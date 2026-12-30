# W19. Three modules, so that they run at the same time.

defmodule Expipe.RuntimeBlockedFileServerTest do
  # A real runtime ends although an expression has blocked Erlang's file server.
  use Expipe.BlockedCase

  describe "W19 with a blocked file server" do
    for {name, read} <- [
          {"File.read", "File.read(fifo)"},
          {"File.open", "{:ok, file} = File.open(fifo); IO.read(file, :line)"}
        ] do
      test "#{name}: the end of the client, signals and the end of the shell end the VM", c do
        for way <- [:client, "TERM", "HUP", :shell] do
          {_, shell} = child("/bin/sleep", ["600"])
          pid = start_runtime(c.socket, watching(shell))
          File.write!(c.socket <> ".lock", "")
          conn = block(c.socket, blocking(c.fifo, unquote(read)))
          assert %{"busy" => "1", "os_pid" => ^pid} = status(c.socket)

          case way do
            :client ->
              :gen_tcp.close(conn)

            :shell ->
              signal("KILL", shell)
              :gen_tcp.close(conn)

            signal ->
              signal(signal, pid)
              assert {:lost, _} = result(conn)
          end

          assert_ends(pid, prompt_ms())
          assert File.ls!(c.dir) == [], "files after #{way}"
          assert_new_runtime(c.socket, pid)
          assert %{"stopping" => "1"} = terminate(c.socket)
          assert wait(fn -> vms(c.dir) == [] end)
        end
      end
    end

    test "T: the files go at once, the VM after the deadline", c do
      pid = start_runtime(c.socket)
      File.write!(c.socket <> ".lock", "")
      conn = block(c.socket, blocking(c.fifo, "File.read(fifo)"))
      assert %{"stopping" => "1", "busy" => "1"} = terminate(c.socket)
      assert File.ls!(c.dir) == []
      # No second evaluation and no invented status: the client reports 69.
      assert {:lost, _} = result(conn)
      assert_ends(pid, forced_ms())
      assert_new_runtime(c.socket, pid)
    end

    test "the shell is gone, but the client is not", c do
      {_, shell} = child("/bin/sleep", ["600"])
      pid = start_runtime(c.socket, watching(shell))
      _conn = block(c.socket, blocking(c.fifo, "File.read(fifo)"))
      signal("KILL", shell)
      assert_ends(pid, forced_ms())
      assert File.ls!(c.dir) == []
    end

    test "a request that leaves it blocked is answered, and the VM is replaced", c do
      pid = start_runtime(c.socket, [{"EXPIPE_KEEP_LOG", "1"}])
      # An expression that gives up waiting. No process of it is left.
      expression =
        "then(fn _ -> task = Task.async(fn -> File.read(#{inspect(c.fifo)}) end); " <>
          "Task.yield(task, 500) || Task.shutdown(task, :brutal_kill); \"gave up\" end)"

      assert %{status: 0, out: "gave up\n", err: ""} = eval(c.socket, expression)
      assert_ends(pid, prompt_ms())
      log = c.socket <> ".log"
      assert File.ls!(c.dir) == [Path.basename(log)]
      assert File.read!(log) =~ ~r/event=stopped reason=file_server_blocked\n\z/
      assert Bitwise.band(File.stat!(log).mode, 0o777) == 0o600
      assert_new_runtime(c.socket, pid)
    end

    test "System.stop/1 in an expression", c do
      pid = start_runtime(c.socket)
      body = "spawn(fn -> File.read(fifo) end); Process.sleep(1_500); System.stop(3)"
      conn = block(c.socket, blocking(c.fifo, body <> "; Process.sleep(:infinity)"))
      assert {:lost, _} = result(conn)
      assert_ends(pid, forced_ms())
      assert File.ls!(c.dir) == []
    end
  end
end

defmodule Expipe.RuntimeBlockedThreadsTest do
  # The same for reads that block a thread of the VM and not the file server.
  use Expipe.BlockedCase

  describe "W19 without a blocked file server" do
    test "a raw read blocks only its request", c do
      pid = start_runtime(c.socket)
      conn = block(c.socket, blocking(c.fifo, "Enum.to_list(File.stream!(fifo))", caller()))
      :gen_tcp.close(conn)
      assert_ends(pid, prompt_ms())
      assert File.ls!(c.dir) == []
    end

    test "every thread for file calls is blocked: the VM ends at the deadline", c do
      all =
        "for _ <- 1..:erlang.system_info(:dirty_io_schedulers), " <>
          "do: spawn(fn -> :file.open(fifo, [:raw, :read]) end)"

      for way <- ["TERM", :client, :completed] do
        pid = start_runtime(c.socket)

        rest =
          if way == :completed, do: "; Process.sleep(1_500)", else: "; Process.sleep(:infinity)"

        conn = block(c.socket, blocking(c.fifo, all <> rest, raw_call()))

        case way do
          "TERM" -> signal("TERM", pid)
          :client -> :gen_tcp.close(conn)
          :completed -> assert {:lost, _} = result(conn)
        end

        assert_ends(pid, forced_ms())
        # No file can be removed in this state. The next start replaces the socket.
        assert File.exists?(c.socket)
        assert_new_runtime(c.socket, pid)
        terminate(c.socket)
        assert wait(fn -> vms(c.dir) == [] end)
      end
    end
  end
end

defmodule Expipe.RuntimeSlowRequestTest do
  # A request that is only slow is not ended.
  use Expipe.BlockedCase

  describe "W19 a slow request is not cut off" do
    test "while its shell and its client are there", c do
      {_, shell} = child("/bin/sleep", ["600"])
      env = [{"EXPIPE_IDLE_TIMEOUT", "1"}, {"EXPIPE_KEEP_LOG", "1"} | watching(shell)]
      conn = accepted(c, env, blocking(c.fifo, "File.read!(fifo)"))
      assert %{"os_pid" => pid, "busy" => "1"} = status(c.socket)
      send_input(conn, "")
      assert {:ok, "Oblocked\n"} = :gen_tcp.recv(conn, 0, 15_000)
      # Longer than the idle timeout, the check for the shell and the deadline.
      assert {:error, :timeout} = :gen_tcp.recv(conn, 0, 5_000)
      write(c.fifo, "late")
      assert %{status: 0, out: "late\n", err: ""} = result(conn)
      # The file server is free again, so the VM stays, until nobody has used it for
      # the idle timeout. That is short, so its log tells this and not a request.
      assert_ends(pid, forced_ms())
      assert log(c) |> List.last() |> String.ends_with?("os_pid=#{pid} event=stopped reason=idle")
    end

    # Starts a runtime with a short idle timeout and has it accept a request. On a
    # slow machine the timeout can be over before the request arrives. Then, and only
    # then, it starts another one.
    defp accepted(c, env, expression, attempts \\ 5) do
      assert {"", 0} = launch(c.socket, env)
      started = fn -> Enum.any?(log(c), &(&1 =~ "event=started")) end
      assert wait(started)

      with {:ok, conn} <- connect(c.socket),
           :ok <- :gen_tcp.send(conn, request(["--", expression])),
           {:ok, "A"} <- :gen_tcp.recv(conn, 0, 30_000) do
        conn
      else
        refused ->
          assert wait(fn -> vms(c.dir) == [] end)
          assert List.last(log(c)) =~ ~r/event=stopped reason=idle\z/, inspect(refused)
          assert attempts > 1, "the runtime was idle for a second in each attempt"
          File.rm!(c.socket <> ".log")
          accepted(c, env, expression, attempts - 1)
      end
    end

    defp log(c) do
      case File.read(c.socket <> ".log") do
        {:ok, text} -> String.split(text, "\n", trim: true)
        _ -> []
      end
    end

    # The cleanup after a call removes the modules that the expression defined. For each
    # it asks the code server, which here answers only now and then, or never.
    for {name, pause, resume?} <- [{"slow", 100, true}, {"blocked", 60_000, false}] do
      @pause pause
      @resume resume?
      test "nor by a cleanup that takes long: #{name}", c do
        pid = start_runtime(c.socket, [{"EXPIPE_KEEP_LOG", "1"}])

        {us, result} = :timer.tc(fn -> eval(c.socket, slow_cleanup(@pause)) end)

        if @resume do
          assert %{status: 0, out: "done\n", err: ""} = result
          # Longer than the deadline, which is the point of the test.
          assert us > 3_500_000
        else
          assert {:lost, _} = result
          # The deadline, and no other limit.
          assert us in 2_500_000..8_000_000
        end

        assert_ends(pid, forced_ms())
        reason = if @resume, do: "leaked", else: "cleanup_blocked"
        assert File.read!(c.socket <> ".log") =~ "event=stopped reason=#{reason}\n"
      end
    end

    # An expression whose cleanup is slow. The process that is left behind waits for the
    # end of the request's process, which is when the cleanup begins. Then nothing may
    # need further code.
    defp slow_cleanup(pause, begun \\ "") do
      """
      then(fn _ ->
        for n <- 1..60, do: Module.create(:"Elixir.Synthetic\#{n}", nil, file: "none", line: 1)
        server = Process.whereis(:code_server)
        {:parent, request} = Process.info(self(), :parent)
        spawn(fn ->
          monitor = Process.monitor(request)
          go_on = fn go_on ->
            :erlang.suspend_process(server)
            receive do after #{pause} -> :ok end
            :erlang.resume_process(server)
            receive do after 1 -> :ok end
            go_on.(go_on)
          end
          receive do {:DOWN, ^monitor, _, _, _} -> :ok end
          #{begun}
          go_on.(go_on)
        end)
        "done"
      end)
      """
    end

    # As above: a cleanup of more than 6 seconds. Here nobody waits for its end.
    test "but its cleanup is, once the client has gone", c do
      pid = start_runtime(c.socket, [{"EXPIPE_KEEP_LOG", "1"}])
      begun = Path.join(c.tmp_dir, "begun")
      expression = slow_cleanup(100, ~s':file.write_file(#{inspect(begun)}, "", [:raw])')
      assert {:accepted, conn} = open(c.socket, ["--", expression])
      send_input(conn, "")
      assert {:ok, "Odone\n"} = :gen_tcp.recv(conn, 0, 15_000)
      assert wait(fn -> File.exists?(begun) end)
      # Some modules later, so that the client was there when the cleanup began.
      Process.sleep(500)
      assert %{"busy" => "1"} = status(c.socket)
      :gen_tcp.close(conn)
      # The deadline of 3 seconds and a busy machine.
      assert_ends(pid, 5_000)
      assert File.read!(c.socket <> ".log") =~ "event=stopped reason=cleanup_blocked\n"
    end

    test "nor by a stop, unless it blocks the file server for good", c do
      pid = start_runtime(c.socket)
      assert {:accepted, conn} = open(c.socket, ["--", "tap(fn _ -> Process.sleep(5_000) end)"])
      send_input(conn, "slept")
      assert %{"stopping" => "1"} = terminate(c.socket)
      assert %{status: 0, out: "slept\n"} = result(conn)
      assert_ends(pid, prompt_ms())

      pid = start_runtime(c.socket)
      # Ready before the stop, because from then on the deadline of 3 seconds runs.
      write = writer(c.fifo, "just in time")
      conn = block(c.socket, blocking(c.fifo, "File.read!(fifo)"))
      assert %{"stopping" => "1"} = terminate(c.socket)
      write.()
      assert %{status: 0, out: "just in time\n"} = result(conn)
      assert_ends(pid, prompt_ms())
    end
  end
end
