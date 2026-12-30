defmodule Expipe.RenderTest do
  use ExUnit.Case, async: true

  alias Expipe.Render

  defp render(value), do: value |> Render.render() |> IO.iodata_to_binary()

  test "A01 strings print as plain text with one appended newline" do
    assert render("AB") == "AB\n"
  end

  test "a string that already ends in a newline gets no second newline" do
    assert render("a\n") == "a\n"
    assert render("a\n\n") == "a\n\n"
  end

  test "an empty string prints one newline" do
    assert render("") == "\n"
  end

  test "A07 UTF-8 strings are printed unchanged" do
    assert render("ÄÖÜ") == "ÄÖÜ\n"
  end

  test "A05 integer lists print as integers, not charlists" do
    assert render([65, 66]) == "[65, 66]\n"
  end

  test "A02 lists of strings use inspect" do
    assert render(["a", "", "b"]) == ~s(["a", "", "b"]\n)
  end

  test "other terms use inspect without colors and with a newline" do
    assert render(3) == "3\n"
    assert render(:ok) == ":ok\n"
    assert render(%{"a" => 1}) == ~s(%{"a" => 1}\n)
    refute render(%{"a" => [1, 2, 3]}) =~ "\e["
  end

  test "non-UTF-8 binaries are inspected" do
    assert render(<<255, 0>>) == "<<255, 0>>\n"
  end

  test "data is never truncated" do
    list = Enum.to_list(1..1000)
    out = render(list)
    assert out =~ "1000]"
    refute out =~ "..."

    long = String.duplicate("x", 10_000)
    assert render([long]) =~ long
  end

  test "a raising Inspect implementation raises instead of printing #Inspect.Error" do
    # Inspect.Date fails on a malformed struct; inspect/2 would otherwise
    # return "#Inspect.Error<...>" with the data and internal stack frames.
    # Elixir 1.18 raises the ArgumentError itself, newer releases wrap it.
    bad = %Date{year: :x, month: 1, day: 1, calendar: Calendar.ISO}

    for value <- [bad, %{"nested" => [bad]}] do
      assert %struct{} = catch_error(render(value))
      assert struct in [ArgumentError, Inspect.Error]
    end
  end

  test "pretty prints at width 80" do
    out = render(Enum.to_list(1..100))
    lines = String.split(out, "\n", trim: true)
    assert length(lines) > 1
    assert Enum.all?(lines, &(String.length(&1) <= 80))
  end
end
