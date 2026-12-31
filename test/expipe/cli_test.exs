defmodule Expipe.CLITest do
  use ExUnit.Case, async: true

  alias Expipe.CLI

  # Runs the CLI core with injected devices. `stdin` is a binary, or :forbidden
  # to assert that standard input is never read.
  defp cli(argv, stdin) do
    {:ok, out} = StringIO.open("")
    {:ok, err} = StringIO.open("")
    test = self()

    read =
      case stdin do
        :forbidden -> fn -> {send(test, :stdin_read), {:ok, ""}} |> elem(1) end
        data -> fn -> {:ok, data} end
      end

    code = CLI.run(argv, stdin: read, stdout: out, stderr: err)
    {_, out_s} = StringIO.contents(out)
    {_, err_s} = StringIO.contents(err)
    {code, out_s, err_s}
  end

  describe "arguments" do
    test "--help prints usage on stdout, exits 0 and never reads stdin" do
      assert {0, out, ""} = cli(["--help"], :forbidden)
      assert out =~ "Usage: expipe [--] EXPRESSION"
      refute_received :stdin_read
    end

    test "--version prints the version, exits 0 and never reads stdin" do
      version = Mix.Project.config()[:version]
      assert {0, "expipe #{version}\n", ""} == cli(["--version"], :forbidden)
      refute_received :stdin_read
    end

    test "C01 missing expression exits 2 without reading stdin" do
      assert {2, "", err} = cli([], :forbidden)
      assert err =~ "expipe: missing EXPRESSION"
      assert err =~ "Usage:"
      refute_received :stdin_read
    end

    test "C01 extra arguments exit 2 without reading stdin" do
      assert {2, "", err} = cli(["lines()", "extra"], :forbidden)
      assert err =~ "exactly one EXPRESSION"
      assert {2, "", _} = cli(["--", "lines()", "extra"], :forbidden)
      refute_received :stdin_read
    end

    test "C01 empty or whitespace-only expression exits 2 without reading stdin" do
      assert {2, "", err} = cli([""], :forbidden)
      assert err =~ "empty EXPRESSION"
      assert {2, "", _} = cli(["  \n\t"], :forbidden)
      assert {2, "", _} = cli(["--", ""], :forbidden)
      refute_received :stdin_read
    end

    test "unknown options exit 2" do
      assert {2, "", err} = cli(["-x"], :forbidden)
      assert err =~ "unknown option"
      refute_received :stdin_read
    end

    test "-- ends option parsing so an expression may start with -" do
      # Piping into a unary operator is an Elixir error, which proves the
      # expression reached Elixir instead of being taken as an option.
      assert {1, "", err} = cli(["--", "-String.to_integer()"], "3")
      assert err =~ "piping into a unary operator"
      assert {2, "", _} = cli(["-String.to_integer()"], :forbidden)
      assert {0, "--help\n", ""} = cli(["--", "then(fn _ -> \"--help\" end)"], "")
      assert {0, ~s(["b"]\n), ""} = cli(["--", ~s{lines() |> Kernel.--(["a"])}], "a\nb\n")
    end

    test "'|>' marks the next argument as the expression, exactly like --" do
      for {expr, input} <- [
            {~s{lines() |> Enum.join(",")}, "a\nb\n"},
            {"-String.to_integer()", "3"},
            {~s{then(fn _ -> "--help" end)}, ""},
            {"Enum.map(", "a"},
            {"nope()", "a"}
          ] do
        assert cli(["|>", expr], input) == cli(["--", expr], input)
      end

      assert {0, "a,b\n", ""} = cli(["|>", ~s{lines() |> Enum.join(",")}], "a\nb\n")
    end

    test "C01 '|>' without exactly one non-empty expression exits 2 without reading stdin" do
      assert {2, "", err} = cli(["|>"], :forbidden)
      assert err =~ "missing EXPRESSION"
      assert err =~ "Usage:"
      assert {2, "", err} = cli(["|>", "lines()", "extra"], :forbidden)
      assert err =~ "exactly one EXPRESSION"
      assert {2, "", err} = cli(["|>", "  "], :forbidden)
      assert err =~ "empty EXPRESSION"
      refute_received :stdin_read
    end

    test "blanks around the expression keep the result; columns count them" do
      for marker <- ["--", "|>"] do
        assert {0, "AB\n", ""} = cli([marker, "  String.trim() |> String.upcase() \t "], " ab ")
        assert {0, "AB\n", ""} = cli([marker, "\tString.upcase()  "], "ab")

        assert {2, "", err} = cli([marker, "   Enum.map(  "], :forbidden)
        assert err =~ ~r/^expipe: 1:12: syntax error: missing terminator: \)/

        assert {1, "", err} = cli([marker, "   lines() |> nope()  "], "a")
        assert err =~ "expipe: 1:15: error: undefined function nope/1"

        assert {0, "1\n", err} = cli([marker, "   then(fn x -> 1 end)  "], "a")
        assert err =~ ~r/^expipe: 1:12: warning: variable "x" is unused/
      end

      refute_received :stdin_read
    end

    test "--help names the form written by the Zsh plugin" do
      assert {0, out, ""} = cli(["--help"], :forbidden)
      assert out =~ ~r/^ +'\|>' .*Zsh plugin$/m
    end

    test "--help describes the resident runtime; its options are not parsed here" do
      assert {0, out, ""} = cli(["--help"], :forbidden)
      assert out =~ "Resident runtime"
      assert out =~ ~r/^ +--one-shot /m
      assert out =~ ~r/^ +--runtime status\|start\|stop /m
      assert {2, "", err} = cli(["--one-shot", "lines()"], :forbidden)
      assert err =~ "unknown option --one-shot"
      assert {2, "", err} = cli(["--runtime", "status"], :forbidden)
      assert err =~ "unknown option --runtime"
      refute_received :stdin_read
    end

    test "a plain expression without --" do
      assert {0, "a,b\n", ""} = cli([~s{lines() |> Enum.uniq() |> Enum.join(",")}], "a\nb\na\n")
    end
  end

  describe "check mode" do
    test "U14 --check exits 3 for false and nil, 0 for every other value, and prints the result" do
      for {expression, status, out} <- [
            {"then(fn _ -> false end)", 3, "false\n"},
            {"then(fn _ -> nil end)", 3, "nil\n"},
            {"json() |> Enum.all?(&(&1 > 2))", 3, "false\n"},
            {"json() |> get_in([Access.at(9)])", 3, "nil\n"},
            {"json() |> Enum.all?(&(&1 > 0))", 0, "true\n"},
            {"then(fn _ -> 0 end)", 0, "0\n"},
            {"then(fn _ -> [] end)", 0, "[]\n"},
            {"then(fn _ -> %{} end)", 0, "%{}\n"},
            {"then(fn _ -> \"\" end)", 0, "\n"},
            {"then(fn _ -> \"false\" end)", 0, "false\n"},
            {"then(fn _ -> :error end)", 0, ":error\n"}
          ],
          marker <- [[], ["--"], ["|>"]] do
        assert {expression, cli(["--check" | marker] ++ [expression], "[1,2,3]")} ==
                 {expression, {status, out, ""}}

        # Without the option nothing changes.
        assert {expression, cli(marker ++ [expression], "[1,2,3]")} == {expression, {0, out, ""}}
      end
    end

    test "U14 with --check errors keep their status, and warnings do not change it" do
      for expression <- [
            "then(fn _ -> raise \"boom\" end)",
            "nope()",
            "Enum.map(",
            "String.trim(); false",
            "then(fn x -> 1 end)"
          ] do
        assert {status, _, err} = result = cli([expression], "a")
        assert err != "" and status in [0, 1, 2]
        assert cli(["--check", expression], "a") == result
      end

      assert {1, "", "expipe: input is not valid UTF-8" <> _} =
               cli(["--check", "lines()"], <<255>>)

      assert {3, "false\n", "expipe: 1:9: warning: " <> _} =
               cli(["--check", "then(fn x -> false end)"], "a")
    end

    test "U14 a result that cannot be written is an error, not a failed check" do
      {:ok, out} = StringIO.open("")
      StringIO.close(out)
      {:ok, err} = StringIO.open("")
      io = [stdin: fn -> {:ok, ""} end, stdout: out, stderr: err]
      assert CLI.run(["--check", "then(fn _ -> false end)"], io) == 1
      assert {_, "expipe: cannot write to standard output\n"} = StringIO.contents(err)
    end

    test "U14 --check with other arguments" do
      assert {2, "", "expipe: missing EXPRESSION\n" <> _} = cli(["--check"], :forbidden)
      assert {2, "", "expipe: missing EXPRESSION\n" <> _} = cli(["--check", "--"], :forbidden)
      assert {2, "", "expipe: empty EXPRESSION\n" <> _} = cli(["--check", " "], :forbidden)
      assert {2, "", "expipe: unknown option -x\n" <> _} = cli(["--check", "-x"], :forbidden)
      assert {2, "", "expipe: expected" <> _} = cli(["--check", "lines()", "b"], :forbidden)
      assert {2, "", "expipe: expected" <> _} = cli(["lines()", "--check"], :forbidden)
      assert {2, "", "expipe: expected" <> _} = cli(["|>", "--check", "lines()"], :forbidden)
      assert cli(["--check", "--help"], :forbidden) == cli(["--help"], :forbidden)
      assert cli(["--check", "--version"], :forbidden) == cli(["--version"], :forbidden)
      # Behind the end of options it is an expression, as before.
      assert {2, "", "expipe: 1:1: syntax error before: '--'\n"} = cli(["--", "--check"], "a")
      # -e means "evaluate" for some programs and "set the exit status" for others.
      assert {2, "", "expipe: unknown option -e\n" <> _} = cli(["-e", "lines()"], :forbidden)
      refute_received :stdin_read
    end

    test "U14 --help describes --check and its status" do
      assert {0, out, ""} = cli(["--help"], :forbidden)
      assert out =~ ~r/^ +--check .*3.*false or nil$/m
      assert out =~ ~r/^Exit status: .*\b3\b/ms
    end
  end

  describe "exit codes and streams" do
    test "C02 syntax error exits 2 with a location and no stdout, before reading stdin" do
      assert {2, "", err} = cli(["Enum.map("], :forbidden)
      assert err =~ ~r/^expipe: 1:9: syntax error: missing terminator: \)/
      refute_received :stdin_read
    end

    test "C02 a second top-level expression exits 2" do
      assert {2, "", err} = cli(["String.trim(); String.upcase()"], :forbidden)
      assert err =~ "exactly one expression"
    end

    test "C03 invalid UTF-8 input exits 1 without echoing input" do
      assert {1, "", err} = cli(["String.length()"], <<"secret", 0xFF>>)
      assert err == "expipe: input is not valid UTF-8 (first invalid byte at offset 6)\n"
    end

    test "C03 compile error exits 1 with location" do
      assert {1, "", err} = cli(["lines() |> nope()"], "a")
      assert err =~ "expipe: 1:12: error: undefined function nope/1"
    end

    test "C03 runtime error exits 1 with banner only" do
      assert {1, "", "expipe: ** (RuntimeError) boom\n"} =
               cli([~s{then(fn _ -> raise "boom" end)}], "a")
    end

    test "warnings go to stderr and keep exit 0" do
      assert {0, "1\n", err} = cli(["then(fn x -> 1 end)"], "a")
      assert err =~ ~r/^expipe: 1:9: warning: variable "x" is unused/
    end

    test "a result whose Inspect implementation raises exits 1 with a bounded message" do
      expr = ~S|then(&%Date{year: &1, month: 1, day: 1, calendar: Calendar.ISO})|
      assert {1, "", err} = cli([expr], String.duplicate("SECRET", 1_000))
      assert err =~ ~r/\Aexpipe: cannot render result: /
      refute err =~ "Inspect.Error"
      assert [_] = String.split(err, "\n", trim: true)
      assert byte_size(err) < 400
    end

    test "IO.puts/1 output appears once and its :ok result is printed" do
      # IO.puts writes to the group leader, not to the injected device.
      output =
        ExUnit.CaptureIO.capture_io(fn ->
          assert {0, ":ok\n", ""} = cli(["IO.puts()"], "hi")
        end)

      assert output == "hi\n"
    end
  end

  describe "bounded diagnostics" do
    test "a huge exception message is cut on a character boundary" do
      input = String.duplicate("ä", 100_000)
      assert {1, "", err} = cli(["then(&raise/1)"], input)
      assert String.valid?(err)
      assert byte_size(err) < 1_000
      assert err =~ "…\n"
      assert [_] = String.split(err, "\n", trim: true)
    end

    test "KeyError over a large map does not dump the input" do
      input = JSON.encode!(Map.new(1..5_000, &{"key#{&1}", String.duplicate("v", 50)}))
      assert {1, "", err} = cli(["json() |> Map.fetch!(\"missing\")"], input)
      assert err =~ "KeyError"
      assert byte_size(err) < 1_000
    end

    test "to_json on a tuple over a large input does not dump it" do
      input = String.duplicate("line\n", 100_000)
      assert {1, "", err} = cli(["lines() |> List.to_tuple() |> to_json()"], input)
      assert byte_size(err) < 1_000
    end

    test "control characters from data are escaped" do
      assert {1, "", err} = cli(["then(&raise/1)"], "a\e[31mred\nb")
      refute err =~ "\e"
      assert err =~ "\\x1B[31mred b"
    end

    test "format_message/1 caps length" do
      msg = CLI.format_message(String.duplicate("x", 10_000))
      assert String.length(msg) <= 301
      assert String.ends_with?(msg, "…")
    end
  end

  # The compiler asks for the callbacks, too; it gets an answer.
  defmodule Broken do
    def behaviour_info(_),
      do: if(:persistent_term.get(__MODULE__, false), do: raise("boom"), else: [])
  end

  defmodule UsesBroken do
    @behaviour Broken
    def abc, do: 1
  end

  describe "first use" do
    # The command has its path if PATH does not find it; see U03 in process_test.exs.
    @shell_hint "expipe: everything after |> is Elixir; to continue in the shell use: " <>
                  "COMMAND | #{Expipe.Eval.command()} 'ELIXIR' > FILE\n"
    @enum_hint "expipe: a string is not a list; divide it first, " <>
                 "for example with lines() or json()\n"

    test "U02 a misspelled function names the similar ones, without arguments" do
      assert {1, "", err} = cli(["Enum.frequences()"], "secret-input")

      assert err =~
               ~r"^expipe: \*\* \(UndefinedFunctionError\) function Enum.frequences/1 is undefined or private\. Did you mean: \* frequencies/1( \* \w+/\d)*\n$"
    end

    test "U02 no suggestion for a missing module or a message of the user" do
      assert {1, "", err} = cli(["NoSuch.lenght()"], "secret-input")
      refute err =~ "Did you mean"
      refute err =~ "secret"

      raised =
        ~s{%UndefinedFunctionError\{message: "mine", module: Enum, function: :mapp, arity: 2\}}

      assert {1, "", err} = cli(["then(fn _ -> raise #{raised} end)"], "")
      assert err == "expipe: ** (UndefinedFunctionError) mine\n"

      incomplete = "then(fn _ -> raise UndefinedFunctionError, module: Enum, function: 1 end)"
      assert {1, "", "expipe: ** (UndefinedFunctionError) " <> _} = cli([incomplete], "")
    end

    # blame/2 asks the behaviours of the module for their callbacks.
    test "U02 a behaviour that raises does not replace the error" do
      :persistent_term.put(Expipe.CLITest.Broken, true)
      assert {1, "", err} = cli(["then(fn _ -> Expipe.CLITest.UsesBroken.abd() end)"], "")

      assert err ==
               "expipe: ** (UndefinedFunctionError) function " <>
                 "Expipe.CLITest.UsesBroken.abd/0 is undefined or private\n"
    after
      :persistent_term.erase(Expipe.CLITest.Broken)
    end

    test "U02 other errors get no blame details" do
      assert {1, "", err} = cli(["then(&Integer.parse(&1, :bad))"], "secret-input")
      refute err =~ "attempted function clauses"
      refute err =~ "secret"
    end

    test "U03 shell syntax after the expression adds one hint" do
      for tail <- [
            " > out.txt",
            " >out.txt",
            " >> out.txt",
            " > /tmp/x",
            " > ~/x",
            " > ./x",
            " > $DIR/x",
            " > logs/out.txt",
            " 2>/dev/null",
            " 2> err.txt",
            " 2>&1",
            " > out.txt 2>&1",
            " &> out.txt",
            " > out.tar.gz",
            " < in.txt",
            " >| out.txt",
            " >> out",
            " 2> err",
            " 2>err",
            " &> log",
            " >| out",
            " > out",
            " >out ",
            " | sort | uniq -c | sort -rn | head -5 | tee x | cat | cat > out.txt 2>&1",
            " | grep ERROR",
            " | wc -l",
            " | sort | uniq -c",
            " | awk '{print $1}'",
            " | grep '[a]' > out.txt",
            " | less",
            " &",
            " & ",
            " > out &",
            " > Notes.txt",
            " > logs/Notes.txt",
            " && echo ok",
            " && echo \"ok\"",
            " && echo ok > out.txt",
            " && echo done!",
            " || echo failed",
            " || grep foo file.txt",
            " && rm -rf x",
            " && ./deploy.sh now",
            " || /usr/bin/true",
            " && ~/bin/notify",
            "; echo done",
            "; echo 'done' ",
            "; rm -f x",
            "; ./deploy.sh",
            ";echo done"
          ] do
        assert {^tail, {status, "", err}} = {tail, cli(["lines() |> length()" <> tail], "a")}
        assert status in [1, 2]
        assert {tail, true} == {tail, String.ends_with?(err, "\n" <> @shell_hint)}
        assert length(String.split(err, @shell_hint)) == 2
        assert err =~ ~r/^expipe: (1:\d+: |\*\* \(UndefinedFunctionError\) function Notes.txt)/
      end
    end

    test "U03 the message for | is short if a hint follows, and complete if not" do
      assert {1, "", err} = cli(["lines() | sort"], "a")
      assert err == "expipe: 1:9: error: misplaced operator |/2\n" <> @shell_hint

      assert {1, "", err} = cli(["lines() | length()"], "a")
      assert err =~ ~r/^expipe: 1:9: error: misplaced operator \|\/2 The \| operator is/
    end

    test "U03 an ordinary Elixir error gets no hint" do
      for expression <- [
            "lines() |> nope()",
            "Enum.map(",
            "String.trim())",
            "lines() |> lenght() > length([1])",
            "lines() |> nope() <> to_string(1)",
            "then(fn s -> s > limit end)",
            "lines() |> lenght() > 1.5",
            "lines() |> lenght() > 3",
            ~s{lines() |> lenght() > String.length("a.b")},
            "lines() |> lenght() >= 3 && true",
            "nope() || true",
            "lines() |> Enum.map(fn [h | t] -> tt end)",
            "json() |> then(&%{&1 | a: nope})",
            "json() |> then(&%{&1 | a: nope}",
            ~s{nope("a | grep b")},
            ~s{nope("a > out.txt")},
            ~s{nope("a > out.txt},
            "nope(~r/a | b/)",
            "nope() # as in | sort > out.txt",
            "Enum.map(&",
            "lines() | length()",
            "lines() | Enum.count()",
            "lines() |> Enum.map(& &1 > ab.c)",
            "String.trim(); String.upcase()",
            "nope() && String.trim(\"a\")",
            "lines() |> length() && nope()",
            "lines() |> length() && limit",
            "lines() |> length() || nope(1) + 2",
            "lines() |> length() || raise nope(1)",
            "nope() || raise \"no lines\"",
            "lines() |> nope() && IO.puts \"x\"",
            "lines() |> Enum.map(fn x -> x && nope x end)",
            "lines() |> Enum.map(fn x -> x; echo x end)",
            ~s{nope("a && echo b")},
            "nope() # && echo ok",
            "String.trim(); x = 1",
            "String.trim(); x and true",
            "String.trim(); x - 1",
            "String.trim(); raise \"x\"",
            "String.trim(); if true, do: 1",
            "String.trim(); import Enum",
            "String.trim(); limit",
            # The helpers are known, too.
            "String.trim(); json \"null\"",
            "String.trim(); lines \"abc\"",
            "String.trim(); to_json 1",
            "lines() |> length() && lines \"a\", 1",
            "then(fn x -> x > Notes.txt end)"
          ] do
        assert {status, "", err} = cli([expression], "a")
        assert {expression, true} == {expression, status in [1, 2]}
        assert {expression, false} == {expression, err =~ "everything after"}
      end
    end

    # Regression: every operator had the text before it parsed again.
    test "U03 the check for the hint is short for a long expression" do
      for n <- [400, 5_000] do
        expression = "nope([" <> String.duplicate("[1 | a ], ", n) <> "0])"
        {time, {1, "", err}} = :timer.tc(fn -> cli([expression], "a") end)
        refute err =~ "everything after"
        assert time < 3_000_000
      end
    end

    test "U03 valid Elixir stays silent, a runtime error gets no hint" do
      assert {0, "true\n", ""} = cli(["lines() |> length() > 0"], "a")
      assert {0, "false\n", ""} = cli([~s{String.trim() > "out.txt"}], "a")
      assert {0, "[\"2\"]\n", ""} = cli(["lines() |> then(fn [_ | t] -> t end)"], "1\n2")
      assert {0, "true\n", ""} = cli(["lines() |> length() > 0 && true || false"], "a")
      assert {1, "", err} = cli(["lines() |> then(&(&1 && raise \"a\"))"], "a")
      refute err =~ "everything after"
      assert {1, "", err} = cli([~s{then(fn _ -> raise "a" end) > Notes.txt}], "a")
      refute err =~ "everything after"
      assert {1, "", err} = cli([~s{then(fn _ -> raise "a" end) # | grep b}], "a")
      refute err =~ "everything after"
      assert {1, "", err} = cli([~s{then(fn _ -> raise "a | grep b" end)}], "a")
      refute err =~ "everything after"
    end

    # An exception that the expression makes itself says nothing about its last part.
    test "U03 no hint for an error that only looks like a missing module" do
      text = "function Notes.txt/0 is undefined (module Notes is not available)"

      for error <- [
            ~s{"#{text}"},
            ~s{UndefinedFunctionError, "#{text}"},
            "UndefinedFunctionError, module: Notes, function: :txt, arity: 0"
          ] do
        assert {1, "", err} = cli(["then(fn _ -> raise #{error} end) > Notes.txt"], "a")
        assert err =~ "function Notes.txt/0 is undefined"
        assert {error, false} == {error, err =~ "everything after"}
      end

      # The input as the message.
      assert {1, "", err} = cli(["then(&raise/1) > Notes.txt"], text)
      refute err =~ "everything after"
    end

    test "U15 a misspelled helper is named in one hint" do
      for {expression, helper} <- [
            {"line()", "lines"},
            {"linse() |> length()", "lines"},
            {"String.trim() |> jsn()", "json"},
            {"jason()", "json"},
            {"json() |> tojson()", "to_json"},
            {"then(&line(&1))", "lines"},
            {"lines() |> Enum.map(&jsons/1)", "json"},
            {"json!()", "json"},
            {"lines!() |> length()", "lines"},
            {"lines?()", "lines"},
            {"lines() |> to_json!()", "to_json"}
          ] do
        assert {1, "", err} = cli([expression], "secret-input")
        assert [error, hint, ""] = String.split(err, "\n")
        assert error =~ ~r/^expipe: 1:\d+: error: undefined function \w+[!?]?\/1 /
        assert {expression, hint} == {expression, "expipe: did you mean #{helper}()?"}
      end

      for expression <- [
            "nope()",
            "join()",
            "link()",
            "list()",
            "line(1)",
            "lines(1)",
            "json!(1)",
            "String.json!()",
            "exit!()",
            "String.line()",
            "then(fn _ -> line end)"
          ] do
        assert {1, "", err} = cli([expression], "a")
        refute err =~ "did you mean"
      end
    end

    test "U04 Enum on a string adds one hint and no more of the input" do
      for expression <- [
            "Enum.count()",
            "String.trim() |> Enum.map(& &1)",
            "then(&for(x <- &1, do: x))"
          ] do
        assert {1, "", err} = cli([expression], "secret")

        # Elixir 1.18 says "for type BitString"; the list of implementations
        # that can follow has another form there, too.
        assert [error, hint] = String.split(err, "\n", parts: 2)
        assert error =~ ~r/^expipe: .*Enumerable not implemented for (type )?BitString/
        assert length(String.split(err, "secret")) <= 2
        assert hint == @enum_hint
      end
    end

    test "U04 no hint for other values and protocols" do
      for expression <- [
            "String.to_integer() |> Enum.count()",
            "then(fn s -> Enum.count({s}) end)",
            "then(&Enum.into([1], &1))",
            "then(fn s -> to_string({s}) end)"
          ] do
        assert {1, "", err} = cli([expression], "1")
        refute err =~ "divide"
      end
    end

    @empty_hint "the input is empty; did the command before the pipe print anything?"
    @blank_hint "the input has only blank characters; did the command before the pipe print anything?"
    @html_hint "the input looks like HTML, for example an error page, not like JSON"
    @text_hint "the input starts with text, not with JSON; for text use lines()"
    @ndjson_hint "the input appears to have one JSON document per line; use lines() |> Enum.map(&json/1)"
    @several_hint "the input appears to contain several JSON documents; json() decodes exactly one"

    test "U13 json() names the likely cause in one hint after the error" do
      for {input, hint} <- [
            {"", @empty_hint},
            {"\n", @blank_hint},
            {" \r\n\t", @blank_hint},
            {"<html>", @html_hint},
            {"\n  <!DOCTYPE html>\n<html><body>secret</body></html>", @html_hint},
            {"<!doctype HTML>", @html_hint},
            {"<HTML lang=\"en\">", @html_hint},
            {"2026-12-01T10:00:01Z INFO secret started\n", @text_hint},
            {"10:00:01 secret\n", @text_hint},
            {"192.168.0.1 - - secret\n", @text_hint},
            {"192.168.0.1\n192.168.0.2\n", @text_hint},
            {"12 secret\n", @text_hint},
            {"-rw-r--r-- secret\n", @text_hint},
            {"- secret\n", @text_hint},
            {"INFO secret\n{\"a\":1}\n", @text_hint},
            {"the secret", @text_hint},
            {"not found: secret", @text_hint},
            {"trueish secret", @text_hint},
            {"übersecret", @text_hint},
            {"[INFO] secret\n", @text_hint},
            {"[2026-12-01 10:00:01] secret\n", @text_hint},
            {"<134>Dec 1 secret", @text_hint},
            {"{\"a\":1}\n{\"a\":\"secret\"}\n", @ndjson_hint},
            {"{\"a\":1}\r\n{\"a\":2}\r\n", @ndjson_hint},
            {"{\"a\":\"}{[\\\"\"} \n{\"a\":2}", @ndjson_hint},
            {"[1]\n[2]\n[3]\n", @ndjson_hint},
            {"1\n2\n", @ndjson_hint},
            {"\"a\"\n\"b\"\n", @ndjson_hint},
            {"1e2\n2e3\n", @ndjson_hint},
            {"-1.5E+2\n0\n", @ndjson_hint},
            {"true\nnull", @ndjson_hint},
            {"{}\n  {}", @ndjson_hint},
            {" \t{} \n\t[1] \n", @several_hint},
            {" [1]\n [2] \r\n", @ndjson_hint},
            {~S({"a":"\ud83d\ude00 \u00e4"}) <> "\n" <> ~S({"a":"\ud83d\ude00"}), @ndjson_hint},
            {"{}\n{\"a\":[{},[],\"]\",-0.5e-1,true,null]}\nsecret", @ndjson_hint},
            {"\n{}\n{}\n", @several_hint},
            {"{}\n{} secret", @several_hint},
            {"10em secret", @text_hint},
            {"{\"a\":1}{\"a\":2}", @several_hint},
            {"{\"a\":1} [2]", @several_hint},
            {"{\n  \"a\": 1\n}\n{\n  \"a\": 2\n}\n", @several_hint},
            {"{\"a\":1}\n\n{\"a\":2}\n", @several_hint},
            {"{\"a\":1}\n{\n  \"a\": 2\n}\n", @several_hint}
          ] do
        assert {1, "", err} = cli(["json()"], input)
        assert [error, second, ""] = String.split(err, "\n")
        assert error =~ ~r/^expipe: \*\* \(JSON.DecodeError\) (invalid byte \d+|unexpected end)/
        assert {input, second} == {input, "expipe: " <> hint}
        refute err =~ "secret"
        # The same error, whoever calls the decoder.
        assert {1, "", ^err} = cli(["JSON.decode!()"], input)
      end
    end

    # The decoder's own message quotes such a sequence.
    test "U13 the error of json() shows nothing of the input" do
      for {input, offset} <- [
            {~S("\uSECR"), 1},
            {~S(["a", "\uD800\u0041", "secret"]), 7},
            {"1e999912345678901234567890", 0},
            {"[1e999912345678901234567890]", 1},
            {~s({"pin": 12345678e9999}), 8}
          ] do
        assert {1, "", err} = cli(["json()"], input)

        assert {input, err} ==
                 {input,
                  "expipe: ** (JSON.DecodeError) unexpected sequence at position " <>
                    "(byte offset) #{offset}\n"}
      end
    end

    test "U13 no hint where the cause is not clear" do
      for input <- [
            "{\"a\": ",
            "{\"a\":1",
            "[1,2",
            "[1,2,",
            "\"abc",
            "tru",
            "nul",
            "-",
            "1e",
            "{nope",
            "{'a': 1}",
            "{\"a\":1,}",
            "[a, b]",
            "['a']",
            "{\"a\":\"x\ny\"}",
            "\"}\n{\"a\":1}",
            "{\"a\":1}}",
            "{\"a\":1} done",
            "{\"a\":1}\ndone",
            "{\"a\":1},{\"a\":2}",
            "\"a\",\"b\"\n",
            "1 2 3",
            "1]",
            "007",
            "null and void",
            "\uFEFF{\"a\":1}",
            "\e[1m{\"a\":1}",
            "\"\\x\"",
            # The second document is cut off or has a mistake.
            "{}\n{",
            "{}\n{bad}",
            "{}\n{\"a\"}",
            "{}\n{\"a\":1,}",
            "{}\n{,}",
            "{}\n[1,]",
            "{}\n[1 2]",
            "{}\n[}",
            "{}\n{\"a\":{}\n",
            "{\"id\":0}\n{\"id\":{}\n",
            "{}\n{\"a\":\"x}",
            "{} {\"a\":",
            "[1][2",
            "{}\n{\"a\":\"\t\"}",
            "{}\n{\"a\":\"\\x\"}",
            "{}\n{\"a\":\"\\u12\"}",
            "{}\n{\"a\":\"\\ud800\"}",
            "{}\n{\"a\":tru}",
            "{}\n{\"a\":truefalse}",
            "{}\n[01]",
            "{}\n[1.]",
            "{}\n[1e999]",
            "1\n2e+",
            "1\n2e9999",
            # The decoder has a limit for integers, too.
            "1\n#{String.duplicate("9", 311)}\n",
            "1\n-#{String.duplicate("9", 201)}\n",
            "{}\n[#{String.duplicate("9", 311)}]\n",
            "1\n-",
            "1\n2x",
            "\"a\"\n\"b",
            "true\nfals",
            # Not clear whether it is a number or text.
            "1e-\n",
            "1e+ 5",
            "10e secret",
            "-\n",
            "1 true",
            "1\n\"a\"",
            # Blank, but not in JSON.
            "\u00A0{}",
            "1\n\u00A0",
            "{}\n\u2003",
            "{}\n\u2003{}",
            "\"a\"\n\u00A0\n"
          ] do
        assert {1, "", err} = cli(["json()"], input)

        assert {^input, ["expipe: ** (JSON.DecodeError) " <> _, ""]} =
                 {input, String.split(err, "\n")}
      end
    end

    # What was decoded is then not the input, so nothing is known about the command.
    test "U13 no hint if something else than the input was decoded" do
      for expression <- [
            "lines() |> Enum.map(&json/1)",
            "then(fn _ -> json(\"\") end)",
            "then(fn _ -> JSON.decode!(\"<html>\") end)",
            "then(fn _ -> raise JSON.DecodeError, \"mine\" end)",
            "then(&raise(JSON.DecodeError, message: \"mine\", data: &1, offset: 0))",
            "then(&raise(JSON.DecodeError, message: \"mine\", data: &1, offset: 7))",
            "then(&raise(JSON.DecodeError, message: \"mine\", data: &1, offset: 99))",
            "then(&raise(JSON.DecodeError, message: \"mine\", data: &1, offset: :x))"
          ] do
        assert {1, "", err} = cli([expression], "{\"a\":1}\n\nINFO text\n")
        assert {expression, 1} == {expression, length(String.split(err, "\n", trim: true))}
      end
    end

    # What the hint recommends works for the input.
    test "U13 the command for one document per line decodes the input" do
      long = String.duplicate("9", 200)

      for input <- [
            "1e2\n2e3\n",
            "{}\n  {}",
            " [1]\n [2] \r\n",
            "true\nnull",
            "1\n-#{long}\n",
            "[1]\n[#{long}.5e99]\n"
          ] do
        assert {1, "", err} = cli(["json()"], input)
        assert [_, command] = Regex.run(~r/; use (lines.*)\n$/, err)
        assert {0, _, ""} = cli([command], input)
      end
    end

    test "U13 the look at the input for a hint is bounded" do
      large = ~s({"a":"#{String.duplicate("x", 8_000_000)}"})
      digits = String.duplicate("1", 8_000_000)

      # Within the bound of 256 KiB a cut-off line cannot be told from a complete one.
      for {input, hint} <- [
            {large <> "\n{}\n", nil},
            {"{}\n" <> large <> "\n", nil},
            {"{}\n" <> String.duplicate("[", 8_000_000), nil},
            {"{}\n" <> digits, nil},
            {"1\n" <> digits, nil},
            {"{}" <> String.duplicate(" ", 8_000_000) <> "x", nil},
            {String.duplicate(" ", 8_000_000), nil},
            {String.duplicate(" ", 8_000_000) <> "INFO", nil},
            {"INFO " <> large, @text_hint},
            {~s({"a":1}\n{"a":2}\n) <> large, @ndjson_hint}
          ] do
        assert {1, "", err} = cli(["json()"], input)
        assert [error | hints] = String.split(err, "\n", trim: true)
        assert error =~ "(JSON.DecodeError)"
        assert hints == if(hint, do: ["expipe: " <> hint], else: [])

        # The hint alone, without the decoder.
        exception = assert_raise JSON.DecodeError, fn -> JSON.decode!(input) end
        {time, _} = :timer.tc(fn -> Expipe.Eval.json_hint(input, exception.offset) end)
        assert time < 500_000
      end
    end

    test "U13 the hint needs no long look at a large input" do
      line = ~s({"a":"#{String.duplicate("x", 90)}"}\n)

      for {input, hint} <- [
            {String.duplicate(line, 100_000), @ndjson_hint},
            {String.duplicate("INFO x\n", 1_000_000), @text_hint}
          ] do
        {time, {1, "", err}} = :timer.tc(fn -> cli(["json()"], input) end)
        assert String.ends_with?(err, hint <> "\n")
        assert time < 3_000_000
      end
    end

    test "U07 the warning about an ambiguous pipe is a complete sentence" do
      assert {1, "", err} = cli(["grep app"], "a b\n")
      assert [warning, error, ""] = String.split(err, "\n")
      assert warning =~ ~r/^expipe: 1:1: warning: parentheses are required/
      assert String.ends_with?(warning, "should be written as foo(1) |> bar(2) |> baz(3)")
      refute err =~ "found at"
      assert error =~ "undefined function grep/2"
    end
  end
end
