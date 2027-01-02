defmodule Expipe.RuntimeBuildTest do
  # Several builds of expipe and one session: the native client of each, real VMs.
  # A build is a copy in the layout of `make install`. The cases at the prompt are
  # in test/zsh/runtime.test.zsh.
  use Expipe.RuntimeCase, async: true

  alias Expipe.ProcessCase

  @moduletag :tmp_dir
  @moduletag :native_build
  @moduletag timeout: 180_000

  @other "9.9.9"
  @compiled "_build/prod/lib/expipe/ebin"
  # Which build evaluates, with the input, and a trace of every evaluation.
  @where ~S"""
  then(fn input ->
    File.write!("runs", "x", [:append])
    "#{input} #{:code.which(Expipe.CLI)}"
  end)
  """
  @refused "expipe: one-shot: the runtime refused the request (code 7): it belongs to another build\n"

  setup %{tmp_dir: d} do
    %{tmp_dir: ProcessCase.physical_path(d)}
  end

  defp build(prefix) do
    lib = Path.join(prefix, "lib/expipe")
    for dir <- [Path.join(prefix, "bin"), lib], do: File.mkdir_p!(dir)
    File.cp!(ProcessCase.launcher(), Path.join(prefix, "bin/expipe"))
    File.cp_r!(Path.join(ProcessCase.root(), "libexec"), Path.join(lib, "libexec"))
    File.cp_r!(ProcessCase.ebin(), Path.join(lib, "ebin"))
    prefix
  end

  # The same with other numbers, compiled in a VM of its own.
  defp rebuild(prefix, file, from, to) do
    source = File.read!(Path.join(ProcessCase.root(), file))
    assert [before, rest] = String.split(source, from)
    changed = Path.join(prefix, Path.basename(file))
    File.write!(changed, [before, to, rest])
    ebin = Path.join(prefix, "lib/expipe/ebin")

    assert {_, 0} =
             System.cmd("elixirc", ["-o", ebin, changed],
               env: [{"ERL_LIBS", nil}],
               cd: prefix,
               stderr_to_stdout: true
             )

    prefix
  end

  defp protocol_2(prefix) do
    file = Path.join(prefix, "protocol.ex")
    File.write!(file, protocol_2())
    options = [env: [{"ERL_LIBS", nil}], cd: prefix, stderr_to_stdout: true]
    ebin = Path.join(prefix, "lib/expipe/ebin")
    assert {_, 0} = System.cmd("elixirc", ["-o", ebin, file], options)
    prefix
  end

  defp other_version(prefix) do
    prefix
    |> build()
    |> rebuild(
      "lib/expipe/cli.ex",
      "@version Mix.Project.config()[:version]",
      ~s(@version "#{@other}")
    )
  end

  # The layout of a git checkout.
  defp checkout(dir) do
    File.mkdir_p!(Path.join(dir, "bin"))
    File.cp!(ProcessCase.launcher(), Path.join(dir, "bin/expipe"))
    File.cp_r!(Path.join(ProcessCase.root(), "libexec"), Path.join(dir, "libexec"))
    File.mkdir_p!(Path.join(dir, @compiled))
    File.cp_r!(ProcessCase.ebin(), Path.join(dir, @compiled))
    dir
  end

  defp beam(prefix) do
    compiled = Path.join(prefix, @compiled)
    ebin = if File.dir?(compiled), do: compiled, else: Path.join(prefix, "lib/expipe/ebin")
    Path.join(ebin, "Elixir.Expipe.CLI.beam")
  end

  # `$A` and `$B` are two clients.
  defp sh(c, script, builds, env \\ []) do
    names = for {name, prefix} <- builds, do: {"#{name}", Path.join(prefix, "bin/expipe")}
    env = [{"EXPIPE_EBIN", nil}, {"EXPIPE_SOCKET", c.socket}, {"W", @where}] ++ names ++ env
    ProcessCase.sh(script, [], dir: c.tmp_dir, env: env)
  end

  defp through(c, prefix, env \\ []), do: sh(c, ~S(printf in | "$A" "$W"), [A: prefix], env)
  defp answer(prefix), do: %{status: 0, out: "in #{beam(prefix)}\n", err: ""}

  defp runs(c) do
    file = Path.join(c.tmp_dir, "runs")
    count = byte_size(File.read!(file))
    File.rm!(file)
    count
  end

  # From a warm runtime of `old` to one of `new`.
  defp switch(c, old, new, env \\ []) do
    assert %{"os_pid" => pid, "ebin" => ebin} = status(c.socket)
    assert ebin == Path.dirname(beam(old))
    log = [{"EXPIPE_DEBUG", "1"} | env]
    assert through(c, new, log) == %{answer(new) | err: @refused}
    # Neither the socket nor the lock file is in the way of the next call.
    assert File.ls!(c.dir) == []
    assert gone?(pid)
    assert through(c, new, log) == answer(new)
    assert %{"requests" => "1", "os_pid" => next} = status(c.socket)
    assert through(c, new, log) == answer(new)
    assert %{"requests" => "2", "os_pid" => ^next} = status(c.socket)
    assert runs(c) == 3
  end

  test "W24 two places, the same version: the selected build answers", %{tmp_dir: d} = c do
    [a, b] = for name <- ~w(a b), do: build(Path.join(d, name))
    assert through(c, a) == answer(a)
    assert runs(c) == 1
    switch(c, a, b)
    switch(c, b, a)
  end

  test "W24 two versions, there and back", %{tmp_dir: d} = c do
    a = build(Path.join(d, "a"))
    b = other_version(Path.join(d, "b"))
    version = "expipe #{Expipe.CLI.version()}\n"
    print = fn prefix -> sh(c, ~S("$A" --version </dev/null), A: prefix) end
    assert through(c, a) == answer(a)
    assert runs(c) == 1
    # Each answer is that of the selected build, one-shot and then warm.
    for _ <- 1..2, do: assert(print.(b) == %{status: 0, out: "expipe #{@other}\n", err: ""})
    assert %{"version" => @other} = status(c.socket)
    for _ <- 1..2, do: assert(print.(a) == %{status: 0, out: version, err: ""})
    assert through(c, a) == answer(a)
    assert runs(c) == 1
    switch(c, a, b)
    switch(c, b, a)
  end

  # As Homebrew does it: a new directory behind a stable path. It can keep the old one.
  test "W24 an upgrade behind a stable path", %{tmp_dir: d} = c do
    [old, new] = for v <- ~w(0.1.0 0.1.0_1), do: build(Path.join(d, "Cellar/expipe/#{v}"))
    opt = Path.join(d, "opt/expipe")
    File.mkdir_p!(Path.dirname(opt))
    File.ln_s!(old, opt)
    for _ <- 1..2, do: assert(through(c, opt) == answer(old))
    assert %{"requests" => "2", "os_pid" => pid} = status(c.socket)
    File.rm!(opt)
    File.ln_s!(new, opt)
    for _ <- 1..3, do: assert(through(c, opt) == answer(new))
    assert gone?(pid)
    assert %{"requests" => "2"} = status(c.socket)
    assert runs(c) == 5
  end

  # A package manager can replace equal files by hard links, as Nix does on request.
  test "W24 two builds whose clients are one file", %{tmp_dir: d} = c do
    [a, b] = for name <- ~w(a b), do: build(Path.join(d, name))
    File.rm!(Path.join(b, "bin/expipe"))
    File.ln!(Path.join(a, "bin/expipe"), Path.join(b, "bin/expipe"))
    assert through(c, a) == answer(a)
    assert runs(c) == 1
    switch(c, a, b)
    switch(c, b, a)
  end

  # Two checkouts, each with an `ebin` that leads to the same directory. The launchers
  # take a directory only if the module that they need is in it, so this one, which has
  # FILES, may be of no use. Gives the environment that selects the code of each.
  defp beside_a_useless_directory(d, how, files) do
    useless = Path.join(d, "useless")
    File.mkdir_p!(useless)
    for file <- files, do: File.cp!(Path.join(ProcessCase.ebin(), file), Path.join(useless, file))

    [a, b] =
      for name <- ~w(a b) do
        dir = checkout(Path.join(d, name))
        File.ln_s!(useless, Path.join(dir, "ebin"))
        dir
      end

    if how == :one_client do
      File.rm!(Path.join(b, "bin/expipe"))
      File.ln!(Path.join(a, "bin/expipe"), Path.join(b, "bin/expipe"))
    end

    for dir <- [a, b] do
      env = if how == :libexec, do: [{"EXPIPE_LIBEXEC", Path.join(dir, "libexec")}], else: []
      {dir, env}
    end
  end

  for how <- [:libexec, :one_client] do
    test "W24 a directory that the launchers do not use says nothing about the build: #{how}",
         %{tmp_dir: d} = c do
      [{a, env_a}, {b, env_b}] =
        beside_a_useless_directory(d, unquote(how), ["Elixir.Expipe.Input.beam"])

      assert through(c, a, env_a) == answer(a)
      assert runs(c) == 1
      switch(c, a, b, env_b)
      switch(c, b, a, env_a)
    end
  end

  # `expipe --version` and the expression come from one build, also if only the code
  # differs and the client is the same.
  test "W24 the same client, and its launchers lead to other code", %{tmp_dir: d} = c do
    old = build(Path.join(d, "old"))
    new = other_version(Path.join(d, "new"))
    print = fn prefix -> sh(c, ~S("$A" --version </dev/null), A: prefix).out end

    # An installation whose lib/expipe is a link to one of several versions.
    linked = Path.join(d, "linked")
    File.mkdir_p!(Path.join(linked, "bin"))
    File.mkdir_p!(Path.join(linked, "lib"))
    File.cp!(ProcessCase.launcher(), Path.join(linked, "bin/expipe"))

    # A checkout in which `ebin` appears, which goes before the compiled code.
    tree = checkout(Path.join(d, "tree"))

    for {prefix, link, first, target, second} <- [
          {linked, "lib/expipe", Path.join(old, "lib/expipe"), Path.join(new, "lib/expipe"), new},
          {tree, "ebin", nil, Path.join(new, "lib/expipe/ebin"), new}
        ] do
      link = Path.join(prefix, link)
      if first, do: File.ln_s!(first, link)
      before = if first, do: answer(old), else: answer(tree)
      for _ <- 1..2, do: assert(through(c, prefix) == before)
      assert print.(prefix) == "expipe #{Expipe.CLI.version()}\n"
      assert %{"requests" => "3", "os_pid" => pid} = status(c.socket)
      if first, do: File.rm!(link)
      File.ln_s!(target, link)
      assert through(c, prefix, [{"EXPIPE_DEBUG", "1"}]) == %{answer(second) | err: @refused}
      assert gone?(pid)
      for _ <- 1..2, do: assert(through(c, prefix) == answer(second))
      assert print.(prefix) == "expipe #{@other}\n"
      assert %{"requests" => "3", "version" => @other} = status(c.socket)
      assert runs(c) == 5
      assert sh(c, ~S("$A" --runtime stop), A: prefix).status == 0
    end
  end

  # `cd` in a shell takes `bin/..` for the directory in which the link `bin` is; for the
  # system it is that to which the link leads. A decoy is where the other reading leads.
  test "W24 the directory bin is a link", %{tmp_dir: d} = c do
    [a, decoy] = for name <- ~w(a decoy), do: checkout(Path.join(d, name))
    alone = Path.join(d, "alone")
    File.mkdir_p!(alone)
    File.rm_rf!(Path.join(decoy, "bin"))
    for dir <- [alone, decoy], do: File.ln_s!(Path.join(a, "bin"), Path.join(dir, "bin"))

    for prefix <- [alone, decoy] do
      oneshot = ~S(printf in | "$A" --one-shot "$W")
      assert sh(c, oneshot, A: prefix) == answer(a)
      # The call through the link starts the runtime, and it is that of the checkout.
      for client <- [prefix, a, prefix], do: assert(through(c, client) == answer(a))
      assert %{"requests" => "3", "ebin" => ebin} = status(c.socket)
      assert ebin == Path.dirname(beam(a))
      assert sh(c, ~S("$A" --runtime stop), A: a).status == 0
    end
  end

  for variable <- ["EXPIPE_EBIN", "EXPIPE_LIBEXEC"] do
    test "W24 #{variable} with a link before ..", %{tmp_dir: d} = c do
      [a, b] = for name <- ~w(a b), do: build(Path.join(d, name))
      # From `b` it looks like `b/lib/expipe/...`, but the link leads into `a`.
      File.ln_s!(Path.join(a, "lib/expipe/libexec"), Path.join(b, "lib/expipe/link"))
      name = if unquote(variable) == "EXPIPE_EBIN", do: "ebin", else: "libexec"
      through_link = [{unquote(variable), Path.join(b, "lib/expipe/link/../#{name}")}]
      direct = fn dir -> [{unquote(variable), Path.join(dir, "lib/expipe/#{name}")}] end
      calls = [{through_link, a}, {direct.(a), a}, {through_link, a}]
      for {env, code} <- calls, do: assert(through(c, a, env) == answer(code))
      assert %{"requests" => "3", "os_pid" => pid} = status(c.socket)
      for _ <- 1..2, do: assert(through(c, a, direct.(b)) == answer(b))
      assert gone?(pid)
    end
  end

  test "W24 EXPIPE_EBIN that `cd` would take for the directory before", %{tmp_dir: d} = c do
    [a, b] = for name <- ~w(a b), do: build(Path.join(d, name))
    File.ln_s!(Path.dirname(beam(a)), Path.join(d, "-"))
    env = [{"EXPIPE_EBIN", "-"}, {"OLDPWD", Path.dirname(beam(b))}]
    for _ <- 1..2, do: assert(through(c, b, env) == answer(a))
    assert %{"requests" => "2"} = status(c.socket)
  end

  test "W24 no directory with the code: the runtime is left alone", %{tmp_dir: d} = c do
    a = build(Path.join(d, "a"))
    assert through(c, a) == answer(a)
    %{"os_pid" => pid} = status(c.socket)
    File.mkdir!(Path.join(d, "empty"))
    File.write!(Path.join(d, "file"), "")
    partial = Path.join(d, "partial")
    File.cp_r!(ProcessCase.ebin(), partial)
    File.rm!(Path.join(partial, "Elixir.Expipe.Runtime.beam"))

    for name <- ~w(missing empty file partial) do
      env = [{"EXPIPE_EBIN", Path.join(d, name)}]

      # The one-shot launcher needs less than the runtime.
      if name == "partial" do
        out = "in #{partial}/Elixir.Expipe.CLI.beam\n"
        assert through(c, a, env) == %{status: 0, out: out, err: ""}
      else
        assert %{status: 127, out: "", err: err} = through(c, a, env)
        assert err =~ "compiled code not found in #{Path.join(d, name)}"
      end

      assert %{status: 1, out: ""} = sh(c, ~S("$A" --runtime start), [A: a], env)
    end

    assert through(c, a) == answer(a)
    assert %{"os_pid" => ^pid, "requests" => "2"} = status(c.socket)

    # Nor is a start tried that must fail, after which others would wait for a minute.
    assert sh(c, ~S("$A" --runtime stop), A: a).status == 0
    assert %{status: 127} = through(c, a, [{"EXPIPE_EBIN", Path.join(d, "empty")}])
    assert File.ls!(c.dir) == []
  end

  # The client names the code and then the launcher looks for it. If the two do not
  # agree, whatever the reason, the runtime must not evaluate. Here the launcher is wrong.
  test "W24 a runtime that was started from other code does not serve", %{tmp_dir: d} = c do
    [a, b] = for name <- ~w(a b), do: build(Path.join(d, name))
    launcher = Path.join(a, "lib/expipe/libexec/expipe-runtime")
    right = File.read!(launcher)

    File.write!(launcher, """
    #!/bin/sh
    EXPIPE_EBIN='#{Path.dirname(beam(b))}' exec '#{b}/lib/expipe/libexec/expipe-runtime' "$@"
    """)

    for _ <- 1..3,
        do: assert(through(c, a, [{"EXPIPE_DEBUG", "1"}]) == %{answer(a) | err: @refused})

    assert %{status: 1, err: err} = sh(c, ~S("$A" --runtime start), A: a)
    assert err =~ "cannot start the resident runtime: each new one refuses this client too; "
    assert runs(c) == 3
    # It was no failed start: the next call does not have to wait.
    File.write!(launcher, right)
    for _ <- 1..2, do: assert(through(c, a) == answer(a))
    assert %{"ebin" => ebin} = status(c.socket)
    assert ebin == Path.dirname(beam(a))
  end

  # Each launcher looks for its own module. If that leads them to different directories,
  # there is no one build that a warm and a one-shot call would both use.
  test "W24 launchers that disagree: every call runs one-shot", %{tmp_dir: d} = c do
    reason = "the launchers do not lead to one build of expipe"
    good = build(Path.join(d, "good"))

    for {module, i} <- Enum.with_index(["Elixir.Expipe.Runtime.beam", "Elixir.Expipe.CLI.beam"]) do
      dir = checkout(Path.join(d, "c#{i}"))
      # Complete but for the module of the other launcher.
      File.cp_r!(ProcessCase.ebin(), Path.join(dir, "ebin"))
      File.rm!(Path.join([dir, "ebin", module]))
      oneshot = if i == 0, do: Path.join(dir, "ebin/Elixir.Expipe.CLI.beam"), else: beam(dir)
      result = %{status: 0, out: "in #{oneshot}\n", err: "expipe: one-shot: #{reason}\n"}

      # Also if a runtime is there, which it leaves alone.
      assert through(c, good) == answer(good)
      %{"os_pid" => pid} = status(c.socket)
      for _ <- 1..2, do: assert(through(c, dir, [{"EXPIPE_DEBUG", "1"}]) == result)
      assert %{out: out, status: 0} = sh(c, ~S("$A" --runtime status), A: dir)
      assert out =~ "\nrefuses=incomplete\n"

      failed = %{
        status: 1,
        out: "",
        err: "expipe: cannot start the resident runtime: #{reason}\n"
      }

      assert sh(c, ~S("$A" --runtime start), A: dir) == failed
      assert %{"os_pid" => ^pid, "requests" => "1"} = status(c.socket)
      assert sh(c, ~S("$A" --runtime stop), A: dir).status == 0

      # And without one none is started.
      assert through(c, dir, [{"EXPIPE_DEBUG", "1"}]) == result
      assert sh(c, ~S("$A" --runtime start), A: dir) == failed
      assert File.ls!(c.dir) == []
      assert runs(c) == 4
    end
  end

  test "W24 one build under several names keeps its runtime", %{tmp_dir: d} = c do
    a = build(Path.join(d, "a"))
    File.ln_s!(a, Path.join(d, "link"))
    File.mkdir_p!(Path.join(d, "farm/bin"))
    File.ln_s!(Path.join(a, "bin/expipe"), Path.join(d, "farm/bin/expipe"))
    ebin = Path.dirname(beam(a))
    File.ln_s!(ebin, Path.join(d, "code"))
    File.ln_s!(Path.join(a, "lib/expipe/libexec"), Path.join(d, "launchers"))

    for calls <- [
          [
            {a, []},
            {Path.join(d, "link"), []},
            {Path.join(d, "farm"), []},
            {a, [{"EXPIPE_EBIN", ""}, {"EXPIPE_LIBEXEC", ""}]}
          ],
          # The variables for tests that name the compiled code.
          [
            {a, [{"EXPIPE_EBIN", ebin}]},
            {a, [{"EXPIPE_EBIN", Path.join(d, "code")}]},
            {a, [{"EXPIPE_EBIN", "a/lib/expipe/ebin"}]},
            {a, [{"EXPIPE_LIBEXEC", Path.join(d, "launchers")}]}
          ]
        ] do
      for {prefix, env} <- calls, do: assert(through(c, prefix, env) == answer(a))
      assert %{"requests" => "4", "os_pid" => pid} = status(c.socket)
      assert sh(c, ~S("$A" --runtime stop), A: a).status == 0
      assert gone?(pid)
    end
  end

  test "W24 the refused call leaves its input to the next program", %{tmp_dir: d} = c do
    [a, b] = for name <- ~w(a b), do: build(Path.join(d, name))
    leaves_input(c, a, b)
  end

  defp leaves_input(c, a, b) do
    File.write!(Path.join(c.tmp_dir, "in"), "data")
    script = ~S({ "$B" --help >/dev/null; echo "$?"; cat; } <in)

    for {old, new} <- [{a, b}, {b, a}] do
      for _ <- 1..2, do: assert(through(c, old).status == 0)
      %{"os_pid" => pid} = status(c.socket)
      assert sh(c, script, B: new) == %{status: 0, out: "0\ndata", err: ""}
      assert gone?(pid)
    end
  end

  # The expression reads a FIFO without a writer, which blocks Erlang's file server.
  # A runtime that was told to stop would end after 3 seconds.
  # Writes to the FIFO. If nobody reads it, because the runtime has ended, the writer
  # would wait for good, and with it whoever reads the output of the tests.
  @release ~S"""
  { echo two >gate; : >written; } & w=$!
  n=0; until [ -e written ] || [ $n -ge 100 ]; do n=$((n + 1)); sleep 0.1; done
  kill $w 2>/dev/null; wait $w 2>/dev/null
  """

  defp keeps_running(c, a, b, reason) do
    script = ~S"""
    mkfifo gate
    printf one | "$A" 'then(fn x -> File.write!("began", ""); x <> File.read!("gate") end)' >first 2>&1 & first=$!
    n=0; until [ -e began ] || [ $n -ge 600 ]; do n=$((n + 1)); sleep 0.05; done
    printf in | EXPIPE_DEBUG=1 "$B" "$W"
    sleep 4
    #{release}
    wait $first
    cat first
    """

    script = String.replace(script, "\#{release}", @release)

    assert sh(c, script, A: a, B: b) ==
             %{status: 0, out: "in #{beam(b)}\nonetwo\n", err: reason}

    assert runs(c) == 1
    assert %{"requests" => "1", "busy" => "0", "os_pid" => pid} = status(c.socket)
    # Now it is idle.
    for _ <- 1..2, do: assert(through(c, b) == answer(b))
    assert gone?(pid)
    assert %{"requests" => "1", "ebin" => ebin} = status(c.socket)
    assert ebin == Path.dirname(beam(b))
    assert runs(c) == 2
  end

  test "W24 a runtime of another build finishes its request, however long", %{tmp_dir: d} = c do
    [a, b] = for name <- ~w(a b), do: build(Path.join(d, name))
    keeps_running(c, a, b, @refused)
  end

  # Two checkouts that differ only in the code which their launchers find.
  test "W24 so does one whose client and useless directory are those of the other build",
       %{tmp_dir: d} = c do
    [{a, []}, {b, []}] = beside_a_useless_directory(d, :one_client, [])
    keeps_running(c, a, b, @refused)
    leaves_input(c, a, b)
  end

  test "W24 so does one of another protocol version", %{tmp_dir: d} = c do
    a = build(Path.join(d, "a"))
    b = build(Path.join(d, "b"))
    protocol_2(b)
    pid = start_runtime(c.socket, [{"EXPIPE_EBIN", Path.dirname(beam(b))}])
    assert %{"protocol" => "2"} = status(c.socket)

    # Its request comes from this test, in place of a client of version 2.
    gate = Path.join(d, "gate")
    {_, 0} = System.cmd("mkfifo", [gate])
    {:ok, conn} = connect(c.socket)
    expr = ~S|then(fn x -> x <> File.read!("gate") end)|
    :ok = :gen_tcp.send(conn, request(["--", expr], version: 2, cwd: d))
    {:ok, "A"} = :gen_tcp.recv(conn, 0, 30_000)
    send_input(conn, "one")
    Process.sleep(200)

    assert %{status: 0, err: err, out: out} = through(c, a, [{"EXPIPE_DEBUG", "1"}])
    assert out == answer(a).out
    assert err =~ "(code 1): unsupported protocol version"
    Process.sleep(4_000)
    System.cmd("/bin/sh", ["-c", @release], cd: d)
    assert %{status: 0, out: "onetwo\n"} = result(conn)
    assert alive?(pid)
    for _ <- 1..2, do: assert(through(c, a) == answer(a))
    assert gone?(pid)
    assert %{"requests" => "1", "protocol" => "3"} = status(c.socket)
    assert runs(c) == 3
  end

  test "W24 simultaneous calls after a switch: each runs once, one runtime is left",
       %{tmp_dir: d} = c do
    [a, b] = for name <- ~w(a b), do: build(Path.join(d, name))
    env = [{"EXPIPE_KEEP_LOG", "1"}]
    assert through(c, a, env) == answer(a)

    script = ~S"""
    for i in 1 2 3 4; do printf $i | "$B" "$W" >"out$i" 2>&1 & done
    wait
    cat out?
    """

    for new <- [b, a, b] do
      %{"os_pid" => pid} = status(c.socket)
      expected = for i <- 1..4, into: "", do: "#{i} #{beam(new)}\n"
      assert sh(c, script, [B: new], env) == %{status: 0, out: expected, err: ""}
      assert gone?(pid)
      # One of the four may have started the new runtime already.
      assert through(c, new, env) == answer(new)
      assert %{"os_pid" => next, "ebin" => ebin} = status(c.socket)
      assert {ebin, vms(c.dir)} == {Path.dirname(beam(new)), [next]}
    end

    assert runs(c) == 1 + 3 * 5
  end

  # The VM holds its own warm-up until the file `go` is there.
  test "W24 a call that waits for the warm-up goes before one of another build",
       %{tmp_dir: d} = c do
    script = ~S"""
    [socket, uid, dir] = System.argv()
    Process.flag(:priority, :high)
    until = fn until, look -> look.() || (Process.sleep(1) && until.(until, look)) end
    server = Expipe.Runtime.Server
    spawn(fn -> Expipe.Runtime.main([socket, uid]) end)
    until.(until, fn -> Process.whereis(server) end)
    %{warm_up: monitor} = :sys.get_state(server)
    true = is_reference(monitor)
    {:monitors, monitors} = Process.info(Process.whereis(server), :monitors)
    [warm_up] = for {:process, pid} <- monitors, do: pid
    # Not while it loads a module: a request that needs the same one would wait for it.
    hold = fn hold ->
      true = :erlang.suspend_process(warm_up)
      {:current_stacktrace, stack} = Process.info(warm_up, :current_stacktrace)
      loads? = Enum.any?(stack, &(elem(&1, 0) in [:code, :code_server, :error_handler]))
      if loads?, do: :erlang.resume_process(warm_up) && hold.(hold)
    end

    hold.(hold)
    file = &to_charlist(Path.join(dir, &1))
    :ok = :file.write_file(file.("held"), "", [:raw])
    until.(until, fn -> :sys.get_state(server).waiting != [] end)
    :ok = :file.write_file(file.("waiting"), "", [:raw])
    until.(until, fn -> match?({:ok, _}, :file.read_file_info(file.("go"), [:raw])) end)
    :erlang.resume_process(warm_up)
    Process.sleep(:infinity)
    """

    {uid, 0} = System.cmd("id", ["-u"])
    args = ["-pa", ProcessCase.ebin(), "-e", script, "--", c.socket, String.trim(uid), d]
    # The id ends with the directory of the code.
    code = File.stat!(ProcessCase.ebin())
    code = Enum.map_join([code.major_device, code.inode], "-", &Integer.to_string(&1, 16))
    own_build = "own-" <> String.downcase(code)
    env = [{"EXPIPE_START_BUILD", own_build}, {"EXPIPE_SESSION_PID", System.pid()}]
    vm = Task.async(fn -> System.cmd("elixir", args, env: env, stderr_to_stdout: true) end)
    there? = fn name -> wait(fn -> File.exists?(Path.join(d, name)) end) end

    ask = fn build ->
      {:ok, conn} = connect(c.socket)
      :ok = :gen_tcp.send(conn, request(["--", "String.upcase()"], build: build))
      conn
    end

    assert there?.("held")
    own = ask.(own_build)
    assert there?.("waiting")
    assert {:ok, <<?N, 7, _::binary>>} = :gen_tcp.recv(ask.("other"), 0, 10_000)
    File.write!(Path.join(d, "go"), "")
    assert {:ok, "A"} = :gen_tcp.recv(own, 0, 30_000)
    assert %{status: 0, out: "ABC\n"} = result(own, "abc")
    assert %{"requests" => "1"} = status(c.socket)

    # Now nobody waits.
    assert {:ok, <<?N, 7, _::binary>>} = :gen_tcp.recv(ask.("other"), 0, 10_000)
    assert {_, 0} = Task.await(vm, 10_000)
  end

  test "W24 --runtime start prepares the runtime of the caller, or says that it did not",
       %{tmp_dir: d} = c do
    [a, b] = for name <- ~w(a b), do: build(Path.join(d, name))
    start = fn prefix -> sh(c, ~S("$A" --runtime start), A: prefix) end
    done = %{status: 0, out: "", err: ""}
    assert start.(a) == done
    assert start.(a) == done
    assert %{"os_pid" => first, "ebin" => ebin} = status(c.socket)
    assert ebin == Path.dirname(beam(a))

    # An idle runtime of another build is replaced, and the first call is warm.
    assert start.(b) == done
    assert gone?(first)
    assert %{"os_pid" => second} = status(c.socket)
    assert through(c, b) == answer(b)
    assert %{"os_pid" => ^second, "requests" => "1"} = status(c.socket)

    # One that evaluates is not.
    {:ok, conn} = connect(c.socket)
    %{"build" => id} = status(c.socket)
    :ok = :gen_tcp.send(conn, request(["--", "String.upcase()"], build: id))
    assert {:ok, "A"} = :gen_tcp.recv(conn, 0, 30_000)

    assert start.(a) == %{
             status: 1,
             out: "",
             err:
               "expipe: cannot start the resident runtime: " <>
                 "one of another build is evaluating a call\n"
           }

    assert start.(b) == done
    assert %{status: 0, out: "ABC\n"} = result(conn, "abc")
    assert %{"os_pid" => ^second} = status(c.socket)
  end

  # Whatever the client can learn before a call: another build, and other code on disk.
  test "W24 status and start say what the next call would get", %{tmp_dir: d} = c do
    a = build(Path.join(d, "a"))
    client = Path.join(a, "bin/expipe")
    start = fn -> sh(c, ~S("$A" --runtime start), A: a) end
    done = %{status: 0, out: "", err: ""}
    busy = "expipe: cannot start the resident runtime: "

    says = fn ->
      %{status: 0, out: out} = sh(c, ~S("$A" --runtime status), A: a)

      for line <- String.split(out, "\n", trim: true),
          into: %{},
          do: List.to_tuple(String.split(line, "="))
    end

    # The next call is warm, in the runtime with this process id.
    ready = fn ->
      assert start.() == done
      assert %{"refuses" => "no", "os_pid" => pid} = says.()
      assert through(c, a, [{"EXPIPE_DEBUG", "1"}]) == answer(a)
      assert %{"os_pid" => ^pid} = says.()
      pid
    end

    first = ready.()
    File.chmod!(client, 0o700)
    assert %{"refuses" => "build", "os_pid" => ^first} = says.()
    second = ready.()
    assert gone?(first)

    # The runtime compares times with a resolution of one second.
    change = fn name ->
      Process.sleep(1_100)
      File.write!(Path.join(Path.dirname(beam(a)), name), "")
    end

    change.("one")
    assert %{"refuses" => "code", "os_pid" => ^second} = says.()
    third = ready.()
    assert gone?(second)

    # A runtime that evaluates is ready for this build, but not after a change.
    {:ok, conn} = connect(c.socket)
    :ok = :gen_tcp.send(conn, request(["--", "String.upcase()"], build: says.()["build"]))
    assert {:ok, "A"} = :gen_tcp.recv(conn, 0, 30_000)
    assert start.() == done
    assert %{"refuses" => "no", "busy" => "1"} = says.()
    change.("two")

    assert start.() == %{
             status: 1,
             out: "",
             err: busy <> "one whose code was changed is evaluating a call\n"
           }

    assert %{status: 0, out: "ABC\n"} = result(conn, "abc")
    assert %{"os_pid" => ^third} = says.()
    ready.()
    assert gone?(third)
  end

  # A client of another build looks at the runtime through this proxy. After it was told
  # "idle", and before it learns that, another call begins.
  defp begins_after_the_look(c, script, client, request) do
    d = c.tmp_dir
    test = self()
    path = Path.join(c.dir, "p.sock")
    options = [:binary, packet: 4, active: false, ifaddr: {:local, path}]
    {:ok, listener} = :gen_tcp.listen(0, options)
    File.chmod!(path, 0o600)
    {_, 0} = System.cmd("mkfifo", [Path.join(d, "gate")])

    expr = ~S"""
    then(fn x ->
      File.write!("runs", "x", [:append])
      x <> File.read!("gate")
    end)
    """

    begin = fn ->
      {:ok, conn} = connect(c.socket)
      :ok = :gen_tcp.send(conn, request(["--", expr], [cwd: d] ++ request))
      {:ok, "A"} = :gen_tcp.recv(conn, 0, 30_000)
      send_input(conn, "one")
      true = wait(fn -> File.exists?(Path.join(d, "runs")) end)
      # Now the expression reads from the pipe.
      Process.sleep(100)
      :ok = :gen_tcp.controlling_process(conn, test)
      send(test, {:conn, conn})
    end

    proxy =
      spawn_link(fn ->
        Enum.reduce_while(Stream.cycle([0]), false, fn _, begun ->
          with {:ok, peer} <- :gen_tcp.accept(listener),
               {:ok, frame} <- :gen_tcp.recv(peer, 0) do
            {:ok, own} = connect(c.socket)
            :ok = :gen_tcp.send(own, frame)
            {:ok, reply} = :gen_tcp.recv(own, 0, 10_000)
            look = match?(<<"S", _::binary>>, frame) and not begun
            if look, do: begin.()
            _ = :gen_tcp.send(peer, reply)
            _ = :gen_tcp.shutdown(peer, :write)
            {:cont, begun or look}
          else
            _ -> {:halt, nil}
          end
        end)
      end)

    pid = status(c.socket)["os_pid"]
    result = sh(c, script, [A: client], [{"EXPIPE_SOCKET", path}])
    assert_receive {:conn, conn}, 5_000
    # A runtime that was told to stop would end this call after 3 seconds.
    Process.sleep(4_000)
    System.cmd("/bin/sh", ["-c", @release], cd: d)
    assert %{status: 0, out: "onetwo\n"} = result(conn)
    assert runs(c) == 1
    assert alive?(pid)
    Process.unlink(proxy)
    :gen_tcp.close(listener)
    result
  end

  @begun %{
    status: 1,
    out: "",
    err: "expipe: cannot start the resident runtime: one of another build is evaluating a call\n"
  }

  test "W24 start does not end a call that begins after it has looked", %{tmp_dir: d} = c do
    [a, b] = for name <- ~w(a b), do: build(Path.join(d, name))
    assert sh(c, ~S("$A" --runtime start), A: a).status == 0
    build = [build: status(c.socket)["build"]]
    assert begins_after_the_look(c, ~S("$A" --runtime start), b, build) == @begun
  end

  test "W24 nor one of another protocol version, which does not know that request",
       %{tmp_dir: d} = c do
    a = build(Path.join(d, "a"))
    b = protocol_2(build(Path.join(d, "b")))
    pid = start_runtime(c.socket, [{"EXPIPE_EBIN", Path.dirname(beam(b))}])
    assert begins_after_the_look(c, ~S("$A" --runtime start), a, version: 2) == @begun

    # Now it is idle.
    assert sh(c, ~S("$A" --runtime start), A: a) == %{status: 0, out: "", err: ""}
    assert gone?(pid)
    assert %{"protocol" => "3"} = status(c.socket)
  end

  test "W24 nor does a call that such a runtime refuses", %{tmp_dir: d} = c do
    a = build(Path.join(d, "a"))
    b = protocol_2(build(Path.join(d, "b")))
    start_runtime(c.socket, [{"EXPIPE_EBIN", Path.dirname(beam(b))}])
    # Warm, so that the call begins within the time that the client waits.
    assert %{status: 0} = eval(c.socket, "String.upcase()", "x", version: 2)

    assert %{status: 0, out: "2\n"} =
             begins_after_the_look(c, ~S[printf in | "$A" 'String.length()'], a, version: 2)
  end

  test "W24 0.1.0-rc.1 can divide each line of the status at every =", %{tmp_dir: d} = c do
    for name <- ["p=1", "line\nfeed"] do
      a = build(Path.join(d, name))
      assert through(c, a) == answer(a)
      %{status: 0, out: out} = sh(c, ~S("$A" --runtime status), A: a)

      for line <- String.split(out, "\n", trim: true),
          do: assert([<<_, _::binary>>, <<_, _::binary>>] = String.split(line, "="))

      refute out =~ "ebin="
      assert sh(c, ~S("$A" --runtime stop), A: a).status == 0
    end
  end

  test "W24 two builds in one pipeline", %{tmp_dir: d} = c do
    [a, b] = for name <- ~w(a b), do: build(Path.join(d, name))
    script = ~S(printf in | "$A" "$W" | "$B" "$W")

    for {first, second} <- [{a, b}, {b, a}, {a, b}, {a, b}] do
      assert sh(c, script, A: first, B: second) ==
               %{status: 0, out: "in #{beam(first)}\n #{beam(second)}\n", err: ""}
    end

    assert runs(c) == 8
    assert length(vms(c.dir)) <= 1
  end
end
