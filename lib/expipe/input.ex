defmodule Expipe.Input do
  @moduledoc """
  Reads the input as one string and validates it as UTF-8.

  In a one-shot call the input is on a descriptor of its own, `{:fd, number}`:
  the launcher gives the VM `/dev/null` as its standard input, because the VM
  reads that slowly, and on OTP 26 and 27 from boot on, whether or not somebody
  asks for it. Nothing is read from the descriptor before `read/1`.

  Without such a descriptor (all numbers that the launcher can use were taken)
  the input is standard input, read through its IO server. That device has
  `encoding: :latin1` until everything is read. On the BEAM this means "pass
  bytes through unchanged": every byte is a character, so no decoding step can
  fail. The launcher starts the VM in this mode, and nothing may switch it to
  unicode before the end of the input, since OTP 26 and 27 decode each chunk with
  the encoding of the moment in which it arrives. Afterwards the device is
  switched to unicode for the output.

  Validation is done here so that invalid input is reported with an offset
  instead of being echoed.
  """

  alias Expipe.Log

  @type error :: {:invalid_utf8, non_neg_integer()} | {:read, term()}

  # The least that is asked for at once from a file.
  @chunk 65_536

  @spec read(IO.device() | {:fd, non_neg_integer()}) :: {:ok, binary()} | {:error, error()}
  def read(device \\ :standard_io)

  # :stdio is an Elixir alias; the Erlang :io functions need the real name.
  def read(:stdio), do: read(:standard_io)

  # In a process of its own, because the port in blocking/1 is linked to it.
  def read({:fd, fd}) do
    {_, ref} = spawn_monitor(fn -> exit({:shutdown, read_fd(fd)}) end)

    receive do
      {:DOWN, ^ref, :process, _, {:shutdown, {:ok, data}}} -> {:ok, data}
      {:DOWN, ^ref, :process, _, {:shutdown, {:error, reason}}} -> {:error, {:read, reason}}
      {:DOWN, ^ref, :process, _, reason} -> {:error, {:read, reason}}
    end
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
  # the same on macOS, but on Linux it opens a file again, at offset 0.
  # :prim_file.file_desc_to_ref/2 is not documented; Erlang/OTP 26 to 29 have it. The
  # file owns the descriptor and closes it when it is garbage, so it must stay
  # referenced, here by close/1, until the port in blocking/1 has been closed.
  defp read_fd(fd) do
    with {:ok, file} <- :prim_file.file_desc_to_ref(fd, [:binary]),
         {:ok, info} <- :file.read_file_info(file) do
      result =
        case {elem(info, 2), elem(info, 1)} do
          # The record #file_info{}: size, type, ... One byte more than there is, so
          # that one read finds the end. The size is a hint only: it is 0 in /proc,
          # and the file can grow.
          {:regular, size} -> read_all(file, max(size + 1, @chunk), [])
          _ -> read_stream(file, fd)
        end

      :file.close(file)
      result
    end
  end

  # :file.read/2 returns less than it was asked for only at the end. To read once
  # more would ask a terminal for a second Ctrl+D.
  defp read_all(file, size, chunks) do
    case :file.read(file, size) do
      {:ok, chunk} when byte_size(chunk) < size -> {:ok, join([chunk | chunks])}
      {:ok, chunk} -> read_all(file, @chunk, [chunk | chunks])
      :eof -> {:ok, join(chunks)}
      {:error, reason} -> {:error, reason}
    end
  end

  # The port can already have seen the end. A terminal reports that only once.
  defp read_stream(file, fd) do
    case blocking(fd) do
      {:eof, chunks} -> {:ok, join(chunks)}
      {:more, chunks} -> read_all(file, @chunk, chunks)
    end
  end

  # A program that shares a pipe or terminal can have set it to non-blocking mode.
  # When it is momentarily empty, :file.read/2 would then fail and drop what it has.
  # A port on a descriptor puts it into blocking mode when it is closed. What the port
  # has read until then is the beginning of the input. It cannot read everything: on
  # macOS it does not see the end of a FIFO, and stops in between.
  defp blocking(fd) do
    port = Port.open({:fd, fd, fd}, [:in, :binary, :eof])
    Port.close(port)
    flush(port, [])
  end

  defp flush(port, chunks) do
    receive do
      {^port, {:data, chunk}} -> flush(port, [chunk | chunks])
      {^port, :eof} -> {:eof, chunks}
    after
      0 -> {:more, chunks}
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
