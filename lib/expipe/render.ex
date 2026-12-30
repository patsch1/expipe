defmodule Expipe.Render do
  @moduledoc """
  Turns an evaluation result into the iodata written to stdout.

  Valid UTF-8 binaries are printed as plain text, with a newline appended only
  when missing. Everything else, including binaries that are not valid UTF-8,
  is printed with uncolored, untruncated `inspect/2` plus a newline. Integer
  lists are never shown as charlists. The output is always valid UTF-8.
  An exception raised by an `Inspect` implementation propagates.
  """

  @inspect_opts [
    limit: :infinity,
    printable_limit: :infinity,
    charlists: :as_lists,
    pretty: true,
    width: 80,
    syntax_colors: [],
    # A failing Inspect implementation raises instead of returning
    # "#Inspect.Error<...>" with the data and internal stack frames.
    safe: false
  ]

  @spec render(term()) :: iodata()
  def render(value) when is_binary(value) do
    if String.valid?(value) do
      if String.ends_with?(value, "\n"), do: value, else: [value, ?\n]
    else
      inspected(value)
    end
  end

  def render(value), do: inspected(value)

  defp inspected(value), do: [inspect(value, @inspect_opts), ?\n]
end
