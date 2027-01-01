defmodule Expipe.EvalTest do
  use ExUnit.Case, async: true

  alias Expipe.Eval

  defp run(suffix, input) do
    with {:ok, parsed} <- Eval.parse(suffix) do
      Eval.eval(parsed, input)
    end
  end

  defp value!(suffix, input) do
    assert {:ok, value, []} = run(suffix, input)
    value
  end

  describe "acceptance transformations" do
    test "A01 trims and upcases" do
      assert value!("String.trim() |> String.upcase()", "  ab  ") == "AB"
    end

    test "A02 lines/0 helper in the first stage" do
      assert value!("lines()", "a\r\n\r\nb\n") == ["a", "", "b"]
    end

    test "A03 lines of empty input" do
      assert value!("lines()", "") == []
    end

    test "A04 map and sum" do
      assert value!("lines() |> Enum.map(&String.to_integer/1) |> Enum.sum()", "1\n2\n") == 3
    end

    test "A05 json/0 helper" do
      assert value!("json()", "[65,66]") == [65, 66]
    end

    test "A06 uniq and join" do
      assert value!(~s{lines() |> Enum.uniq() |> Enum.join(",")}, "a\na\nb\n") == "a,b"
    end

    test "A07 UTF-8 upcase" do
      assert value!("String.upcase()", "äöü\n") == "ÄÖÜ\n"
    end

    test "A08 a pipe marker inside an Elixir string is data" do
      assert value!(~s{String.replace("x", "a |> b")}, "x") == "a |> b"
    end

    test "A09 regex sigil" do
      assert value!(~s{String.replace(~r/[0-9]/, "")}, "a1b2") == "ab"
    end

    test "A10 then/2 with an anonymous function" do
      assert value!("String.to_integer() |> then(fn x -> x + 1 end)", "42") == 43
    end

    test "A11 frequencies over decoded JSON, encoded back" do
      input =
        ~s({"items":[{"status":{"phase":"Running"}},{"status":{"phase":"Failed"}},{"status":{"phase":"Running"}}]})

      out =
        value!(
          ~s{json() |> get_in(["items"]) |> Enum.frequencies_by(& &1["status"]["phase"]) |> to_json()},
          input
        )

      assert JSON.decode!(out) == %{"Running" => 2, "Failed" => 1}
    end

    test "B12 input text that looks like code stays data" do
      input = "raise(\"unexpected\")\n$(touch SHOULD_NOT_EXIST)\n\#{1+1}\n"

      assert value!(~s{lines() |> Enum.join(",")}, input) ==
               "raise(\"unexpected\"),$(touch SHOULD_NOT_EXIST),\#{1+1}"
    end
  end

  describe "semantics of input |> SUFFIX" do
    test "operator precedence matches the source text" do
      assert value!("lines() |> length() == 2", "a\nb\n") == true
    end

    test "captures and nested pipes inside arguments" do
      assert value!("lines() |> Enum.map(&(&1 |> String.upcase()))", "a\nb\n") == ["A", "B"]
    end

    test "multi-line suffix that is still one expression" do
      assert value!("lines()\n|> Enum.count()", "a\nb\n") == 2
    end

    test "IO.puts/1 returns :ok which is the result" do
      assert ExUnit.CaptureIO.capture_io(fn ->
               assert value!("IO.puts()", "hi") == :ok
             end) == "hi\n"
    end

    test "the input variable name is not a fixed public name" do
      assert {:error, :compile, diags} = run("then(fn _ -> input end)", "x")
      assert Enum.any?(diags, &(&1.message =~ "undefined variable"))
    end
  end

  test "U13 a decoding error inside an exit reason shows nothing of the input" do
    error = assert_raise JSON.DecodeError, fn -> JSON.decode!(~S("\uSECR")) end
    expected = "** (JSON.DecodeError) unexpected sequence at position (byte offset) 1"

    assert Eval.banner(:error, error, []) == expected
    assert Eval.banner(:exit, {error, []}, []) =~ expected
    exit = {{error, []}, {Task, :await, [1, 2]}}
    assert Eval.banner(:exit, exit, []) =~ expected
    refute Eval.banner(:exit, exit, []) =~ "SECR"
  end

  describe "U13 an exception of the decoder inside another value" do
    @frame {JSON, :decode!, ["SECRET"], [file: ~c"lib/json.ex", line: 1]}

    defp decode_error,
      do: assert_raise(JSON.DecodeError, fn -> JSON.decode!(~S("\uSECR_MORE")) end)

    test "U13 shows neither its text nor its data, and no stack frame" do
      e = decode_error()

      for {kind, reason} <- [
            {:exit, e},
            {:exit, {:error, e}},
            {:exit, {:shutdown, {e, [@frame]}}},
            {:exit, {{:nested, e}, [@frame]}},
            {:exit, {{:noproc, e}, {GenServer, :call, [self(), e, 5000]}}},
            {:exit, {e, {GenServer, :call, [self(), [@frame], 5000]}}},
            {:throw, e},
            {:throw, [1, {2, %{key: [e | e]}}]},
            {:throw, %{e => 1}},
            {:throw, {e, [@frame]}},
            {:error, %ErlangError{original: e}},
            {:error, %MatchError{term: {:error, e}}},
            {:error, %KeyError{key: :a, term: %{e: {:ok, [e]}}}}
          ] do
        text = Eval.banner(kind, reason, [])
        assert {reason, true} == {reason, text =~ "JSON.DecodeError"}
        assert text =~ "unexpected sequence at position (byte offset) 1"
        assert {text, false} == {text, text =~ "SEC"}
        refute text =~ "json.ex"
      end
    end

    test "U13 other values are shown as before" do
      for value <- [
            {:shutdown, {:a, [1, 2 | 3]}},
            %{1 => "a", :b => [c: ~D[2026-01-01]], "k" => MapSet.new([1])},
            {{:error, {:unexpected_sequence, 1, "x"}}, []},
            [{:a, :b, 1, :no_location}],
            Enum.to_list(1..1_000)
          ] do
        assert Eval.banner(:exit, value, []) == "** (exit) " <> Exception.format_exit(value)
        assert Eval.banner(:throw, value, []) == Exception.format_banner(:throw, value)
      end
    end

    # What is not looked at is not shown.
    test "U13 the look into a value is bounded" do
      e = decode_error()
      # Few words of memory, but 2^60 elements for a walk.
      shared = Enum.reduce(1..60, e, fn _, x -> {x, x} end)
      large = Map.new(1..300_000, &{&1, e})

      for value <- [shared, large, {Enum.to_list(1..300_000), e}, List.duplicate(e, 300_000)] do
        {time, text} = :timer.tc(fn -> Eval.banner(:exit, value, []) end)
        refute text =~ "SEC"
        assert time < 2_000_000
      end

      # The exception keeps its name and its other fields.
      error = %KeyError{key: :missing, term: large}
      assert Eval.banner(:error, error, []) =~ ~r/^\*\* \(KeyError\) key :missing not found in:/
    end
  end

  # A hint is an extra; the error in front of it must be shown in any case.
  test "U03 a hint that cannot be made is left out" do
    assert Eval.shell_hints("nope() && echo ok", :compile, [%{}]) == []
  end

  describe "C02 syntax errors" do
    test "missing terminator reports a suffix-relative location" do
      assert {:error, :syntax, [diag]} = Eval.parse("Enum.map(")
      assert diag.severity == :error
      assert diag.message =~ "missing terminator"
      assert diag.position == {1, 9}
    end

    test "location on a later line is unchanged" do
      assert {:error, :syntax, [diag]} = Eval.parse("lines()\n|> foo(")
      assert diag.position == {2, 7}
    end

    test "unexpected token includes the token" do
      assert {:error, :syntax, [diag]} = Eval.parse("String.trim())")
      assert diag.message =~ ")"
      assert diag.position == {1, 14}
    end

    test "empty and comment-only suffixes are rejected" do
      assert {:error, :syntax, [%{message: msg}]} = Eval.parse("")
      assert msg =~ "empty"
      assert {:error, :syntax, _} = Eval.parse("   \n ")
      assert {:error, :syntax, _} = Eval.parse("# only a comment")
    end

    test "a second top-level expression is rejected before evaluation" do
      suffix = ~s{String.trim(); send(self(), :evaluated)}
      assert {:error, :syntax, [%{message: msg}]} = Eval.parse(suffix)
      assert msg =~ "exactly one expression"
      refute_received :evaluated

      assert {:error, :syntax, _} = Eval.parse("String.trim()\nString.upcase()")
    end
  end

  describe "C03 compile and runtime errors" do
    test "unknown local function is a compile error with a suffix-relative location" do
      assert {:error, :compile, diags} = run("lines() |> nope()", "a")
      assert [%{severity: :error, message: msg, position: {1, 12}}] = diags
      assert msg =~ "undefined function nope/1"
    end

    test "unknown local function in the first stage maps into the suffix" do
      assert {:error, :compile, [%{position: {1, 1}}]} = run("nope()", "a")
    end

    test "unknown remote function is a runtime error" do
      assert {:error, :runtime, [%{message: msg}]} = run("NoSuchModule.f()", "a")
      assert msg =~ "UndefinedFunctionError"
    end

    test "raise/1 is a runtime error without a stacktrace" do
      assert {:error, :runtime, [%{message: msg}]} = run(~s{then(fn _ -> raise "boom" end)}, "a")
      assert msg == "** (RuntimeError) boom"
    end

    test "throw and exit are runtime errors" do
      assert {:error, :runtime, [%{message: "** (throw) :t"}]} =
               run("then(fn _ -> throw(:t) end)", "")

      assert {:error, :runtime, [%{message: "** (exit) :bye"}]} =
               run("then(fn _ -> exit(:bye) end)", "")
    end

    test "a crash of a linked process is reported as a runtime error" do
      suffix = "then(fn _ -> spawn_link(fn -> exit(:linked) end); Process.sleep(1000) end)"
      assert {:error, :runtime, [%{message: msg}]} = run(suffix, "")
      assert msg =~ "linked"
    end

    @tag capture_log: true
    test "C03 an exception carried in an exit reason shows no stack frames or arguments" do
      input = "secret-input"

      for suffix <- [
            # A crashed linked process: Erlang error, its top frame holds the input.
            "then(fn s -> spawn_link(fn -> String.to_integer(s, :bad) end); Process.sleep(1000) end)",
            "then(fn _ -> spawn_link(fn -> raise ArgumentError, \"x\" end); Process.sleep(1000) end)",
            # Task.await with exits trapped: {{reason, stacktrace}, {Task, :await, args}}.
            "then(fn s -> Process.flag(:trap_exit, true); " <>
              "Task.async(fn -> String.to_integer(s, :bad) end) |> Task.await() end)"
          ] do
        assert {:error, :runtime, [%{message: msg}]} = run(suffix, input)
        assert msg =~ ~r/an exception was raised:\s+\*\* \(ArgumentError\)/
        refute msg =~ input
        refute msg =~ ~r/\.(erl|ex):\d/
      end
    end

    test "invalid JSON is a runtime error that does not dump the input" do
      assert {:error, :runtime, [%{message: msg}]} = run("json()", "{secret-input")
      assert msg =~ "JSON.DecodeError"
      refute msg =~ "secret-input"
    end

    test "FunctionClauseError carries no argument dump" do
      input = String.duplicate("secret", 1000)

      assert {:error, :runtime, [%{message: msg}]} =
               run("lines() |> Enum.map(&String.to_integer/1)", input)

      refute msg =~ "secret"
    end

    test "undefined variable is a compile error" do
      assert {:error, :compile, [%{message: msg, position: {1, 29}}]} =
               run("lines() |> Enum.map(fn _ -> y end)", "a")

      assert msg =~ "undefined variable"
    end
  end

  describe "warnings" do
    test "warnings are returned with suffix-relative locations and do not fail" do
      assert {:ok, 1, [%{severity: :warning, message: msg, position: {1, 9}}]} =
               run("then(fn x -> 1 end)", "a")

      assert msg =~ "unused"
    end
  end
end
