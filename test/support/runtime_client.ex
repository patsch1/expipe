defmodule Expipe.RuntimeClient do
  @moduledoc """
  A client for protocol version 3 and helpers that start real daemons through
  `libexec/expipe-runtime`, for tests and measurements.

  It encodes frames itself instead of using `Expipe.Runtime.Protocol`, so
  that a mistake there cannot hide.
  """

  @launcher Path.expand("../../libexec/expipe-runtime", __DIR__)

  def launcher, do: @launcher

  @doc "A short, private, not yet created runtime directory; socket paths are limited."
  def runtime_dir do
    id = :crypto.strong_rand_bytes(5) |> Base.encode16(case: :lower)
    "/tmp/xp-#{id}"
  end

  @doc "Runs the launcher script and waits for the socket."
  def start(socket, env \\ []) do
    {"", 0} = launch(socket, env)
    wait(fn -> connects?(socket) end) || raise "the runtime did not answer on its socket"
    :ok
  end

  @doc """
  Runs the launcher script only. The runtime watches this VM as its shell, so it
  ends when an interrupted run could not end it. `{"EXPIPE_SESSION_PID", nil}`
  in `env` starts one that watches nobody.
  """
  def launch(socket, env \\ []) do
    ebin = Path.dirname(to_string(:code.which(Expipe.Runtime)))
    defaults = %{"EXPIPE_EBIN" => ebin, "EXPIPE_SESSION_PID" => System.pid()}

    System.cmd(@launcher, ["start", socket],
      env: Map.merge(defaults, Map.new(env)),
      stderr_to_stdout: true
    )
  end

  defp connects?(socket) do
    case connect(socket) do
      {:ok, conn} -> :gen_tcp.close(conn) == :ok
      _ -> false
    end
  end

  def connect(socket),
    do: :gen_tcp.connect({:local, socket}, 0, [:binary, packet: 4, active: false], 1_000)

  @doc """
  Polls until `fun` returns a truthy value, or gives nil after `ms`. The time
  that `fun` takes counts, too; only a call that has begun is not cut off.
  """
  def wait(fun, ms \\ 10_000), do: wait_until(fun, System.monotonic_time(:millisecond) + ms)

  defp wait_until(fun, deadline) do
    cond do
      result = fun.() -> result
      System.monotonic_time(:millisecond) >= deadline -> nil
      true -> Process.sleep(10) && wait_until(fun, deadline)
    end
  end

  def bytes32(data), do: <<byte_size(data)::32, data::binary>>

  @doc "The Q frame. Options: `:cwd`, `:env` (list of `NAME=value`), `:version`,
  `:build` (a runtime that no client has started takes any)."
  def request(args, opts \\ []) do
    env = Keyword.get(opts, :env, ["PATH=" <> System.get_env("PATH")])

    IO.iodata_to_binary([
      "QXP",
      <<Keyword.get(opts, :version, 3)::16>>,
      # Version 2 did not know the build.
      if(opts[:version] == 2, do: "", else: bytes32(Keyword.get(opts, :build, ""))),
      bytes32(Keyword.get(opts, :cwd, "/")),
      <<length(args)::32>>,
      Enum.map(args, &bytes32/1),
      <<length(env)::32>>,
      Enum.map(env, &bytes32/1)
    ])
  end

  @doc "Sends a request. Returns `{:accepted, conn}` or `{:refused, code, message}`."
  def open(socket, args, opts \\ []) do
    {:ok, conn} = connect(socket)
    :ok = :gen_tcp.send(conn, request(args, opts))

    case :gen_tcp.recv(conn, 0, 30_000) do
      {:ok, "A"} -> {:accepted, conn}
      {:ok, <<?N, code, message::binary>>} -> {:refused, code, message}
      other -> other
    end
  end

  @doc "Waits for the runtime's request for input, which must be the next frame."
  def wanted(conn) do
    {:ok, "R"} = :gen_tcp.recv(conn, 0, 30_000)
    :ok
  end

  @doc "Sends all input and its end, after the runtime has asked for it."
  def send_input(conn, data) do
    wanted(conn)
    push_input(conn, data)
  end

  defp push_input(conn, data) do
    for <<chunk::binary-size(65_536) <- data>>, do: :gen_tcp.send(conn, [?D, chunk])
    rest = binary_part(data, byte_size(data), -rem(byte_size(data), 65_536))
    if rest != "", do: :gen_tcp.send(conn, [?D, rest])
    :gen_tcp.send(conn, "Z")
  end

  @doc """
  Reads frames up to X and the close after it. Sends `input` when the runtime
  asks for it; without `input` it must not ask.
  """
  def result(conn, input \\ nil), do: result(conn, input, %{out: [], err: [], frames: []})

  defp result(conn, input, acc) do
    case :gen_tcp.recv(conn, 0, 60_000) do
      {:ok, "R"} when is_binary(input) ->
        push_input(conn, input)
        result(conn, nil, acc)

      {:ok, <<?O, data::binary>>} ->
        result(conn, input, %{acc | out: [acc.out, data], frames: [{:out, data} | acc.frames]})

      {:ok, <<?E, data::binary>>} ->
        result(conn, input, %{acc | err: [acc.err, data], frames: [{:err, data} | acc.frames]})

      {:ok, <<?X, status>>} ->
        {:error, :closed} = :gen_tcp.recv(conn, 0, 5_000)
        :gen_tcp.close(conn)

        %{
          status: status,
          out: IO.iodata_to_binary(acc.out),
          err: IO.iodata_to_binary(acc.err),
          frames: Enum.reverse(acc.frames)
        }

      {:error, reason} ->
        {:lost, reason}
    end
  end

  @doc "A complete call. Returns `%{status:, out:, err:, frames:}` or a refusal."
  def call(socket, args, input \\ "", opts \\ []) do
    with {:accepted, conn} <- open(socket, args, opts), do: result(conn, input)
  end

  def eval(socket, expression, input \\ "", opts \\ []),
    do: call(socket, ["--", expression], input, opts)

  def status(socket, version \\ 3), do: info(socket, ?S, version)
  def terminate(socket, version \\ 3), do: info(socket, ?T, version)

  @doc "Ends an idle runtime. Returns its status, or `{:ok, refusal}`."
  def terminate_idle(socket, version \\ 3), do: info(socket, ?U, version)

  @doc "The protocol module of this checkout, changed to what a runtime of version 2 read."
  def protocol_2 do
    source = File.read!(Path.expand("../../lib/expipe/runtime/protocol.ex", __DIR__))

    Enum.reduce(
      [
        {"@version 3\n", "@version 2\n"},
        {"with <<size::32, build::binary-size(size), rest::binary>> <- body,",
         "with {build, rest} <- {\"\", body},"},
        {"  def decode_first(<<?U,", "  def decode_first(<<?u,"}
      ],
      source,
      fn {from, to}, source ->
        [before, rest] = String.split(source, from)
        before <> to <> rest
      end
    )
  end

  defp info(socket, type, version) do
    with {:ok, conn} <- connect(socket),
         :ok <- :gen_tcp.send(conn, <<type, "XP", version::16>>),
         {:ok, <<?I, lines::binary>>} <- :gen_tcp.recv(conn, 0, 10_000) do
      :gen_tcp.close(conn)

      for line <- String.split(lines, "\n", trim: true), into: %{} do
        [key, value] = String.split(line, "=", parts: 2)
        {key, value}
      end
    end
  end

  def alive?(os_pid),
    do: match?({_, 0}, System.cmd("kill", ["-0", os_pid], stderr_to_stdout: true))

  @doc "OS pids of all VMs whose socket is in `dir`, found by their command line."
  def vms(dir) do
    if File.exists?("/proc/self/cmdline") do
      for file <- Path.wildcard("/proc/[0-9]*/cmdline"),
          {:ok, line} <- [File.read(file)],
          line =~ "beam" and line =~ dir <> "/",
          do: file |> Path.dirname() |> Path.basename()
    else
      {out, _} = System.cmd("pgrep", ["-f", "beam.* " <> dir <> "/"])
      String.split(out)
    end
  end

  @doc "Ends the OS process, by force if it does not end within two seconds."
  def kill(os_pid) do
    System.cmd("kill", ["-TERM", os_pid], stderr_to_stdout: true)

    if !wait(fn -> not alive?(os_pid) end, 2_000),
      do: System.cmd("kill", ["-KILL", os_pid], stderr_to_stdout: true)
  end
end
