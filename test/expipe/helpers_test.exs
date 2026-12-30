defmodule Expipe.HelpersTest do
  use ExUnit.Case, async: true

  import Expipe.Helpers

  describe "lines/1" do
    test "A02 splits on CRLF and LF and keeps blank lines" do
      assert lines("a\r\n\r\nb\n") == ["a", "", "b"]
    end

    test "A03 empty input yields an empty list" do
      assert lines("") == []
    end

    test "drops only the empty segment caused by one final terminator" do
      assert lines("a\nb") == ["a", "b"]
      assert lines("a\n") == ["a"]
      assert lines("a\n\n") == ["a", ""]
      assert lines("\n") == [""]
      assert lines("a\r\n") == ["a"]
    end

    test "preserves spaces and lone carriage returns" do
      assert lines("  a  \n\tb\n") == ["  a  ", "\tb"]
      assert lines("a\rb\n") == ["a\rb"]
    end

    test "rejects non-binaries" do
      # Process.get/2 hides the literal from the type checker.
      assert_raise FunctionClauseError, fn -> lines(Process.get(:unset, ~c"abc")) end
    end
  end

  describe "json/1" do
    test "A05 decodes arrays of integers" do
      assert json("[65,66]") == [65, 66]
    end

    test "decodes objects with string keys without creating atoms" do
      key = "expipe_key_that_is_not_an_atom_#{System.unique_integer([:positive])}"

      assert json(~s({"#{key}": {"b": [1, 2.5, null, true]}})) == %{
               key => %{"b" => [1, 2.5, nil, true]}
             }

      assert_raise ArgumentError, fn -> String.to_existing_atom(key) end
    end

    test "C03 invalid JSON raises a decode error" do
      assert_raise JSON.DecodeError, fn -> json("{nope") end
    end
  end

  describe "to_json/1" do
    test "encodes JSON-compatible values" do
      assert to_json(%{"Running" => 2}) == ~s({"Running":2})
      assert to_json([1, "a", nil]) == ~s([1,"a",null])
    end

    test "raises for values JSON cannot represent" do
      assert_raise Protocol.UndefinedError, fn -> to_json({:a, :b}) end
    end
  end
end
