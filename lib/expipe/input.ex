defmodule Expipe.Input do
  @moduledoc """
  Reads standard input as one string and validates it as UTF-8.

  The device has `encoding: :latin1` until everything is read. On the BEAM
  this means "pass bytes through unchanged": every byte is a character, so no
  decoding step can fail. The launcher starts the VM in this mode, and nothing
  may switch it to unicode before the end of the input: on OTP 26 and 27 the
  VM reads standard input from boot on, whether or not somebody asks for it,
  and decodes each chunk with the encoding of that moment. Afterwards the
  device is switched to unicode for the output. Validation is done here so
  that invalid input is reported with an offset instead of being echoed.
  """

  @type error :: {:invalid_utf8, non_neg_integer()} | {:read, term()}

  @spec read(IO.device()) :: {:ok, binary()} | {:error, error()}
  def read(device \\ :standard_io)

  # :stdio is an Elixir alias; the Erlang :io functions need the real name.
  def read(:stdio), do: read(:standard_io)

  def read(device) do
    _ = :io.setopts(device, binary: true, encoding: :latin1)

    try do
      case IO.binread(device, :eof) do
        :eof -> {:ok, ""}
        data when is_binary(data) -> {:ok, data}
        {:error, reason} -> {:error, {:read, reason}}
      end
    after
      :io.setopts(device, encoding: :unicode)
    end
  end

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
