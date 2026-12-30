defmodule Expipe.RuntimeSlowReaderTest do
  # W22: a call has finished, but its reader does not read, and the VM is to end.
  use Expipe.RuntimeCase, async: true

  import Expipe.BlockedCase, only: [child: 2, signal: 2, assert_ends: 2, prompt_ms: 0]

  alias Expipe.ProcessCase

  @moduletag :tmp_dir
  @moduletag timeout: 120_000

  # Longer than all the limits on the way: a VM that ends gives other connections 1.5
  # seconds, a finished connection its client 1 second, and Erlang a closed socket 5
  # seconds without progress.
  @pause 9_000

  # Part of an expression. Writes until nothing more fits into the buffers between the
  # VM and its reader and the rest waits in the VM, but not so much that the expression
  # has to wait. That is the state in which output was lost, and it depends on no size.
  # Gives the number of bytes.
  @fill """
  waiting? = fn ->
    Enum.any?(Port.list(), &match?({:ok, [send_pend: n]} when n > 0, :inet.getstat(&1, [:send_pend])))
  end
  full? = fn -> waiting?.() and (Process.sleep(300); waiting?.()) end
  chunk = String.duplicate("x", 1_000)
  written =
    Enum.find(Stream.iterate(1_000, & &1 + 1_000), fn _ -> IO.write(chunk); full?.() end)
  """

  defp filling(last), do: "then(fn _ -> #{@fill}; #{last} end)"

  defp ask(socket, last) do
    assert {:accepted, conn} = open(socket, ["--", filling(last)])
    send_input(conn, "")
    conn
  end

  # All of the output, in one piece, and the status.
  defp assert_complete(conn, way) do
    assert %{status: 0, out: out, err: ""} = result(conn), way
    [data, last, ""] = String.split(out, "\n")
    assert byte_size(data) == String.to_integer(last), way
    assert byte_size(data) > 1_000
  end

  @newline ~S|IO.write("\n"); written|

  test "W22 the output of a finished call is delivered, whatever ends the VM", c do
    {_, shell} = child("/bin/sleep", ["600"])
    fifo = Path.join(c.tmp_dir, "fifo")
    {_, 0} = System.cmd("mkfifo", [fifo])
    session = [{"EXPIPE_SESSION_PID", shell}, {"EXPIPE_SESSION_CHECK", "1"}]

    ways = [
      {"leaked", [], "spawn(fn -> Process.sleep(:infinity) end); " <> @newline},
      {"max_requests", [{"EXPIPE_MAX_REQUESTS", "1"}], @newline},
      {"file_server_blocked", [],
       "task = Task.async(fn -> File.read(#{inspect(fifo)}) end); " <>
         "Process.sleep(500); Task.shutdown(task, :brutal_kill); " <> @newline},
      {"idle", [{"EXPIPE_IDLE_TIMEOUT", "3"}], @newline},
      {"session_ended", session, @newline},
      {"terminated", [], @newline}
    ]

    runs =
      for {{reason, env, last}, n} <- Enum.with_index(ways) do
        socket = Path.join(c.dir, "#{n}.sock")
        pid = start_runtime(socket, [{"EXPIPE_KEEP_LOG", "1"} | env])
        %{reason: reason, socket: socket, pid: pid, conn: ask(socket, last)}
      end

    # Every call is over; nothing was read.
    for %{reason: reason} = run <- runs, reason in ["session_ended", "terminated"] do
      assert wait(fn -> match?(%{"busy" => "0", "requests" => "1"}, status(run.socket)) end)
    end

    signal("KILL", shell)
    for %{reason: "terminated"} = run <- runs, do: terminate(run.socket)
    for run <- runs, do: assert(wait(fn -> not File.exists?(run.socket) end), run.reason)
    Process.sleep(@pause)

    for run <- runs do
      # The next one has the socket already, and keeps it.
      new = start_runtime(run.socket)
      File.write!(run.socket <> ".lock", "")
      assert alive?(run.pid), run.reason
      assert_complete(run.conn, run.reason)
      assert_ends(run.pid, prompt_ms())
      assert %{"os_pid" => ^new} = status(run.socket)
      assert File.exists?(run.socket <> ".lock")
      log = File.read!(run.socket <> ".log")
      assert [_] = Regex.scan(~r/event=stopped/, log)
      assert log =~ "os_pid=#{run.pid} event=stopped reason=#{run.reason}\n"
      kill(new)
    end
  end

  # A stopping VM asks the file server for 3 seconds and then ends, whatever its request
  # does. Here the request is over by then, and only its output is still there.
  test "W22 also if the call had blocked the file server when it was stopped", c do
    fifo = Path.join(c.tmp_dir, "fifo")
    {_, 0} = System.cmd("mkfifo", [fifo])
    pid = start_runtime(c.socket, [{"EXPIPE_KEEP_LOG", "1"}])

    # The read goes on in the file server when the task is gone. The call ends once the
    # stop has removed the socket.
    last = """
    stopped? = fn -> :file.read_link_info(#{inspect(c.socket)}, [:raw]) == {:error, :enoent} end
    task = Task.async(fn -> File.read(#{inspect(fifo)}) end)
    Process.sleep(200)
    Task.shutdown(task, :brutal_kill)
    IO.puts(:stderr, "blocked")
    Enum.find(Stream.repeatedly(fn -> Process.sleep(10); stopped?.() end), & &1)
    #{@fill}
    IO.write("\\n")
    written
    """

    assert {:accepted, conn} = open(c.socket, ["--", "then(fn _ -> #{last} end)"])
    send_input(conn, "")
    assert {:ok, "Eblocked\n"} = :gen_tcp.recv(conn, 0, 15_000)
    assert %{"stopping" => "1", "busy" => "1"} = terminate(c.socket)
    Process.sleep(@pause)
    assert alive?(pid)
    assert_complete(conn, "blocked, then stopped")
    assert_ends(pid, prompt_ms())
    assert File.read!(c.socket <> ".log") =~ "event=stopped reason=terminated\n"
  end

  # It never lost anything.
  test "W22 also from a VM that does not end", c do
    pid = start_runtime(c.socket)
    conn = ask(c.socket, @newline)
    assert wait(fn -> match?(%{"busy" => "0"}, status(c.socket)) end)
    Process.sleep(@pause)
    assert_complete(conn, "not ending")
    assert %{"os_pid" => ^pid} = status(c.socket)
  end

  describe "W22 the VM waits for its last reader only" do
    test "it ends when the client goes, by whatever signal", c do
      pid = start_runtime(c.socket)
      conn = ask(c.socket, @newline)
      assert wait(fn -> match?(%{"busy" => "0"}, status(c.socket)) end)
      terminate(c.socket)
      Process.sleep(2_500)
      assert alive?(pid)
      :gen_tcp.close(conn)
      assert_ends(pid, prompt_ms())

      # A signal ends it at once, as during a call.
      pid = start_runtime(c.socket)
      conn = ask(c.socket, @newline)
      assert wait(fn -> match?(%{"busy" => "0"}, status(c.socket)) end)
      terminate(c.socket)
      signal("TERM", pid)
      assert_ends(pid, 1_000)
      assert {:lost, _} = result(conn)
    end

    test "other connections have the limit of before", c do
      # Alone: one that says nothing.
      pid = start_runtime(c.socket)
      {:ok, silent} = connect(c.socket)
      # It is there: a connection that came later was served.
      terminate(c.socket)
      assert_ends(pid, 3_000)
      :gen_tcp.close(silent)

      # Beside a slow reader: nobody waits for it once the reader is done.
      pid = start_runtime(c.socket)
      conn = ask(c.socket, @newline)
      assert wait(fn -> match?(%{"busy" => "0"}, status(c.socket)) end)
      {:ok, silent} = connect(c.socket)
      terminate(c.socket)
      Process.sleep(2_500)
      assert_complete(conn, "beside a silent one")
      assert_ends(pid, 1_000)
      :gen_tcp.close(silent)
    end

    @tag :native_build
    test "stop returns at once, and the client in a pipeline has everything", c do
      pid = start_runtime(c.socket)
      File.write!(Path.join(c.tmp_dir, "expression"), filling(@newline))

      # The reader waits for the file `read`. The second call comes when the VM has left.
      script = ~S"""
      { "$L" "$(cat expression)" </dev/null 2>err; echo $? >status; } |
        { until [ -e read ]; do sleep 0.05; done; cat; } >out &
      until "$L" --runtime status | grep '^requests=1$' >/dev/null; do sleep 0.05; done
      start=$(date +%s); "$L" --runtime stop; echo "stop: $? $(($(date +%s) - start))"
      "$L" --runtime status
      printf abc | "$L" 'String.upcase()'
      sleep 3; [ ! -e status ] && echo "still waiting"
      : >read; wait; cat status err
      """

      opts = [dir: c.tmp_dir, env: [{"EXPIPE_SOCKET", c.socket}]]
      assert %{status: 0, out: out, err: ""} = ProcessCase.sh(script, [], opts)

      assert [stop, "not running", "ABC", "still waiting", "0"] =
               String.split(out, "\n", trim: true)

      assert stop in ["stop: 0 0", "stop: 0 1"]
      [data, last, ""] = File.read!(Path.join(c.tmp_dir, "out")) |> String.split("\n")
      assert byte_size(data) == String.to_integer(last)
      assert_ends(pid, prompt_ms())
    end
  end
end
