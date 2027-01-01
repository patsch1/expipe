defmodule Expipe.Runtime.Connection do
  @moduledoc """
  One client connection, from its first frame to its last.

  A request runs in a process of its own, so that this one can watch the
  socket and end the request when the client disconnects. That process reads
  standard input and calls the same `Expipe.CLI` code as the one-shot
  launcher; the client is asked for input only when that code wants it, and the
  expression starts only after the client has sent all of its input.
  """

  alias Expipe.{CLI, Log}
  alias Expipe.Runtime.{Context, Device, Protocol, Server, Toolchain}

  @internal :"$expipe_internal"
  @delivers :"$expipe_delivers"
  @sent :"$expipe_sent"
  # How long the socket is kept for a client that has not closed it.
  @drain_ms 1_000
  # How often to look whether a slow reader has taken everything, or is still there.
  @poll_ms 50
  @max_chunk Protocol.chunk_size()
  # How long the file server may take to answer after a request. It is idle then,
  # unless something the expression did still occupies it.
  @file_server_ms 1_000

  @doc """
  Marks the calling process as part of the runtime, so that it is not taken
  for a process that an expression left behind.
  """
  def mark_internal, do: Process.put(@internal, true)

  @spec internal?(pid()) :: boolean()
  def internal?(pid) do
    case Process.info(pid, :dictionary) do
      {:dictionary, dictionary} -> List.keymember?(dictionary, @internal, 0)
      # Already gone.
      nil -> true
    end
  end

  @doc """
  Whether the call of this connection is over and its client still has to take the
  last of the output. A VM that ends waits for that.
  """
  @spec delivers?(pid()) :: boolean()
  def delivers?(pid) do
    case Process.info(pid, :dictionary) do
      {:dictionary, dictionary} -> List.keymember?(dictionary, @delivers, 0)
      nil -> false
    end
  end

  @doc false
  def run(socket, first_frame_timeout_ms) do
    mark_internal()

    receive do
      {:socket_ready, ^socket} -> :ok
    end

    with {:ok, frame} <- :gen_tcp.recv(socket, 0, first_frame_timeout_ms) do
      case Protocol.decode_first(frame) do
        {:evaluate, request} -> evaluate(socket, request)
        {:refuse, reason, message} -> reply(socket, Protocol.refused(reason, message))
        :status -> reply(socket, Protocol.info(Server.info() ++ noticed()))
        :terminate -> reply(socket, Protocol.info(Server.stop()))
        :terminate_idle -> reply(socket, idle_reply(Server.stop_idle()))
        :invalid -> :ok
      end
    end

    :gen_tcp.close(socket)
  end

  # Sends the last frame. Closing a socket with unread input makes the client
  # see an error instead of the data on some systems, so the input is
  # discarded until the client closes its end.
  defp reply(socket, frame) do
    _ = :gen_tcp.send(socket, frame)
    finish(socket)
  end

  defp finish(socket) do
    _ = :gen_tcp.shutdown(socket, :write)
    drain(socket, System.monotonic_time(:millisecond) + @drain_ms)
  end

  # The last frame of a call. While the reader of the pipeline pauses, it waits in the
  # queue of this VM behind the rest of the output, and a VM that halts loses both. So
  # this process, for which the VM waits, stays until everything is on its way.
  # Reading shows when the client goes.
  defp deliver(socket, frame) do
    _ = :gen_tcp.send(socket, frame)
    await_sent(socket)
    finish(socket)
  end

  defp await_sent(socket) do
    with {:ok, [send_pend: bytes]} when bytes > 0 <- :inet.getstat(socket, [:send_pend]),
         read when read == {:error, :timeout} or elem(read, 0) == :ok <-
           :gen_tcp.recv(socket, 0, @poll_ms),
         do: await_sent(socket)
  end

  defp drain(socket, deadline) do
    left = deadline - System.monotonic_time(:millisecond)

    if left > 0 do
      with {:ok, _} <- :gen_tcp.recv(socket, 0, left), do: drain(socket, deadline)
    end
  end

  defp evaluate(socket, %{build: build, cwd: cwd, args: args, env: env}) do
    with :ok <- check_args(args),
         :ok <- Server.acquire(build) do
      # An earlier expression can have blocked what the preparation needs, also after its
      # call was over: the file server, an output device, the process that keeps the
      # arguments, the code server. Nothing here waits for a client. The evaluation has no deadline.
      deadline = Server.start_deadline()

      # After the slot was taken, which can mean a wait for the warm-up.
      case if(Toolchain.touched?(), do: :code_changed, else: Context.apply(cwd, env)) do
        :ok ->
          _ = :gen_tcp.send(socket, Protocol.accepted())

          case serve(socket, args, deadline) do
            {:completed, status} -> deliver(socket, Protocol.exited(status))
            :code_changed -> deliver(socket, Protocol.output(?E, code_changed()))
            _ -> :ok
          end

        # Nothing was read or evaluated, so the client can run one-shot.
        :code_changed ->
          Server.release(:code_changed)

          reply(
            socket,
            Protocol.refused(
              :stopping,
              "a directory with the code of Elixir, Erlang or expipe was changed"
            )
          )

        {:error, message} ->
          Context.restore()
          Server.release(:not_started)
          reply(socket, Protocol.refused(:context, message))
      end
    else
      {:error, :busy} -> reply(socket, busy())
      {:error, :stopping} -> reply(socket, Protocol.refused(:stopping, "the runtime is stopping"))
      {:error, :build} -> reply(socket, Protocol.refused(:build, "it belongs to another build"))
      {:error, message} -> reply(socket, Protocol.refused(:context, message))
    end
  end

  defp busy, do: Protocol.refused(:busy, "another request is running")
  defp idle_reply({:error, :busy}), do: busy()
  defp idle_reply(info), do: Protocol.info(info)

  # What the next request would be told.
  defp noticed, do: if(Toolchain.noticed?(), do: [code_changed: 1], else: [])

  # The files were there when the request was accepted, and the expression may
  # have run. Without an exit status the client reports a lost runtime.
  defp code_changed do
    "expipe: a directory with the code of the running Elixir, Erlang or expipe was changed " <>
      "during the call; the next call starts a new runtime\n"
  end

  # The one-shot path decides what such an argument means.
  defp check_args(args) do
    if Enum.all?(args, &String.valid?/1),
      do: :ok,
      else: {:error, "an argument is not valid UTF-8"}
  end

  defp serve(socket, args, deadline) do
    connection = self()
    stdout = sink(socket, ?O, connection)
    {:ok, device} = Device.start_link(sink: stdout)
    :ok = Device.attach(:user, stdout)
    :ok = Device.attach(:standard_error, sink(socket, ?E, connection))
    Log.reset()
    System.argv(args)
    modules = :erlang.loaded()
    # Parsing can load code, and until the input is asked for nobody would notice that
    # the client has gone. So the code server has to answer now. This is a question to its
    # process in every release from OTP 26 on, unlike :code.get_mode/0.
    _ = :code.root_dir()
    Server.cancel_deadline(deadline)

    {pid, monitor} =
      spawn_monitor(fn ->
        Process.group_leader(self(), device)
        status = run_cli(args, fn -> ask_stdin(socket, connection) end)
        exit({:shutdown, {:status, status}})
      end)

    outcome = watch(%{socket: socket, pid: pid, monitor: monitor, evaluating: false})

    # Every step from here on can block for good, whatever the outcome: an expression
    # can leave a device or the log in any state. So the VM ends when the deadline is
    # over. Nobody waits for a cancelled request. While the client of another one is
    # there, the deadline starts again as long as a step may still take its time.
    deadline = Server.start_deadline()
    waited_for? = outcome not in [:cancelled, :not_started]
    if not waited_for?, do: kill(pid, device)
    renew = if waited_for?, do: &renew_deadline(&1, socket), else: & &1
    renew_if_sending = &if(sending?(socket), do: renew.(&1), else: &1)

    {outcome, deadline} = report_kill(outcome, deadline, renew_if_sending)
    # Log events of the request belong to its stderr. Its three steps have limits.
    deadline = step(&Log.flush/0, deadline, renew)
    # The output may still wait for a slow reader, however long that takes.
    deadline = step(fn -> release_devices(device) end, deadline, renew_if_sending)
    # Many modules take long on a slow machine, and the client waits for its
    # status. So the deadline starts again after each of them while it is there.
    deadline = unload(modules, renew.(deadline), renew)
    System.argv([])
    Context.restore()
    outcome = if failed?(outcome) and Toolchain.changed?(), do: :code_changed, else: outcome
    released = released(outcome)
    if released not in [:cancelled, :not_started], do: Process.put(@delivers, true)
    Server.cancel_deadline(deadline)

    # Before the exit status is sent: a client that starts after this one has
    # exited must find the slot free, or the socket gone.
    :ok = Server.release(released)
    outcome
  end

  # Only an expression that kills processes on purpose gets here.
  defp report_kill(:killed, deadline, renew) do
    write = fn -> IO.write(:stderr, "expipe: the evaluation was killed\n") end
    {{:completed, 1}, step(write, deadline, renew)}
  end

  defp report_kill(outcome, deadline, _renew), do: {outcome, deadline}

  defp release_devices(device) do
    :ok = Device.detach(:standard_error)
    :ok = Device.detach(:user)
    :ok = Device.stop(device)
  end

  # Runs a step of the cleanup that can block, and gives the deadline that is then
  # valid. In a process of its own, so that this one can look after the deadline.
  defp step(fun, deadline, renew) do
    {_, monitor} =
      spawn_monitor(fn ->
        mark_internal()
        fun.()
      end)

    await_step(monitor, deadline, renew)
  end

  defp await_step(monitor, deadline, renew) do
    receive do
      {:DOWN, ^monitor, _, _, :normal} -> deadline
      {:DOWN, ^monitor, _, _, reason} -> exit(reason)
    after
      @poll_ms -> await_step(monitor, renew.(deadline), renew)
    end
  end

  # Whether output waits for the client, or some was sent since the last look.
  defp sending?(socket) do
    case :inet.getstat(socket, [:send_oct, :send_pend]) do
      {:ok, stat} ->
        Process.put(@sent, stat[:send_oct]) != stat[:send_oct] or stat[:send_pend] > 0

      _ ->
        false
    end
  end

  # A VM whose file server is blocked would hang in the next expression that
  # uses a file.
  defp released({:completed, _}),
    do: if(Server.file_server?(@file_server_ms), do: :completed, else: :blocked)

  defp released(outcome), do: outcome

  # Usage and syntax errors (2) do not depend on code that is loaded later, and with
  # --check a result of false or nil (3) is no failure of the call.
  defp failed?({:completed, status}), do: status not in [0, 2, 3]
  defp failed?(_), do: false

  # The CLI reports errors itself, but it cannot if code for that is missing.
  # Then the error is not shown: a report by the VM could contain input.
  defp run_cli(args, stdin) do
    CLI.run_guarded(args, stdin: stdin)
  catch
    _, _ ->
      IO.write(:stderr, "expipe: the call failed, and the error cannot be shown\n")
      1
  end

  defp sink(socket, type, connection) do
    fn data ->
      with {:error, _} <- send_all(socket, Protocol.output(type, data)) do
        send(connection, {:output_lost, socket})
        {:error, :terminated}
      end
    end
  end

  defp send_all(_socket, []), do: :ok

  defp send_all(socket, [frame | rest]),
    do: with(:ok <- :gen_tcp.send(socket, frame), do: send_all(socket, rest))

  # Runs in the request's process, when the CLI asks for standard input: the
  # arguments and the syntax are valid. If the client is gone, the read fails.
  defp ask_stdin(socket, connection) do
    _ = :gen_tcp.send(socket, Protocol.input_wanted())
    read_stdin(socket, connection, [])
  end

  defp read_stdin(socket, connection, chunks) do
    case :gen_tcp.recv(socket, 0) do
      {:ok, <<?D, chunk::binary>>} when byte_size(chunk) in 1..@max_chunk ->
        read_stdin(socket, connection, [chunk | chunks])

      {:ok, "Z"} ->
        send(connection, {:evaluating, self()})
        {:ok, chunks |> Enum.reverse() |> IO.iodata_to_binary()}

      # Disconnected, or a frame that has no place here.
      _ ->
        send(connection, {:input_lost, self()})
        Process.sleep(:infinity)
    end
  end

  # Until all input has arrived the request's process reads the socket and
  # notices a disconnect. After that this process does.
  defp watch(%{socket: socket, pid: pid, monitor: monitor} = state) do
    receive do
      {:evaluating, ^pid} ->
        _ = :inet.setopts(socket, active: :once)
        watch(%{state | evaluating: true})

      {:input_lost, ^pid} ->
        :not_started

      {:DOWN, ^monitor, _, _, {:shutdown, {:status, status}}} ->
        _ = :inet.setopts(socket, active: false)
        {:completed, status}

      {:DOWN, ^monitor, _, _, _} ->
        _ = :inet.setopts(socket, active: false)
        :killed

      # The client went away, or sent something after the end of its input.
      {event, ^socket} when event in [:tcp_closed, :output_lost] ->
        cancelled(state)

      {event, ^socket, _} when event in [:tcp, :tcp_error] ->
        cancelled(state)
    end
  end

  defp cancelled(%{evaluating: true}), do: :cancelled
  defp cancelled(_), do: :not_started

  # Everything an expression spawns inherits its group leader. After a
  # cancelled evaluation the VM ends anyway; this stops the work at once.
  defp kill(pid, device) do
    Process.exit(pid, :kill)

    for other <- led_by(device), do: Process.exit(other, :kill)
  end

  # Also those that have ended since they were listed: whose they were is not
  # known any more, and one may have started another process just before.
  defp led_by(device) do
    for pid <- Process.list(),
        pid != device,
        Process.info(pid, :group_leader) in [nil, {:group_leader, device}],
        do: pid
  end

  # Modules defined by the expression would make the next `defmodule` of the
  # same name print a warning that a fresh VM does not print. Modules loaded
  # from files that are still there stay, which saves loading them again.
  @doc false
  def unload(before, deadline, renew) do
    now = :erlang.loaded()

    # Usually equal, which is found at once. A difference in their order only costs the
    # comparison one by one. Their number would say nothing: a call can remove modules.
    if now == before do
      deadline
    else
      Enum.reduce(now -- before, deadline, fn module, deadline ->
        unload(module)
        renew.(deadline)
      end)
    end
  end

  defp unload(module) do
    if not from_disk?(module) do
      :code.purge(module)
      :code.delete(module)
      :code.purge(module)
    end
  end

  # Nobody else reads the socket now, and a client has nothing more to send. Whatever
  # the look finds means that it has gone. Then the last deadline stays.
  defp renew_deadline(deadline, socket) do
    if :gen_tcp.recv(socket, 0, 0) == {:error, :timeout} do
      new = Server.start_deadline()
      Server.cancel_deadline(deadline)
      new
    else
      deadline
    end
  end

  # A module that an expression defined has no path. One with a path stays if the next
  # call would find it, too. An upgrade may have removed the files of the installation
  # meanwhile, and what is loaded of it may be in use, so there the path is enough.
  defp from_disk?(module) do
    case with(false <- :code.is_loaded(module), do: noted(module)) do
      {:file, file} when is_list(file) ->
        # Raw: the expression may have blocked the file server.
        Path.type(file) == :absolute and
          (Toolchain.installed?(file) or match?({:ok, _}, :file.read_file_info(file, [:raw])))

      _ ->
        false
    end
  end

  # The code server makes a module usable first and then notes its path. By the time
  # it answers another question, that is done.
  defp noted(module) do
    _ = :code.get_path()
    :code.is_loaded(module)
  end

  @warm_up [
    {~S'json() |> get_in(["a"]) |> Enum.frequencies_by(& &1["b"]) |> to_json()',
     ~S'{"a":[{"b":"c"}]}'},
    {~S'lines() |> Enum.map(fn x -> String.upcase(x) end) |> Enum.uniq()', "a\nb\n"},
    {~S'then(fn _ -> raise "warm-up" end)', ""},
    {~S'then(fn unused -> 1 end)', ""},
    # Reports of a crashed server and a crashed process. Until Logger has
    # translated one of each, code for that is missing.
    {~S'then(fn _ -> {:ok, pid} = Agent.start(fn -> 1 end); Agent.get(pid, & &1.a) end)', ""},
    {~S'then(fn _ -> spawn(fn -> NoSuch.warm_up() end) end)', ""}
  ]

  @doc """
  Evaluates a few fixed expressions without a client, so that the first
  request does not have to load the code for parsing, evaluation, JSON,
  diagnostics and rendering. Loads the code that must not be missing later.

  Ends when all processes that the expressions started have ended and their
  crashes were reported. A later report would go to the first caller.
  """
  def warm_up(expressions \\ @warm_up) do
    Toolchain.load()
    {:ok, device} = Device.start_link(sink: fn _ -> :ok end)
    Process.group_leader(self(), device)

    for {expression, input} <- expressions,
        do: CLI.run_guarded(["--", expression], stdin: fn -> {:ok, input} end)

    await_end(device)
    Log.flush()
    Device.stop(device)
  end

  defp await_end(device) do
    case led_by(device) -- [self()] do
      [] ->
        :ok

      pids ->
        for pid <- pids do
          monitor = Process.monitor(pid)

          receive do
            {:DOWN, ^monitor, _, _, _} -> :ok
          after
            # None takes that long. A killed process is not reported.
            1_000 -> Process.exit(pid, :kill)
          end
        end

        # They may have started others.
        await_end(device)
    end
  end
end
