defmodule Expipe.ProcessTest do
  # Runs the real launcher on a real BEAM in OS pipelines. Fixtures are written
  # into ExUnit's per-test temporary directory and fed through `cat |`.
  use ExUnit.Case, async: true

  import Expipe.ProcessCase

  @moduletag :tmp_dir
  @moduletag timeout: 120_000

  defp ok(dir, data, expr, opts \\ []) do
    assert %{status: 0, err: "", out: out} = pipe(dir, data, [expr], opts)
    out
  end

  # A UTF-8 locale that exists here. en_US.UTF-8 is missing from minimal Linux
  # images; asking for it there silently gives the C locale, which hid an
  # OTP 27 stdin decoding bug under UTF-8 locales.
  defp utf8_locale do
    Enum.find(~w(C.UTF-8 en_US.UTF-8 C.utf8 en_US.utf8), fn loc ->
      case System.cmd("locale", ["charmap"], env: [{"LC_ALL", loc}], stderr_to_stdout: true) do
        {out, 0} -> String.trim(out) in ["UTF-8", "utf8"]
        _ -> false
      end
    end) || flunk("no UTF-8 locale available (tried C.UTF-8 and en_US.UTF-8)")
  end

  describe "A · value transformations through the real launcher" do
    test "A01 trim and upcase", %{tmp_dir: d} do
      assert ok(d, "  ab  ", "String.trim() |> String.upcase()") == "AB\n"
    end

    test "A02 lines with CRLF and a blank line", %{tmp_dir: d} do
      assert ok(d, "a\r\n\r\nb\n", "lines()") == ~s(["a", "", "b"]\n)
    end

    test "A03 lines of empty input", %{tmp_dir: d} do
      assert ok(d, "", "lines()") == "[]\n"
    end

    test "A04 map and sum", %{tmp_dir: d} do
      assert ok(d, "1\n2\n", "lines() |> Enum.map(&String.to_integer/1) |> Enum.sum()") == "3\n"
    end

    test "A05 integer list is displayed as integers", %{tmp_dir: d} do
      assert ok(d, "[65,66]", "json()") == "[65, 66]\n"
    end

    test "A06 behind an ordinary Unix pipeline", %{tmp_dir: d} do
      script = ~S[printf 'a\nb\na\n' | sort | "$L" "$1"]
      expr = ~s{lines() |> Enum.uniq() |> Enum.join(",")}
      r = sh(script, [expr], dir: d)

      assert r == %{status: 0, err: "", out: "a,b\n"}
    end

    test "A07 UTF-8 in and out with exactly one LF (C and UTF-8 locales)", %{tmp_dir: d} do
      for loc <- ["C", utf8_locale()] do
        assert ok(d, "äöü\n", "String.upcase()", lc_all: loc) == "ÄÖÜ\n"
        assert ok(d, "€😀\n", "String.length()", lc_all: loc) == "3\n"
        assert ok(d, "x", ~s{then(fn _ -> "€ ä" end)}, lc_all: loc) == "€ ä\n"
      end
    end

    test "A08 pipe marker inside an Elixir string", %{tmp_dir: d} do
      assert ok(d, "x", ~s{String.replace("x", "a |> b")}) == "a |> b\n"
    end

    test "A09 regex", %{tmp_dir: d} do
      assert ok(d, "a1b2", ~s{String.replace(~r/[0-9]/, "")}) == "ab\n"
    end

    test "A10 then/2", %{tmp_dir: d} do
      assert ok(d, "42", "String.to_integer() |> then(fn x -> x + 1 end)") == "43\n"
    end

    test "A11 API response to JSON", %{tmp_dir: d} do
      File.write!(
        Path.join(d, "pods.json"),
        ~s({"items":[{"status":{"phase":"Running"}},{"status":{"phase":"Failed"}},{"status":{"phase":"Running"}}]})
      )

      expr =
        ~s{json() |> get_in(["items"]) |> Enum.frequencies_by(& &1["status"]["phase"]) |> to_json()}

      assert %{status: 0, err: "", out: out} = sh(~s(cat pods.json | "$L" "$1"), [expr], dir: d)
      assert String.ends_with?(out, "\n")
      assert JSON.decode!(out) == %{"Running" => 2, "Failed" => 1}
    end

    test "A12 4 MiB of input with and without trailing LF; data never in argv", %{tmp_dir: d} do
      size = 4 * 1024 * 1024
      without_lf = String.duplicate("abcdefgh", div(size, 8))
      with_lf = binary_part(without_lf, 0, size - 1) <> "\n"

      for data <- [without_lf, with_lf] do
        assert byte_size(data) == size
        # The expression records the VM's own argv, which must not contain the data.
        expr =
          "then(fn s -> {byte_size(s), Enum.sum(Enum.map(:init.get_plain_arguments(), &length/1))} end)"

        assert %{status: 0, err: "", out: out} = pipe(d, data, [expr])
        assert {4_194_304, argv_bytes} = Code.eval_string(out) |> elem(0)
        assert argv_bytes < 1_000
      end

      assert ok(d, with_lf, "byte_size()") == "4194304\n"
      assert ok(d, without_lf, "byte_size()") == "4194304\n"
    end
  end

  describe "input that arrives while the VM boots" do
    # On OTP 26 and 27 the VM reads stdin from boot on. The producer writes
    # small pieces all that time, so that every change of the device's encoding
    # before the end of the input meets data. The lines are 11 bytes long: reads
    # of a power of two end inside a character. The second part, "Ã¤", is valid
    # UTF-8 again when it has been decoded once too often.
    @line "ä€Ã¤b\n"
    @slow_producer ~S{i=0; while [ $i -lt 300 ]; do cat slice || exit; i=$((i + 1)); done}

    test "A07 multi-byte characters arrive unchanged", %{tmp_dir: d} do
      File.write!(Path.join(d, "slice"), String.duplicate(@line, 500))
      expected = String.duplicate(String.upcase(@line), 150_000)

      for _ <- 1..5 do
        r = sh(@slow_producer <> ~S( | "$L" "$1"), ["String.upcase()"], dir: d)
        # Comparing r itself would print the megabytes.
        assert {r.status, r.err, r.out == expected} == {0, "", true}
      end
    end

    test "C03 the offset of an invalid byte counts the bytes of the input", %{tmp_dir: d} do
      File.write!(Path.join(d, "slice"), String.duplicate(@line, 500))
      script = "(#{@slow_producer}; printf '\\377') | \"$L\" \"$1\""

      for _ <- 1..3 do
        assert sh(script, ["byte_size()"], dir: d) == %{
                 status: 1,
                 out: "",
                 err:
                   "expipe: input is not valid UTF-8 (first invalid byte at offset #{byte_size(@line) * 150_000})\n"
               }
      end
    end
  end

  describe "B12 · data stays data" do
    test "B12 code-like input lines are joined literally", %{tmp_dir: d} do
      input = "raise(\"unexpected\")\n$(touch SHOULD_NOT_EXIST)\n\#{1+1}\n"

      assert ok(d, input, ~s{lines() |> Enum.join(",")}) ==
               "raise(\"unexpected\"),$(touch SHOULD_NOT_EXIST),\#{1+1}\n"

      refute File.exists?(Path.join(d, "SHOULD_NOT_EXIST"))
    end
  end

  describe "C01 · CLI arguments" do
    test "C01 missing, extra and empty arguments exit 2 with usage on stderr", %{tmp_dir: d} do
      for args <- [[], ["lines()", "x"], [""], ["   "], ["--"], ["--", "a", "b"]] do
        assert %{status: 2, out: "", err: err} = pipe(d, "data", args)
        assert err =~ "expipe: "
        assert err =~ "Usage:"
      end
    end

    test "--help and --version work with stdin closed", %{tmp_dir: d} do
      assert %{status: 0, err: "", out: help} = sh(~s("$L" --help <&-), [], dir: d)
      assert help =~ "Usage: expipe [--] EXPRESSION"
      assert %{status: 0, err: "", out: version} = sh(~s("$L" --version <&-), [], dir: d)
      assert version == "expipe #{Mix.Project.config()[:version]}\n"
    end

    test "--help, --version and usage errors never read stdin", %{tmp_dir: d} do
      # stdin is a FIFO whose writer stays open without writing; a read would block.
      script = ~S"""
      mkfifo fifo
      (exec 3>fifo >/dev/null 2>&1; exec sleep 10) &
      writer=$!
      start=$(date +%s)
      "$L" "$@" <fifo
      st=$?
      end=$(date +%s)
      kill $writer 2>/dev/null
      echo "status=$st elapsed=$((end - start))"
      """

      for {args, code} <- [
            {["--help"], 0},
            {["--version"], 0},
            {[], 2},
            {[""], 2},
            {["a", "b"], 2},
            {["|>"], 2}
          ] do
        File.rm(Path.join(d, "fifo"))
        %{out: out} = sh(script, args, dir: d)
        assert [_, st, el] = Regex.run(~r/status=(\d+) elapsed=(\d+)/, out)
        assert String.to_integer(st) == code
        assert String.to_integer(el) < 8, "#{inspect(args)} waited for stdin"
      end
    end

    test "-- ends options; expression bytes arrive exactly", %{tmp_dir: d} do
      # A ~S heredoc has no escapes or interpolation, so the output must equal the
      # literal exactly; the expression also spans several lines.
      literal = "-e +Bd -- '$HOME' \"dq\" `id` $(id) \\ ä€ -extra -noshell !! *"
      expr = "then(fn _ -> ~S\"\"\"\n" <> literal <> "\n\"\"\" end)"

      for args <- [[expr], ["--", expr]] do
        assert %{status: 0, err: "", out: out} = pipe(d, "", args, lc_all: utf8_locale())
        assert out == literal <> "\n"
      end

      # An expression that starts with - is an option unless it follows --.
      assert %{status: 2, out: ""} = pipe(d, "3", ["-String.to_integer()"])
      assert %{status: 1, out: "", err: err} = pipe(d, "3", ["--", "-String.to_integer()"])
      assert err =~ "piping into a unary operator"
      assert %{status: 1, out: ""} = pipe(d, "3", ["--", "+String.length()"])
      assert ok(d, "a\nb\n", ~s{lines() |> Kernel.--(["a"])}) == ~s(["b"]\n)
    end
  end

  describe "the form the Zsh plugin writes to history" do
    test "'|>' EXPRESSION evaluates padded expressions; other counts exit 2", %{tmp_dir: d} do
      # As typed in a shell, with the marker quoted and padding kept.
      assert %{status: 0, err: "", out: "ABC\n"} =
               sh(~S[printf abc | "$L" '|>' ' String.upcase()  '], [], dir: d)

      assert %{status: 2, out: "", err: err} = pipe(d, "a", ["|>", "  Enum.map( "])
      assert err =~ ~r/\Aexpipe: 1:11: syntax error: missing terminator: \)/

      for args <- [["|>"], ["|>", "lines()", "x"]] do
        assert %{status: 2, out: "", err: err} = pipe(d, "data", args)
        assert err =~ "Usage:"
      end
    end
  end

  describe "C02 · syntax errors" do
    test "C02 malformed Elixir exits 2 with a suffix-relative location", %{tmp_dir: d} do
      assert %{status: 2, out: "", err: err} = pipe(d, "a", ["Enum.map("])
      assert err =~ ~r/\Aexpipe: 1:9: syntax error: missing terminator: \)/
    end

    test "C02 a second top-level expression is rejected before evaluation", %{tmp_dir: d} do
      assert %{status: 2, out: "", err: err} =
               pipe(d, "a", [~s{String.trim(); File.write!("SIDE_EFFECT", "x")}])

      assert err =~ "exactly one expression"
      refute File.exists?(Path.join(d, "SIDE_EFFECT"))
    end
  end

  describe "C03 · input, compile and runtime failures" do
    @secret "SECRET-INPUT-7c1e"

    for {name, input, expr} <- [
          {"invalid JSON", "{\"#{@secret}\": ", "json()"},
          {"invalid UTF-8 bytes", <<@secret::binary, 0xFF, 0xFE>>, "String.length()"},
          {"raise/1", @secret, ~s{then(fn _ -> raise "unexpected" end)}},
          {"unknown local function", @secret, "lines() |> no_such_helper()"},
          {"unknown remote function", @secret, "NoSuchModule.f()"},
          {"undefined variable", @secret, "then(fn _ -> nope end)"}
        ] do
      test "C03 #{name} exits 1 with empty stdout and no input dump", %{tmp_dir: d} do
        assert %{status: 1, out: "", err: err} = pipe(d, unquote(input), [unquote(expr)])
        assert err =~ ~r/\Aexpipe: /
        refute err =~ @secret
      end
    end

    test "C03 stdin that cannot be read exits 1 with one short line", %{tmp_dir: d} do
      assert %{status: 1, out: "", err: err} = sh(~S["$L" 'lines()' </], [], dir: d)
      assert err == "expipe: cannot read standard input: illegal operation on a directory\n"

      # The launcher catches a directory before the VM starts, but not a descriptor
      # that is open and not readable.
      assert %{status: 1, out: "", err: err} = sh(~S["$L" 'lines()' 0>wo], [], dir: d)
      assert err == "expipe: cannot read standard input: bad file number\n"
    end

    test "C03 a result whose Inspect implementation raises exits 1 with nothing on stdout",
         %{tmp_dir: d} do
      expr = ~S"""
      then(fn s ->
        defmodule BadInspect do
          defstruct [:data]

          defimpl Inspect do
            def inspect(%{data: data}, _opts), do: raise(ArgumentError, "cannot show " <> data)
          end
        end

        struct(BadInspect, data: s)
      end)
      """

      assert %{status: 1, out: "", err: err} =
               pipe(d, String.duplicate("SECRET-", 20_000), [expr])

      # Elixir 1.18 raises the original exception, newer releases wrap it in
      # an Inspect.Error whose message quotes it.
      assert err =~ ~r/\Aexpipe: cannot render result: .*cannot show SECRET-/
      assert [_] = String.split(err, "\n", trim: true)
      assert byte_size(err) < 400
      refute err =~ "Inspect.Error"
    end

    test "C03 diagnostics are one line per problem and include locations", %{tmp_dir: d} do
      assert %{err: "expipe: input is not valid UTF-8 (first invalid byte at offset 2)\n"} =
               pipe(d, <<"ab", 0xFF>>, ["String.length()"])

      assert %{err: err} = pipe(d, "a", ["lines() |> no_such_helper()"])
      assert err =~ ~r/\Aexpipe: 1:12: error: undefined function no_such_helper\/1/
    end

    test "bounded diagnostics for errors over a large input", %{tmp_dir: d} do
      big = JSON.encode!(Map.new(1..20_000, &{"k#{&1}", "#{@secret}#{&1}"}))
      lines = Enum.map_join(1..50_000, "\n", &"#{@secret}-#{&1}")

      cases = [
        {big, ~s{json() |> Map.fetch!("missing")}, "KeyError"},
        {lines, "lines() |> Enum.map(&String.to_integer/1)", "ArgumentError"},
        {lines, "lines() |> List.to_tuple() |> to_json()", "Protocol.UndefinedError"},
        {lines, "then(&raise/1)", "RuntimeError"},
        {lines, "then(&throw/1)", "throw"}
      ]

      for {input, expr, kind} <- cases do
        assert %{status: 1, out: "", err: err} = pipe(d, input, [expr])
        assert err =~ kind
        assert byte_size(err) < 1_000, "#{expr} wrote #{byte_size(err)} bytes to stderr"
      end
    end
  end

  describe "C07 · non-interactive zsh" do
    @describetag :zsh

    test "C07 explicit CLI in a zsh -f pipeline and pipestatus of a failing producer", %{
      tmp_dir: d
    } do
      script = ~S"""
      zsh -fc '
        printf "a b\n" | "$L" "String.upcase()"
        { printf abc; print -u2 notice; exit 7 } | "$L" "String.upcase()"
        print -r -- "pipestatus=${pipestatus[*]} status=$?"
        setopt pipefail
        { printf abc; exit 7 } | "$L" "String.upcase()"
        print -r -- "pipefail=$?"
      '
      """

      assert %{status: 0, out: out, err: "notice\n"} = sh(script, [], dir: d)
      assert out == "A B\n" <> "ABC\n" <> "pipestatus=7 0 status=0\n" <> "ABC\n" <> "pipefail=7\n"
    end
  end

  describe "output, flushing and signals" do
    test "multi-megabyte string output is flushed completely", %{tmp_dir: d} do
      expr = ~S[then(fn _ -> String.duplicate("ab\n", 2_000_000) end)]

      assert %{status: 0, err: "", out: out} =
               sh(~s("$L" "$1" </dev/null | wc -c), [expr], dir: d)

      assert String.trim(out) == "6000000"
    end

    test "multi-megabyte inspected output is flushed completely", %{tmp_dir: d} do
      expected =
        inspect(Enum.to_list(1..300_000), limit: :infinity, pretty: true, width: 80) <> "\n"

      assert %{status: 0, err: "", out: out} =
               pipe(d, "", ["then(fn _ -> Enum.to_list(1..300_000) end)"])

      assert byte_size(out) > 2_000_000
      assert out == expected
    end

    test "a closed downstream pipe terminates promptly without a crash dump", %{tmp_dir: d} do
      script = ~S"""
      start=$(date +%s)
      { "$L" "$1" </dev/null; echo "expipe=$?" >status; } | head -c 1 >/dev/null
      end=$(date +%s)
      cat status
      echo "elapsed=$((end - start))"
      """

      expr = ~s{then(fn _ -> String.duplicate("x", 20_000_000) end)}
      assert %{out: out, err: err} = sh(script, [expr], dir: d)
      assert [_, code] = Regex.run(~r/expipe=(\d+)/, out)
      assert [_, el] = Regex.run(~r/elapsed=(\d+)/, out)
      assert String.to_integer(el) < 10
      assert code == "141"
      assert err == ""
      refute File.exists?(Path.join(d, "erl_crash.dump"))
    end

    test "a closed or read-only stdout exits 1 with a message", %{tmp_dir: d} do
      File.write!(Path.join(d, "ro"), "")

      for redirect <- [">&-", "1<ro"] do
        assert sh(~s[printf x | "$L" 'String.upcase()' #{redirect}], [], dir: d) ==
                 %{status: 1, out: "", err: "expipe: cannot write to standard output\n"},
               redirect
      end
    end

    test "SIGINT terminates the VM promptly without a break menu or leftovers", %{tmp_dir: d} do
      {status, output} = signal_running_vm(d, "-INT")
      refute output =~ "BREAK"
      # Killed by SIGINT: reported as 128 + 2, like any interrupted Unix command.
      assert status == 130
    end

    test "SIGTERM kills the VM quietly with status 143", %{tmp_dir: d} do
      {status, output} = signal_running_vm(d, "-TERM")
      assert output == ""
      assert status == 143
    end

    # A stand-in for `elixir` holds the start in the shell scripts.
    test "SIGTERM before the VM starts: status 143, no output", %{tmp_dir: d} do
      File.mkdir!(Path.join(d, "bin"))
      stub = Path.join(d, "bin/elixir")
      # The launcher changes to the directory of the compiled code.
      File.write!(stub, "#!/bin/sh\n: > \"$HOME/held\"\nexec sleep 60\n")
      File.chmod!(stub, 0o755)
      path = Path.join(d, "bin") <> ":/usr/bin:/bin"

      assert terminate_held(d, [{"PATH", path}]) == {143, "", false}
    end

    # The user's own switches hold the start: the VM has booted, Elixir has not
    # started. Without the switch of the launcher the call ended with status 0 here,
    # and with a notice of the VM.
    test "SIGTERM before Elixir starts: status 143, no output, nothing evaluated",
         %{tmp_dir: d} do
      hold = ~s|-eval file:write_file("#{d}/held",[]),timer:sleep(60000).|
      assert terminate_held(d, [{"ELIXIR_ERL_OPTIONS", hold}]) == {143, "", false}
    end

    test "ELIXIR_ERL_OPTIONS of the caller apply, and the expression sees them unchanged",
         %{tmp_dir: d} do
      expr = ~S|then(fn _ -> {System.get_env("ELIXIR_ERL_OPTIONS"), :init.get_argument(:xp)} end)|

      # Set by the shell: this test itself may have got the variable.
      for {set, out} <- [
            {"unset ELIXIR_ERL_OPTIONS", ~s({nil, :error}\n)},
            {"export ELIXIR_ERL_OPTIONS=", ~s({"", :error}\n)},
            {"export ELIXIR_ERL_OPTIONS='-xp  a b'", ~s({"-xp  a b", {:ok, [[[97], [98]]]}}\n)}
          ] do
        r = sh(set <> ~S(; "$L" --one-shot "$1" </dev/null), [expr], dir: d)
        assert r == %{status: 0, out: out, err: ""}
      end
    end

    test "stdout bytes are not double-encoded under LC_ALL=C or UTF-8", %{tmp_dir: d} do
      for loc <- ["C", utf8_locale()] do
        assert ok(d, "äöü", "then(& &1)", lc_all: loc) == "äöü\n"
        assert ok(d, "äöü", "then(&[&1])", lc_all: loc) == ~s(["äöü"]\n)
        assert ok(d, "x", ~s{then(fn _ -> <<0xFF>> end)}, lc_all: loc) == "<<255>>\n"
      end
    end

    test "IO.puts output and the :ok result appear once each", %{tmp_dir: d} do
      for loc <- ["C", utf8_locale()] do
        assert ok(d, "hé", "IO.puts()", lc_all: loc) == "hé\n:ok\n"
      end
    end

    test "U16 dbg() writes no color codes into a pipe or a file", %{tmp_dir: d} do
      expected =
        ~s([expipe:1: \(file\)]\ninput #=> "a\\n"\n|> String.upcase\(\) #=> "A\\n"\n\nA\n)

      expression = "String.upcase() |> dbg()"
      assert pipe(d, "a\n", [expression]) == %{status: 0, out: expected, err: ""}
      script = ~S(echo a | "$L" "$1" >out; cat out)
      assert sh(script, [expression], dir: d) == %{status: 0, out: expected, err: ""}
    end

    test "log output and crash reports of processes the expression starts go to stderr",
         %{tmp_dir: d} do
      expr = ~S"""
      then(fn _ ->
        require Logger
        Logger.error("logged-line")
        {:ok, pid} = Task.start(fn -> raise "task-crash" end)
        ref = Process.monitor(pid)
        receive do: ({:DOWN, ^ref, _, _, _} -> :done)
      end)
      """

      assert %{status: 0, out: ":done\n", err: err} = pipe(d, "", [expr])
      assert err =~ "logged-line"
      assert err =~ "task-crash"
      assert_bounded_log(err)
    end

    test "crash reports over a large input are short single lines without stacktraces",
         %{tmp_dir: d} do
      input = String.duplicate("SECRET-", 20_000)

      task = """
      then(fn s ->
        {:ok, pid} = Task.start(fn -> String.to_integer(s) end)
        ref = Process.monitor(pid)
        receive do: ({:DOWN, ^ref, _, _, _} -> :ok)
      end)
      """

      stream = "lines() |> Task.async_stream(&String.to_integer/1) |> Enum.to_list()"

      assert %{status: 0, out: ":ok\n", err: err} = pipe(d, input, [task])
      assert err =~ ~r/\Aexpipe: \[error\] Task .* terminating: \*\* \(ArgumentError\)/
      assert_bounded_log(err)

      assert %{status: 1, out: "", err: err} = pipe(d, input, [stream])
      assert err =~ "ArgumentError"
      assert_bounded_log(err)
    end

    test "Logger.warning in an expression reaches stderr, never stdout", %{tmp_dir: d} do
      expr = ~S{then(fn s -> require Logger; Logger.warning("careful"); s end)}

      assert pipe(d, "data", [expr]) == %{
               status: 0,
               out: "data\n",
               err: "expipe: [warning] careful\n"
             }
    end

    test "the number of log lines per run is capped", %{tmp_dir: d} do
      expr =
        ~S|then(fn _ -> require Logger; Enum.each(1..100, &Logger.error("event #{&1}")); :ok end)|

      assert %{status: 0, out: ":ok\n", err: err} = pipe(d, "", [expr])
      lines = String.split(err, "\n", trim: true)
      assert length(lines) == 21
      assert hd(lines) == "expipe: [error] event 1"
      assert List.last(lines) == "expipe: further log messages not shown"
    end

    test "warnings go to stderr and keep exit 0", %{tmp_dir: d} do
      assert %{status: 0, out: "1\n", err: err} = pipe(d, "a", ["then(fn x -> 1 end)"])
      assert err =~ ~r/\Aexpipe: 1:9: warning: variable "x" is unused/
    end
  end

  describe "options of the one-shot launcher" do
    test "one leading --one-shot is dropped, by the client or the launcher", %{tmp_dir: d} do
      for exe <- [launcher(), Path.join(root(), "libexec/expipe-oneshot")] do
        opts = [env: [{"L", exe}]]

        assert pipe(d, "ab", ["--one-shot", "|>", "String.upcase()"], opts) ==
                 %{status: 0, out: "AB\n", err: ""}

        assert %{status: 2, out: "", err: err} =
                 pipe(d, "ab", ["--", "a", "--one-shot"], opts)

        assert err =~ "Usage:"
      end
    end

    test "U14 --check with the client, with --one-shot and with the launcher alone", %{tmp_dir: d} do
      oneshot = Path.join(root(), "libexec/expipe-oneshot")

      for exe <- [launcher(), oneshot], first <- [[], ["--one-shot"]] do
        call = &pipe(d, "[1,2,3]", first ++ ["--check" | &1], env: [{"L", exe}])

        assert call.(["json() |> Enum.all?(&(&1 > 2))"]) == %{status: 3, out: "false\n", err: ""}
        assert call.(["|>", "json() |> Enum.all?()"]) == %{status: 0, out: "true\n", err: ""}
        assert %{status: 1, out: "", err: "expipe: ** " <> _} = call.(["json() |> Map.keys()"])
      end
    end

    # During `make install`, or after one that was stopped, the launcher and the compiled
    # code can come from two versions. A launcher from before --check takes a check for a
    # usage error and withholds its input: this one would then pass for any input.
    test "U14 a check does not run behind a launcher that does not know --check", %{tmp_dir: d} do
      new = File.read!(Path.join(root(), "libexec/expipe-oneshot"))
      old = Path.join(d, "expipe-oneshot")

      # The two places where the launcher knows the option.
      without = String.replace(new, ~r/^  while .*--check.*\n/m, "")
      assert without != new
      File.write!(old, String.replace(without, ~r/^.*__EXPIPE_CHECK.*\n/m, ""))
      File.chmod!(old, 0o755)
      env = [{"L", old}]

      for marker <- [[], ["|>"]] do
        assert %{status: 2, out: "", err: err} =
                 pipe(
                   d,
                   "down\n",
                   ["--check" | marker] ++ [~s{lines() |> Enum.all?(&(&1 == "up"))}],
                   env: env
                 )

        assert err =~ ~r/^expipe: --check .* install expipe again\n$/
      end

      # Everything else works, and the variable is not left for the expression.
      assert %{status: 0, out: "A\n", err: ""} = pipe(d, "a", ["String.upcase()"], env: env)
      assert %{status: 0, out: "expipe " <> _} = pipe(d, "", ["--check", "--version"], env: env)

      names = ~s|then(fn _ -> for {"__EXPIPE" <> _ = n, _} <- System.get_env(), do: n end)|
      launcher = [{"L", Path.join(root(), "libexec/expipe-oneshot")}]
      assert %{status: 0, out: "[]\n", err: ""} = pipe(d, "", ["--check", names], env: launcher)
      assert %{status: 0, out: "[]\n", err: ""} = pipe(d, "", [names], env: launcher)
    end

    test "U03 the hint names a command that this shell finds", %{tmp_dir: d} do
      hint = fn opts ->
        assert %{status: 1, out: "", err: err} = pipe(d, "a", ["lines() | sort"], opts)
        assert [_, text] = Regex.run(~r/ use: COMMAND \| (.*) 'ELIXIR' > FILE\n$/, err)
        text
      end

      path = System.get_env("PATH")
      bin = Path.join(d, "with space")
      File.mkdir!(bin)
      # In a directory of this name there is no program.
      File.mkdir_p!(Path.join(d, "other/expipe"))
      File.ln_s!(launcher(), Path.join(bin, "expipe"))
      assert hint.(env: [{"PATH", bin <> ":" <> path}]) == "expipe"

      # Not on PATH: the command that belongs to the code, as one word for a shell.
      plain = Path.join(d, "other") <> ":" <> Expipe.ParityCases.plain_path(Path.join(d, "plain"))
      command = hint.(env: [{"PATH", plain}])
      assert command =~ "/bin/expipe"
      assert %{status: 0, out: "A\n"} = sh("printf a | #{command} 'String.upcase()'", [], dir: d)

      # Code in a place without a command next to it.
      ebin = Path.join(d, "ebin")
      File.cp_r!(ebin(), ebin)
      assert hint.(env: [{"PATH", plain}, {"EXPIPE_EBIN", ebin}]) == "expipe"
    end

    # A diagnostic is one line of bounded length with single spaces.
    test "U03 the hint shows a path only if it can show it unchanged", %{tmp_dir: d} do
      # The path of a test directory is long already.
      short = Expipe.RuntimeClient.runtime_dir()
      on_exit(fn -> File.rm_rf!(short) end)
      plain = Expipe.ParityCases.plain_path(Path.join(d, "plain"))
      oneshot = Path.join(root(), "libexec/expipe-oneshot")

      for {name, shown?} <- [
            {"one space", true},
            {"it's", true},
            {"ä$x", true},
            {"two  spaces", false},
            {"tab\there", false},
            {"line\nfeed", false},
            {String.duplicate("x", 220), false},
            # Two codepoints for each character that one sees.
            {String.duplicate("x", 60) <> "/" <> String.duplicate("q\u0307", 80), false},
            # The line has just enough room.
            {String.duplicate("x", 150), true}
          ] do
        own = Path.join(short, name)
        ebin = Path.join(own, "lib/expipe/ebin")
        File.mkdir_p!(Path.join(own, "bin"))
        File.mkdir_p!(Path.dirname(ebin))
        File.cp_r!(ebin(), ebin)
        File.ln_s!(launcher(), Path.join(own, "bin/expipe"))
        env = [{"PATH", plain}, {"EXPIPE_EBIN", ebin}, {"L", oneshot}]
        assert %{status: 1, out: "", err: err} = pipe(d, "a", ["lines() | sort"], env: env)
        assert [_, hint, ""] = String.split(err, "\n")
        assert String.length(hint) <= 310
        assert [_, command] = Regex.run(~r/ use: COMMAND \| (.*) 'ELIXIR' > FILE$/, hint)
        assert {name, command != "PATH_OF_EXPIPE"} == {name, shown?}

        if shown? do
          script = "printf a | #{command} 'String.upcase()'"
          assert {name, sh(script, [], dir: d)} == {name, %{status: 0, out: "A\n", err: ""}}
        end
      end
    end

    # The launcher does not give the input to a VM that needs none. The stand-in
    # for `elixir` takes all it can get: its standard input, and the descriptor on
    # which the launcher passes the input of an expression.
    @greedy_stub ~S"""
    #!/bin/sh
    printf '[%s]' "$(cat; [ -z "${__EXPIPE_STDIN-}" ] ||
      perl -e 'open my $f, "<&=", $ENV{__EXPIPE_STDIN} or die; print <$f>')"
    """

    test "W17 one-shot --help and --version give the VM no input", %{tmp_dir: d} do
      File.mkdir!(Path.join(d, "bin"))
      File.write!(Path.join(d, "in"), "data")
      stub = Path.join(d, "bin/elixir")
      File.write!(stub, @greedy_stub)
      File.chmod!(stub, 0o755)
      launcher = Path.join(root(), "libexec/expipe-oneshot")
      env = [{"PATH", Path.join(d, "bin") <> ":/usr/bin:/bin"}, {"LAUNCHER", launcher}]
      call = fn script, arg -> sh(script, [arg], dir: d, env: env) end

      for exe <- [~S("$LAUNCHER"), ~S("$LAUNCHER" --one-shot), ~S("$L" --one-shot)] do
        script = "{ #{exe} \"$1\"; cat; } <in"

        for option <- ["--help", "--version"] do
          assert call.(script, option) == %{status: 0, out: "[]data", err: ""}
        end

        assert call.(script, "lines()") == %{status: 0, out: "[data]", err: ""}
      end
    end

    # Calls that the CLI answers without an expression, and calls with one,
    # among them expressions that look like options, blanks or patterns.
    @no_expression [
      [],
      ["--"],
      ["|>"],
      ["--help"],
      ["--help", "lines()"],
      ["--version"],
      ["--version", "lines()"],
      ["-x"],
      ["-x", "lines()"],
      ["-"],
      ["---"],
      ["--helpful"],
      ["-String.to_integer()"],
      [""],
      [" "],
      [" \t\n\v\f\r"],
      ["\n"],
      ["--", ""],
      ["|>", " \r\n "],
      ["a", "b"],
      ["", "lines()"],
      ["lines()", ""],
      ["lines()", "--help"],
      ["--", "a", "b"],
      ["|>", "a", "b"],
      ["--", "--", "lines()"],
      ["|>", "--", "lines()"],
      ["--check"],
      ["--check", "--"],
      ["--check", " "],
      ["--check", "-x"],
      ["--check", "--help"],
      ["--check", "--version"],
      ["--check", "a", "b"],
      ["--check", "|>", "a", "b"],
      ["--check", "--check"],
      ["lines()", "--check"],
      ["|>", "--check", "lines()"]
    ]
    @expression [
      ["lines()"],
      ["x"],
      ["0"],
      ["lines() |> length()"],
      ["lines()\n|> length()\n"],
      ["  lines()"],
      ["\n\t lines()"],
      ["\v\f\rlines()"],
      [" -x"],
      [" --help"],
      ["--", "lines()"],
      ["--", "-x"],
      ["--", "--help"],
      ["--", "--version"],
      ["--", "--"],
      ["--", "|>"],
      ["|>", "x"],
      ["|>", "-x"],
      ["|>", "--"],
      ["|>", "  String.upcase()  "],
      ["*"],
      ["?"],
      ["!"],
      ["]"],
      ["\\"],
      ["'"],
      ["ä"],
      ["\u00A0x"],
      ["--check", "lines()"],
      ["--check", "--", "lines()"],
      ["--check", "|>", "-x"],
      ["--check", "--check", "lines()"],
      ["--", "--check"],
      # Only the parser in the VM finds these errors.
      ["Enum.map("],
      ["# nothing"]
    ]
    # Blank for the CLI, not for the launcher, which knows only ASCII blanks.
    @unicode_blank [
      ["\u00A0"],
      ["--", " \u2003"],
      ["--check", "\u00A0"],
      ["--check", "--", " \u2003"]
    ]

    test "W17 the launcher withholds the input exactly from calls without an expression",
         %{tmp_dir: d} do
      File.mkdir!(Path.join(d, "bin"))
      File.write!(Path.join(d, "in"), "data")
      stub = Path.join(d, "bin/elixir")
      File.write!(stub, @greedy_stub)
      File.chmod!(stub, 0o755)
      launcher = Path.join(root(), "libexec/expipe-oneshot")
      env = [{"PATH", Path.join(d, "bin") <> ":/usr/bin:/bin"}, {"LAUNCHER", launcher}]

      wrong =
        for {calls, kind, given} <- [
              {@no_expression, :no_expression, "[]data"},
              {@expression, :expression, "[data]"},
              {@unicode_blank, :no_expression, "[data]"}
            ],
            args <- calls,
            locale <- ["C", utf8_locale()],
            exe <- [~S("$LAUNCHER"), ~S("$LAUNCHER" --one-shot)],
            found = {
              classify(args),
              sh("{ #{exe} \"$@\"; cat; } <in", args, dir: d, env: env, lc_all: locale)
            },
            found != {kind, %{status: 0, out: given, err: ""}},
            do: {args, locale, exe, found}

      assert wrong == []
    end

    # The client and the launcher both know --one-shot. Only the first one of a call is
    # the option; a second one must not get lost between the two.
    test "W17 --one-shot counts once, through the client and the launcher alone", %{tmp_dir: d} do
      File.mkdir!(Path.join(d, "bin"))
      File.write!(Path.join(d, "in"), "data")
      stub = Path.join(d, "bin/elixir")
      # The arguments of the CLI, which are the last ones, and then the input.
      arguments = ~S(for a do [ "$a" = -- ] && break; shift; done; printf '<%s>' "$@")
      File.write!(stub, @greedy_stub <> arguments <> "\n")
      File.chmod!(stub, 0o755)
      launcher = Path.join(root(), "libexec/expipe-oneshot")
      env = [{"PATH", Path.join(d, "bin") <> ":/usr/bin:/bin"}, {"LAUNCHER", launcher}]
      call = &sh("{ #{&1} \"$@\"; cat; } <in", &2, dir: d, env: env)
      lists = @no_expression ++ @expression ++ @unicode_blank ++ [["--runtime", "status"]]

      wrong =
        for args <- lists,
            first <- [["--one-shot"], ["--one-shot", "--one-shot"]],
            alone = call.(~S("$LAUNCHER"), first ++ args),
            client = call.(~S("$L"), first ++ args),
            given = Enum.map_join(["--"] ++ tl(first) ++ args, &"<#{&1}>"),
            client != alone or alone.status != 0 or not String.contains?(alone.out, given) or
              (tl(first) != [] and alone.out != "[]#{given}data"),
            do: {first ++ args, alone, client}

      assert wrong == []
    end

    test "W17 a second --one-shot is an unknown option and leaves the input alone",
         %{tmp_dir: d} do
      File.write!(Path.join(d, "in"), "data")

      for {args, option} <- [
            {["--one-shot", "--one-shot", "lines()"], "--one-shot"},
            {["--one-shot", "--one-shot", "--", "lines()"], "--one-shot"},
            {["--one-shot", "--one-shot", "--help"], "--one-shot"},
            {["--one-shot", "--one-shot"], "--one-shot"},
            {["--one-shot", "--runtime", "status"], "--runtime"},
            {["--one-shot", "--one-shot", "--check", "lines()"], "--one-shot"},
            {["--one-shot", "--check", "--one-shot", "lines()"], "--one-shot"}
          ],
          exe <- [~S("$L"), Path.join(root(), "libexec/expipe-oneshot")] do
        r = sh("{ #{exe} \"$@\"; echo $?; cat; } <in", args, dir: d)
        assert {exe, args, r.out} == {exe, args, "2\ndata"}
        assert r.err =~ ~r/\Aexpipe: unknown option #{option}\nUsage: /
      end
    end

    # What the real CLI does with ARGS, without evaluating anything.
    defp classify(args) do
      {:ok, device} = StringIO.open("")
      io = [stdin: fn -> throw(:input_wanted) end, stdout: device, stderr: device]
      status = Expipe.CLI.run(args, io)
      {_, text} = StringIO.contents(device)
      if status == 0 or text =~ "\nUsage:", do: :no_expression, else: :expression
    catch
      :input_wanted -> :expression
    end

    test "W17 one-shot calls without an expression leave standard input alone", %{tmp_dir: d} do
      File.write!(Path.join(d, "in"), "data")

      for {args, status} <- [
            {["--help"], 0},
            {["--version"], 0},
            {["-x"], 2},
            {["a", "b"], 2},
            {["|>", " "], 2}
          ],
          script <- [
            ~S({ "$L" --one-shot "$@" >/dev/null 2>&1; echo "$?"; cat; } <in),
            ~S(cat in | { "$L" --one-shot "$@" >/dev/null 2>&1; echo "$?"; cat; })
          ] do
        assert sh(script, args, dir: d) == %{status: 0, out: "#{status}\ndata", err: ""}
      end
    end

    test "W17 a directory on stdin matters only to a one-shot call that reads it",
         %{tmp_dir: d} do
      launcher = Path.join(root(), "libexec/expipe-oneshot")

      for exe <- [~S("$LAUNCHER"), ~S("$L" --one-shot)] do
        call = &sh(exe <> ~S( "$@" </), &1, dir: d, env: [{"LAUNCHER", launcher}])
        assert %{status: 0, out: "Usage: expipe" <> _, err: ""} = call.(["--help"])
        assert %{status: 0, out: "expipe " <> _, err: ""} = call.(["--version"])
        assert %{status: 2, out: "", err: "expipe: unknown option -x\n" <> _} = call.(["-x"])
        assert %{status: 2, out: "", err: "expipe: missing EXPRESSION\n" <> _} = call.([])

        assert call.(["lines()"]) == %{
                 status: 1,
                 out: "",
                 err: "expipe: cannot read standard input: illegal operation on a directory\n"
               }
      end
    end

    test "--runtime on the one-shot launcher is a usage error", %{tmp_dir: d} do
      File.ln_s!(Path.join(root(), "libexec/expipe-oneshot"), Path.join(d, "expipe"))

      for command <- ["status", "start", "stop"] do
        assert sh(~s(./expipe --runtime "$1" </dev/null), [command], dir: d) == %{
                 status: 2,
                 out: "",
                 err:
                   "expipe: the resident runtime needs the native client; " <>
                     "this is the one-shot launcher\n"
               }
      end
    end
  end

  describe "launcher hardening" do
    test "no implicit code from the current directory", %{tmp_dir: d} do
      # A planted Elixir module, a planted stdlib replacement, and startup files.
      plant(d, :"Elixir.Planted", "PLANTED_ELIXIR")
      plant(d, :json, "PLANTED_JSON")
      plant(d, :"Elixir.Expipe.Helpers", "PLANTED_HELPERS")
      File.write!(Path.join(d, ".iex.exs"), ~s{File.write!("PLANTED_IEX", "")})
      File.write!(Path.join(d, "mix.exs"), ~s{File.write!("PLANTED_MIX", "")})
      File.write!(Path.join(d, ".erlang"), ~s{file:write_file("PLANTED_ERLANG", "").})
      # HOME is elsewhere: a .erlang in HOME is the user's own configuration.
      home = Path.join(d, "home")
      File.mkdir_p!(home)
      opts = [env: [{"HOME", home}]]

      assert %{status: 1, out: "", err: err} = pipe(d, "", ["Planted.run()"], opts)
      assert err =~ "UndefinedFunctionError"
      assert ok(d, "[1]", "json()", opts) == "[1]\n"
      assert ok(d, "a\n", "lines()", opts) == ~s(["a"]\n)

      assert ok(d, "", ~s{then(fn _ -> Enum.member?(:code.get_path(), ~c".") end)}, opts) ==
               "false\n"

      for sentinel <-
            ~w(PLANTED_ELIXIR PLANTED_JSON PLANTED_HELPERS PLANTED_IEX PLANTED_MIX PLANTED_ERLANG) do
        refute File.exists?(Path.join(d, sentinel)), "#{sentinel} was executed"
      end
    end

    test "the expression runs in the caller's directory with its PWD", %{tmp_dir: d} do
      File.mkdir_p!(Path.join(d, "sub dir"))
      File.write!(Path.join(d, "sub dir/data.txt"), "from file")

      expr = ~S"""
      then(fn _ ->
        {File.read!("data.txt"), File.cwd!() == Path.expand("."), System.get_env("PWD"),
         System.get_env("EXPIPE_CWD"), System.get_env("EXPIPE_PWD")}
      end)
      """

      script = ~S"""
      cd "sub dir" && printf '' | "$L" "$1"
      """

      assert %{status: 0, err: "", out: out} = sh(script, [expr], dir: d)
      {value, _} = Code.eval_string(out)
      physical = d |> Path.join("sub dir") |> physical_path()
      assert {"from file", true, pwd, nil, nil} = value
      assert pwd in [Path.join(d, "sub dir"), physical]
    end

    # The VM decodes such a value as Latin-1 and would write it back as UTF-8.
    test "a PATH that is not UTF-8 reaches child processes unchanged", %{tmp_dir: d} do
      expr = ~S"""
      then(fn _ ->
        {out, 0} = System.cmd("sh", ["-c", "printf %s \"$PATH\" | od -An -v -tx1"])
        out
      end)
      """

      for {entry, hex} <- [{~S"/x\377y", "2f 78 ff 79"}, {~S"/x\303\274y", "2f 78 c3 bc 79"}] do
        script = ~S|PATH=$PATH:$(printf "$2"); export PATH; "$L" "$1" </dev/null|
        assert %{status: 0, err: "", out: out} = sh(script, [expr, entry], dir: d)
        assert out |> String.split() |> Enum.join(" ") |> String.ends_with?(hex)
      end
    end

    test "a deleted working directory: the expression runs in /", %{tmp_dir: d} do
      script = ~S"""
      mkdir gone && cd gone && rmdir ../gone && printf x | "$L" "$1"
      """

      assert %{status: 0, out: "X\n", err: err} = sh(script, ["String.upcase()"], dir: d)
      assert shell_init_only?(err), err

      expr = ~S|then(fn _ -> {File.cwd!(), System.get_env("PWD")} end)|
      assert %{status: 0, out: ~s({"/", "/"}\n), err: err} = sh(script, [expr], dir: d)
      assert shell_init_only?(err), err
    end

    test "missing compiled code exits 127 with a hint", %{tmp_dir: d} do
      assert %{status: 127, out: "", err: err} =
               pipe(d, "", ["lines()"], env: [{"EXPIPE_EBIN", Path.join(d, "nope")}])

      assert err =~ "make build"
    end

    test "missing elixir exits 127 with a hint", %{tmp_dir: d} do
      bin = Path.join(d, "bin")
      File.mkdir_p!(bin)

      for tool <- ~w(cat dirname readlink) do
        File.ln_s!(System.find_executable(tool), Path.join(bin, tool))
      end

      assert %{status: 127, out: "", err: err} = pipe(d, "", ["lines()"], env: [{"PATH", bin}])
      assert err =~ "elixir"
      assert err =~ "PATH"
    end

    test "finds the installed and checkout layouts through a chain of symlinks", %{tmp_dir: d} do
      for {layout, ebin_rel, libexec_rel} <- [
            {"installed", "lib/expipe/ebin", "lib/expipe/libexec"},
            {"checkout", "_build/prod/lib/expipe/ebin", "libexec"}
          ] do
        prefix = Path.join(d, "#{layout} prefix")
        File.mkdir_p!(Path.join(prefix, "bin"))
        File.mkdir_p!(Path.join(prefix, libexec_rel))

        File.cp!(
          Path.join(root(), "libexec/expipe-oneshot"),
          Path.join([prefix, libexec_rel, "expipe-oneshot"])
        )

        # The native client is copied, the symlink of a build without a C
        # compiler is made again.
        case File.read_link(launcher()) do
          {:ok, _} ->
            File.ln_s!("../#{libexec_rel}/expipe-oneshot", Path.join(prefix, "bin/expipe"))

          {:error, _} ->
            File.cp!(launcher(), Path.join(prefix, "bin/expipe"))
        end

        File.mkdir_p!(Path.dirname(Path.join(prefix, ebin_rel)))
        File.ln_s!(ebin(), Path.join(prefix, ebin_rel))

        # relative link -> absolute link -> launcher
        links = Path.join(d, "#{layout}-links")
        File.mkdir_p!(links)
        File.ln_s!(Path.join(prefix, "bin/expipe"), Path.join(links, "abs"))
        File.ln_s!("abs", Path.join(links, "expipe"))

        r =
          sh(~S[printf ab | "$1" "String.upcase()"], [Path.join(links, "expipe")],
            dir: d,
            env: [{"EXPIPE_EBIN", ""}]
          )

        assert r == %{status: 0, err: "", out: "AB\n"}, layout
      end
    end
  end

  defp plant(dir, module, sentinel) do
    forms =
      [
        {:attribute, 1, :module, module},
        {:attribute, 1, :compile, :export_all},
        {:function, 1, :__planted__, 0,
         [
           {:clause, 1, [], [],
            [
              {:call, 1, {:remote, 1, {:atom, 1, :file}, {:atom, 1, :write_file}},
               [{:string, 1, ~c"#{sentinel}"}, {:bin, 1, []}]}
            ]}
         ]}
      ] ++
        for name <- [:run, :decode, :lines, :on_load_marker], arity <- [0, 1, 2, 3] do
          args = for i <- 1..arity//1, do: {:var, 1, :"_A#{i}"}

          {:function, 1, name, arity,
           [{:clause, 1, args, [], [{:call, 1, {:atom, 1, :__planted__}, []}]}]}
        end

    forms = forms ++ [{:attribute, 1, :on_load, {:__planted__, 0}}]
    # on_load must be declared before functions; reorder.
    {attrs, funs} = Enum.split_with(forms, &(elem(&1, 0) == :attribute))
    {:ok, ^module, bin} = :compile.forms(attrs ++ funs, [:binary, :nowarn_unused_function])
    File.write!(Path.join(dir, "#{module}.beam"), bin)
  end

  # /bin/sh itself may report the missing directory once at startup, before
  # the launcher's first line runs: bash (macOS) prints "shell-init: error
  # retrieving current directory: ...", dash (Debian) "sh: 0: getcwd() failed: ...".
  defp shell_init_only?(err) do
    err
    |> String.split("\n", trim: true)
    |> Enum.all?(
      &(&1 =~ ~r/\A(shell-init: error retrieving current directory|sh: 0: getcwd\(\) failed)/)
    )
  end

  # Every line is a bounded "expipe: " diagnostic and no stacktrace frame
  # such as "(elixir 1.18.4) lib/task/supervised.ex:101: ..." appears.
  defp assert_bounded_log(err) do
    assert byte_size(err) < 1_500, "#{byte_size(err)} bytes on stderr"
    lines = String.split(err, "\n", trim: true)
    assert Enum.all?(lines, &String.starts_with?(&1, "expipe: ")), err
    assert Enum.all?(lines, &(String.length(&1) <= 310)), err
    refute err =~ ~r/\((elixir|stdlib|kernel|erts)[ -][\d.]+\)|\w\.(ex|exs|erl):\d+/
    refute err =~ ~r/Function: |Args: /
  end

  # Starts a VM that sleeps, sends it `signal` once it is evaluating and
  # returns its exit status (as the port reports it) and its output. The
  # expression says that it runs by writing a file: a signal during VM boot
  # still gets the VM's default handling (docs/SPEC.md).
  defp signal_running_vm(d, signal) do
    running = Path.join(d, "running")
    refute File.exists?(running)

    port =
      Port.open({:spawn_executable, "/bin/sh"}, [
        :binary,
        :exit_status,
        :eof,
        :stderr_to_stdout,
        cd: d,
        env: [
          {~c"EXPIPE_EBIN", String.to_charlist(ebin())},
          {~c"HOME", String.to_charlist(d)}
        ],
        args: [
          "-c",
          "exec \"$0\" 'then(fn _ -> File.write!(\"running\", \"\"); Process.sleep(60_000) end)' </dev/null",
          launcher()
        ]
      ])

    {:os_pid, pid} = Port.info(port, :os_pid)
    wait_until(fn -> File.exists?(running) end, 60_000)
    kids = children(pid)
    assert kids != []

    started = System.monotonic_time(:millisecond)
    {_, 0} = kill(signal, pid)

    assert_receive {^port, {:exit_status, status}}, 2_000
    elapsed = System.monotonic_time(:millisecond) - started
    output = collect(port)

    assert elapsed < 2_000
    wait_until(fn -> not Enum.any?(kids, &alive?/1) end, 5_000)
    {status, output}
  end

  # Starts a one-shot call whose start is held by something that writes the file
  # `held`, and sends SIGTERM. Returns the status as a shell reports it, the output,
  # and whether the expression ran.
  defp terminate_held(d, env) do
    script = ~S"""
    "$L" --one-shot 'then(fn _ -> File.write!("ran", "") end)' </dev/null >out 2>&1 &
    i=0
    until [ -e held ] || [ $i -ge 600 ]; do sleep 0.1; i=$((i + 1)); done
    kill "$!"
    wait "$!"
    echo "$? $([ -e held ] && echo held)"
    """

    %{out: out} = sh(script, [], dir: d, env: env)
    assert [status, "held"] = String.split(out)

    {String.to_integer(status), File.read!(Path.join(d, "out")),
     File.exists?(Path.join(d, "ran"))}
  end

  # pgrep where available (macOS, most Linux); /proc on minimal Linux images.
  defp children(pid) do
    if System.find_executable("pgrep") do
      case System.cmd("pgrep", ["-P", Integer.to_string(pid)]) do
        {out, 0} -> out |> String.split() |> Enum.map(&String.to_integer/1)
        {_, _} -> []
      end
    else
      for stat <- Path.wildcard("/proc/[0-9]*/stat"),
          {:ok, content} <- [File.read(stat)],
          # Fields after the parenthesized command name: state ppid ...
          [_, ppid | _] <- [content |> String.split(") ") |> List.last() |> String.split()],
          ppid == Integer.to_string(pid),
          do: stat |> Path.dirname() |> Path.basename() |> String.to_integer()
    end
  end

  # The shell builtin, since minimal images have no kill executable.
  defp kill(signal, pid),
    do: System.cmd("/bin/sh", ["-c", ~s(kill "$1" "$2" 2>/dev/null), "sh", signal, "#{pid}"])

  defp alive?(pid), do: match?({_, 0}, kill("-0", pid))

  defp wait_until(fun, timeout) do
    cond do
      fun.() ->
        :ok

      timeout <= 0 ->
        flunk("condition not met in time")

      true ->
        Process.sleep(50)
        wait_until(fun, timeout - 50)
    end
  end

  defp collect(port, acc \\ "") do
    receive do
      {^port, {:data, data}} -> collect(port, acc <> data)
      {^port, :eof} -> Port.close(port) && acc
    after
      5_000 -> flunk("the output was not closed, so far: #{inspect(acc)}")
    end
  end
end
