defmodule Expipe.RuntimeContextTest do
  # Working directory, environment and output per request, in one and in two
  # sessions, against real daemons.
  use Expipe.RuntimeCase, async: true

  @moduletag :tmp_dir
  @moduletag timeout: 60_000

  @names ~w(ROOTDIR BINDIR EMU PROGNAME ERL_CRASH_DUMP_BYTES)

  # The environment an expression sees, without the protected names.
  defp env_seen(socket, opts) do
    %{status: 0, out: out, err: ""} = eval(socket, "then(fn _ -> System.get_env() end)", "", opts)
    out |> Code.eval_string() |> elem(0) |> Map.drop(@names)
  end

  defp path, do: "PATH=" <> System.get_env("PATH")

  test "working directory: relative paths, changes between requests", %{socket: s, tmp_dir: d} do
    start_runtime(s)

    for name <- ["one", "two words", "drei ä€"] do
      dir = Path.join(d, name)
      File.mkdir!(dir)
      File.write!(Path.join(dir, "data"), "in " <> name)

      assert %{status: 0, out: out} = eval(s, ~s{then(&File.read!/1)}, "data", cwd: dir)
      assert out == "in #{name}\n"

      expr =
        ~s|then(fn _ -> {out, 0} = System.cmd("/bin/pwd", ["-P"]); File.write!("made", out); File.cwd!() end)|

      assert %{status: 0, out: out} = eval(s, expr, "", cwd: dir)
      {real, 0} = System.cmd("/bin/pwd", ["-P"], cd: dir)
      assert File.read!(Path.join(dir, "made")) == real
      assert Path.basename(String.trim_trailing(out)) |> String.normalize(:nfc) == name
    end
  end

  test "a directory that cannot be entered is refused, nothing runs", %{socket: s, tmp_dir: d} do
    pid = start_runtime(s)

    for cwd <- [Path.join(d, "missing"), "", ".", "a\0b"] do
      assert {:refused, 3, _} = open(s, ["--", "lines()"], cwd: cwd)
      assert %{"busy" => "0", "requests" => "0"} = status(s)
    end

    assert %{status: 0, out: "/\n"} = eval(s, "then(fn _ -> File.cwd!() end)")
    assert %{"os_pid" => ^pid} = status(s)
  end

  test "the environment equals the request's, also for child processes", %{socket: s} do
    # Variables of the shell that started the VM are not visible.
    start_runtime(s, [{"FROM_START", "leaked"}])

    vars = %{
      "PATH" => System.get_env("PATH"),
      "EMPTY" => "",
      "MULTI" => "a\nb=c",
      "UTF8" => "ä€😀",
      "ERL_CRASH_DUMP_SECONDS" => "7"
    }

    env = for {name, value} <- vars, do: "#{name}=#{value}"
    assert env_seen(s, env: env) == vars
    assert env_seen(s, env: [path()]) == Map.take(vars, ["PATH"])

    # Entries without a name or value are not variables; the first of two counts.
    odd = ["=C:=x", "NOVALUE", "", "A=1", "A=2", path()]
    assert env_seen(s, env: odd) == %{"PATH" => vars["PATH"], "A" => "1"}

    expr = ~S|then(fn _ -> {out, 0} = System.cmd("env", []); out end)|
    assert %{out: out} = eval(s, expr, "", env: ["ONLY=child ä", path()])
    assert out =~ "ONLY=child ä\n"
    refute out =~ "FROM_START"
    refute out =~ "MULTI"
  end

  test "protected names keep the values of the VM", %{socket: s} do
    start_runtime(s)
    expr = ~s|then(fn _ -> Map.take(System.get_env(), #{inspect(@names)}) end)|
    assert %{out: before} = eval(s, expr)
    assert before =~ ~s("ERL_CRASH_DUMP_BYTES" => "0")
    forged = for name <- @names, do: name <> "=forged"
    assert %{out: ^before} = eval(s, expr, "", env: [path() | forged])
    # Programs still start.
    assert %{status: 0, out: "{\"\", 0}\n"} =
             eval(s, ~s|then(fn _ -> System.cmd("true", []) end)|, "", env: [path() | forged])
  end

  test "what the VM cannot represent goes to the one-shot path", %{socket: s} do
    start_runtime(s)
    assert {:refused, 3, _} = open(s, ["--", "lines()"], env: [<<"RAW=x", 0xFF>>, path()])
    assert {:refused, 3, _} = open(s, ["--", "lines()"], env: ["NUL=a\0b", path()])
    assert {:refused, 3, _} = open(s, ["--", <<"lines()", 0xFF>>])
    assert env_seen(s, env: ["A=1", path()]) |> Map.keys() == ["A", "PATH"]
  end

  test "nothing of a request is left for the next one", %{socket: s, tmp_dir: d} do
    pid = start_runtime(s)

    change = ~S"""
    then(fn _ ->
      System.put_env("SET_BY_EXPRESSION", "1")
      System.delete_env("PATH")
      File.cd!("/usr")
      IO.puts(:stderr, "secret-err")
      :io.setopts(encoding: :latin1)
      :io.setopts(:standard_error, encoding: :latin1)
      IO.puts("secret-out")
      FINISH
    end)
    """

    for finish <- ["1", ~s(raise "secret-error"), "exit(:secret)"] do
      expr = String.replace(change, "FINISH", finish)
      opts = [cwd: d, env: ["ONE=secret-env", path()]]
      assert %{status: status, err: "secret-err\n" <> _} = eval(s, expr, "secret-in", opts)
      assert status == if(finish == "1", do: 0, else: 1)

      refute inspect(status(s)) =~ "secret"
      assert env_seen(s, env: ["TWO=2", path()]) |> Map.keys() == ["PATH", "TWO"]

      assert %{status: 0, out: "/\n", err: ""} = eval(s, "then(fn _ -> File.cwd!() end)")
      expr = ~s|then(fn _ -> IO.puts(:stderr, "€"); IO.puts("€"); System.argv() end)|
      assert %{status: 0, out: "€\n" <> rest, err: "€\n"} = eval(s, expr)
      refute rest =~ "secret"
    end

    assert %{"os_pid" => ^pid} = status(s)
  end

  test "a module defined by an expression is gone afterwards", %{socket: s} do
    pid = start_runtime(s)
    expr = "then(fn _ -> defmodule(Defined, do: def(f, do: 1)); Defined.f() end)"

    for _ <- 1..3 do
      assert %{status: 0, out: "1\n", err: ""} = eval(s, expr)
      expr = "then(fn _ -> Code.ensure_loaded?(Defined) end)"
      assert %{status: 0, out: "false\n"} = eval(s, expr)
    end

    # Within one evaluation the warning is as useful as in a fresh VM.
    twice = "then(fn _ -> defmodule(D, do: nil); defmodule(D, do: nil); 1 end)"
    assert %{status: 0, err: err} = eval(s, twice)
    assert err =~ "redefining module D"
    assert %{"os_pid" => ^pid} = status(s)
  end

  test "code is never loaded from the request's directory", %{socket: s, tmp_dir: d} do
    [{module, beam}] = Code.compile_string("defmodule PlantedByTest do\n def f, do: 1\nend")
    :code.purge(module)
    :code.delete(module)
    File.write!(Path.join(d, "Elixir.PlantedByTest.beam"), beam)

    # Relative entries in ERL_LIBS end up in the code path.
    start_runtime(s, [{"ERL_LIBS", "."}])
    expr = "then(fn _ -> {Code.ensure_loaded?(PlantedByTest), ~c\".\" in :code.get_path()} end)"
    assert %{status: 0, out: "{false, false}\n"} = eval(s, expr, "", cwd: d)
  end

  test "two sessions at the same time see only their own context", %{dir: dir, tmp_dir: d} do
    sessions =
      for name <- ["a", "b"] do
        socket = Path.join(dir, name <> ".sock")
        pid = start_runtime(socket)
        cwd = Path.join(d, name)
        File.mkdir!(cwd)
        File.write!(Path.join(cwd, "same-name"), "file of #{name}")
        env = ["MARK=env of #{name}", "ONLY_#{String.upcase(name)}=1", path()]
        %{name: name, socket: socket, pid: pid, opts: [cwd: cwd, env: env]}
      end

    assert sessions |> Enum.map(& &1.pid) |> Enum.uniq() |> length() == 2

    expr = ~S"""
    then(fn input ->
      IO.puts(:stderr, "err " <> input)
      Process.sleep(20)
      only = for {"ONLY_" <> _ = name, _} <- System.get_env(), do: name
      IO.puts(File.read!("same-name") <> ", " <> System.get_env("MARK") <> ", " <> hd(only) <> ", #{length(only)}")
      FINISH
    end)
    """

    run = fn %{name: name} = session, i ->
      {finish, status, last, diag} =
        if rem(i, 2) == 0,
          do: {"File.write!(\"out\", input)", 0, ":ok\n", ""},
          else: {"raise \"boom \" <> input", 1, "", "expipe: ** (RuntimeError) boom in #{name}\n"}

      expr = String.replace(expr, "FINISH", finish)
      result = eval(session.socket, expr, "in #{name}", session.opts)

      assert Map.delete(result, :frames) == %{
               status: status,
               out: "file of #{name}, env of #{name}, ONLY_#{String.upcase(name)}, 1\n" <> last,
               err: "err in #{name}\n" <> diag
             }
    end

    sessions
    |> Enum.map(fn session -> Task.async(fn -> Enum.each(1..20, &run.(session, &1)) end) end)
    |> Task.await_many(30_000)

    for %{name: name, socket: socket, pid: pid, opts: opts} <- sessions do
      assert %{"os_pid" => ^pid, "requests" => "20"} = status(socket)
      assert File.read!(Path.join(opts[:cwd], "out")) == "in #{name}"
    end

    # Ending one session leaves the other alone.
    [a, b] = sessions
    terminate(a.socket)
    assert gone?(a.pid)
    assert %{status: 0} = eval(b.socket, "lines()")
  end
end
