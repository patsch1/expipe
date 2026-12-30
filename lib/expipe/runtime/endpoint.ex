defmodule Expipe.Runtime.Endpoint do
  @moduledoc """
  The socket file of a resident runtime and its neighbors: `<socket>.lock`,
  which clients create while they start a runtime, and `<socket>.log`, the
  lifecycle log.

  The runtime directory must belong to the user and be closed to everyone
  else. That, and not the mode of the socket, keeps other users out.

  Everything that runs after the start uses raw file calls, which do not go
  through Erlang's file server: an expression can block that for good, and the
  VM must still be able to end.
  """

  require Record

  alias Expipe.Runtime.Protocol

  Record.defrecordp(:file_info, Record.extract(:file_info, from_lib: "kernel/include/file.hrl"))

  @enforce_keys [:path, :uid]
  defstruct [:path, :uid, :listener, :identity, :start, :closing, log: false]

  @type t :: %__MODULE__{}

  @max_log_bytes 65_536
  # The states of `closing`, which all copies of an open endpoint share.
  @open 0
  @closing 1
  @closed 2
  # Room for output without a context switch per small write; macOS gives
  # Unix sockets only 8 KiB.
  @buffer 262_144

  @doc """
  `start` is the id of the start that this VM was launched for. The client has
  written it into the lock file. `nil` for a VM launched without the client.
  """
  @spec new(Path.t(), non_neg_integer(), boolean(), String.t() | nil) :: t()
  def new(path, uid, log, start \\ nil),
    do: %__MODULE__{path: path, uid: uid, log: log, start: start}

  @doc """
  Checks or creates the directory and listens on the socket. A socket file
  that refuses connections is replaced; one that accepts them belongs to a
  running VM and gives `{:error, :already_running}`.

  Several VMs may do this at the same moment. Each one binds and listens under a
  name that only it uses, so it knows for certain which file is its own, and then
  links that file to the socket path, which fails if there is one. A VM that has
  found a stale file may still remove the new one of a faster VM. That VM sees
  with `ours?/1` that its file is gone and ends.

  `expipe --runtime stop` takes back a start by removing the lock file. If that
  has happened since this VM was launched, the result is
  `{:error, :session_stopped}`. The look before listening keeps the VM away from
  the socket of a later start. The one afterwards leaves no gap: `stop` removes
  the lock file first and then looks for a socket.
  """
  @spec open(t()) :: {:ok, t()} | {:error, atom()}
  def open(endpoint) do
    with :ok <- check_directory(Path.dirname(endpoint.path), endpoint.uid),
         :ok <- check_start(endpoint),
         {:ok, open} <- listen(endpoint, 3) do
      with {:error, _} = error <- check_start(open) do
        # The lock file, if there is one, belongs to a later start.
        if ours?(open), do: :file.delete(open.path, [:raw])
        :gen_tcp.close(open.listener)
        error
      else
        :ok -> {:ok, open}
      end
    end
  end

  defp check_start(%{start: nil}), do: :ok

  defp check_start(%{path: path, start: start}),
    do: if(File.read(path <> ".lock") == {:ok, start}, do: :ok, else: {:error, :session_stopped})

  defp check_directory(dir, uid) do
    # lstat before chmod: an existing directory is checked, never changed.
    if File.mkdir(dir) == :ok, do: File.chmod(dir, 0o700)
    private_directory(dir, uid)
  end

  defp private_directory(dir, uid) do
    case lstat(dir) do
      {:ok, %{type: :directory, uid: ^uid, mode: mode}} when Bitwise.band(mode, 0o077) == 0 -> :ok
      _ -> {:error, :unsafe_directory}
    end
  end

  defp lstat(path) do
    with {:ok, info} <- :file.read_link_info(path, [:raw, time: :posix]),
         do: {:ok, File.Stat.from_record(info)}
  end

  defp listen(endpoint, attempts) do
    # Before anything is created: usually another VM is already there.
    with :ok <- clear(endpoint),
         {:ok, listener, name} <- bind(Path.dirname(endpoint.path), attempts) do
      identity = identity(name)
      _ = File.chmod(name, 0o600)
      result = publish(name, endpoint, attempts)
      _ = File.rm(name)

      if result == :ok do
        closing = :atomics.new(1, [])
        {:ok, %{endpoint | listener: listener, identity: identity, closing: closing}}
      else
        :gen_tcp.close(listener)
        result
      end
    end
  end

  # The name has 7 characters, so that it fits into a socket address wherever a
  # name of that length does. A file that has it already belongs to another VM
  # and is left alone.
  defp bind(_dir, 0), do: {:error, :address_in_use}

  defp bind(dir, attempts) do
    seed = {System.pid(), make_ref(), System.os_time()}
    # Always six digits. Padding with String would load Unicode tables, about 12 ms.
    id = Integer.to_string(36 ** 5 + :erlang.phash2(seed, 36 ** 6 - 36 ** 5), 36)
    name = Path.join(dir, "." <> id)

    options = [
      :binary,
      ifaddr: {:local, name},
      packet: 4,
      packet_size: Protocol.max_frame(),
      active: false,
      backlog: 128,
      sndbuf: @buffer,
      recbuf: @buffer
    ]

    case :gen_tcp.listen(0, options) do
      {:ok, listener} -> {:ok, listener, name}
      {:error, :eaddrinuse} -> bind(dir, attempts - 1)
      {:error, reason} -> {:error, reason}
    end
  end

  defp publish(_name, _endpoint, 0), do: {:error, :address_in_use}

  defp publish(name, endpoint, attempts) do
    case File.ln(name, endpoint.path) do
      # Another VM was faster; look at its socket.
      {:error, :eexist} ->
        with :ok <- clear(endpoint), do: publish(name, endpoint, attempts - 1)

      result ->
        result
    end
  end

  defp clear(%{path: path, uid: uid}) do
    case found = File.lstat(path, time: :posix) do
      {:error, :enoent} ->
        :ok

      # S_IFSOCK
      {:ok, %{uid: ^uid, mode: mode}} when Bitwise.band(mode, 0o170000) == 0o140000 ->
        case :gen_tcp.connect({:local, path}, 0, [], 1_000) do
          {:ok, socket} ->
            :gen_tcp.close(socket)
            {:error, :already_running}

          {:error, :econnrefused} ->
            # Another VM may have replaced it since. The look again leaves only
            # an instant in which its file can be removed instead.
            if File.lstat(path, time: :posix) == found, do: File.rm(path)
            :ok

          {:error, :enoent} ->
            :ok

          {:error, _} ->
            {:error, :already_running}
        end

      _ ->
        {:error, :unsafe_socket}
    end
  end

  @doc """
  Whether the socket file is still the one this VM created. To be asked only
  while the VM listens: the listening socket holds the file, so that no other
  file gets its number, also after it was removed.
  """
  @spec ours?(t()) :: boolean()
  def ours?(endpoint), do: endpoint.identity == identity(endpoint.path)

  defp identity(path) do
    case lstat(path) do
      {:ok, stat} -> {stat.major_device, stat.inode}
      _ -> nil
    end
  end

  @doc """
  Removes the files and stops listening.

  The order matters. A client that finds no socket takes the lock and starts
  the next VM, whose files must not be removed here. So the lock goes first,
  while the socket still accepts connections and nobody needs the lock, and
  the socket file goes before the listener is closed. Nothing is removed when
  the socket file is no longer this VM's own.

  With a reason, it is noted in the lifecycle log. Several processes may close: the
  server, and a signal at any time. Only the first call has an effect, whichever copy
  of the endpoint it has. After it the VM does not listen any more, so `ours?/1` could
  take the file of a successor for its own.
  """
  @spec close(t(), atom()) :: :ok
  def close(endpoint, reason \\ nil) do
    case :atomics.compare_exchange(endpoint.closing, 1, @open, @closing) do
      :ok ->
        if reason, do: log(endpoint, :stopped, reason)

        if ours?(endpoint) do
          _ = :file.delete(endpoint.path <> ".lock", [:raw])
          _ = :file.delete(endpoint.path, [:raw])
        end

        :gen_tcp.close(endpoint.listener)
        :atomics.put(endpoint.closing, 1, @closed)

      _ ->
        await_closed(endpoint)
    end
  end

  # The other process may be between two of these steps, and the caller may end the VM
  # next.
  defp await_closed(endpoint) do
    if :atomics.get(endpoint.closing, 1) != @closed do
      Process.sleep(1)
      await_closed(endpoint)
    end

    :ok
  end

  @doc """
  Adds a line to the lifecycle log, if one was asked for. `event` and
  `reason` are atoms from the source code, never data from a request.
  """
  @spec log(t(), atom(), atom()) :: :ok
  def log(endpoint, event, reason \\ :none)
  def log(%{log: false}, _event, _reason), do: :ok

  def log(%{path: path, uid: uid}, event, reason) when is_atom(event) and is_atom(reason) do
    file = path <> ".log"
    time = DateTime.utc_now() |> DateTime.truncate(:second) |> DateTime.to_iso8601()
    line = "#{time} os_pid=#{System.pid()} event=#{event} reason=#{reason}\n"

    with :ok <- private_directory(Path.dirname(path), uid) do
      # Several VMs that start for one socket write here at the same moment.
      # Each line is appended in one write, so none overwrites another, and a
      # file that is not there yet is not removed: another VM may just have
      # created it. Only a log that has grown large, or is no regular file,
      # starts again.
      case lstat(file) do
        {:ok, %{type: :regular, size: size}} when size < @max_log_bytes -> :ok
        {:error, :enoent} -> :ok
        _ -> :file.delete(file, [:raw])
      end

      _ = :file.write_file(file, line, [:raw, :append])
      _ = :file.write_file_info(file, file_info(mode: 0o600), [:raw])
    end

    :ok
  end
end
