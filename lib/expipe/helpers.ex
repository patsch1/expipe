defmodule Expipe.Helpers do
  @moduledoc """
  Helpers imported into every expipe expression.

  The input string is the implicit first argument, so `lines()` in an
  expression means `lines(input)`.
  """

  @doc """
  Splits a string into lines on LF or CRLF.

  Spaces, blank lines and lone carriage returns are preserved. Only the empty
  segment caused by a final line terminator is dropped; `""` yields `[]`.
  """
  @spec lines(String.t()) :: [String.t()]
  def lines(""), do: []

  def lines(string) when is_binary(string) do
    # :binary.split/3 prefers the longest pattern at a position, so CRLF wins over LF.
    case :binary.split(string, ["\r\n", "\n"], [:global]) |> Enum.reverse() do
      ["" | rest] -> Enum.reverse(rest)
      parts -> Enum.reverse(parts)
    end
  end

  @doc """
  Decodes one complete JSON document with `JSON.decode!/1`.

  Object keys stay strings; no atoms are created from input.
  """
  @spec json(String.t()) :: term()
  def json(string) when is_binary(string), do: JSON.decode!(string)

  @doc "Encodes a JSON-compatible value with `JSON.encode!/1`."
  @spec to_json(term()) :: String.t()
  def to_json(value), do: JSON.encode!(value)
end
