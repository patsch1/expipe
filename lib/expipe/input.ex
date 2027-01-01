defmodule Expipe.Input do
  @moduledoc """
  Reads the input as one string and validates it as UTF-8.

  In a one-shot call the input is on a descriptor of its own, `{:fd, number}`:
  the launcher gives the VM `/dev/null` as its standard input, because the VM
  reads that slowly, and on OTP 26 and 27 from boot on, whether or not somebody
  asks for it. Nothing is read from the descriptor before `read/1`.

  A launcher of 0.1.0-rc.1 passes the input as standard input, read through its
  IO server. That device has `encoding: :latin1` until everything is read. On the
  BEAM this means "pass bytes through unchanged": every byte is a character, so no
  decoding step can fail. That launcher starts the VM in this mode, and nothing may
  switch it to unicode before the end of the input, since OTP 26 and 27 decode each
  chunk with the encoding of the moment in which it arrives. Afterwards the device
  is switched to unicode for the output.

  Validation is done here so that invalid input is reported with an offset
  instead of being echoed.
  """

  alias Expipe.Log

  @type error :: {:invalid_utf8, non_neg_integer()} | {:read, term()}

  # What is asked for at once: from a stream, and at most from a file.
  @chunk 65_536
  @large 268_435_456

  # A stream in non-blocking mode that is empty is asked again after this time (ms).
  @wait 10

  # More than a message of a socket can have.
  @message 8_388_608

  # Not documented. Erlang/OTP 26 to 29 have it; Expipe.CLI.one_shot/1 looks.
  @compile {:no_warn_undefined, {:prim_file, :file_desc_to_ref, 2}}

  @spec read(IO.device() | {:fd, String.t()}) :: {:ok, binary()} | {:error, error()}
  def read(device \\ :standard_io)

  # :stdio is an Elixir alias; the Erlang :io functions need the real name.
  def read(:stdio), do: read(:standard_io)

  # After the number the native client tells what it saw: "+" non-blocking mode, "s" a
  # stream socket.
  def read({:fd, number}) do
    [fd | _] = :binary.split(number, ["+", "s"])
    fd = :erlang.binary_to_integer(fd)
    seen = {:binary.match(number, "+") != :nomatch, :binary.match(number, "s") != :nomatch}

    with {:error, reason} <- read_fd(fd, seen), do: {:error, {:read, reason}}
  end

  def read(device) do
    _ = :io.setopts(device, binary: true, encoding: :latin1)

    try do
      case IO.binread(device, :eof) do
        :eof -> {:ok, ""}
        data when is_binary(data) -> {:ok, data}
        # The IO server only says :terminated; the filter in Expipe.Log
        # kept the reader's real reason, such as :eisdir.
        {:error, reason} -> {:error, {:read, Log.io_error(:stdin) || reason}}
      end
    after
      :io.setopts(device, encoding: :unicode)
    end
  end

  # The descriptor itself is read, at its current position. Opening /dev/fd/N does
  # the same on macOS, but on Linux it opens a file again, at offset 0. The file made
  # here owns the descriptor and closes it.
  defp read_fd(fd, seen) do
    with {:ok, file} <- :prim_file.file_desc_to_ref(fd, [:binary]),
         {:ok, info} <- :file.read_file_info(file) do
      # The record #file_info{}: size, type, ...
      result =
        case elem(info, 2) do
          :directory -> {:error, :eisdir}
          :regular -> read_file(file, elem(info, 1))
          _ -> read_stream(file, fd, info, seen)
        end

      :file.close(file)
      result
    end
  end

  # One byte more than there is left, so that one read finds the end. The size is a
  # hint only: it is 0 in /proc, and the file can grow.
  defp read_file(file, size) do
    with {:ok, position} <- :file.position(file, :cur) do
      read_all(file, (size - position + 1) |> max(@chunk) |> min(@large), [])
    end
  end

  # For files, and for streams that wait for data (blocking mode). :file.read/2 returns
  # less than it was asked for only at the end. To read once more would ask a terminal
  # for a second Ctrl+D.
  defp read_all(file, size, chunks) do
    case :file.read(file, size) do
      {:ok, chunk} when byte_size(chunk) < size -> {:ok, join([chunk | chunks])}
      {:ok, chunk} -> read_all(file, size, [chunk | chunks])
      :eof -> {:ok, join(chunks)}
      {:error, reason} -> {:error, reason}
    end
  end

  # A stream may be shared with other programs, and one of them can have set it to
  # non-blocking mode, or do so at any time. The mode belongs to the open file and not
  # to the descriptor, so it must stay as it is. In this mode a :file.read/2 that asks
  # for more than there is fails, and drops what it has. So either the stream is opened
  # again, which gives an open file with a mode of its own, or no more is read than
  # is there.
  defp read_stream(file, fd, info, {nonblocking?, stream?}) do
    linux? = :os.type() == {:unix, :linux}

    case {Bitwise.band(elem(info, 7), 0o170000) == 0o140000, linux?} do
      {true, _} -> read_socket(file, fd, linux?, nonblocking?, stream?)
      {_, true} -> read_linux(file, fd)
      _ -> read_bsd(file, info, nonblocking?)
    end
  end

  # A socket cannot be opened again, and one that is not a stream has messages: a read
  # that asks for less than the next message drops the rest of it. So nothing small may be
  # read to wait for more. The type is known only if the native client has seen a stream.
  # An empty message is the end, as for every program that calls read(2).
  defp read_socket(file, _, false, _, true), do: read_available(file, [])

  defp read_socket(file, fd, linux?, nonblocking?, stream?) do
    cond do
      socket_nonblocking?(fd, linux?, nonblocking?) -> receive_all(fd, linux?)
      stream? -> read_all(file, @chunk, [])
      true -> read_messages(file)
    end
  end

  # The client's descriptors are above 9. For those of the launcher there is no other way
  # on macOS than to ask lsof, which is a part of the system; -b -w keep it from looking at
  # file systems. A wrong "no" gives an error later, not a part of the input.
  defp socket_nonblocking?(fd, true, seen?) do
    case open_flags(fd) do
      {:ok, flags} -> Bitwise.band(flags, 0o4000) != 0
      _ -> seen?
    end
  end

  defp socket_nonblocking?(fd, false, seen?) when fd > 9, do: seen?

  defp socket_nonblocking?(fd, false, _) do
    command = "/usr/sbin/lsof -b -w -a -p #{:os.getpid()} -d #{fd} +fg -F G 2>/dev/null"

    with [_, flags] <- :binary.split(:erlang.list_to_binary(:os.cmd(~c"#{command}")), "G0x"),
         {flags, _} <- Integer.parse(flags, 16) do
      Bitwise.band(flags, 4) != 0
    else
      _ -> false
    end
  end

  # In blocking mode one read takes message after message until the end. If it comes back
  # full, the last message may have been cut.
  defp read_messages(file) do
    case :file.read(file, @large) do
      {:ok, data} when byte_size(data) < @large -> {:ok, data}
      {:ok, _} -> {:error, :emsgsize}
      :eof -> {:ok, ""}
      {:error, reason} -> {:error, reason}
    end
  end

  # In non-blocking mode :file.read/2 cannot take a whole message without the danger of
  # losing it. The module :socket can, and it can wait. It puts a socket into non-blocking
  # mode when it takes it over, which changes nothing here, and into blocking mode when it
  # closes it. So the process that owns it stays until the VM ends.
  defp receive_all(fd, linux?) do
    reader = self()

    {pid, monitor} =
      spawn_monitor(fn ->
        send(reader, {self(), receive_from(fd, linux?)})
        Process.sleep(:infinity)
      end)

    receive do
      {^pid, result} ->
        Process.demonitor(monitor, [:flush])
        result

      {:DOWN, ^monitor, _, _, _} ->
        {:error, :enotsup}
    end
  end

  # macOS cannot tell the domain of a socket. It matters for addresses only.
  defp receive_from(fd, linux?) do
    options = if linux?, do: %{}, else: %{domain: :local, protocol: :default}

    with {:ok, socket} <- :socket.open(fd, Map.put(options, :dup, true)),
         do: receive_messages(socket, [])
  end

  # The copy frees the rest of the large buffer.
  defp receive_messages(socket, chunks) do
    case :socket.recvmsg(socket, @message, 0, [], :infinity) do
      {:ok, %{iov: iov, flags: flags}} ->
        data = :erlang.iolist_to_binary(iov)

        cond do
          :trunc in flags -> {:error, :emsgsize}
          data == "" -> {:ok, join(chunks)}
          true -> receive_messages(socket, [:binary.copy(data) | chunks])
        end

      {:error, :closed} ->
        {:ok, join(chunks)}

      {:error, reason} ->
        {:error, reason}
    end
  end

  # /proc tells how the descriptor was opened, and can open pipes, FIFOs and terminals
  # again. To open a FIFO for reading waits for a writer, if there is none any more,
  # unless this process is one itself for that moment.
  defp read_linux(file, fd) do
    path = ~c"/proc/self/fd/" ++ :erlang.integer_to_list(fd)

    with {:ok, flags} <- open_flags(fd),
         {:readable, true} <- {:readable, Bitwise.band(flags, 0o3) != 1},
         {:opened, _, {:ok, writer}} <-
           {:opened, flags, :file.open(path, [:raw, :binary, :read, :write])},
         again = :file.open(path, [:raw, :binary, :read]),
         :ok = :file.close(writer),
         {:opened, _, {:ok, again}} <- {:opened, flags, again} do
      result = read_all(again, @chunk, [])
      :file.close(again)
      result
    else
      {:readable, false} -> {:error, :ebadf}
      # /dev/null, a terminal or pipe of another user.
      {:opened, flags, _} when Bitwise.band(flags, 0o4000) != 0 -> read_bytes(file, [])
      # Blocking, or no /proc.
      _ -> read_all(file, @chunk, [])
    end
  end

  defp open_flags(fd) do
    with {:ok, text} <-
           :prim_file.read_file(~c"/proc/self/fdinfo/" ++ :erlang.integer_to_list(fd)),
         [_, rest] <- :binary.split(text, "flags:\t"),
         [flags, _] <- :binary.split(rest, "\n") do
      {:ok, :erlang.binary_to_integer(flags, 8)}
    end
  end

  # macOS tells as the size of a pipe or stream socket how much there is to read. Of a FIFO
  # it does not, and a terminal can be opened again. #file_info{}: device numbers.
  defp read_bsd(file, info, nonblocking?) do
    case {elem(info, 2), elem(info, 9)} do
      {:device, _} -> read_device(file, elem(info, 10), nonblocking?)
      # A pipe has no device.
      {_, 0} -> read_available(file, [])
      _ when nonblocking? -> read_bytes(file, [])
      _ -> read_all(file, @chunk, [])
    end
  end

  # A terminal is /dev/ttysNNN with the minor number NNN, or it was opened as /dev/tty.
  # To read at a position fails for it, with another error if it is not readable.
  defp read_device(file, number, nonblocking?) do
    name = number |> Bitwise.band(0xFFFFFF) |> Integer.to_string() |> String.pad_leading(3, "0")

    again =
      with {:error, :enxio} <- :file.pread(file, 0, 1) do
        Enum.find_value(["/dev/ttys" <> name, "/dev/tty"], fn path ->
          with {:ok, info} <- :file.read_file_info(path, [:raw]),
               true <- elem(info, 10) == number,
               {:ok, again} <- :file.open(path, [:raw, :binary, :read]) do
            again
          else
            _ -> nil
          end
        end)
      else
        _ -> nil
      end

    cond do
      again ->
        result = read_all(again, @chunk, [])
        :file.close(again)
        result

      nonblocking? ->
        read_bytes(file, [])

      true ->
        read_all(file, @chunk, [])
    end
  end

  defp read_available(file, chunks) do
    with {:ok, info} <- :file.read_file_info(file) do
      # One byte waits for more, or finds the end.
      case read_present(file, max(elem(info, 1), 1)) do
        {:ok, chunk} -> read_available(file, [chunk | chunks])
        :eof -> {:ok, join(chunks)}
        {:error, reason} -> {:error, reason}
      end
    end
  end

  # Slow, 7 microseconds for a byte, but nothing can get lost.
  defp read_bytes(file, chunks) do
    case read_present(file, 1) do
      {:ok, byte} -> read_bytes(file, [byte | chunks])
      :eof -> {:ok, join(chunks)}
      {:error, reason} -> {:error, reason}
    end
  end

  # Only an error of a read of one byte means that nothing was lost.
  defp read_present(file, size) do
    case :file.read(file, size) do
      {:error, reason} when reason in [:eagain, :ewouldblock] and size == 1 ->
        Process.sleep(@wait)
        read_present(file, 1)

      result ->
        result
    end
  end

  # A single chunk is not copied.
  defp join([chunk]), do: chunk
  defp join(chunks), do: chunks |> Enum.reverse() |> IO.iodata_to_binary()

  @spec validate(binary()) :: {:ok, String.t()} | {:error, error()}
  def validate(data) when is_binary(data) do
    if String.valid?(data) do
      {:ok, data}
    else
      {:error, {:invalid_utf8, invalid_offset(data)}}
    end
  end

  @spec format_error(error()) :: String.t()
  def format_error({:invalid_utf8, offset}),
    do: "input is not valid UTF-8 (first invalid byte at offset #{offset})"

  # What the IO server reports when its reader is gone, reason unknown.
  def format_error({:read, :terminated}), do: "cannot read standard input"

  def format_error({:read, reason}) when is_atom(reason),
    do: "cannot read standard input: #{:file.format_error(reason)}"

  def format_error({:read, reason}),
    do: "cannot read standard input: #{inspect(reason)}"

  # The ::utf8 segment rejects surrogates, overlong forms and truncated
  # sequences, like String.valid?/1. Only called for invalid input.
  defp invalid_offset(data), do: byte_size(data) - byte_size(skip_valid(data))

  defp skip_valid(<<_::utf8, rest::binary>>), do: skip_valid(rest)
  defp skip_valid(rest), do: rest
end
