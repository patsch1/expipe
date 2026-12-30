defmodule Expipe.RuntimeStopTest do
  # `expipe --runtime stop` while the runtime is still starting: the real client,
  # launcher and VM. The `elixir` on PATH holds every boot until the test lets it
  # go on, so that "during the start" is a state and not a race. The cases at the
  # prompt are in test/zsh/runtime.test.zsh, also W21.
  use Expipe.RuntimeCase, async: true

  alias Expipe.ProcessCase
  alias Expipe.Runtime.Endpoint

  @moduletag :tmp_dir
  @moduletag :native_build
  @moduletag timeout: 120_000

  # Boot N makes the directory boot.N and waits for the file go.N. One-shot calls
  # pass. Without a sign from the test it gives up.
  @elixir ~S"""
  #!/bin/sh
  case "$*" in *Expipe.Runtime.main*) ;; *) exec "$REAL_ELIXIR" "$@" ;; esac
  n=1
  until mkdir "$GATE/boot.$n" 2>/dev/null; do n=$((n + 1)); done
  echo $$ >"$GATE/boot.$n/pid"
  i=0
  until [ -e "$GATE/go.$n" ]; do
    [ ! -e "$GATE/quit" ] && [ $i -lt 1200 ] || exit 1
    i=$((i + 1)); sleep 0.05
  done
  exec "$REAL_ELIXIR" "$@"
  """

  setup %{tmp_dir: d, socket: s} do
    File.mkdir!(Path.join(d, "bin"))
    File.write!(Path.join(d, "bin/elixir"), @elixir)
    File.chmod!(Path.join(d, "bin/elixir"), 0o755)

    on_exit(fn ->
      File.write!(Path.join(d, "quit"), "")
      # Once the boots are over, Expipe.RuntimeCase finds the VMs.
      for file <- Path.wildcard(Path.join(d, "boot.*/pid")),
          pid = String.trim(File.read!(file)),
          pid != "",
          do: wait(fn -> not alive?(pid) end)
    end)

    env = [
      {"EXPIPE_SOCKET", s},
      {"EXPIPE_KEEP_LOG", "1"},
      {"EXPIPE_START_TIMEOUT", ProcessCase.start_timeout()},
      {"GATE", d},
      {"REAL_ELIXIR", System.find_executable("elixir")},
      {"PATH", Path.join(d, "bin") <> ":" <> System.get_env("PATH")}
    ]

    %{opts: [dir: d, env: env]}
  end

  # The client in the background. It ends with a message {port, {:exit_status, _}}.
  defp client(c, args, env) do
    # Later entries win.
    env = Map.new(c.opts[:env] ++ [{"EXPIPE_EBIN", ProcessCase.ebin()} | env])

    port =
      Port.open({:spawn_executable, "/bin/sh"}, [
        :binary,
        :exit_status,
        :stderr_to_stdout,
        cd: c.tmp_dir,
        args: ["-c", ~S(exec "$0" "$@" <in), ProcessCase.launcher() | args],
        env: for({k, v} <- env, do: {~c"#{k}", ~c"#{v}"})
      ])

    {:os_pid, pid} = Port.info(port, :os_pid)
    {port, "#{pid}"}
  end

  defp run_call(c, env \\ []) do
    File.write!(Path.join(c.tmp_dir, "in"), "abc")
    client(c, ["String.upcase()"], env)
  end

  defp run_start(c, env \\ []) do
    File.write!(Path.join(c.tmp_dir, "in"), "")
    client(c, ["--runtime", "start"], env)
  end

  defp run_stop(c), do: ProcessCase.sh(~S("$L" --runtime stop), [], c.opts)

  defp has_open?(pid, path) do
    if File.exists?("/proc/self/fd") do
      Path.wildcard("/proc/#{pid}/fd/*") |> Enum.any?(&(File.read_link(&1) == {:ok, path}))
    else
      {out, _} = System.cmd("/usr/sbin/lsof", ["-p", pid], stderr_to_stdout: true)
      out =~ Path.basename(path)
    end
  end

  defp output(port, acc \\ "") do
    receive do
      {^port, {:data, data}} -> output(port, acc <> data)
      {^port, {:exit_status, status}} -> {status, acc}
    after
      15_000 -> flunk("the client does not end")
    end
  end

  defp interrupt({port, pid}) do
    {_, 0} = System.cmd("kill", ["-INT", pid])
    assert {130, ""} = output(port)
  end

  defp booting(c, n),
    do:
      assert(wait(fn -> File.exists?(Path.join(c.tmp_dir, "boot.#{n}/pid")) end), "no boot #{n}")

  defp boots(c), do: length(Path.wildcard(Path.join(c.tmp_dir, "boot.*")))

  # Lets boot N go on, until its VM says in the log whether it serves the session.
  defp release(c, n) do
    before = length(log(c))
    File.write!(Path.join(c.tmp_dir, "go.#{n}"), "")
    assert wait(fn -> length(log(c)) > before end), "boot #{n} does not end"
    Enum.at(log(c), before)
  end

  defp log(c) do
    case File.read(c.socket <> ".log") do
      {:ok, text} -> Regex.scan(~r/event=(\S+ reason=\S+)\n/, text) |> Enum.map(&List.last/1)
      _ -> []
    end
  end

  defp assert_nothing_left(c) do
    assert wait(fn -> vms(c.dir) == [] end), "a VM is left"
    assert File.ls!(c.dir) -- ["s.sock.log"] == []
  end

  @ended "not_started reason=session_stopped"
  @ok %{status: 0, out: "", err: ""}

  describe "W21 stop during a start" do
    test "W21 the start ends at once, and its VM as soon as it has booted", c do
      {port, _} = run_start(c)
      booting(c, 1)
      assert run_stop(c) == @ok

      # Before the boot goes on.
      assert {1, "expipe: cannot start the resident runtime: " <> why} = output(port)
      assert why == "the runtime was stopped meanwhile\n"
      assert File.ls!(c.dir) == []

      assert release(c, 1) == @ended
      assert_nothing_left(c)
      assert boots(c) == 1
    end

    test "W21 a first call that was interrupted leaves no VM", c do
      call = run_call(c)
      booting(c, 1)
      interrupt(call)
      assert run_stop(c) == @ok
      assert release(c, 1) == @ended
      assert_nothing_left(c)
    end

    # The plugin of an older version runs both.
    test "W21 start and stop after an interrupted call leave no VM", c do
      call = run_call(c)
      booting(c, 1)
      interrupt(call)
      {port, _} = run_start(c)
      booting(c, 2)
      assert release(c, 1) == "started reason=none"
      assert {0, ""} = output(port)
      assert run_stop(c) == @ok
      File.write!(Path.join(c.tmp_dir, "go.2"), "")
      assert wait(fn -> length(log(c)) == 3 end)
      assert Enum.sort(log(c)) == [@ended, "started reason=none", "stopped reason=terminated"]
      assert_nothing_left(c)
    end

    test "W21 a VM that boots longer than the start timeout is not missed", c do
      {port, _} = run_start(c, [{"EXPIPE_START_TIMEOUT", "1"}])
      booting(c, 1)
      assert {1, "expipe: " <> _} = output(port)
      assert File.exists?(c.socket <> ".nostart")
      assert run_stop(c) == @ok
      assert release(c, 1) == @ended
      assert_nothing_left(c)
    end

    test "W21 calls that wait for the start run one-shot and start nothing", c do
      env = [{"EXPIPE_START_TIMEOUT", "60"}]
      {first, _} = run_call(c, env)
      booting(c, 1)
      {second, pid} = run_call(c, env)
      assert wait(fn -> has_open?(pid, c.socket <> ".lock") end), "it does not wait for the lock"
      assert run_stop(c) == @ok
      assert {0, "ABC\n"} = output(first)
      assert {0, "ABC\n"} = output(second)
      assert boots(c) == 1
      assert release(c, 1) == @ended
      assert_nothing_left(c)
    end
  end

  describe "W21 a start after the stop" do
    for {name, order} <- [{"before", [1, 2]}, {"after", [2, 1]}] do
      @order order
      test "W21 is served by its own VM; the stopped one boots #{name} it", c do
        stopped = run_call(c)
        booting(c, 1)
        interrupt(stopped)
        assert run_stop(c) == @ok

        {port, _} = run_call(c, [{"EXPIPE_START_TIMEOUT", "60"}])
        booting(c, 2)
        events = Map.new(@order, &{&1, release(c, &1)})
        assert events == %{1 => @ended, 2 => "started reason=none"}
        assert {0, "ABC\n"} = output(port)

        assert wait(fn -> length(vms(c.dir)) == 1 end)
        assert %{"requests" => "1", "os_pid" => vm} = status(c.socket)
        assert [^vm] = vms(c.dir)
        {again, _} = run_call(c)
        assert {0, "ABC\n"} = output(again)
        assert %{"requests" => "2", "os_pid" => ^vm} = status(c.socket)
        assert run_stop(c) == @ok
        assert_nothing_left(c)
      end
    end
  end

  describe "W21 without a stop" do
    test "W21 the VM of an interrupted call serves the next one", c do
      first = run_call(c)
      booting(c, 1)
      interrupt(first)
      {port, _} = run_call(c, [{"EXPIPE_START_TIMEOUT", "60"}])
      booting(c, 2)
      assert release(c, 1) == "started reason=none"
      assert {0, "ABC\n"} = output(port)
      assert release(c, 2) == "not_started reason=already_running"
      assert %{"requests" => "1"} = status(c.socket)
    end

    test "W21 a VM that comes after the start timeout serves later calls", c do
      {port, _} = run_call(c, [{"EXPIPE_START_TIMEOUT", "1"}])
      booting(c, 1)
      assert {0, "ABC\n"} = output(port)
      assert release(c, 1) == "started reason=none"
      {again, _} = run_call(c)
      assert {0, "ABC\n"} = output(again)
      assert %{"requests" => "1"} = status(c.socket)
      assert boots(c) == 1
    end

    test "W21 a lock file with other content does not prevent a start", c do
      File.mkdir!(c.dir)
      File.chmod!(c.dir, 0o700)
      File.write!(Path.join(c.tmp_dir, "go.1"), "")

      for content <- ["", "not an id\n", <<0, 1, 2>>, String.duplicate("a", 500)] do
        File.write!(c.socket <> ".lock", content)
        File.rm_rf!(Path.join(c.tmp_dir, "boot.1"))
        {port, _} = run_start(c)
        assert {0, ""} = output(port)
        assert run_stop(c) == @ok
        assert_nothing_left(c)
      end
    end
  end

  test "W21 a VM listens only for the start that is in the lock file", %{socket: s, dir: dir} do
    File.mkdir!(dir)
    File.chmod!(dir, 0o700)
    uid = File.stat!(dir).uid
    endpoint = Endpoint.new(s, uid, false, "1-2")
    assert Endpoint.open(endpoint) == {:error, :session_stopped}
    File.write!(s <> ".lock", "1-3")
    assert Endpoint.open(endpoint) == {:error, :session_stopped}
    assert File.ls!(dir) == ["s.sock.lock"]
    File.write!(s <> ".lock", "1-2")
    assert {:ok, open} = Endpoint.open(endpoint)
    Endpoint.close(open)
    assert File.ls!(dir) == []
    # Launched without the client: no start to compare with.
    assert {:ok, open} = Endpoint.open(Endpoint.new(s, uid, false))
    Endpoint.close(open)
  end

  # The lock file is a FIFO here: the first look finds the id, and the second one
  # gets its answer only when the socket is there.
  test "W21 a start that is stopped while the VM begins to listen", c do
    %{socket: s, dir: dir, tmp_dir: tmp_dir} = c
    File.mkdir!(dir)
    File.chmod!(dir, 0o700)
    {_, 0} = System.cmd("mkfifo", [s <> ".lock"])

    script = Path.join(tmp_dir, "writer")

    File.write!(script, ~S"""
    printf 1-2 >"$1.lock"
    i=0; until [ -S "$1" ] || [ $i -ge 1000 ]; do i=$((i + 1)); sleep 0.01; done
    printf 1-3 >"$1.lock"
    [ $i -lt 1000 ]
    """)

    # Not System.cmd/3: when the test fails, the writer waits for a reader for ever
    # and has to be killed.
    {writer, _} = Expipe.BlockedCase.child("/bin/sh", [script, s])
    endpoint = Endpoint.new(s, File.stat!(dir).uid, false, "1-2")
    assert Endpoint.open(endpoint) == {:error, :session_stopped}
    assert_receive {^writer, {:exit_status, 0}}, 20_000
    # The lock file of the later start stays.
    assert File.ls!(dir) == ["s.sock.lock"]
  end
end
