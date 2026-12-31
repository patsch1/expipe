defmodule Expipe.ClientRuntimeTest do
  # The real client (bin/expipe) and the real runtime together, where no
  # terminal is needed. The cases at the prompt are in
  # test/zsh/runtime.test.zsh; both use the W series.
  use Expipe.RuntimeCase, async: true

  import Expipe.ParityCases

  alias Expipe.{Diagnostics, ProcessCase}

  @moduletag :tmp_dir
  @moduletag :native_build
  @moduletag timeout: 180_000

  test "W01 --one-shot and warm calls give the same stdout, stderr and status",
       %{socket: s, tmp_dir: d} do
    cases = command_cases()

    one_shot =
      cases
      |> Task.async_stream(
        fn {args, input} ->
          ProcessCase.pipe(d, input(input), ["--one-shot" | args], env: [{"EXPIPE_SOCKET", s}])
        end,
        timeout: 60_000,
        max_concurrency: 4
      )
      |> Enum.map(fn {:ok, result} -> normalize(result) end)

    # --one-shot has not started one.
    refute File.exists?(s)
    pid = start_runtime(s)

    for {{args, input}, expected} <- Enum.zip(cases, one_shot) do
      warm = ProcessCase.pipe(d, input(input), args, env: [{"EXPIPE_SOCKET", s}])
      assert {args, normalize(warm)} == {args, expected}
    end

    requests = Integer.to_string(length(cases))
    assert %{"os_pid" => ^pid, "requests" => ^requests} = status(s)
  end

  test "W04 the first call starts the runtime and uses it", %{socket: s, dir: dir, tmp_dir: d} do
    opts = [env: [{"EXPIPE_SOCKET", s}]]

    assert %{status: 0, out: "ABC\n", err: ""} =
             ProcessCase.pipe(d, "abc", ["String.upcase()"], opts)

    assert %{"requests" => "1", "os_pid" => pid} = status(s)
    assert Bitwise.band(File.lstat!(dir).mode, 0o777) == 0o700

    # Calls at the same time get right results, whoever has the slot.
    script = ~S"""
    for i in 1 2 3 4 5 6; do printf "$i" | "$L" 'then(&(&1 <> &1))' >"out$i" & done
    wait
    cat out?
    """

    assert ProcessCase.sh(script, [], [dir: d] ++ opts).out == "11\n22\n33\n44\n55\n66\n"

    assert %{status: 0} = ProcessCase.sh(~S("$L" --runtime stop), [], [dir: d] ++ opts)
    assert gone?(pid)
    assert File.ls!(dir) == []
  end

  # The environment for `env_seen/4`, apart from the variables of the test.
  defp base_env(s, d) do
    %{
      "PATH" => plain_path(Path.join(d, "tools")),
      "HOME" => d,
      "LC_ALL" => "C",
      "EXPIPE_EBIN" => ProcessCase.ebin(),
      "EXPIPE_START_TIMEOUT" => ProcessCase.start_timeout(),
      "EXPIPE_SOCKET" => s
    }
  end

  defp assert_env_of_the_caller(s, d, env) do
    env = Map.merge(base_env(s, d), env)
    seen = Map.put(env, "PWD", d)

    for args <- [["--one-shot"], []] do
      {own, child} = env_seen(ProcessCase.launcher(), args, d, env)
      assert {args, own} == {args, seen}
      assert {args, child} == {args, seen}
    end
  end

  test "one-shot and warm calls see the caller's environment, call by call",
       %{socket: s, tmp_dir: d} do
    d = ProcessCase.physical_path(d)
    pid = start_runtime(s)

    # The value of one call is not there in the next.
    for value <- env_values() do
      env = if value, do: %{"EXPIPE_PATH" => value}, else: %{}
      assert_env_of_the_caller(s, d, env)
    end

    requests = Integer.to_string(length(env_values()))
    assert %{"os_pid" => ^pid, "requests" => ^requests} = status(s)
  end

  # sh exports a variable again, with the new value, when a script assigns to
  # one that it got from its environment. The names come from the launcher, so
  # that a new variable there cannot be forgotten; the others are those of the
  # scripts `elixir` and `erl`.
  test "variables with the names that the launchers use reach the expression",
       %{socket: s, tmp_dir: d} do
    d = ProcessCase.physical_path(d)
    start_runtime(s)
    source = File.read!(Path.join(ProcessCase.root(), "libexec/expipe-oneshot"))

    launcher =
      for [_, name] <- Regex.scan(~r/^[^#'\n]*?\b([A-Za-z_]\w*)=/m, source),
          not String.starts_with?(name, "__EXPIPE_"),
          name not in ["PATH", "ERL_CRASH_DUMP_SECONDS"],
          do: name

    assert "ebin" in launcher and "elixir_path" in launcher
    others = ~w(EXPIPE_CWD EXPIPE_PWD MODE ERL ERL_EXEC ELIXIR_VERSION SELF SCRIPT_PATH ERTS_BIN)
    others = others ++ ~w(I E S C LENGTH VAL DIR CANDIDATE)

    env = for name <- Enum.uniq(launcher ++ others), into: %{}, do: {name, "the caller's"}
    assert_env_of_the_caller(s, d, env)
  end

  # bash as /bin/sh drops the variable before the launcher can read it, but the
  # directory changes of the launcher must not show either.
  test "OLDPWD is the caller's or missing in a one-shot call, and the caller's in a warm one",
       %{socket: s, tmp_dir: d} do
    d = ProcessCase.physical_path(d)
    start_runtime(s)
    env = Map.put(base_env(s, d), "OLDPWD", "/")
    {own, child} = env_seen(ProcessCase.launcher(), ["--one-shot"], d, env)
    assert {own["OLDPWD"], child["OLDPWD"]} in [{"/", "/"}, {nil, nil}]
    {own, child} = env_seen(ProcessCase.launcher(), [], d, env)
    assert {own["OLDPWD"], child["OLDPWD"]} == {"/", "/"}
  end

  # A command substitution in the launcher would drop the line feed: the
  # expression would run in the sibling directory, or in / if there is none.
  test "a working directory whose name ends in a line feed", %{socket: s, tmp_dir: d} do
    d = ProcessCase.physical_path(d)
    start_runtime(s)
    File.mkdir_p!(Path.join(d, "both"))
    File.write!(Path.join(d, "both/f"), "wrong")

    expr = ~S"""
    then(fn _ ->
      {child, 0} = System.cmd("/bin/pwd", ["-P"])
      IO.write(inspect({File.cwd!(), System.get_env("PWD"), child, File.read!("f")}, limit: :infinity))
      ""
    end)
    """

    for name <- ["both\n", "alone\n", "two\n\n"], args <- [["--one-shot"], []] do
      dir = Path.join(d, name)
      File.mkdir_p!(dir)
      File.write!(Path.join(dir, "f"), "right")

      result =
        ProcessCase.sh(~S("$L" "$@" </dev/null), args ++ [expr],
          dir: dir,
          env: [{"EXPIPE_SOCKET", s}]
        )

      expected = inspect({dir, dir, dir <> "\n", "right"}) <> "\n"
      assert {name, args, result} == {name, args, %{status: 0, out: expected, err: ""}}
    end

    assert %{"requests" => "3"} = status(s)
  end

  # bash, as /bin/sh, takes its options from an exported SHELLOPTS and writes
  # every change back, so that the options of the launchers would reach the
  # script `elixir`, and those of both the expression.
  test "an exported SHELLOPTS breaks no call and reaches the expression",
       %{dir: dir, tmp_dir: d} do
    d = ProcessCase.physical_path(d)
    one_shot = Path.join(ProcessCase.root(), "libexec/expipe-oneshot")

    for {options, n} <-
          Enum.with_index([
            "braceexpand:hashall:interactive-comments",
            "braceexpand:errexit:hashall:interactive-comments:noglob:nounset"
          ]) do
      # The warm call starts the runtime, with the same environment.
      s = Path.join(dir, "#{n}.sock")
      env = Map.put(base_env(s, d), "SHELLOPTS", options)
      seen = Map.put(env, "PWD", d)

      assert {options, env_seen(ProcessCase.launcher(), [], d, env)} == {options, {seen, seen}}
      assert %{"requests" => "1"} = status(s)

      for {cli, args} <- [{ProcessCase.launcher(), ["--one-shot"]}, {one_shot, []}] do
        {own, child} = env_seen(cli, args, d, env)
        assert own == child
        assert {options, Map.delete(own, "SHELLOPTS")} == {options, Map.delete(seen, "SHELLOPTS")}
        # bash adds this one by itself when it runs as sh.
        assert String.split(own["SHELLOPTS"], ":") -- ["posix"] == String.split(options, ":")
      end
    end
  end

  # env(1) sets the option for the CLI only: bash 3.2 of macOS loses it and prints
  # "SHELLOPTS: readonly variable" when one script starts another, also when
  # `elixir` is called alone. So stderr does not count here.
  test "with allexport in SHELLOPTS the launcher's variables stay out of the expression",
       %{tmp_dir: d} do
    names = "~w(self base ebin fix user_cwd elixir_path)"
    expr = "then(fn _ -> System.get_env() |> Map.take(#{names}) end)"
    script = ~S(exec env SHELLOPTS=allexport:hashall "$L" --one-shot "$1" </dev/null)
    assert %{status: 0, out: "%{}\n"} = ProcessCase.sh(script, [expr], dir: d)
  end

  # `cat` shows what is left at the offset that the call has left behind.
  for {name, status, calls} <- [
        {"--help", 0, [["--help"]]},
        {"--version", 0, [["--version"]]},
        {"wrong arguments", 2, [[], ["-x"], ["a", "b"], ["|>", " "]]},
        {"a syntax error", 2, [["Enum.map("], ["|>", "lines(); lines()"]]}
      ] do
    @status status
    @calls calls
    test "W17 #{name}: a file, a pipe and a silent producer are left alone",
         %{socket: s, tmp_dir: d} do
      start_runtime(s)
      opts = [dir: d, env: [{"EXPIPE_SOCKET", s}]]
      File.write!(Path.join(d, "in"), "data")
      {_, 0} = System.cmd("mkfifo", [Path.join(d, "f")])

      scripts = [
        file: ~S({ "$L" "$@" >/dev/null 2>&1; echo "$?"; cat; } <in),
        pipe: ~S(cat in | { "$L" "$@" >/dev/null 2>&1; echo "$?"; cat; }),
        # Nothing is written while the call runs. The script itself holds the
        # other end, so that no process is left.
        silent: ~S"""
        exec 3<>f; "$L" "$@" <&3 >/dev/null 2>&1; echo "$?"
        echo data >&3; read -r l <&3; printf %s "$l"
        """
      ]

      results =
        for args <- @calls, {kind, script} <- scripts, _ <- 1..10 do
          {args, kind, ProcessCase.sh(script, args, opts)}
        end

      expected = %{status: 0, out: "#{@status}\ndata", err: ""}
      wrong = for {args, kind, result} <- results, result != expected, do: {args, kind, result}
      assert Enum.frequencies(wrong) == %{}

      requests = Integer.to_string(length(results))
      assert %{"requests" => ^requests} = status(s)
    end
  end

  # On macOS poll(2) does not tell that the writers of a named pipe have gone.
  test "W17 the input ends with the last writer of a named pipe", %{socket: s, tmp_dir: d} do
    start_runtime(s)

    writers = [
      {"ABC", "printf abc >f"},
      {"ABC", "exec 3>f; printf abc >&3; sleep 0.3; exec 3>&-"},
      {"ABC", "exec 3>f; for x in a b c; do printf $x >f; sleep 0.02; done; exec 3>&-"},
      {"", ": >f"}
    ]

    # In the second one the writer has gone before the client starts.
    calls = [
      ~S("$L" "$2" <f),
      ~S(exec 4<f; until [ -e gone ]; do sleep 0.01; done; "$L" "$2" <&4)
    ]

    results =
      for {expected, writer} <- writers, call <- calls, _ <- 1..3 do
        # A client that hangs ends with its runtime, so nothing waits for it here.
        script = """
        rm -f f out gone; mkfifo f
        sh -c "$1" & w=$!
        { #{call} >new 2>&1; mv new out; } >/dev/null 2>&1 &
        wait "$w"; : >gone
        n=0; until [ -e out ] || [ $n -ge 250 ]; do n=$((n + 1)); sleep 0.02; done
        cat out 2>/dev/null || echo hangs
        """

        got =
          ProcessCase.sh(script, [writer, "String.upcase()"], dir: d, env: [{"EXPIPE_SOCKET", s}])

        expected = if expected == "", do: "\n", else: expected <> "\n"
        {writer, call, got == %{status: 0, out: expected, err: ""}, got}
      end

    assert for({_, _, false, _} = wrong <- results, do: wrong) == []
    assert status(s)["requests"] == "24"
  end

  test "W17 a directory on stdin matters only to a call that reads it",
       %{socket: s, tmp_dir: d} do
    start_runtime(s)
    call = &ProcessCase.sh(~S("$L" "$@" </), &1, dir: d, env: [{"EXPIPE_SOCKET", s}])

    assert %{status: 0, out: "Usage: expipe" <> _, err: ""} = call.(["--help"])
    assert %{status: 0, out: "expipe " <> _, err: ""} = call.(["--version"])
    assert %{status: 2, out: "", err: "expipe: unknown option -x\n" <> _} = call.(["-x"])

    assert call.(["lines()"]) == %{
             status: 1,
             out: "",
             err: "expipe: cannot read standard input: illegal operation on a directory\n"
           }
  end

  # `cat | wc -c`: on its own, `wc` may take the size of the file.
  test "W17 a syntax error with a large input consumes none of it", %{socket: s, tmp_dir: d} do
    start_runtime(s)
    opts = [dir: d, env: [{"EXPIPE_SOCKET", s}]]
    File.write!(Path.join(d, "big"), :binary.copy("x", 8_000_000))

    for script <- [
          ~S({ "$L" 'Enum.map(' 2>/dev/null; echo "$?"; cat | wc -c; } <big),
          ~S(cat big | { "$L" 'Enum.map(' 2>/dev/null; echo "$?"; cat | wc -c; })
        ] do
      assert %{status: 0, err: "", out: out} = ProcessCase.sh(script, [], opts)
      assert String.split(out) == ["2", "8000000"]
    end

    assert %{"requests" => "2"} = status(s)
  end

  test "W17 an evaluation reads its input once and to the end", %{socket: s, tmp_dir: d} do
    start_runtime(s)
    opts = [dir: d, env: [{"EXPIPE_SOCKET", s}]]
    File.write!(Path.join(d, "big"), :binary.copy("0123456789", 500_000))

    expr =
      ~S|then(&{byte_size(&1), :erlang.md5(&1) == :erlang.md5(:binary.copy("0123456789", 500_000))})|

    # The next call on the same descriptor finds the end of the input.
    for script <- [
          ~S({ "$L" "$1"; cat; "$L" "$2"; } <big),
          ~S(cat big | { "$L" "$1"; cat; "$L" "$2"; })
        ] do
      assert ProcessCase.sh(script, [expr, "byte_size()"], opts) ==
               %{status: 0, out: "{5000000, true}\n0\n", err: ""}
    end

    assert %{"requests" => "4"} = status(s)
  end

  # The client and the runtime of another version are these with another number
  # in them, here the previous one: version 2 did not know the build.
  test "W16 client of version 2, runtime of version 3: one-shot, and the runtime is replaced",
       %{socket: s, tmp_dir: d} do
    source = File.read!(Path.join(ProcessCase.root(), "client/expipe.c"))
    assert [before, rest] = String.split(source, "PROTOCOL = 3,")
    other = Path.join(d, "expipe-other")
    File.write!(other <> ".c", [before, "PROTOCOL = 2,", rest])
    [cc | cc_args] = System.get_env("CC", "cc") |> String.split()
    assert {_, 0} = System.cmd(cc, cc_args ++ ["-std=c99", "-o", other, other <> ".c"])

    mismatch(s, d, start_runtime(s), other, "supported: 3")
  end

  test "W16 client of version 3, runtime of version 2: one-shot, and the runtime is replaced",
       %{socket: s, tmp_dir: d} do
    source = File.read!(Path.join(ProcessCase.root(), "lib/expipe/runtime/protocol.ex"))
    assert [before, rest] = String.split(source, "@version 3\n")
    ebin = Path.join(d, "ebin")
    File.cp_r!(ProcessCase.ebin(), ebin)
    file = Path.join(d, "protocol.ex")
    File.write!(file, [before, "@version 2\n", rest])

    # In a VM of its own: this one keeps its module.
    assert {_, 0} =
             System.cmd("elixirc", ["-o", ebin, file], env: [{"ERL_LIBS", nil}], cd: d)

    old = start_runtime(s, [{"EXPIPE_EBIN", ebin}])
    assert %{"protocol" => "2"} = status(s)
    mismatch(s, d, old, ProcessCase.launcher(), "supported: 2")
  end

  defp mismatch(s, d, old, client, message) do
    env = [
      {"EXPIPE_SOCKET", s},
      {"EXPIPE_LIBEXEC", Path.join(ProcessCase.root(), "libexec")},
      {"EXPIPE_DEBUG", "1"}
    ]

    # The input is untouched when one-shot takes over, and is evaluated once.
    expr = ~S|tap(&File.write!("runs", &1 <> "\n", [:append]))|

    assert %{status: 0, out: "abc\n", err: err} =
             ProcessCase.pipe(d, "abc", [expr], env: [{"L", client} | env])

    assert err ==
             "expipe: one-shot: the runtime refused the request (code 1): " <>
               "unsupported protocol version; #{message}\n"

    assert File.read!(Path.join(d, "runs")) == "abc\n"
    assert gone?(old)
    # It has removed its files, so nothing of it is in the way of the next one.
    dir = Path.dirname(s)
    assert File.ls!(dir) == []

    # The next call, here of the matching version, starts a new runtime. A correct
    # result alone could come from one-shot; with EXPIPE_DEBUG that writes a notice.
    upcase = fn env -> ProcessCase.pipe(d, "abc", ["String.upcase()"], env: env) end
    {us, result} = :timer.tc(fn -> upcase.([{"EXPIPE_KEEP_LOG", "1"} | env]) end)

    Diagnostics.note(
      "the call that starts the new runtime took #{div(us, 1000)} ms, " <>
        "EXPIPE_START_TIMEOUT was #{ProcessCase.start_timeout()} s"
    )

    assert %{status: 0, out: "ABC\n", err: ""} = result
    assert %{"requests" => "1", "os_pid" => new, "protocol" => "3"} = status(s)
    assert new != old

    # And it stays: the call after that is warm.
    assert %{status: 0, out: "ABC\n", err: ""} = upcase.(env)
    assert %{"requests" => "2", "os_pid" => ^new} = status(s)

    assert ProcessCase.sh(~S("$L" --runtime stop), [], dir: d, env: env) ==
             %{status: 0, out: "", err: ""}

    assert gone?(new)
    # No socket, lock file or marker of a failed start, and only one VM was started.
    assert File.ls!(dir) == [Path.basename(s) <> ".log"]
    assert vms(dir) == []

    assert Regex.scan(~r/os_pid=(\d+) event=(\S+) reason=(\S+)\n/, File.read!(s <> ".log"),
             capture: :all_but_first
           ) == [[new, "started", "none"], [new, "stopped", "terminated"]]
  end
end
