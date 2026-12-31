defmodule Expipe.Runtime.Server do
  @moduledoc """
  Owns the listening socket, the single execution slot and the life of the VM.

  A connection that wants to evaluate must `acquire/0` the slot and
  `release/1` it before it answers. `release/1` decides whether the VM is
  replaced: it then stops listening at once, and the VM ends when the open
  connections are done. This process never waits for an expression, so
  status requests are answered at any time.

  The VM must be able to end whatever an expression has blocked. Nothing on the
  way to the end uses Erlang's file server, and where a raw file call could
  block as well, because each needs one of a few threads, a deadline applies:
  `:erlang.halt/2` needs no file and none of these threads.
  """

  use GenServer

  alias Expipe.Runtime.{Connection, Context, Device, Endpoint, Protocol, Session, Toolchain}

  # How long connections may delay the end, other than the running request and calls
  # that are over but whose output the client has not taken yet.
  @linger_ms 1_500
  # How long processes, ports and memory of a finished request may take to go.
  @settle_ms [1, 2, 5, 12]
  @socket_check_ms 30_000
  # For steps that normally take milliseconds and after which the VM ends or is
  # free again. Below the 5 seconds that `expipe --runtime stop` waits.
  @deadline_ms 3_000
  # The last part of it, see `handle_info/2` for a deadline. Several times as long as
  # the holder of the slot waits between two looks.
  @last_ms 250
  @deadline :"$expipe_deadline"

  @type outcome :: :completed | :blocked | :not_started | :cancelled | :code_changed

  def start_link(opts), do: GenServer.start_link(__MODULE__, opts, name: __MODULE__)

  @doc """
  Takes the slot for the calling process and a client of the given build. For one of
  another build there is no slot, and the VM makes room for a runtime of that build,
  unless it is evaluating a request. Its socket is gone before the answer comes.
  """
  @spec acquire(binary()) :: :ok | {:error, :busy | :stopping | :build}
  def acquire(build), do: GenServer.call(__MODULE__, {:acquire, build}, :infinity)

  @doc "Frees the slot. The context must already be restored."
  @spec release(outcome()) :: :ok
  def release(outcome), do: GenServer.call(__MODULE__, {:release, outcome}, :infinity)

  @doc """
  Called by the holder of the slot before it prepares an evaluation or tidies up. If
  it has not cancelled the deadline in time, released the slot, or started another
  deadline, it is stuck, and the VM ends.
  """
  @spec start_deadline() :: reference()
  def start_deadline do
    ms = @deadline_ms - @last_ms
    due = System.monotonic_time(:millisecond) + ms
    timer = :erlang.start_timer(ms, __MODULE__, {:deadline, self(), due})
    Process.put(@deadline, timer)
    timer
  end

  @spec cancel_deadline(reference()) :: :ok
  def cancel_deadline(timer) do
    # Its message may be on the way already.
    if Process.get(@deadline) == timer, do: Process.delete(@deadline)
    :erlang.cancel_timer(timer, async: true, info: false)
  end

  @doc "Whether Erlang's file server answers within the given time."
  @spec file_server?(timeout()) :: boolean()
  def file_server?(ms) do
    _ = :sys.get_state(:file_server_2, ms)
    true
  catch
    :exit, _ -> false
  end

  @spec info() :: keyword()
  def info, do: GenServer.call(__MODULE__, :info, :infinity)

  @doc "Stops accepting; the VM ends after a running request. Returns `info/0`."
  @spec stop() :: keyword()
  def stop, do: GenServer.call(__MODULE__, :stop, :infinity)

  @doc """
  The same, but only if no request holds the slot or waits for it. That is decided here,
  where the slot is given away, so no request can begin in between.
  """
  @spec stop_idle() :: keyword() | {:error, :busy}
  def stop_idle, do: GenServer.call(__MODULE__, :stop_idle, :infinity)

  @impl true
  def init(opts) do
    Process.flag(:trap_exit, true)

    case Endpoint.open(opts[:endpoint]) do
      {:ok, endpoint} ->
        Endpoint.log(endpoint, :started)
        trap_signals(endpoint)

        state = %{
          endpoint: endpoint,
          settings: opts[:settings],
          connections: opts[:connections],
          acceptor: start_acceptor(endpoint.listener, opts),
          watch: watch_session(opts[:settings]),
          # Asked now: an expression can change the code path.
          ebin: Toolchain.own_dir(),
          started_at: System.os_time(:second),
          started: System.monotonic_time(:millisecond),
          requests: 0,
          holder: nil,
          # The warm-up holds the slot; requests that arrive meanwhile wait.
          warm_up: elem(spawn_monitor(&Connection.warm_up/0), 1),
          waiting: [],
          baseline: nil,
          idle_timer: nil,
          stopping: nil,
          lingering: %{}
        }

        Process.send_after(self(), :check_socket, 1_000)
        {:ok, start_idle_timer(state)}

      {:error, reason} ->
        # Usually another VM that already serves this socket. There is nobody
        # to report to; the client sees that the socket does not answer.
        Endpoint.log(opts[:endpoint], :not_started, reason)
        halt()
    end
  end

  # Default handling would stop the VM without removing the files.
  defp trap_signals(endpoint) do
    for signal <- [:sigterm, :sighup] do
      System.trap_signal(signal, fn ->
        close(endpoint, :signal)
        halt()
      end)
    end
  end

  # Without the shell's process id nobody is watched.
  defp watch_session(%{session_pid: nil}), do: nil

  defp watch_session(settings),
    do: Session.start_link(settings.session_pid, settings.session_check_s * 1000)

  defp start_acceptor(listener, opts) do
    spawn_link(fn ->
      accept(listener, opts[:connections], opts[:settings].first_frame_timeout_ms)
    end)
  end

  defp accept(listener, connections, timeout) do
    case :gen_tcp.accept(listener) do
      {:ok, socket} ->
        case Task.Supervisor.start_child(connections, Connection, :run, [socket, timeout]) do
          {:ok, pid} ->
            _ = :gen_tcp.controlling_process(socket, pid)
            send(pid, {:socket_ready, socket})

          _ ->
            :gen_tcp.close(socket)
        end

        accept(listener, connections, timeout)

      {:error, :closed} ->
        :ok

      # Out of descriptors, or a client that has already gone.
      {:error, _} ->
        Process.sleep(10)
        accept(listener, connections, timeout)
    end
  end

  @impl true
  def handle_call({:acquire, _}, _from, %{stopping: reason} = state) when reason != nil,
    do: {:reply, {:error, :stopping}, state}

  def handle_call({:acquire, build}, _from, %{settings: %{build: own}} = state)
      when own != nil and build != own do
    # Requests that wait for the warm-up are of this build and go first.
    if state.holder == nil and state.waiting == [],
      do: {:reply, {:error, :build}, state |> begin_stop(:other_build) |> linger()},
      else: {:reply, {:error, :build}, state}
  end

  def handle_call({:acquire, _}, from, %{baseline: nil} = state),
    do: {:noreply, %{state | waiting: [from | state.waiting]}}

  def handle_call({:acquire, _}, from, %{holder: nil} = state),
    do: {:reply, :ok, grant(from, state)}

  def handle_call({:acquire, _}, _from, state), do: {:reply, {:error, :busy}, state}

  def handle_call({:release, outcome}, {pid, _}, %{holder: {pid, monitor}} = state) do
    Process.demonitor(monitor, [:flush])
    state = %{state | holder: nil}

    {reason, state} =
      case outcome do
        :completed -> recycle_reason(%{state | requests: state.requests + 1}, @settle_ms)
        :blocked -> {:file_server_blocked, %{state | requests: state.requests + 1}}
        :cancelled -> {:cancelled, state}
        :code_changed -> {:code_changed, state}
        :not_started -> {nil, state}
      end

    state = if reason, do: begin_stop(state, reason), else: start_idle_timer(state)
    {:reply, :ok, linger(state)}
  end

  def handle_call(:info, _from, state), do: {:reply, info(state), state}

  def handle_call(:stop_idle, _from, %{holder: holder, waiting: waiting} = state)
      when holder != nil or waiting != [],
      do: {:reply, {:error, :busy}, state}

  def handle_call(stop, _from, state) when stop in [:stop, :stop_idle] do
    state = begin_stop(state, :terminated)
    {:reply, info(state), linger(state)}
  end

  @impl true
  def handle_info({:DOWN, monitor, _, _, _}, %{warm_up: monitor} = state) do
    state = %{state | warm_up: nil, baseline: baseline(state)}
    {waiting, state} = {Enum.reverse(state.waiting), %{state | waiting: []}}

    case waiting do
      [] ->
        {:noreply, state}

      callers when state.stopping != nil ->
        Enum.each(callers, &GenServer.reply(&1, {:error, :stopping}))
        {:noreply, state}

      [first | others] ->
        GenServer.reply(first, :ok)
        Enum.each(others, &GenServer.reply(&1, {:error, :busy}))
        {:noreply, grant(first, state)}
    end
  end

  # The process that held the slot failed. Nobody else can tidy up.
  def handle_info({:DOWN, monitor, _, _, _}, %{holder: {_, monitor}} = state) do
    halt_later()
    Device.detach(:user)
    Device.detach(:standard_error)
    Context.restore()
    {:noreply, %{state | holder: nil} |> begin_stop(:connection_failed) |> linger()}
  end

  def handle_info({:DOWN, monitor, _, _, _}, state) do
    state = %{state | lingering: Map.delete(state.lingering, monitor)}
    if ended?(state), do: halt()
    {:noreply, state}
  end

  def handle_info({:timeout, timer, :idle}, %{idle_timer: timer} = state),
    do: {:noreply, state |> begin_stop(:idle) |> linger()}

  # The file is gone (a cleaned temporary directory) or belongs to another VM
  # (two that started at the same moment): no client can reach this one.
  def handle_info(:check_socket, %{stopping: nil} = state) do
    Process.send_after(self(), :check_socket, @socket_check_ms)

    if state.holder == nil and not Endpoint.ours?(state.endpoint),
      do: {:noreply, state |> begin_stop(:socket_lost) |> linger()},
      else: {:noreply, state}
  end

  # The end of the last client that still reads ends its connection, and that the VM.
  def handle_info(:linger_timeout, state) do
    lingering = Map.filter(state.lingering, fn {_, pid} -> Connection.delivers?(pid) end)
    state = %{state | lingering: lingering}
    if ended?(state), do: halt()
    {:noreply, state}
  end

  # The holder may be stuck. Or the whole VM was stopped or got no time: then this message
  # is here before the holder could start the deadline again, and it does so now. If the
  # message is late, the time was not the holder's, which gets all of it once more.
  def handle_info({:timeout, timer, {:deadline, pid, due}}, %{holder: {pid, _}} = state) do
    late? = System.monotonic_time(:millisecond) - due > @last_ms
    :erlang.start_timer(if(late?, do: @deadline_ms, else: @last_ms), self(), {:last, timer, pid})
    {:noreply, state}
  end

  def handle_info({:timeout, _, {:last, timer, pid}}, %{holder: {pid, _}} = state) do
    # Of one that has died meanwhile, the next message tells.
    with {:dictionary, dictionary} <- Process.info(pid, :dictionary),
         {@deadline, ^timer} <- List.keyfind(dictionary, @deadline, 0) do
      begin_stop(state, :cleanup_blocked)
      halt()
    end

    {:noreply, state}
  end

  # Stopping, and the running request has blocked the file server. If the request is
  # over by now, its client gets the output.
  def handle_info(:file_server_blocked, %{holder: holder} = state) do
    if holder, do: halt()
    {:noreply, state}
  end

  def handle_info({:EXIT, pid, _}, %{acceptor: pid, stopping: nil} = state),
    do: {:noreply, state |> begin_stop(:listener_failed) |> linger()}

  # The shell is gone, or an expression has killed the process that watches it.
  def handle_info({:EXIT, pid, reason}, %{watch: pid, stopping: nil} = state) do
    reason = if reason == :normal, do: :session_ended, else: :watch_failed
    {:noreply, state |> begin_stop(reason) |> linger()}
  end

  def handle_info(_, state), do: {:noreply, state}

  # Reached through :init.stop/0, for example System.stop/1 in an expression.
  @impl true
  def terminate(_reason, state) do
    # Not cancelled: the rest of the shutdown can block, too.
    halt_later()
    Endpoint.close(state.endpoint, :vm_shutdown)
  end

  defp grant({pid, _}, state) do
    if state.idle_timer, do: :erlang.cancel_timer(state.idle_timer)
    %{state | holder: {pid, Process.monitor(pid)}, idle_timer: nil}
  end

  defp start_idle_timer(state) do
    timer = :erlang.start_timer(state.settings.idle_timeout_s * 1000, self(), :idle)
    %{state | idle_timer: timer}
  end

  defp begin_stop(%{stopping: nil} = state, reason) do
    if state.holder, do: watch_file_server()
    close(state.endpoint, reason)
    %{state | stopping: reason}
  end

  defp begin_stop(state, _reason), do: state

  defp close(endpoint, reason) do
    guard = halt_later()
    Endpoint.close(endpoint, reason)
    Process.exit(guard, :kill)
  end

  defp halt_later do
    spawn(fn ->
      Process.sleep(@deadline_ms)
      halt()
    end)
  end

  # A stopping VM lets its request finish, however long that takes. Not when the
  # request has blocked the file server: it may never end, and nobody can reach
  # this VM any more to stop it.
  defp watch_file_server do
    server = self()
    spawn_link(fn -> watch_file_server(server) end)
  end

  defp watch_file_server(server) do
    if file_server?(@deadline_ms) do
      Process.sleep(500)
      watch_file_server(server)
    else
      send(server, :file_server_blocked)
    end
  end

  # Once stopping and without a running request: wait until every connection
  # has sent its last frame, but not for long, except for the output of a call.
  defp linger(%{stopping: reason, holder: nil} = state) when reason != nil do
    pids = Task.Supervisor.children(state.connections)
    if pids == [], do: halt()
    Process.send_after(self(), :linger_timeout, @linger_ms)
    %{state | lingering: Map.new(pids, &{Process.monitor(&1), &1})}
  end

  defp linger(state), do: state

  defp ended?(state),
    do: state.stopping != nil and state.holder == nil and state.lingering == %{}

  # Without flushing: a port left behind by an expression could block forever.
  # What clients must receive was delivered before their connections ended.
  defp halt, do: :erlang.halt(0, flush: false)

  ## Growth

  defp recycle_reason(state, settle) do
    %{max_requests: requests, max_memory_mb: memory, max_atoms: atoms} = state.settings
    {leaked?, state} = leaked?(state)

    cond do
      state.requests >= requests ->
        {:max_requests, state}

      :erlang.system_info(:atom_count) > atoms ->
        {:max_atoms, state}

      leaked? or :erlang.memory(:total) > memory * 1_048_576 ->
        # What the evaluation used is released asynchronously.
        case settle do
          [ms | rest] ->
            Process.sleep(ms)
            recycle_reason(state, rest)

          [] ->
            {if(leaked?, do: :leaked, else: :max_memory), state}
        end

      true ->
        {nil, state}
    end
  end

  # Whether a process or port exists that is neither from boot nor part of a
  # connection. Only a list of all of them shows that for certain, but it scans
  # the whole tables, which takes about a millisecond. Counting proves the usual
  # case without it: the known ones were all there before the counts are read,
  # so those that are still there afterwards were counted. If they make up the
  # whole count, nothing else existed at that moment. If they do not, a
  # connection may just have opened or closed, and the lists decide.
  #
  # A process of the VM that was restarted counts as left behind: it has lost
  # the state of the one from boot.
  defp leaked?(state) do
    # The order of these steps matters.
    connections = Task.Supervisor.children(state.connections)
    sockets = Enum.flat_map(connections, &linked_ports/1)
    counts = {:erlang.system_info(:process_count), :erlang.system_info(:port_count)}

    # What has ended is dropped, so that its identifier means nothing later.
    baseline = %{
      processes: Enum.filter(state.baseline.processes, &Process.alive?/1),
      ports: Enum.filter(state.baseline.ports, &open?/1)
    }

    known = {
      length(baseline.processes) + Enum.count(connections, &Process.alive?/1),
      length(baseline.ports) + Enum.count(sockets, &open?/1)
    }

    leaked? = counts != known and unknown(state, baseline) != %{processes: [], ports: []}
    {leaked?, %{state | baseline: baseline}}
  end

  defp linked_ports(pid) do
    case Process.info(pid, :links) do
      {:links, links} -> Enum.filter(links, &is_port/1)
      nil -> []
    end
  end

  defp open?(port), do: Port.info(port, :id) != nil

  defp baseline(state), do: unknown(state, %{processes: [], ports: []})

  # All processes and ports except the known ones and the connections. The port
  # of a new connection belongs to the acceptor for a moment, and the process
  # that watches the shell may have a port at any time. The supervisor is asked
  # last: it knows every connection that is in the lists and has not marked
  # itself yet.
  defp unknown(%{acceptor: acceptor, watch: watch} = state, known) do
    processes = Enum.reject(Process.list() -- known.processes, &Connection.internal?/1)

    ports =
      for port <- Port.list() -- known.ports,
          {:connected, owner} <- [Port.info(port, :connected)],
          owner not in [acceptor, watch] and not Connection.internal?(owner),
          do: {port, owner}

    connections = Task.Supervisor.children(state.connections)

    %{
      processes: processes -- connections,
      ports: for({port, owner} <- ports, owner not in connections, do: port)
    }
  end

  defp info(state) do
    settings = state.settings

    [
      protocol: Protocol.version(),
      version: Expipe.CLI.version(),
      os_pid: System.pid(),
      started_at: state.started_at,
      uptime_ms: System.monotonic_time(:millisecond) - state.started,
      requests: state.requests,
      busy: if(state.holder, do: 1, else: 0),
      idle_timeout_s: settings.idle_timeout_s,
      memory_bytes: :erlang.memory(:total),
      atom_count: :erlang.system_info(:atom_count),
      atom_limit: :erlang.system_info(:atom_limit),
      max_requests: settings.max_requests,
      max_memory_mb: settings.max_memory_mb,
      max_atoms: settings.max_atoms
    ] ++
      if(settings.session_pid, do: [session_pid: settings.session_pid], else: []) ++
      for(
        {key, value} <- [build: settings.build, ebin: state.ebin],
        line?(value),
        do: {key, value}
      ) ++
      if(state.stopping, do: [stopping: 1], else: [])
  end

  # The plugin of 0.1.0-rc.1, which a shell can still have after an upgrade, divides all
  # lines at every `=` and expects two parts.
  defp line?(value), do: value not in [nil, ""] and not String.contains?(value, ["\n", "="])
end
