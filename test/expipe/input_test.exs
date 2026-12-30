defmodule Expipe.InputTest do
  use ExUnit.Case, async: true

  alias Expipe.Input

  describe "validate/1" do
    test "accepts empty input" do
      assert Input.validate("") == {:ok, ""}
    end

    test "accepts UTF-8 and preserves line endings" do
      assert Input.validate("äöü\r\n€\n") == {:ok, "äöü\r\n€\n"}
    end

    test "C03 rejects invalid UTF-8 with the byte offset of the first invalid byte" do
      assert Input.validate(<<"ab", 0xFF, "cd">>) == {:error, {:invalid_utf8, 2}}
      assert Input.validate(<<0xC3>>) == {:error, {:invalid_utf8, 0}}
      assert Input.validate(<<"ä", 0xC3, 0x28>>) == {:error, {:invalid_utf8, 2}}
    end

    test "rejects encoded surrogates and overlong forms" do
      assert {:error, {:invalid_utf8, 0}} = Input.validate(<<0xED, 0xA0, 0x80>>)
      assert {:error, {:invalid_utf8, 1}} = Input.validate(<<"a", 0xC0, 0xAF>>)
    end
  end

  describe "read/1" do
    test "reads all bytes through EOF from a device" do
      {:ok, dev} = StringIO.open("a\nb\n")
      assert Input.read(dev) == {:ok, "a\nb\n"}
    end

    test "empty input is the empty string" do
      {:ok, dev} = StringIO.open("")
      assert Input.read(dev) == {:ok, ""}
    end
  end

  describe "format_error/1" do
    test "never includes input bytes" do
      msg = Input.format_error({:invalid_utf8, 2})
      assert msg =~ "not valid UTF-8"
      assert msg =~ "2"
    end

    test "read errors name the POSIX reason in words" do
      assert Input.format_error({:read, :eisdir}) ==
               "cannot read standard input: illegal operation on a directory"

      assert Input.format_error({:read, :ebadf}) =~ ~r/\Acannot read standard input: \w/
    end
  end
end
