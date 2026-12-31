defmodule Expipe.RuntimeTest do
  # Protocol, slot, lifecycle and growth limits of a real daemon.
  use Expipe.RuntimeCase, async: true

  @moduletag :tmp_dir
  @moduletag timeout: 120_000

  # Sends raw bytes, without the framing of the socket driver.
  defp raw(socket, bytes) do
    {:ok, conn} = :gen_tcp.connect({:local, socket}, 0, [:binary, active: false])
    :ok = :gen_tcp.send(conn, bytes)
    conn
  end

  defp frame(payload), do: <<byte_size(payload)::32, payload::binary>>

  describe "requests" do
    test "two requests are answered by the same VM, which counts them", %{socket: s} do
      pid = start_runtime(s)
      assert %{"requests" => "0", "busy" => "0", "protocol" => "3"} = status(s)
      assert %{status: 0, out: "ABC\n", err: ""} = eval(s, "String.upcase()", "abc")
      assert %{"requests" => "1", "os_pid" => ^pid} = status(s)
      assert %{status: 0, out: out} = eval(s, "then(fn _ -> System.pid() end)")
      assert out == pid <> "\n"
      assert %{"requests" => "2", "os_pid" => ^pid} = status(s)
    end

    test "status names version, uptime and all limits", %{socket: s} do
      now = System.os_time(:second)

      start_runtime(s, [
        {"EXPIPE_IDLE_TIMEOUT", "77"},
        {"EXPIPE_MAX_REQUESTS", "78"},
        {"EXPIPE_MAX_MEMORY_MB", "790"},
        {"EXPIPE_MAX_ATOMS", "nonsense"}
      ])

      info = status(s)

      assert %{
               "idle_timeout_s" => "77",
               "max_requests" => "78",
               "max_memory_mb" => "790",
               "atom_limit" => limit,
               "version" => version
             } = info

      assert version == Mix.Project.config()[:version]

      assert String.to_integer(info["max_atoms"]) == div(String.to_integer(limit), 2)
      assert abs(String.to_integer(info["started_at"]) - now) < 60
      for key <- ~w(uptime_ms memory_bytes atom_count), do: assert(info[key] =~ ~r/\A\d+\z/)
      refute is_map_key(info, "stopping")
    end

    test "a second request is refused as busy and served after the first", %{socket: s} do
      start_runtime(s)
      assert {:accepted, first} = open(s, ["--", "String.upcase()"])
      assert %{"busy" => "1"} = status(s)
      assert {:refused, 2, _} = open(s, ["--", "lines()"])
      send_input(first, "first")
      assert %{status: 0, out: "FIRST\n"} = result(first)
      # Right after X: the slot was freed before X was sent.
      assert %{status: 0, out: "[]\n"} = eval(s, "lines()")
      assert %{"busy" => "0", "requests" => "2"} = status(s)
    end

    test "the slot is free as soon as X was read, every time", %{socket: s} do
      pid = start_runtime(s)
      for i <- 1..200, do: assert(%{status: 0} = eval(s, "String.length()", "#{i}"))
      assert %{"requests" => "200", "os_pid" => ^pid} = status(s)
    end

    test "a failed evaluation is followed by a healthy one", %{socket: s} do
      pid = start_runtime(s)

      for expr <- [
            ~s{then(fn _ -> raise "x" end)},
            "then(fn _ -> exit(:x) end)",
            "then(fn _ -> throw(:x) end)",
            "then(fn _ -> Process.exit(self(), :kill) end)",
            "nope()"
          ] do
        assert %{status: 1, out: "", err: "expipe: " <> _} = eval(s, expr)
        assert %{status: 0, out: "[\"a\"]\n", err: ""} = eval(s, "lines()", "a\n")
      end

      assert %{"os_pid" => ^pid} = status(s)
    end

    test "large input and output", %{socket: s} do
      start_runtime(s)
      size = 48 * 1024 * 1024
      data = String.duplicate("abcdefg\n", div(size, 8))
      assert %{status: 0, out: out, err: ""} = eval(s, "byte_size()", data)
      assert out == "#{size}\n"
      assert %{status: 0, out: ^data, err: ""} = eval(s, "then(fn x -> x end)", data)
      assert %{status: 0, out: "0\n"} = eval(s, "byte_size()", "")
    end

    test "W17 the runtime asks for input once, and only for a valid expression", %{socket: s} do
      start_runtime(s)

      frames = fn args ->
        assert {:accepted, conn} = open(s, args)

        fn -> :gen_tcp.recv(conn, 0, 30_000) end
        |> Stream.repeatedly()
        |> Enum.reduce_while([], fn
          {:ok, "R"}, acc -> {:cont, [:wanted | :gen_tcp.send(conn, "Z") && acc]}
          {:ok, <<type, _::binary>>}, acc -> {:cont, [<<type>> | acc]}
          {:error, :closed}, acc -> {:halt, Enum.reverse(acc)}
        end)
      end

      assert frames.(["|>", "lines()"]) == [:wanted, "O", "X"]
      # Compiling comes after the input, as in a one-shot call.
      assert frames.(["nope()"]) == [:wanted, "E", "X"]
      for args <- [["--help"], ["--version"]], do: assert(frames.(args) == ["O", "X"])

      for args <- [[], ["-x"], ["a", "b"], ["--", " "], ["--", "Enum.map("], ["lines(); 1"]],
          do: assert(frames.(args) == ["E", "X"])
    end

    test "usage and syntax errors answer without any input", %{socket: s} do
      start_runtime(s)

      for {args, code} <- [{["--help"], 0}, {["--version"], 0}, {[], 2}, {["--", "Enum.map("], 2}] do
        assert {:accepted, conn} = open(s, args)
        assert %{status: ^code} = result(conn)
      end

      # Input that nobody reads does not get in the way of the answer.
      assert {:accepted, conn} = open(s, ["--", "Enum.map("])
      for _ <- 1..3, do: :gen_tcp.send(conn, ["D", String.duplicate("x", 65_536)])
      assert %{status: 2, err: "expipe: 1:9: syntax error" <> _} = result(conn)
      assert %{status: 0} = eval(s, "lines()")
    end
  end

  describe "protocol errors" do
    test "a first frame that is not this protocol is closed without a reply", %{socket: s} do
      start_runtime(s)

      for payload <- ["", "Q", "hello", "QXQ" <> <<3::16>>, "RXP" <> <<3::16>>, "SXP", "D"] do
        conn = raw(s, frame(payload))
        assert {:error, :closed} = :gen_tcp.recv(conn, 0, 5_000)
      end

      assert %{"requests" => "0"} = status(s)
    end

    test "a request that cannot be decoded is refused", %{socket: s} do
      start_runtime(s)
      good = request(["--", "lines()"])

      for payload <- [
            "QXP" <> <<3::16>>,
            "QXP" <> <<1>>,
            binary_part(good, 0, byte_size(good) - 1),
            good <> "x",
            "QXP" <> <<3::16, 0xFFFFFFFF::32>>,
            "QXP" <> <<3::16, 1::32, "/", 0xFFFFFFFF::32>>,
            "QXP" <> <<3::16, 0::32, 1::32, "/", 0xFFFFFFFF::32>>
          ] do
        {:ok, conn} = connect(s)
        :ok = :gen_tcp.send(conn, payload)
        assert {:ok, <<?N, 5, _::binary>>} = :gen_tcp.recv(conn, 0, 5_000)
        assert {:error, :closed} = :gen_tcp.recv(conn, 0, 5_000)
      end

      assert %{status: 0} = eval(s, "lines()")
    end

    test "the frame limit is 1 MiB of payload", %{socket: s} do
      start_runtime(s)
      overhead = byte_size(request(["--", ""]))
      largest = "String.length()" |> String.pad_trailing(1_048_577 - overhead)
      assert byte_size(request(["--", largest])) == 1_048_577
      assert %{status: 0, out: "3\n"} = eval(s, largest, "abc")

      conn = raw(s, <<1_048_578::32, "QXP", 3::16>>)
      assert {:error, :closed} = :gen_tcp.recv(conn, 0, 2_000)
      conn = raw(s, <<0xFFFFFFFF::32, "QXP", 3::16>>)
      assert {:error, :closed} = :gen_tcp.recv(conn, 0, 2_000)
    end

    test "a partial first frame followed by silence is closed after the timeout", %{socket: s} do
      start_runtime(s, [{"EXPIPE_FIRST_FRAME_TIMEOUT_MS", "300"}])
      full = frame(request(["--", "lines()"]))

      for part <- ["", binary_part(full, 0, 2), binary_part(full, 0, byte_size(full) - 1)] do
        conn = raw(s, part)
        assert {:error, :timeout} = :gen_tcp.recv(conn, 0, 100)
        assert {:error, :closed} = :gen_tcp.recv(conn, 0, 3_000)
      end

      # A connection in this state holds nothing up.
      _open = raw(s, "\0")
      assert %{status: 0} = eval(s, "lines()")
    end

    test "connections that send nothing are neither requests nor activity", c do
      %{socket: s, dir: dir} = c

      pid =
        start_runtime(s, [
          {"EXPIPE_IDLE_TIMEOUT", "2"},
          {"EXPIPE_FIRST_FRAME_TIMEOUT_MS", "200"},
          {"EXPIPE_KEEP_LOG", "1"}
        ])

      # Half of them close at once, the others wait to be closed.
      silent =
        spawn_link(fn ->
          for i <- Stream.iterate(1, &(&1 + 1)) do
            with {:ok, conn} when rem(i, 2) == 0 <- connect(s), do: :gen_tcp.close(conn)
            Process.sleep(20)
          end
        end)

      assert gone?(pid)
      Process.unlink(silent)
      Process.exit(silent, :kill)
      assert File.ls!(dir) == ["s.sock.log"]
      assert [started, stopped] = File.read!(s <> ".log") |> String.split("\n", trim: true)
      assert started =~ "event=started"
      assert stopped =~ "event=stopped reason=idle"
    end

    test "Q of another version is refused, S and T are answered", %{socket: s} do
      pid = start_runtime(s)
      assert {:refused, 1, message} = open(s, ["--", "lines()"], version: 2)
      assert message =~ "supported: 3"
      assert {:refused, 1, _} = open(s, ["--", "lines()"], version: 4)
      assert %{"protocol" => "3", "os_pid" => ^pid} = status(s, 999)
      assert %{"protocol" => "3", "stopping" => "1"} = terminate(s, 999)
      assert gone?(pid)
    end

    test "a wrong frame after A ends the request; the next one works", %{socket: s, tmp_dir: d} do
      pid = start_runtime(s)
      touch = ~s{then(fn _ -> File.write!("ran", "x") end)}

      for bad <- ["Q", "D", "", "Dx" <> String.duplicate("x", 65_536), "Zx"] do
        assert {:accepted, conn} = open(s, ["--", touch], cwd: d)
        wanted(conn)
        :gen_tcp.send(conn, bad)
        assert {:lost, _} = result(conn)
      end

      refute File.exists?(Path.join(d, "ran"))
      assert %{"os_pid" => ^pid, "busy" => "0", "requests" => "0"} = status(s)
      assert %{status: 0} = eval(s, "lines()")
    end
  end

  describe "end of the VM" do
    test "T ends the process and removes socket and lock file", %{socket: s, dir: dir} do
      pid = start_runtime(s)
      File.write!(s <> ".lock", "")
      assert %{"stopping" => "1", "os_pid" => ^pid} = terminate(s)
      # Already gone when T is answered.
      assert File.ls!(dir) == []
      assert gone?(pid)
      assert {:error, :enoent} = connect(s)
    end

    test "W24 U ends an idle runtime only, in any version", %{socket: s, dir: dir} do
      pid = start_runtime(s)
      {:accepted, conn} = open(s, ["--", "String.upcase()"])
      assert {:ok, <<?N, 2, _::binary>>} = terminate_idle(s)
      assert %{status: 0, out: "ABC\n"} = result(conn, "abc")
      assert %{status: 0, out: "ABC\n"} = eval(s, "String.upcase()", "abc")
      assert %{"stopping" => "1", "os_pid" => ^pid, "requests" => "2"} = terminate_idle(s, 999)
      assert File.ls!(dir) == []
      assert gone?(pid)
    end

    test "T lets a running request finish", %{socket: s, dir: dir} do
      pid = start_runtime(s)
      assert {:accepted, conn} = open(s, ["--", "String.upcase()"])
      assert %{"stopping" => "1", "busy" => "1"} = terminate(s)
      assert File.ls!(dir) == []
      send_input(conn, "abc")
      assert %{status: 0, out: "ABC\n"} = result(conn)
      assert gone?(pid)
    end

    test "idle expiry ends the process; requests postpone it", %{socket: s, dir: dir} do
      pid = start_runtime(s, [{"EXPIPE_IDLE_TIMEOUT", "2"}])
      File.write!(s <> ".lock", "")

      for _ <- 1..4 do
        Process.sleep(700)
        assert %{status: 0} = eval(s, "lines()")
      end

      # A running request is not idle, however slow its input.
      assert {:accepted, conn} = open(s, ["--", "lines()"])
      Process.sleep(2_500)
      send_input(conn, "")
      assert %{status: 0} = result(conn)

      # Status requests do not keep a VM alive.
      started = System.monotonic_time(:millisecond)
      assert wait(fn -> not is_map(status(s)) end)
      assert (System.monotonic_time(:millisecond) - started) in 1_500..5_000
      assert gone?(pid)
      assert File.ls!(dir) == []
    end

    test "SIGTERM removes the files", %{socket: s, dir: dir} do
      pid = start_runtime(s)
      System.cmd("kill", ["-TERM", pid])
      assert gone?(pid)
      assert File.ls!(dir) == []
    end

    test "an expression that stops the VM gets no second run", %{socket: s, dir: dir} do
      pid = start_runtime(s)
      assert {:lost, :closed} = eval(s, "then(fn _ -> System.halt(3) end)")
      assert gone?(pid)
      # Not an orderly exit: the stale socket is replaced by the next start.
      new = start_runtime(s)
      assert new != pid

      expr = "then(fn _ -> System.stop(3); Process.sleep(:infinity) end)"
      assert {:lost, :closed} = eval(s, expr)
      assert gone?(new)
      assert File.ls!(dir) == []
    end

    test "a signal to a VM that is already stopping leaves the files of its successor", c do
      %{socket: s, dir: dir, tmp_dir: d} = c
      pid = start_runtime(s, [{"EXPIPE_KEEP_LOG", "1"}])
      # Once the old VM does not listen any more, a new socket can get the number of
      # the old one. A second name of the old file has it for certain.
      kept = Path.join(d, "kept")
      File.ln!(s, kept)
      assert {:accepted, conn} = open(s, ["--", "then(fn _ -> Process.sleep(:infinity) end)"])
      send_input(conn, "")
      assert %{"stopping" => "1"} = terminate(s)
      assert File.ls!(dir) == ["s.sock.log"]

      File.rename!(kept, s)
      File.write!(s <> ".lock", "of the successor")
      System.cmd("kill", ["-TERM", pid])
      assert gone?(pid)
      assert Enum.sort(File.ls!(dir)) == ["s.sock", "s.sock.lock", "s.sock.log"]
      # It has stopped once, and for the first reason.
      assert [{^pid, "stopped", "terminated"}] = logged_ends(s, 1)
    end

    test "files of a newer VM at the same path are left alone", %{socket: s, dir: dir} do
      old = start_runtime(s)
      assert {:accepted, conn} = open(s, ["--", "lines()"])
      File.rm!(s)
      new = start_runtime(s)
      assert new != old
      File.write!(s <> ".lock", "")

      send_input(conn, "")
      assert %{status: 0} = result(conn)
      System.cmd("kill", ["-TERM", old])
      assert gone?(old)
      assert Enum.sort(File.ls!(dir)) == ["s.sock", "s.sock.lock"]
      assert %{"os_pid" => ^new} = status(s)
      assert %{status: 0} = eval(s, "lines()")
    end

    test "a VM whose socket file disappeared ends", %{socket: s, dir: dir} do
      pid = start_runtime(s)
      File.rm_rf!(dir)
      assert gone?(pid)
    end
  end

  describe "W12 the end of the shell" do
    # A process that stands in for the shell. The VM of the tests is its parent
    # and collects its status at once.
    defp shell do
      port = Port.open({:spawn_executable, "/bin/sleep"}, args: ["600"])
      {:os_pid, pid} = Port.info(port, :os_pid)
      pid = to_string(pid)
      on_exit(fn -> if alive?(pid), do: signal("KILL", pid) end)
      pid
    end

    defp signal(name, pid), do: System.cmd("kill", ["-" <> name, pid], stderr_to_stdout: true)

    defp watching(shell, seconds \\ 1),
      do: [{"EXPIPE_SESSION_PID", shell}, {"EXPIPE_SESSION_CHECK", to_string(seconds)}]

    test "the VM ends and removes its files when the shell is gone", %{socket: s, dir: dir} do
      shell = shell()
      pid = start_runtime(s, [{"EXPIPE_KEEP_LOG", "1"} | watching(shell)])
      File.write!(s <> ".lock", "")
      Process.sleep(2_500)
      assert %{"session_pid" => ^shell, "os_pid" => ^pid} = status(s)
      assert %{status: 0} = eval(s, "lines()")

      signal("KILL", shell)
      assert wait(fn -> not alive?(pid) end, 3_000)
      assert File.ls!(dir) == ["s.sock.log"]
      assert File.read!(s <> ".log") =~ ~r/event=stopped reason=session_ended\n\z/
    end

    test "also when the shell was gone before the VM was ready", %{socket: s, dir: dir} do
      shell = shell()
      signal("KILL", shell)
      assert wait(fn -> not alive?(shell) end)
      # The VM may be gone before it could be asked anything; its log stays.
      assert {"", 0} = launch(s, [{"EXPIPE_KEEP_LOG", "1"} | watching(shell)])
      log = s <> ".log"
      assert wait(fn -> File.exists?(log) and File.read!(log) =~ "reason=session_ended" end)
      assert wait(fn -> vms(dir) == [] end)
      assert File.ls!(dir) == ["s.sock.log"]
    end

    test "looking for the shell does not need the file server", %{socket: s} do
      start_runtime(s, watching(shell(), 3600))
      # As while an expression reads a file that never answers.
      expr =
        "then(fn _ -> :ok = :sys.suspend(:file_server_2); " <>
          "task = Task.async(fn -> Expipe.Runtime.Session.gone?(String.to_integer(System.pid())) end); " <>
          "answer = Task.yield(task, 3_000) || Task.shutdown(task, :brutal_kill); " <>
          ":ok = :sys.resume(:file_server_2); inspect(answer) end)"

      assert %{status: 0, out: "{:ok, false}\n"} = eval(s, expr)
    end

    test "a stopped shell keeps its runtime", %{socket: s} do
      shell = shell()
      pid = start_runtime(s, watching(shell))
      signal("STOP", shell)
      Process.sleep(2_500)
      assert %{"os_pid" => ^pid} = status(s)
      signal("CONT", shell)
      assert %{status: 0} = eval(s, "lines()")
      assert %{"os_pid" => ^pid, "requests" => "1"} = status(s)
    end

    test "without a usable process id nobody is watched", %{socket: s, dir: dir} do
      for {value, n} <- Enum.with_index([nil, "", "0", "-5", "12x"]) do
        socket = Path.join(dir, "#{n}.sock")
        pid = start_runtime(socket, watching(value))
        refute is_map_key(status(socket), "session_pid")
        {socket, pid}
      end
      |> tap(fn _ -> Process.sleep(2_000) end)
      |> Enum.each(fn {socket, pid} -> assert %{"os_pid" => ^pid} = status(socket) end)

      refute File.exists?(s)
    end

    # So that an interrupted `mix test`, which cannot clean up, leaves no VM.
    test "the runtimes of the tests watch the VM of the tests", %{socket: s} do
      start_runtime(s)
      assert status(s)["session_pid"] == System.pid()
    end

    test "a running request finishes, once", %{socket: s, dir: dir, tmp_dir: d} do
      shell = shell()
      pid = start_runtime(s, watching(shell))
      touch = ~s{tap(fn _ -> File.write!("runs", "x", [:append]); Process.sleep(2_500) end)}
      assert {:accepted, conn} = open(s, ["--", touch], cwd: d)
      send_input(conn, "abc")
      assert wait(fn -> File.exists?(Path.join(d, "runs")) end)
      signal("KILL", shell)
      # Nothing new is accepted, and the client that is there gets its answer.
      assert wait(fn -> File.ls!(dir) == [] end, 2_000)
      assert %{status: 0, out: "abc\n"} = result(conn)
      assert gone?(pid)
      assert File.read!(Path.join(d, "runs")) == "x"
    end

    test "looking for the shell is not taken for a leak", %{socket: s} do
      pid = start_runtime(s, watching(shell(), 3600))

      # A port of the process that looks, as while `kill -0` runs.
      expr =
        ~S'then(fn _ -> port = Port.open({:spawn_executable, "/bin/cat"}, []); ' <>
          "Port.connect(port, :sys.get_state(Expipe.Runtime.Server).watch); " <>
          ~S'Process.unlink(port); "ok" end)'

      assert %{status: 0, out: "ok\n"} = eval(s, expr)
      assert %{status: 0} = eval(s, "lines()")
      assert %{"os_pid" => ^pid, "requests" => "2"} = status(s)
    end

    test "an expression that kills the watch ends the VM", %{socket: s, dir: dir} do
      pid = start_runtime(s, watching(shell(), 3600))
      expr = "tap(fn _ -> Process.exit(:sys.get_state(Expipe.Runtime.Server).watch, :kill) end)"
      assert %{status: 0} = eval(s, expr)
      assert gone?(pid)
      assert File.ls!(dir) == []
    end
  end

  describe "start" do
    # The VMs that have logged their end, as soon as there are `count`.
    defp logged_ends(socket, count) do
      with {:ok, log} <- File.read(socket <> ".log") do
        ends =
          for [_ | fields] <-
                Regex.scan(~r/os_pid=(\d+) event=(not_started|stopped) reason=(\w+)\n/, log),
              do: List.to_tuple(fields)

        if length(ends) == count, do: ends
      else
        _ -> nil
      end
    end

    test "two launches for one socket leave one VM", %{socket: s, dir: dir} do
      pid = start_runtime(s)
      assert {"", 0} = launch(s, [{"EXPIPE_KEEP_LOG", "1"}])
      # Only the second VM writes a log. It says there that it gives up, so it
      # has been there, and its process must end.
      assert [{second, "not_started", "already_running"}] = wait(fn -> logged_ends(s, 1) end)
      assert second != pid
      assert gone?(second)
      assert vms(dir) == [pid]
      assert %{"os_pid" => ^pid} = status(s)
    end

    test "simultaneous launches leave one VM, also over a stale socket", %{socket: s, dir: dir} do
      old = start_runtime(s)
      System.cmd("kill", ["-KILL", old])
      assert gone?(old)
      assert File.exists?(s)

      launch = fn -> launch(s, [{"EXPIPE_KEEP_LOG", "1"}]) end
      1..4 |> Enum.map(fn _ -> Task.async(launch) end) |> Task.await_many(30_000)
      # Three have been there and have given up; the fourth serves the socket.
      # One that lost its socket file to another needs a second to notice.
      ended = wait(fn -> logged_ends(s, 3) end)
      assert is_list(ended), "log: #{inspect(File.read(s <> ".log"))}"
      for {os_pid, _, _} <- ended, do: assert(gone?(os_pid))
      assert is_map(status(s))
      assert [status(s)["os_pid"]] == vms(dir)
      assert %{status: 0} = eval(s, "lines()")
    end

    # The boots above rarely end at the same moment. These VMs run only the code that
    # opens the socket, for one path after the other, each at an agreed time.
    @opens ~S"""
    [dir, uid, paths] = System.argv()
    alias Expipe.Runtime.Endpoint
    new = &Endpoint.new(Path.join(dir, &1), String.to_integer(uid), false)
    # Loads the code.
    {:ok, first} = Endpoint.open(new.("first" <> System.pid()))
    Endpoint.close(first)
    IO.puts("ready")
    start = IO.gets("") |> String.trim() |> String.to_integer()
    now = fn -> System.os_time(:microsecond) end

    results =
      for n <- 1..String.to_integer(paths) do
        at = start + n * 10_000
        Process.sleep(max(div(at - now.(), 1000) - 1, 0))
        Enum.find(Stream.repeatedly(now), &(&1 >= at))
        Endpoint.open(new.("#{n}"))
      end

    IO.puts("opened")
    IO.gets("")

    IO.puts(Enum.map_join(results, " ", fn
      {:ok, open} -> if(Endpoint.ours?(open), do: "own", else: "lost")
      {:error, reason} -> reason
    end))

    # Listens until the test closes the pipe.
    IO.gets("")
    """

    test "VMs that open a stale socket at the same instant: one takes it for its own", c do
      %{dir: dir} = c
      paths = 150
      File.mkdir!(dir)
      File.chmod!(dir, 0o700)

      for n <- 1..paths do
        {:ok, listener} = :gen_tcp.listen(0, ifaddr: {:local, Path.join(dir, "#{n}")})
        :gen_tcp.close(listener)
      end

      args = ["-pa", Expipe.ProcessCase.ebin(), "-e", @opens, "--", dir]
      args = args ++ ["#{File.stat!(dir).uid}", "#{paths}"]
      options = [:binary, line: 100_000, args: args]

      vms =
        for _ <- 1..4,
            do: Port.open({:spawn_executable, System.find_executable("elixir")}, options)

      line = fn vm ->
        assert_receive {^vm, {:data, {:eol, line}}}, 30_000
        line
      end

      for vm <- vms, do: assert(line.(vm) == "ready")
      start = System.os_time(:microsecond) + 100_000
      for vm <- vms, do: Port.command(vm, "#{start}\n")
      for vm <- vms, do: assert(line.(vm) == "opened")
      # Only now is it certain who has which file.
      for vm <- vms, do: Port.command(vm, "\n")
      results = for vm <- vms, do: vm |> line.() |> String.split()

      owners = Enum.zip_with(results, fn path -> Enum.count(path, &(&1 == "own")) end)
      assert Enum.frequencies(owners) == %{1 => paths}

      assert results |> List.flatten() |> Enum.uniq() |> Enum.sort() |> List.delete("lost") ==
               ["already_running", "own"]

      assert length(File.ls!(dir)) == paths
      Enum.each(vms, &Port.close/1)
    end

    test "the directory and the socket are private", %{socket: s, dir: dir} do
      start_runtime(s)
      assert Bitwise.band(File.lstat!(dir).mode, 0o777) == 0o700
      assert Bitwise.band(File.lstat!(s).mode, 0o777) == 0o600
    end

    # Runs the launcher with an `elixir` that does not detach the VM but records
    # its process id, output and exit status. A VM that refuses its socket is
    # there for a fraction of a second; looking for it in the process list can
    # miss it. Returns the status once the VM has ended by itself.
    defp launch_and_wait(socket, dir) do
      bin = Path.join(dir, "bin")
      File.rm_rf!(bin)
      File.mkdir!(bin)

      File.write!(Path.join(bin, "elixir"), """
      #!/bin/sh
      [ "$1 $2" = "--erl -detached +Bd +fnu" ] || { echo "unexpected: $*"; exit 1; }
      shift 2
      (
        sh -c 'echo $$ > "$0/pid"; exec "$@"' "$BIN" "$ELIXIR" --erl "-noinput +Bd +fnu" "$@"
        echo $? > "$BIN/status.new"
        mv "$BIN/status.new" "$BIN/status"
      ) > "$BIN/output" 2>&1 < /dev/null &
      """)

      File.chmod!(Path.join(bin, "elixir"), 0o755)

      env = [
        {"PATH", bin <> ":" <> System.get_env("PATH")},
        {"BIN", bin},
        {"ELIXIR", System.find_executable("elixir")}
      ]

      assert {"", 0} = launch(socket, env)
      ended = wait(fn -> File.exists?(Path.join(bin, "status")) end)
      # A VM that has not refused serves the socket now and must not stay.
      with nil <- ended,
           {:ok, pid} <- File.read(Path.join(bin, "pid")),
           do: kill(String.trim(pid))

      read = &File.read(Path.join(bin, &1))
      assert ended, "the VM did not end: #{inspect(pid: read.("pid"), output: read.("output"))}"
      {:ok, status} = read.("status")
      {String.trim(status), read.("output")}
    end

    test "an unsafe directory or socket path is refused", %{socket: s, dir: dir, tmp_dir: d} do
      # `halt()`: the VM has booted, has checked the path and has given up.
      refused = fn path ->
        assert launch_and_wait(path, d) == {"0", {:ok, ""}}
        assert vms(dir) == []
      end

      File.mkdir!(dir)
      File.chmod!(dir, 0o750)
      refused.(s)
      assert File.ls!(dir) == []
      # Checked, not repaired.
      assert Bitwise.band(File.lstat!(dir).mode, 0o777) == 0o750

      File.chmod!(dir, 0o700)
      File.write!(s, "a file")
      refused.(s)
      assert File.read!(s) == "a file"

      # A symbolic link to a private directory.
      private = Path.join(d, "private")
      File.mkdir!(private)
      File.chmod!(private, 0o700)
      File.ln_s!(private, Path.join(dir, "link"))
      refused.(Path.join(dir, "link/s.sock"))
      assert File.ls!(private) == []
    end

    test "the launcher returns at once and the VM holds none of its descriptors", %{socket: s} do
      script = ~S'''
      exec 5>&1
      "$1" start "$2" | cat
      echo "launched"
      '''

      {us, {out, 0}} =
        :timer.tc(fn ->
          System.cmd("/bin/sh", ["-c", script, "sh", launcher(), s],
            env: [{"EXPIPE_EBIN", Expipe.ProcessCase.ebin()}],
            stderr_to_stdout: true
          )
        end)

      # System.cmd/3 itself returns only when nobody holds its pipe.
      assert out == "launched\n"
      assert us < 5_000_000
      assert wait(fn -> is_map(status(s)) end)
    end

    test "the launcher reports missing code, missing elixir and wrong arguments", c do
      env = fn vars -> [stderr_to_stdout: true, env: vars] end

      assert {out, 127} =
               System.cmd(launcher(), ["start", c.socket], env.([{"EXPIPE_EBIN", c.tmp_dir}]))

      assert out =~ ~r/\Aexpipe-runtime: compiled code not found in .*\n\z/

      vars = [{"EXPIPE_EBIN", Expipe.ProcessCase.ebin()}, {"PATH", "/usr/bin:/bin"}]

      if System.find_executable("elixir") not in ["/usr/bin/elixir", "/bin/elixir"] do
        assert {out, 127} = System.cmd(launcher(), ["start", c.socket], env.(vars))
        assert out =~ ~r/\Aexpipe-runtime: elixir not found.*\n\z/
      end

      for args <- [[], ["start"], ["stop", c.socket], ["start", "relative.sock"]] do
        assert {"expipe-runtime: " <> _, 2} = System.cmd(launcher(), args, env.([]))
      end
    end

    test "the launcher works in a deleted directory", %{socket: s, tmp_dir: d} do
      script =
        ~S(mkdir gone && cd gone && rmdir ../gone && "$1" start "$2" </dev/null >/dev/null 2>&1)

      env = [{"EXPIPE_EBIN", Expipe.ProcessCase.ebin()}]
      assert {_, 0} = System.cmd("/bin/sh", ["-c", script, "sh", launcher(), s], cd: d, env: env)
      assert wait(fn -> is_map(status(s)) end)
      assert %{status: 0} = eval(s, "lines()")
    end

    test "the installed layout is found relative to the launcher", c do
      File.mkdir_p!(Path.join(c.tmp_dir, "lib/libexec"))
      copy = Path.join(c.tmp_dir, "lib/libexec/expipe-runtime")
      File.cp!(launcher(), copy)
      File.cp_r!(Expipe.ProcessCase.ebin(), Path.join(c.tmp_dir, "lib/ebin"))
      link = Path.join(c.tmp_dir, "link")
      File.ln_s!(copy, link)

      assert {"", 0} = System.cmd(link, ["start", c.socket], env: [{"EXPIPE_EBIN", nil}])
      assert wait(fn -> is_map(status(c.socket)) end)

      expr = "then(fn _ -> List.to_string(:code.which(Expipe.CLI)) end)"
      assert %{out: out} = eval(c.socket, expr)
      assert out =~ "/lib/ebin/"
    end

    test "the VM is not distributed, whatever the environment asks for", %{socket: s} do
      start_runtime(s, [
        {"ERL_FLAGS", "-sname expipe_test"},
        {"ERL_AFLAGS", "-sname expipe_test"},
        {"ELIXIR_ERL_OPTIONS", "-sname expipe_test"}
      ])

      expr = "then(fn _ -> {Node.alive?(), Process.whereis(:net_kernel)} end)"
      assert %{out: "{false, nil}\n"} = eval(s, expr)

      # The only network-like port is the Unix socket listener and this connection.
      expr =
        "then(fn _ -> for {:ok, {a, _}} <- Enum.map(Port.list(), &:inet.sockname/1), do: a end)"

      assert %{out: out} = eval(s, expr)
      assert out |> Code.eval_string() |> elem(0) |> Enum.uniq() == [:local]
    end
  end

  describe "cancellation" do
    test "a disconnect stops a running expression and recycles", %{socket: s, tmp_dir: d} do
      pid = start_runtime(s)
      beat = Path.join(d, "beat")

      # A process of the expression that is not linked to it.
      expr = """
      then(fn _ ->
        spawn(fn -> Enum.each(1..100_000, fn i -> File.write!("beat", "\#{i}"); Process.sleep(5) end) end)
        Process.sleep(:infinity)
      end)
      """

      assert {:accepted, conn} = open(s, ["--", expr], cwd: d)
      send_input(conn, "")
      assert wait(fn -> File.exists?(beat) end)
      assert vms(Path.dirname(s)) == [pid]
      :gen_tcp.close(conn)

      assert gone?(pid)
      last = File.read!(beat)
      Process.sleep(100)
      assert File.read!(beat) == last
      assert File.ls!(Path.dirname(s)) == []

      assert start_runtime(s) != pid
      assert %{status: 0, out: "[]\n"} = eval(s, "lines()")
    end

    test "a disconnect while the expression computes or writes", %{socket: s} do
      for expr <- [
            ~s{then(fn _ -> IO.puts("yes"); Enum.reduce(Stream.cycle([1]), 0, &+/2) end)},
            ~s{then(fn _ -> Enum.each(Stream.cycle([1]), fn _ -> IO.puts("yes") end) end)}
          ] do
        pid = start_runtime(s)
        assert {:accepted, conn} = open(s, ["--", expr])
        send_input(conn, "")
        # The expression is running.
        assert {:ok, "Oyes\n" <> _} = :gen_tcp.recv(conn, 0, 30_000)
        assert %{"busy" => "1"} = status(s)
        :gen_tcp.close(conn)
        assert gone?(pid)
      end
    end

    test "a disconnect before the end of the input runs nothing", %{socket: s, tmp_dir: d} do
      pid = start_runtime(s)

      partial = fn conn ->
        :ok = wanted(conn)
        :gen_tcp.send(conn, "Dpartial")
      end

      for send <- [fn _ -> :ok end, partial] do
        assert {:accepted, conn} =
                 open(s, ["--", ~s{then(fn _ -> File.write!("ran", "x") end)}], cwd: d)

        send.(conn)
        Process.sleep(50)
        :gen_tcp.close(conn)
        assert wait(fn -> status(s)["busy"] == "0" end)

        assert %{status: 0, out: "/\n"} = eval(s, "then(fn _ -> File.cwd!() end)")
      end

      assert %{"os_pid" => ^pid} = status(s)
      refute File.exists?(Path.join(d, "ran"))
    end
  end

  describe "recycling" do
    # The answer is complete, and socket and process are gone afterwards.
    defp assert_recycled(socket, pid) do
      assert {:error, :enoent} = connect(socket)
      assert gone?(pid)
    end

    test "after the configured number of requests", %{socket: s} do
      pid = start_runtime(s, [{"EXPIPE_MAX_REQUESTS", "3"}])
      for _ <- 1..2, do: assert(%{status: 0} = eval(s, "lines()"))
      assert %{"os_pid" => ^pid} = status(s)
      assert %{status: 0, out: "[]\n"} = eval(s, "lines()")
      assert_recycled(s, pid)
      assert start_runtime(s) != pid
    end

    test "above the memory limit", %{socket: s} do
      pid = start_runtime(s, [{"EXPIPE_MAX_MEMORY_MB", "150"}])
      # Memory that is only used during a request does not count.
      assert %{status: 0} =
               eval(s, ~s{then(fn _ -> byte_size(String.duplicate("x", 300_000_000)) end)})

      assert %{"os_pid" => ^pid} = status(s)
      expr = ~s{then(fn _ -> :persistent_term.put(:big, String.duplicate("x", 200_000_000)) end)}
      assert %{status: 0, out: ":ok\n"} = eval(s, expr)
      assert_recycled(s, pid)
    end

    test "above the atom limit; many unique expressions stay below a bound", %{socket: s} do
      start_runtime(s)
      assert %{status: 0} = eval(s, "then(fn x -> String.length(x) end)", "x")
      before = String.to_integer(status(s)["atom_count"])
      assert terminate(s)
      assert wait(fn -> File.ls!(Path.dirname(s)) == [] end)

      limit = before + 500
      pid = start_runtime(s, [{"EXPIPE_MAX_ATOMS", "#{limit}"}])
      assert %{status: 0} = eval(s, "then(fn x -> String.length(x) end)", "x")
      before = String.to_integer(status(s)["atom_count"])

      {served, peak} =
        Enum.reduce_while(1..2_000, {0, before}, fn i, {_, peak} ->
          name = "unique_name_#{i}"

          assert %{status: 0, out: "1\n"} =
                   eval(s, "then(fn #{name} -> String.length(#{name}) end)", "x")

          case status(s) do
            %{"atom_count" => count} -> {:cont, {i, String.to_integer(count)}}
            _ -> {:halt, {i, peak}}
          end
        end)

      assert served in 100..1_000
      assert peak in before..limit
      assert_recycled(s, pid)

      IO.puts(
        "\natoms: #{before} at start, #{peak} before the recycle, #{served} unique expressions, limit #{limit}"
      )
    end

    test "when a process or a port is left behind", %{socket: s} do
      for expr <- [
            "then(fn _ -> spawn(fn -> Process.sleep(:infinity) end); 1 end)",
            "then(fn _ -> Agent.start(fn -> 1 end); 1 end)",
            ~s|then(fn _ -> spawn(fn -> Port.open({:spawn, "cat"}, []); Process.sleep(:infinity) end); 1 end)|
          ] do
        pid = start_runtime(s)
        assert %{status: 0, out: "1\n"} = eval(s, expr)
        assert_recycled(s, pid)
      end
    end

    test "not when processes and ports end with the request", %{socket: s} do
      pid = start_runtime(s)

      for expr <- [
            "then(fn _ -> Task.async(fn -> 1 end) |> Task.await() end)",
            "then(fn _ -> spawn(fn -> Process.sleep(8) end); 1 end)",
            ~s|then(fn _ -> System.cmd("true", []) end)|
          ],
          _ <- 1..5 do
        assert %{status: status} = eval(s, expr)
        assert status in [0, 1]
      end

      assert %{"os_pid" => ^pid} = status(s)
    end

    test "status requests during evaluations are not taken for leaks", %{socket: s} do
      pid = start_runtime(s)

      poller =
        Task.async(fn ->
          for _ <- 1..300, do: assert(%{"os_pid" => ^pid} = status(s))
        end)

      for _ <- 1..150, do: assert(%{status: 0} = eval(s, "lines()"))
      Task.await(poller, 30_000)
      assert %{"os_pid" => ^pid} = status(s)
    end
  end

  # The numbers of processes and ports say nothing about which ones they are.
  describe "leaks with unchanged counts" do
    # Ends processes the VM had at boot (those of the Logger application) for
    # good and evaluates `then` with `ended`, how many there are fewer now.
    defp after_ending(then) do
      """
      then(fn _ ->
        before = length(Process.list())
        :ok = Application.stop(:logger)
        ended = before - length(Process.list())
        true = ended > 0
        #{then}
      end)
      """
    end

    # As many processes as have ended. Each is running when the request ends.
    @leave_as_many """
    for _ <- 1..ended, do: spawn(fn -> Process.sleep(:infinity) end)
    ^before = length(Process.list())
    :left
    """

    test "processes left behind in place of ended ones recycle", %{socket: s} do
      pid = start_runtime(s)
      assert %{status: 0, out: ":left\n", err: ""} = eval(s, after_ending(@leave_as_many))
      assert_recycled(s, pid)
    end

    test "a restarted process of the VM recycles", %{socket: s} do
      pid = start_runtime(s)

      # Same count, but the new process has lost the state of the old one.
      expr = """
      then(fn _ ->
        old = Process.whereis(:elixir_config)
        monitor = Process.monitor(old)
        Process.exit(old, :kill)
        receive do: ({:DOWN, ^monitor, _, _, _} -> :ok)
        new = Enum.find_value(Stream.cycle([1]), fn _ -> Process.whereis(:elixir_config) end)
        new != old
      end)
      """

      assert %{status: 0, out: "true\n"} = eval(s, expr)
      assert_recycled(s, pid)
    end

    test "a port left behind in place of a closed one recycles", %{socket: s} do
      pid = start_runtime(s)

      # A connection closes its socket shortly before it ends. The one started
      # here stays in that state: a process of the runtime without a port. The
      # port left behind belongs to a process of the VM, so that no process is
      # left with it.
      expr = """
      then(fn _ ->
        parent = self()

        Task.Supervisor.start_child(Expipe.Runtime.Connections, fn ->
          Expipe.Runtime.Connection.mark_internal()
          send(parent, :started)
          Process.sleep(:infinity)
        end)

        receive do: (:started -> :ok)
        port = Port.open({:spawn, "cat"}, [])
        true = Port.connect(port, Process.whereis(:init))
        Process.unlink(port)
      end)
      """

      assert %{status: 0, out: "true\n"} = eval(s, expr)
      assert_recycled(s, pid)
    end

    test "a connection the supervisor still counts hides nothing", %{socket: s} do
      pid = start_runtime(s)

      # A connection ends shortly before its supervisor learns of it. An entry
      # for a process that has ended keeps that moment. It stands for the one
      # process and the one port that a connection has.
      expr = """
      then(fn _ ->
        {ended, monitor} = spawn_monitor(fn -> :ok end)
        receive do: ({:DOWN, ^monitor, _, _, _} -> :ok)

        :sys.replace_state(Expipe.Runtime.Connections, fn state ->
          [{_, child} | _] = Map.to_list(state.children)
          %{state | children: Map.put(state.children, ended, child)}
        end)

        parent = self()

        spawn(fn ->
          Port.open({:spawn, "cat"}, [])
          send(parent, :opened)
          Process.sleep(:infinity)
        end)

        receive do: (:opened -> 1)
      end)
      """

      assert %{status: 0, out: "1\n"} = eval(s, expr)
      assert_recycled(s, pid)
    end

    test "open and refused connections neither hide nor cause a leak", %{socket: s} do
      pid = start_runtime(s)
      silent = for _ <- 1..3, do: s |> connect() |> elem(1)

      # All of them exist when the first request ends.
      assert {:accepted, first} = open(s, ["--", "lines()"])
      assert {:refused, 2, _} = open(s, ["--", "lines()"])
      assert %{"busy" => "1", "os_pid" => ^pid} = status(s)
      send_input(first, "")
      assert %{status: 0} = result(first)
      assert %{"os_pid" => ^pid, "requests" => "1"} = status(s)

      # One fewer, and one process more.
      assert {:accepted, second} =
               open(s, ["--", "then(fn _ -> spawn(fn -> Process.sleep(:infinity) end); 1 end)"])

      :ok = :gen_tcp.close(hd(silent))
      assert %{"busy" => "1"} = status(s)
      send_input(second, "")
      assert %{status: 0, out: "1\n"} = result(second)
      assert_recycled(s, pid)
    end

    test "ended processes of the VM are no leak and hide no later one", %{socket: s} do
      pid = start_runtime(s)

      # Processes that come and go in the same request do not count.
      come_and_go = "Task.await(Task.async(fn -> ended > 0 end))"
      assert %{status: 0, out: "true\n"} = eval(s, after_ending(come_and_go))
      assert %{"os_pid" => ^pid, "requests" => "1"} = status(s)
      for _ <- 1..5, do: assert(%{status: 0} = eval(s, "lines()"))
      assert %{"os_pid" => ^pid, "requests" => "6"} = status(s)

      expr = "then(fn _ -> spawn(fn -> Process.sleep(:infinity) end); 1 end)"
      assert %{status: 0, out: "1\n"} = eval(s, expr)
      assert_recycled(s, pid)
    end

    test "ordinary requests keep the VM", %{socket: s} do
      pid = start_runtime(s)

      expressions = [
        "lines()",
        "then(fn _ -> Task.await(Task.async(fn -> 1 end)) end)",
        "then(fn _ -> {:ok, a} = Agent.start(fn -> 1 end); Agent.stop(a) end)",
        ~s|then(fn _ -> System.cmd("true", []) end)|,
        ~s|then(fn _ -> File.exists?("/") end)|
      ]

      for i <- 1..100 do
        expr = Enum.at(expressions, rem(i, length(expressions)))
        assert %{status: 0, err: ""} = eval(s, expr)
        count = "#{i}"
        assert %{"os_pid" => ^pid, "requests" => ^count} = status(s)
      end
    end

    test "the check still works after a cancelled request", %{socket: s} do
      pid = start_runtime(s)
      # Before the end of the input: the VM stays.
      assert {:accepted, conn} = open(s, ["--", "lines()"])
      :gen_tcp.close(conn)
      assert wait(fn -> status(s)["busy"] == "0" end)
      assert %{status: 0, out: "[]\n"} = eval(s, "lines()")
      assert %{"os_pid" => ^pid, "requests" => "1"} = status(s)
      assert %{status: 0, out: ":left\n"} = eval(s, after_ending(@leave_as_many))
      assert_recycled(s, pid)

      # While the expression runs: the VM ends, the next one is healthy.
      pid = start_runtime(s)

      assert {:accepted, conn} =
               open(s, ["--", ~s|then(fn _ -> IO.puts("on"); Process.sleep(:infinity) end)|])

      send_input(conn, "")
      assert {:ok, "Oon\n"} = :gen_tcp.recv(conn, 0, 10_000)
      :gen_tcp.close(conn)
      assert gone?(pid)
      new = start_runtime(s)
      for _ <- 1..2, do: assert(%{status: 0} = eval(s, "lines()"))
      assert %{"os_pid" => ^new, "requests" => "2"} = status(s)
    end
  end

  describe "privacy" do
    @marker "SYNTHETIC-MARKER-51b7"

    test "nothing of a request is written; a crash leaves no dump", c do
      %{socket: s, dir: dir, tmp_dir: d} = c
      work = Path.join(d, @marker)
      File.mkdir!(work)

      opts = [
        cwd: work,
        # The request must not be able to turn dumps back on.
        env: ["M=" <> @marker, "ERL_CRASH_DUMP_BYTES=9999999", "ERL_CRASH_DUMP_SECONDS=30"]
      ]

      assert_clean = fn ->
        for file <- File.ls!(dir), {:ok, data} <- [File.read(Path.join(dir, file))] do
          refute data =~ @marker, "marker in #{file}"
          assert data == "" or file == "s.sock.log"
        end

        assert File.ls!(work) == []
        refute File.exists?("/erl_crash.dump")
      end

      pid = start_runtime(s, [{"EXPIPE_KEEP_LOG", "1"}])

      for expr <- [
            ~s{then(fn x -> x <> "#{@marker}" end)},
            ~s{then(fn x -> raise x <> "#{@marker}" end)},
            ~s|then(fn x -> {pid, ref} = spawn_monitor(fn -> raise x end); receive(do: ({:DOWN, ^ref, _, _, _} -> {pid, 1})) end)|
          ] do
        assert %{status: _} = eval(s, expr, @marker, opts)
        assert_clean.()
      end

      assert Bitwise.band(File.lstat!(s <> ".log").mode, 0o777) == 0o600

      # An abort with a slogan is what writes erl_crash.dump.
      expr = ~s{then(fn _ -> :erlang.halt(~c"#{@marker}") end)}
      assert {:lost, _} = eval(s, expr, @marker, opts)
      assert gone?(pid)
      assert_clean.()

      pid = start_runtime(s, [{"EXPIPE_KEEP_LOG", "1"}])

      assert {:accepted, conn} =
               open(
                 s,
                 ["--", ~s|then(fn _ -> IO.puts("on"); Process.sleep(:infinity) end)|],
                 opts
               )

      send_input(conn, @marker)
      assert {:ok, "Oon\n"} = :gen_tcp.recv(conn, 0, 30_000)
      System.cmd("kill", ["-USR1", pid])
      assert gone?(pid)
      assert_clean.()
      assert File.read!(s <> ".log") =~ ~r/ event=started reason=none\n/
    end

    test "without EXPIPE_KEEP_LOG there is no log", %{socket: s, dir: dir} do
      start_runtime(s)
      assert %{status: 0} = eval(s, "lines()")
      assert File.ls!(dir) == ["s.sock"]
    end
  end
end
