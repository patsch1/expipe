defmodule Expipe.Runtime.Protocol do
  @moduledoc """
  Frames of protocol version 3, see `docs/PROTOCOL.md`.

  A frame is one type byte and a payload. The 4-byte length in front of it is
  added and removed by the socket (`packet: 4`), which also enforces
  `max_frame/0`.
  """

  @version 3
  @magic "XP"
  @max_payload 1_048_576
  # Largest payload of a D frame, and the size of the O and E frames sent.
  @chunk 65_536

  # Reasons for not starting a request, sent in an N frame.
  @codes %{version: 1, busy: 2, context: 3, stopping: 4, malformed: 5, limit: 6, build: 7}

  @type refusal :: :version | :busy | :context | :stopping | :malformed | :limit | :build
  @type request :: %{
          build: binary(),
          cwd: binary(),
          args: [binary()],
          env: [{binary(), binary()}]
        }

  def version, do: @version
  def max_frame, do: @max_payload + 1
  def chunk_size, do: @chunk

  @doc """
  Decodes the first frame of a connection. `:invalid` means: not this
  protocol, close without a reply.
  """
  @spec decode_first(binary()) ::
          {:evaluate, request()}
          | :status
          | :terminate
          | :terminate_idle
          | {:refuse, refusal(), String.t()}
          | :invalid
  # Stable across versions: the rest of the payload is ignored.
  def decode_first(<<?S, @magic, _version::16, _::binary>>), do: :status
  def decode_first(<<?T, @magic, _version::16, _::binary>>), do: :terminate

  def decode_first(<<?U, @magic, _version::16, _::binary>>), do: :terminate_idle

  def decode_first(<<?Q, @magic, @version::16, body::binary>>) do
    with <<size::32, build::binary-size(size), rest::binary>> <- body,
         <<size::32, cwd::binary-size(size), argc::32, rest::binary>> <- rest,
         {:ok, args, <<envc::32, rest::binary>>} <- strings(argc, rest, []),
         {:ok, env, ""} <- strings(envc, rest, []) do
      {:evaluate, %{build: build, cwd: cwd, args: args, env: Enum.flat_map(env, &variable/1)}}
    else
      _ -> {:refuse, :malformed, "malformed request"}
    end
  end

  def decode_first(<<?Q, @magic, _version::16, _::binary>>),
    do: {:refuse, :version, "unsupported protocol version; supported: #{@version}"}

  def decode_first(<<?Q, @magic, _::binary>>), do: {:refuse, :malformed, "malformed request"}
  def decode_first(_), do: :invalid

  defp strings(0, rest, acc), do: {:ok, Enum.reverse(acc), rest}

  defp strings(n, <<size::32, string::binary-size(size), rest::binary>>, acc),
    do: strings(n - 1, rest, [string | acc])

  defp strings(_, _, _), do: :error

  # An environment may hold entries that are not variables (no name or no
  # "="). No program can look them up, so they are dropped.
  defp variable(entry) do
    case :binary.split(entry, "=") do
      [name, value] when name != "" -> [{name, value}]
      _ -> []
    end
  end

  @spec accepted() :: iodata()
  def accepted, do: "A"

  @doc "Asks the client for standard input, which it does not read before."
  @spec input_wanted() :: iodata()
  def input_wanted, do: "R"

  @spec refused(refusal(), String.t()) :: iodata()
  def refused(reason, message), do: [?N, Map.fetch!(@codes, reason), message]

  @spec info([{atom(), term()}]) :: iodata()
  def info(fields), do: [?I | for({key, value} <- fields, do: "#{key}=#{value}\n")]

  @spec exited(0..255) :: iodata()
  def exited(status), do: [?X, status]

  @doc "Splits output into frames of type `?O` or `?E`; none for empty output."
  @spec output(byte(), binary()) :: [iodata()]
  def output(_type, ""), do: []

  def output(type, <<chunk::binary-size(@chunk), rest::binary>>),
    do: [[type, chunk] | output(type, rest)]

  def output(type, data), do: [[type, data]]
end
