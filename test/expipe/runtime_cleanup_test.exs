# W23. A call is over, but a step of the cleanup after it does not return, or one of the
# preparation of the next call. Four modules with tests, so that they run at the same time.

defmodule Expipe.CleanupCase do
  # What both parts need. `ask/3` starts a call whose cleanup finds an output device in a
  # state that the expression has chosen.
  use ExUnit.CaseTemplate

  import Expipe.BlockedCase
  import Expipe.RuntimeCase
  import Expipe.RuntimeClient

  using do
    quote do
      use Expipe.BlockedCase
      import Expipe.CleanupCase
    end
  end

  # Part of an expression. `during.(DEVICE, FUN)` has an output device call FUN once the
  # evaluation is over, and write what it returns. The device is busy from now on, so
  # the cleanup finds it in this state, whatever the timing.
  @during """
  {:parent, request} = Process.info(self(), :parent)
  during = fn device, fun ->
    late = fn ->
      monitor = Process.monitor(request)
      receive do {:DOWN, ^monitor, _, _, _} -> fun.() end
    end
    send(device, {:io_request, self(), make_ref(), {:put_chars, :unicode, :erlang, :apply, [late, []]}})
  end
  _ = during
  """

  def expression(body), do: "then(fn _ -> #{@during}; #{body}; \"done\" end)"

  # Starts the call and returns when its result has arrived.
  def ask(c, body, env \\ []) do
    pid = start_runtime(c.socket, [{"EXPIPE_KEEP_LOG", "1"} | env])
    assert {:accepted, conn} = open(c.socket, ["--", expression(body)])
    send_input(conn, "")
    assert {:ok, "Odone\n"} = :gen_tcp.recv(conn, 0, 15_000)
    {pid, conn}
  end

  def stopped(c) do
    log = File.read!(c.socket <> ".log")
    Regex.scan(~r/event=stopped reason=(\S+)/, log) |> Enum.map(&List.last/1)
  end

  # The bound is that of the deadline: no other limit has ended the VM.
  def assert_replaced(c, pid) do
    assert_ends(pid, forced_ms())
    assert stopped(c) == ["cleanup_blocked"]
    assert File.ls!(c.dir) == ["s.sock.log"]
    assert_new_runtime(c.socket, pid)
    assert %{"stopping" => "1"} = terminate(c.socket)
    assert wait(fn -> vms(c.dir) == [] end)
    File.rm!(c.socket <> ".log")
  end
end

defmodule Expipe.RuntimeStuckCleanupTest do
  # The runtime ends, whether or not somebody still waits for it.
  use Expipe.CleanupCase

  @forever "fn -> Process.sleep(:infinity) end"

  describe "W23 a cleanup that is stuck ends the runtime" do
    for {name, body} <- [
          {"stdout is suspended", ":sys.suspend(:user)"},
          {"stderr is suspended", ":sys.suspend(:standard_error)"},
          {"a request to stdout does not end", "during.(:user, #{@forever})"},
          {"a request to stderr does not end", "during.(:standard_error, #{@forever})"},
          # Sent by the device that is detached before.
          {"a request to the device of the call does not end",
           "own = Process.group_leader(); request = {:put_chars, :unicode, Process, :sleep, [:infinity]}; " <>
             "during.(:standard_error, fn -> send(own, {:io_request, self(), make_ref(), request}); \"\" end)"},
          {"stdout is a process that does not answer",
           "Process.unregister(:user); Process.register(spawn(#{@forever}), :user)"}
        ] do
      test "while the client waits: #{name}", c do
        {pid, conn} = ask(c, unquote(body))
        # No status, so the client reports 69. It is not evaluated again.
        assert {:error, :closed} = :gen_tcp.recv(conn, 0, forced_ms())
        assert_replaced(c, pid)
      end
    end

    test "after the evaluation was killed, which is reported on stderr", c do
      pid = start_runtime(c.socket, [{"EXPIPE_KEEP_LOG", "1"}])

      body =
        "IO.puts(\"last\"); :sys.suspend(:standard_error); Process.exit(request, :kill); " <>
          "Process.sleep(:infinity)"

      assert {:accepted, conn} = open(c.socket, ["--", expression(body)])
      send_input(conn, "")
      assert {:ok, "Olast\n"} = :gen_tcp.recv(conn, 0, 15_000)
      assert {:error, :closed} = :gen_tcp.recv(conn, 0, forced_ms())
      assert_replaced(c, pid)
    end
  end
end

defmodule Expipe.RuntimeLeftCleanupTest do
  # Also when nobody waits any more, or the runtime has been told to end.
  use Expipe.CleanupCase

  describe "W23 a cleanup that is stuck ends the runtime" do
    # The state is reached when the file is there.
    defp begun(c) do
      file = Path.join(c.tmp_dir, "begun")
      write = ":file.write_file(#{inspect(file)}, \"\", [:raw])"
      {file, "during.(:user, fn -> #{write}; Process.sleep(:infinity) end)"}
    end

    test "when the client leaves", c do
      {file, body} = begun(c)
      {pid, conn} = ask(c, body)
      assert wait(fn -> File.exists?(file) end)
      assert %{"busy" => "1", "os_pid" => ^pid} = status(c.socket)
      :gen_tcp.close(conn)
      assert_replaced(c, pid)
    end

    test "when the runtime is stopped meanwhile, with and without its client", c do
      for client <- [:stays, :leaves] do
        {file, body} = begun(c)
        {pid, conn} = ask(c, body)
        assert wait(fn -> File.exists?(file) end)
        assert %{"busy" => "1", "stopping" => "1"} = terminate(c.socket)
        if client == :leaves, do: :gen_tcp.close(conn)
        assert_ends(pid, forced_ms())
        assert stopped(c) == ["terminated"]
        File.rm!(c.socket <> ".log")
        File.rm!(file)
      end
    end

    test "when the shell ends meanwhile", c do
      {_, shell} = child("/bin/sleep", ["600"])
      {file, body} = begun(c)
      {pid, conn} = ask(c, body, watching(shell))
      assert wait(fn -> File.exists?(file) end)
      signal("KILL", shell)
      :gen_tcp.close(conn)
      assert_ends(pid, forced_ms())
      assert [reason] = stopped(c)
      # Whichever comes first.
      assert reason in ["session_ended", "cleanup_blocked"]
    end
  end
end

defmodule Expipe.RuntimeBlockedBetweenCallsTest do
  # The cleanup went well, and then something that the next call needs is blocked.
  use Expipe.CleanupCase

  alias Expipe.ProcessCase

  # A first call that is answered and leaves nothing behind but a timer. When that is
  # over, stdout runs BODY, in which `suspend.(NAME)` works, and then makes a file. The
  # test waits for this file, so the state is there before the next call, and the slot is
  # free, because the first call has its status and nothing else is running.
  defp blocked_between(c, body, env \\ []) do
    file = Path.join(c.tmp_dir, "blocked")
    File.rm(file)
    pid = start_runtime(c.socket, [{"EXPIPE_KEEP_LOG", "1"} | env])

    expression = """
    then(fn _ ->
      suspend = fn name -> send(name, {:system, {self(), make_ref()}, :suspend}) end
      _ = suspend
      later = fn -> #{body}; :file.write_file(#{inspect(file)}, "", [:raw]); "" end
      request = {:put_chars, :unicode, :erlang, :apply, [later, []]}
      Process.send_after(:user, {:io_request, self(), make_ref(), request}, 1_000)
      "first"
    end)
    """

    assert %{status: 0, out: "first\n", err: ""} = eval(c.socket, expression)
    refute File.exists?(file), "the timer was over before the end of the first call"
    assert wait(fn -> File.exists?(file) end)
    assert %{"busy" => "0", "requests" => "1", "os_pid" => ^pid} = status(c.socket)
    pid
  end

  defp ran(c), do: Path.join(c.tmp_dir, "ran")

  # Elixir can load code when it parses the line feed, before it asks for the input.
  defp second(c), do: ~s[then(fn _ -> File.write!(#{inspect(ran(c))}, "\\n"); "second" end)]

  # The second call, which was accepted and hangs.
  defp hanging(c) do
    assert {:accepted, conn} = open(c.socket, ["--", second(c)])
    assert %{"busy" => "1"} = status(c.socket)
    conn
  end

  # For the outputs: the device of the timer suspends itself once it is done.
  for {name, body} <- [
        {"stdout", "suspend.(:user)"},
        {"stderr", "suspend.(:standard_error)"},
        {"the arguments", "suspend.(:elixir_config)"},
        {"the code server", "suspend.(:code_server)"}
      ] do
    @body body
    test "W23 blocked between two calls: #{name}, the client waits", c do
      pid = blocked_between(c, @body)
      conn = hanging(c)
      # Not even asked for its input.
      assert {:error, :closed} = :gen_tcp.recv(conn, 0, forced_ms())
      assert_replaced(c, pid)
      refute File.exists?(ran(c))
    end

    test "W23 blocked between two calls: #{name}, nobody waits", c do
      for way <- [:client, :stop, :shell] do
        {_, shell} = child("/bin/sleep", ["600"])
        pid = blocked_between(c, @body, watching(shell))
        conn = hanging(c)
        if way == :stop, do: assert(%{"stopping" => "1", "busy" => "1"} = terminate(c.socket))
        if way == :shell, do: signal("KILL", shell)
        if way != :stop, do: :gen_tcp.close(conn)
        assert_ends(pid, forced_ms())
        assert File.ls!(c.dir) == ["s.sock.log"]
        assert [reason] = stopped(c)
        assert reason in ["cleanup_blocked", "terminated", "session_ended"]
        assert_new_runtime(c.socket, pid)
        terminate(c.socket)
        assert wait(fn -> vms(c.dir) == [] end)
        File.rm!(c.socket <> ".log")
        refute File.exists?(ran(c))
      end
    end
  end

  # Needed to enter the directory, before the call is accepted.
  @tag :native_build
  test "W23 blocked between two calls: the file server, the call runs one-shot", c do
    pid = blocked_between(c, "suspend.(:file_server_2)")
    opts = [dir: c.tmp_dir, env: [{"EXPIPE_SOCKET", c.socket}]]
    script = ~S[printf abc | "$L" 'String.upcase()']
    assert %{status: 0, out: "ABC\n", err: ""} = ProcessCase.sh(script, [], opts)
    assert_replaced(c, pid)
  end

  @tag :native_build
  test "W23 blocked between two calls: the real client says that nothing ran", c do
    pid = blocked_between(c, "suspend.(:user)")
    opts = [dir: c.tmp_dir, env: [{"EXPIPE_SOCKET", c.socket}]]
    File.write!(Path.join(c.tmp_dir, "in"), "abc")
    script = ~S({ "$L" "$1"; echo "status $?"; cat; } <in)
    assert %{out: out, err: err} = ProcessCase.sh(script, [second(c)], opts)
    assert out == "status 69\nabc"

    assert err ==
             "expipe: resident runtime lost before the expression ran; " <>
               "no input was consumed, not retried\n"

    refute File.exists?(ran(c))
    assert_replaced(c, pid)
  end

  # The deadline is over while the VM is stopped, and the call goes on right after it.
  test "W23 the deadline before an evaluation does not end the evaluation", c do
    go = Path.join(c.tmp_dir, "go")

    # Answers once the file is there. The second call waits for that.
    body = """
    there? = fn -> match?({:ok, _}, :file.read_link_info(#{inspect(go)}, [:raw])) end
    late = fn -> Enum.find(Stream.repeatedly(fn -> Process.sleep(10); there?.() end), & &1); "" end
    request = {:put_chars, :unicode, :erlang, :apply, [late, []]}
    send(:user, {:io_request, self(), make_ref(), request})
    """

    pid = blocked_between(c, body)
    assert {:accepted, conn} = open(c.socket, ["--", "tap(fn _ -> Process.sleep(4_000) end)"])
    signal("STOP", pid)
    Process.sleep(4_000)
    File.write!(go, "")
    signal("CONT", pid)
    assert %{status: 0, out: "slept\n", err: ""} = result(conn, "slept")
    assert %{"busy" => "0", "os_pid" => ^pid} = status(c.socket)
  end
end

defmodule Expipe.RuntimePausedCleanupTest do
  # It does not end while the cleanup only waits for a slow reader.
  use Expipe.CleanupCase

  alias Expipe.{Diagnostics, ProcessCase}

  # More than all buffers on the way take.
  @size 3_000_000
  @output "fn -> String.duplicate(\"x\", #{@size}) end"
  # Twice the deadline.
  @pause 6_500

  describe "W23 a cleanup that waits for the reader goes on" do
    test "while the reader pauses, and then delivers everything", c do
      for device <- [":user", ":standard_error"] do
        {pid, conn} = ask(c, "during.(#{device}, #{@output})")
        Process.sleep(@pause)
        assert %{"busy" => "1", "os_pid" => ^pid} = status(c.socket)
        assert %{status: 0, out: out, err: err} = result(conn)
        assert {byte_size(out), byte_size(err)} in [{@size, 0}, {0, @size}]
        # Nothing was wrong, so the VM stays.
        assert %{"busy" => "0", "os_pid" => ^pid} = status(c.socket)
        kill(pid)
        File.rm_rf!(c.dir)
      end
    end

    test "also if the runtime is stopped meanwhile", c do
      {pid, conn} = ask(c, "during.(:user, #{@output})")
      assert %{"busy" => "1", "stopping" => "1"} = terminate(c.socket)
      Process.sleep(@pause)
      assert %{status: 0, out: out, err: ""} = result(conn)
      assert byte_size(out) == @size
      assert_ends(pid, prompt_ms())
      assert stopped(c) == ["terminated"]
    end

    test "until the client leaves", c do
      {pid, conn} = ask(c, "during.(:user, #{@output})")
      Process.sleep(500)
      assert %{"busy" => "1"} = status(c.socket)
      :gen_tcp.close(conn)
      # The output has no reader any more, and nothing else is in the way.
      assert wait(fn -> match?(%{"busy" => "0"}, status(c.socket)) end, prompt_ms())
      assert %{"os_pid" => ^pid} = status(c.socket)
      assert %{status: 0, out: "ABC\n", err: ""} = eval(c.socket, "String.upcase()", "abc")
    end

    # The deadline is over by the time the VM goes on.
    test "also if the whole VM was stopped for a while", c do
      {pid, conn} = ask(c, "during.(:user, #{@output})")
      assert %{"busy" => "1"} = status(c.socket)
      signal("STOP", pid)
      Process.sleep(4_000)
      signal("CONT", pid)
      assert %{"busy" => "1", "os_pid" => ^pid} = status(c.socket)
      # Longer than the last part of the deadline.
      Process.sleep(1_000)
      assert %{status: 0, out: out, err: ""} = result(conn)
      assert byte_size(out) == @size
      assert %{"busy" => "0", "os_pid" => ^pid} = status(c.socket)
    end

    # When the VM goes on, the device still computes for one timer of 600 ms, however
    # busy the machine was before the stop: it waits for `go`, which is made while the
    # VM is stopped. That is longer than the last part of the deadline (250 ms), so the
    # VM would end first if the server did not grant the time again, and a fifth of the
    # 3 seconds that it grants. One timer and not many short ones, whose delays on a
    # busy machine add up.
    test "also if a device was computing when the whole VM was stopped", c do
      begun = Path.join(c.tmp_dir, "begun")
      go = Path.join(c.tmp_dir, "go")

      late = """
      fn ->
        :ok = :file.write_file(#{inspect(begun)}, "", [:raw])
        there? = fn -> match?({:ok, _}, :file.read_link_info(#{inspect(go)}, [:raw])) end
        Enum.find(Stream.repeatedly(fn -> Process.sleep(10); there?.() end), & &1)
        Process.sleep(600)
        "late\\n"
      end
      """

      {pid, conn} = ask(c, "during.(:user, #{late})")
      assert wait(fn -> File.exists?(begun) end)
      # Some looks of the connection later. The first one starts the deadline again,
      # because it has no earlier count of the output; the others renew nothing.
      Process.sleep(500)
      stopped_at = Diagnostics.now()
      signal("STOP", pid)
      Process.sleep(4_000)
      File.write!(go, "")
      signal("CONT", pid)
      continued_at = Diagnostics.now()
      result = result(conn)

      Diagnostics.note(
        "the VM was stopped for #{continued_at - stopped_at} ms; " <>
          "the result took #{Diagnostics.now() - continued_at} ms after that"
      )

      assert %{status: 0, out: "late\n", err: ""} = result
      assert %{"busy" => "0", "os_pid" => ^pid} = status(c.socket)
    end

    # The report waits behind the output.
    test "also with the report of a killed evaluation", c do
      pid = start_runtime(c.socket)

      body =
        "during.(:standard_error, #{@output}); IO.puts(\"last\"); " <>
          "Process.exit(request, :kill); Process.sleep(:infinity)"

      assert {:accepted, conn} = open(c.socket, ["--", expression(body)])
      send_input(conn, "")
      assert {:ok, "Olast\n"} = :gen_tcp.recv(conn, 0, 15_000)
      Process.sleep(@pause)
      assert %{"busy" => "1", "os_pid" => ^pid} = status(c.socket)
      assert %{status: 1, out: "", err: err} = result(conn)
      report = "expipe: the evaluation was killed\n"
      assert byte_size(err) == @size + byte_size(report)
      assert String.ends_with?(err, report)
    end

    # Requests that a device still has to answer when the evaluation is over.
    test "while there is output now and then, also to a fast reader", c do
      body = "for n <- 1..10, do: during.(:user, fn -> Process.sleep(500); \"\#{n}\\n\" end)"
      {pid, conn} = ask(c, body)
      assert %{status: 0, out: out, err: ""} = result(conn)
      assert out == Enum.map_join(1..10, &"#{&1}\n")
      assert %{"busy" => "0", "os_pid" => ^pid} = status(c.socket)
    end

    # The log has limits of its own, longer than the deadline.
    test "while the log does not answer", c do
      body = """
      me = self()
      spawn(fn ->
        :erlang.suspend_process(Process.whereis(:logger_proxy))
        send(me, :suspended)
        Process.sleep(:infinity)
      end)
      receive do :suspended -> :ok end
      """

      {pid, conn} = ask(c, body)
      assert %{status: 0, out: "", err: ""} = result(conn)
      assert_ends(pid, prompt_ms())
      assert stopped(c) == ["leaked"]
    end
  end

  # The real client, when it is stopped itself or the program behind it does not read.
  @tag :native_build
  test "W23 a client that is stopped or cannot write gets everything later", c do
    go = Path.join(c.tmp_dir, "go")

    # The output comes when the client or its reader has stopped.
    wait_for_go = """
    fn ->
      there? = fn -> match?({:ok, _}, :file.read_link_info(#{inspect(go)}, [:raw])) end
      Enum.find(Stream.repeatedly(fn -> Process.sleep(10); there?.() end), & &1)
      String.duplicate("x", #{@size})
    end
    """

    File.write!(Path.join(c.tmp_dir, "expression"), expression("during.(:user, #{wait_for_go})"))

    script = ~S"""
    rm -f pipe first read go; mkfifo pipe; : >empty
    "$L" "$(cat expression)" <empty >pipe 2>err & client=$!
    { read -r first; echo "$first" >first; until [ -e read ]; do sleep 0.05; done; wc -c; } <pipe >rest & reader=$!
    until [ -s first ]; do sleep 0.05; done
    if [ "$1" = client ]; then kill -STOP $client; : >read; fi
    : >go; sleep 6.5; : >read
    if [ "$1" = client ]; then kill -CONT $client; fi
    wait $client; echo "status $?"; wait $reader
    cat first rest err | tr -d ' '
    """

    pid = start_runtime(c.socket)
    opts = [dir: c.tmp_dir, env: [{"EXPIPE_SOCKET", c.socket}]]

    for who <- ["client", "reader"] do
      assert %{status: 0, out: out, err: ""} = ProcessCase.sh(script, [who], opts)
      assert out == "status 0\ndone\n#{@size}\n", who
      assert %{"busy" => "0", "os_pid" => ^pid} = status(c.socket)
    end
  end
end
