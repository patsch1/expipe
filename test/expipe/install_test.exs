defmodule Expipe.InstallTest do
  # `make build` without a C compiler, `make install` and `make uninstall`
  # into a temporary prefix. The installed
  # CLI must run on its own: from another directory, through a symlink and
  # without EXPIPE_EBIN. Needs `make`; builds the prod code if necessary.
  use ExUnit.Case, async: true

  import Expipe.ParityCases, only: [env_seen: 4, env_values: 0, plain_path: 1]

  @moduletag :install
  @moduletag :tmp_dir
  @moduletag timeout: 300_000

  @root Path.expand("../..", __DIR__)
  @version Mix.Project.config()[:version]

  defp make(args, home, root \\ @root) do
    {out, status} = try_make(args, home, root)
    assert status == 0, "make #{Enum.join(args, " ")} failed:\n#{out}"
    out
  end

  defp try_make(args, home, root \\ @root, extra_env \\ []) do
    # A clean environment for the child: no test-build override, no MIX_ENV
    # inherited from `mix test`.
    env = [{"HOME", home}, {"EXPIPE_EBIN", nil}, {"MIX_ENV", nil}, {"MIX_BUILD_PATH", nil}]
    # In a copy of the checkout the test decides how bin/expipe is built.
    env = if root == @root, do: env, else: [{"EXPIPE_NATIVE", nil} | env]
    System.cmd("make", ["-C", root | args], env: env ++ extra_env, stderr_to_stdout: true)
  end

  # The output of a call, with stderr, in a shell with this PATH.
  defp call(cli, args, dir, path \\ System.get_env("PATH")) do
    env = [{"HOME", dir}, {"EXPIPE_EBIN", nil}, {"LC_ALL", "C"}, {"PATH", path}]
    script = ~S(printf ab | "$0" "$@" 2>&1)
    System.cmd("/bin/sh", ["-c", script, cli | args], cd: dir, env: env)
  end

  defp checkout(tmp) do
    copy = Path.join(tmp, "checkout")
    File.mkdir_p!(copy)

    for name <- ~w(LICENSE Makefile mix.exs lib client libexec scripts expipe.plugin.zsh) do
      File.cp_r!(Path.join(@root, name), Path.join(copy, name))
    end

    copy
  end

  defp sh(script, args, dir) do
    env = [{"HOME", dir}, {"EXPIPE_EBIN", nil}, {"LC_ALL", "C"}]
    System.cmd("/bin/sh", ["-c", script, "sh" | args], cd: dir, env: env)
  end

  defp files_under(dir) do
    Path.wildcard(Path.join(dir, "**"), match_dot: true) |> Enum.reject(&File.dir?/1)
  end

  test "install, run from elsewhere and through a symlink, uninstall", %{tmp_dir: tmp} do
    # A space in the prefix catches unquoted paths in the Makefile and launcher.
    prefix = Path.join(tmp, "pre fix")
    elsewhere = Path.join(tmp, "elsewhere")
    File.mkdir_p!(elsewhere)

    out = make(["install", "PREFIX=#{prefix}"], tmp)
    assert out =~ "source '#{prefix}/share/expipe/expipe.plugin.zsh'"

    cli = Path.join(prefix, "bin/expipe")
    ebin = Path.join(prefix, "lib/expipe/ebin")
    libexec = Path.join(prefix, "lib/expipe/libexec")
    assert File.regular?(cli)
    assert Bitwise.band(File.stat!(cli).mode, 0o111) != 0
    assert File.regular?(Path.join(ebin, "Elixir.Expipe.CLI.beam"))
    assert File.regular?(Path.join(ebin, "expipe.app"))
    assert File.regular?(Path.join(prefix, "share/expipe/expipe.plugin.zsh"))
    license = File.read!(Path.join(@root, "LICENSE"))
    assert license =~ "MIT License"
    assert File.read!(Path.join(prefix, "share/expipe/LICENSE")) == license

    for name <- ["expipe-oneshot", "expipe-runtime"] do
      assert Bitwise.band(File.stat!(Path.join(libexec, name)).mode, 0o111) != 0
    end

    assert Enum.all?(
             files_under(prefix),
             &String.starts_with?(&1, [
               cli,
               ebin <> "/",
               libexec <> "/",
               prefix <> "/share/expipe/"
             ])
           )

    link = Path.join(elsewhere, "expipe-link")
    File.ln_s!(cli, link)

    for exe <- [cli, link] do
      script = ~S[printf 'a\nb\na\n' | "$1" 'lines() |> Enum.uniq() |> Enum.join(",")']
      assert sh(script, [exe], elsewhere) == {"a,b\n", 0}
      assert sh(~S["$1" --version </dev/null], [exe], elsewhere) == {"expipe #{@version}\n", 0}
    end

    # The checkout's own build is not involved: the installed copy keeps
    # working when the checkout layout is not next to it.
    assert {_, 0} = sh(~S["$1" -- 'byte_size()' </dev/null], [cli], elsewhere)

    make(["uninstall", "PREFIX=#{prefix}"], tmp)
    assert files_under(prefix) == []
    refute File.exists?(Path.join(prefix, "lib/expipe"))
    refute File.exists?(Path.join(prefix, "share/expipe"))
    # The symlink outside the prefix is the test's own and now dangles.
    assert {:ok, _} = File.read_link(link)
    refute File.exists?(link)
  end

  test "DESTDIR stages exactly the expected files under the prefix", %{tmp_dir: tmp} do
    destdir = Path.join(tmp, "stage")
    make(["install", "DESTDIR=#{destdir}", "PREFIX=/opt/expipe-test"], tmp)
    root = Path.join(destdir, "opt/expipe-test")

    built = Path.join(@root, "_build/prod/lib/expipe/ebin") |> File.ls!()

    expected =
      [
        "bin/expipe",
        "lib/expipe/libexec/expipe-oneshot",
        "lib/expipe/libexec/expipe-runtime",
        "share/expipe/LICENSE",
        "share/expipe/expipe.plugin.zsh"
      ] ++
        Enum.map(built, &Path.join("lib/expipe/ebin", &1))

    installed = files_under(destdir) |> Enum.map(&Path.relative_to(&1, root))
    assert Enum.sort(installed) == Enum.sort(expected)

    assert {"expipe " <> _, 0} =
             sh(~S["$1" --version </dev/null], [Path.join(root, "bin/expipe")], tmp)

    make(["uninstall", "DESTDIR=#{destdir}", "PREFIX=/opt/expipe-test"], tmp)
    assert files_under(destdir) == []
  end

  test "uninstall leaves unrelated files in the prefix alone", %{tmp_dir: tmp} do
    prefix = Path.join(tmp, "shared")
    other = [Path.join(prefix, "bin/other-tool"), Path.join(prefix, "lib/expipe/ebin/keep.txt")]

    for file <- other do
      File.mkdir_p!(Path.dirname(file))
      File.write!(file, "x")
    end

    make(["install", "PREFIX=#{prefix}"], tmp)
    make(["uninstall", "PREFIX=#{prefix}"], tmp)

    assert Enum.sort(files_under(prefix)) == Enum.sort(other)
  end

  test "upgrade over v0.1, where bin/expipe is the shell launcher", %{tmp_dir: tmp} do
    prefix = Path.join(tmp, "old")
    cli = Path.join(prefix, "bin/expipe")
    stale = Path.join(prefix, "lib/expipe/ebin/Elixir.Expipe.Removed.beam")

    for {file, content} <- [
          {cli, "#!/bin/sh\necho 'v0.1 launcher'\n"},
          {stale, "x"},
          {Path.join(prefix, "lib/expipe/ebin/expipe.app"), "x"},
          {Path.join(prefix, "share/expipe/expipe.plugin.zsh"), "x"}
        ] do
      File.mkdir_p!(Path.dirname(file))
      File.write!(file, content)
    end

    File.chmod!(cli, 0o755)

    make(["install", "PREFIX=#{prefix}"], tmp)
    refute File.exists?(stale)
    assert sh(~S[printf ab | "$1" 'String.upcase()'], [cli], tmp) == {"AB\n", 0}

    make(["uninstall", "PREFIX=#{prefix}"], tmp)
    assert files_under(prefix) == []
    refute File.exists?(Path.join(prefix, "lib/expipe"))
    refute File.exists?(Path.join(prefix, "share/expipe"))
  end

  test "without a C compiler: one-shot bin/expipe, installed without Mix and compiler",
       %{tmp_dir: tmp} do
    copy = checkout(tmp)
    none = Path.join(tmp, "no-such-program")
    launcher = Path.join(copy, "libexec/expipe-oneshot")
    source = File.read!(launcher)
    built = Path.join(copy, "bin/expipe")
    upcase = ~S[printf ab | "$1" 'String.upcase()']

    assert make(["build", "CC=#{none}"], tmp, copy) =~
             "bin/expipe: one-shot launcher (no C compiler '#{none}')"

    assert File.read_link(built) == {:ok, "../libexec/expipe-oneshot"}
    assert sh(upcase, [built], tmp) == {"AB\n", 0}

    # A compiler that fails counts as none; so does the switch.
    assert make(["client", "CC=false"], tmp, copy) =~ "(C compiler 'false' failed)"
    assert make(["client", "EXPIPE_NATIVE=0"], tmp, copy) =~ "(EXPIPE_NATIVE=0)"
    assert sh(upcase, [built], tmp) == {"AB\n", 0}

    prefix = Path.join(tmp, "prefix")
    cli = Path.join(prefix, "bin/expipe")
    install = ["install", "PREFIX=#{prefix}", "MIX=#{none}", "CC=#{none}"]

    # The second time bin/expipe is a symlink already.
    for _ <- 1..2 do
      make(install, tmp, copy)
      assert File.read_link(cli) == {:ok, "../lib/expipe/libexec/expipe-oneshot"}
      assert sh(upcase, [cli], tmp) == {"AB\n", 0}
    end

    # A later installation with a client must not write through the symlink.
    File.rm!(built)
    File.write!(built, "#!/bin/sh\necho client\n")
    make(install, tmp, copy)
    assert File.lstat!(cli).type == :regular
    assert sh(~S["$1"], [cli], tmp) == {"client\n", 0}
    assert File.read!(Path.join(prefix, "lib/expipe/libexec/expipe-oneshot")) == source
    assert File.read!(launcher) == source

    make(["uninstall", "PREFIX=#{prefix}"], tmp, copy)
    assert files_under(prefix) == []
  end

  @tag :native_client
  test "with a C compiler: a native bin/expipe that replaces an old symlink", %{tmp_dir: tmp} do
    copy = Path.join(tmp, "checkout")
    File.mkdir_p!(copy)

    for name <- ~w(Makefile client libexec scripts) do
      File.cp_r!(Path.join(@root, name), Path.join(copy, name))
    end

    launcher = Path.join(copy, "libexec/expipe-oneshot")
    source = File.read!(launcher)
    make(["client", "EXPIPE_NATIVE=0"], tmp, copy)
    assert make(["client", "EXPIPE_NATIVE=1"], tmp, copy) =~ "bin/expipe: native client"

    assert File.lstat!(Path.join(copy, "bin/expipe")).type == :regular
    assert File.read!(launcher) == source
    # Nothing but the client is left in bin.
    assert File.ls!(Path.join(copy, "bin")) == ["expipe"]

    assert sh(~S["$1" --runtime status 2>/dev/null], [Path.join(copy, "bin/expipe")], tmp) ==
             {"not running\n", 1}
  end

  # A new file is a new build, which costs one start of the runtime.
  @tag :native_client
  test "W24 make build leaves an unchanged native client alone", %{tmp_dir: tmp} do
    copy = Path.join(tmp, "checkout")
    File.mkdir_p!(copy)

    for name <- ~w(Makefile client scripts),
        do: File.cp_r!(Path.join(@root, name), Path.join(copy, name))

    client = Path.join(copy, "bin/expipe")

    built = fn flags ->
      assert make(["client", "EXPIPE_NATIVE=1", "CPPFLAGS=#{flags}"], tmp, copy) =~
               "bin/expipe: native client"

      assert File.ls!(Path.dirname(client)) == ["expipe"]
      Map.take(File.stat!(client, time: :posix), [:inode, :ctime, :mode])
    end

    first = built.("")
    Process.sleep(1_100)
    assert built.("") == first
    other = built.("-DEXPIPE_MAX_PAYLOAD=65536")
    refute other == first
    # One that cannot run is replaced, although its content is right.
    File.chmod!(client, 0o644)
    assert built.("-DEXPIPE_MAX_PAYLOAD=65536").mode == other.mode
  end

  # Homebrew installs into $prefix/Cellar/expipe/VERSION and links from there
  # into $prefix; $prefix/opt/expipe is the current version. An upgrade removes
  # the old version. Which CLI the plugin uses there: test/zsh/install.test.zsh.
  test "Homebrew layout: runs through the links, also after an upgrade", %{tmp_dir: tmp} do
    prefix = Path.join(tmp, "hb")

    link = fn version ->
      make(["install", "PREFIX=#{prefix}/Cellar/expipe/#{version}"], tmp)

      for {name, target} <- [
            {"opt/expipe", ""},
            {"bin/expipe", "/bin/expipe"},
            {"lib/expipe", "/lib/expipe"},
            {"share/expipe", "/share/expipe"}
          ] do
        File.mkdir_p!(Path.dirname(Path.join(prefix, name)))
        File.rm(Path.join(prefix, name))
        File.ln_s!("../Cellar/expipe/#{version}#{target}", Path.join(prefix, name))
      end
    end

    works = fn ->
      for cli <- ["bin/expipe", "opt/expipe/bin/expipe"] do
        cli = Path.join(prefix, cli)
        assert call(cli, ["String.upcase()"], tmp) == {"AB\n", 0}
        assert call(cli, ["--version"], tmp) == {"expipe #{@version}\n", 0}
      end

      assert File.regular?(Path.join(prefix, "share/expipe/expipe.plugin.zsh"))
    end

    link.("0.1.0")
    works.()
    link.("0.1.0_1")
    File.rm_rf!(Path.join(prefix, "Cellar/expipe/0.1.0"))
    works.()
  end

  test "ELIXIR_PATH: the Elixir of a package comes first", %{tmp_dir: tmp} do
    prefix = Path.join(tmp, "prefix")
    wrong = Path.join(tmp, "wrong")
    right = Path.join(tmp, "right & proper")

    for {dir, script} <- [
          {wrong, "echo wrong elixir; exit 9"},
          {right, ~s(exec "#{System.find_executable("elixir")}" "$@")}
        ] do
      File.mkdir_p!(dir)
      File.write!(Path.join(dir, "elixir"), "#!/bin/sh\n#{script}\n")
      File.chmod!(Path.join(dir, "elixir"), 0o755)
    end

    path = "#{wrong}:#{System.get_env("PATH")}"
    cli = Path.join(prefix, "bin/expipe")
    source = File.read!(Path.join(@root, "libexec/expipe-oneshot"))

    make(["install", "PREFIX=#{prefix}"], tmp)
    assert {"wrong elixir\n", 9} = call(cli, ["String.upcase()"], tmp, path)
    assert File.read!(Path.join(prefix, "lib/expipe/libexec/expipe-oneshot")) == source

    make(["install", "PREFIX=#{prefix}", "ELIXIR_PATH=#{right}:/nowhere"], tmp)
    assert call(cli, ["String.upcase()"], tmp, path) == {"AB\n", 0}

    for name <- ~w(expipe-oneshot expipe-runtime) do
      file = Path.join(prefix, "lib/expipe/libexec/#{name}")
      assert File.read!(file) =~ "\nelixir_path='#{right}:/nowhere'\n"
      assert Bitwise.band(File.stat!(file).mode, 0o777) == 0o755
    end
  end

  # A call during the installation, or after one that was stopped, must not find a launcher
  # that is newer than the code it starts. The other way round is safe; see U14 in
  # process_test.exs.
  test "U14 the launchers are installed after the compiled code", %{tmp_dir: tmp} do
    prefix = Path.join(tmp, "prefix")

    # Stands in for the program `install` and writes down what is there at each file.
    program = Path.join(tmp, "install")

    File.write!(program, ~S"""
    #!/bin/sh
    ls "$SEEN/ebin" "$SEEN/libexec" 2>/dev/null | tr '\n' ' ' >> "$SEEN.log"
    echo >> "$SEEN.log"
    exec install "$@"
    """)

    File.chmod!(program, 0o755)
    seen = Path.join(prefix, "lib/expipe")
    args = ["install", "PREFIX=#{prefix}", "INSTALL=#{program}", "ELIXIR_PATH=/x/bin"]
    assert {_, 0} = try_make(args, tmp, @root, [{"SEEN", seen}])

    states = (seen <> ".log") |> File.read!() |> String.split("\n", trim: true)
    launcher = Enum.filter(states, &(&1 =~ ~r/expipe-(oneshot|runtime)/))
    assert launcher != [] and Enum.all?(launcher, &(&1 =~ "Elixir.Expipe.CLI.beam"))
    assert Enum.any?(states, &(&1 =~ "Elixir.Expipe.CLI.beam" and not (&1 =~ "expipe-oneshot")))
    assert File.read!(Path.join(seen, "libexec/expipe-oneshot")) =~ ~r{^elixir_path='/x/bin'$}m
  end

  test "a prefix that is not absolute is refused", %{tmp_dir: tmp} do
    # Zsh passes PREFIX=~/.local on with the tilde.
    copy = checkout(tmp)

    for target <- ~w(install uninstall), prefix <- ["~/.local", "rel", ""] do
      args = [target, "PREFIX=#{prefix}", "EXPIPE_NATIVE=0"]
      assert {out, status} = try_make(args, tmp, copy)
      assert status != 0
      assert out =~ "expipe: PREFIX must be an absolute path, not '#{prefix}'"
      assert out =~ ~s(make #{target} PREFIX="$HOME/.local")
    end

    refute File.exists?(Path.join(copy, "~"))
    refute File.exists?(Path.join(copy, "rel"))
  end

  test "directories that are there keep their mode", %{tmp_dir: tmp} do
    prefix = Path.join(tmp, "prefix")

    dirs =
      for {dir, mode} <- [{"bin", 0o700}, {"share", 0o775}], do: {Path.join(prefix, dir), mode}

    for {dir, mode} <- dirs do
      File.mkdir_p!(dir)
      File.chmod!(dir, mode)
    end

    make(["install", "PREFIX=#{prefix}"], tmp)
    for {dir, mode} <- dirs, do: assert(Bitwise.band(File.stat!(dir).mode, 0o777) == mode)
  end

  test "a prefix without write permission: nothing is changed, and what to do", %{tmp_dir: tmp} do
    prefix = Path.join(tmp, "system")
    make(["install", "PREFIX=#{prefix}"], tmp)
    before = files_under(prefix)
    bin = Path.join(prefix, "bin")
    fresh = Path.join(tmp, "readonly")
    File.mkdir_p!(fresh)
    for dir <- [bin, fresh], do: File.chmod!(dir, 0o555)
    on_exit(fn -> for dir <- [bin, fresh], do: File.chmod(dir, 0o755) end)

    # Root may write anywhere.
    if System.cmd("id", ["-u"]) != {"0\n", 0} do
      for {target, dir} <- [
            {"install", prefix},
            {"install", Path.join(fresh, "new")},
            {"uninstall", prefix}
          ] do
        assert {out, status} = try_make([target, "PREFIX=#{dir}"], tmp)
        assert status != 0
        assert out =~ "expipe: no permission to write to #{dir}"
        assert out =~ "sudo make #{target} PREFIX='#{dir}'"
      end

      assert files_under(prefix) == before
      assert File.ls!(fresh) == []
    end
  end

  test "without write permission: the advice keeps DESTDIR and ELIXIR_PATH", %{tmp_dir: tmp} do
    readonly = Path.join(tmp, "readonly")
    File.mkdir_p!(readonly)
    File.chmod!(readonly, 0o555)
    on_exit(fn -> File.chmod(readonly, 0o755) end)
    pinned = "ELIXIR_PATH=/it's one:/two"
    quoted = ~S"ELIXIR_PATH='/it'\''s one:/two'"

    # Root may write anywhere.
    if System.cmd("id", ["-u"]) != {"0\n", 0} do
      assert {out, status} = try_make(["install", "PREFIX=#{readonly}", pinned], tmp)
      assert status != 0
      assert out =~ ~s(  make install PREFIX="$HOME/.local" #{quoted}\n)
      assert out =~ "  sudo make install PREFIX='#{readonly}' #{quoted}\n"

      # A command without DESTDIR would install into the live system.
      staged = ["install", "DESTDIR=#{readonly}", "PREFIX=/opt/x", pinned]
      assert {out, status} = try_make(staged, tmp)
      assert status != 0
      assert out =~ "no permission to write to #{readonly}/opt/x"
      assert out =~ "Set DESTDIR to a directory that you can write to."
      refute out =~ ~r/sudo|PREFIX=/
      assert File.ls!(readonly) == []
    end
  end

  test "the closing message says which CLI shells will find", %{tmp_dir: tmp} do
    prefix = Path.join(tmp, "one")
    other = Path.join(tmp, "two")
    path = System.get_env("PATH")
    install = &try_make(["install", "PREFIX=#{&1}"], tmp, @root, [{"PATH", &2}])

    assert {out, 0} = install.(prefix, path)
    assert out =~ "#{prefix}/bin is not on PATH"

    assert {out, 0} = install.(prefix, "#{prefix}/bin:#{path}")
    refute out =~ "PATH"

    # Another installation comes first on PATH.
    assert {out, 0} = install.(other, "#{prefix}/bin:#{other}/bin:#{path}")
    assert out =~ "#{prefix}/bin/expipe comes first on PATH"

    # The same directory written in another way: a slash at the end, a symlink.
    link = Path.join(tmp, "link")
    File.ln_s!(prefix, link)

    for {given, bin} <- [
          {prefix <> "/", prefix},
          {prefix, prefix <> "/"},
          {link, prefix},
          {prefix, link}
        ] do
      assert {out, 0} = install.(given, "#{bin}/bin:#{path}")
      refute out =~ "PATH"
      refute out =~ "//"
    end

    # A staged installation is not the one that will run.
    assert {out, 0} = try_make(["install", "DESTDIR=#{tmp}/stage", "PREFIX=/opt/x"], tmp)
    refute out =~ "PATH"
  end

  test "uninstall says so when there is nothing to remove", %{tmp_dir: tmp} do
    prefix = Path.join(tmp, "nothing")
    assert make(["uninstall", "PREFIX=#{prefix}"], tmp) =~ "No expipe installation in #{prefix}"
    refute File.exists?(prefix)

    # Also where nothing could be written: no need for sudo.
    readonly = Path.join(tmp, "readonly")
    File.mkdir_p!(readonly)
    File.chmod!(readonly, 0o555)
    on_exit(fn -> File.chmod(readonly, 0o755) end)
    out = make(["uninstall", "PREFIX=#{readonly}"], tmp)
    assert out =~ "No expipe installation in #{readonly}"
    refute out =~ "sudo"
  end

  # What `make uninstall` prints, without the lines of make itself (`make -C`).
  defp uninstall(args, home),
    do: try_make(["--no-print-directory", "uninstall" | args], home)

  defp none(prefix),
    do: "No expipe installation in #{prefix}. Use the PREFIX of 'make install'.\n"

  @done "Done. Remove the 'source' line from ~/.zshrc if you added it.\n"

  # With PREFIX alone and staged with DESTDIR: the arguments and the directory.
  defp targets(tmp) do
    [
      {["PREFIX=#{tmp}/live"], "#{tmp}/live"},
      {["DESTDIR=#{tmp}/stage", "PREFIX=/opt/x"], "#{tmp}/stage/opt/x"}
    ]
  end

  test "uninstall without an installation says only that and changes nothing", %{tmp_dir: tmp} do
    for {args, dir} <- targets(tmp) do
      assert uninstall(args, tmp) == {none(dir), 0}
      refute File.exists?(dir)

      # Files and directories of others, also in the directories of expipe.
      other = for f <- ~w(bin/tool lib/expipe/ebin/keep.txt share/expipe/x), do: Path.join(dir, f)

      for file <- other do
        File.mkdir_p!(Path.dirname(file))
        File.write!(file, "x")
      end

      assert uninstall(args, tmp) == {none(dir), 0}
      assert Enum.sort(files_under(dir)) == Enum.sort(other)
    end
  end

  test "uninstall twice, next to unrelated files", %{tmp_dir: tmp} do
    for {args, dir} <- targets(tmp), other <- [[], ["bin/tool", "lib/expipe/ebin/keep.txt"]] do
      other = Enum.map(other, &Path.join(dir, &1))

      for file <- other do
        File.mkdir_p!(Path.dirname(file))
        File.write!(file, "x")
      end

      make(["install" | args], tmp)
      assert uninstall(args, tmp) == {@done, 0}
      assert Enum.sort(files_under(dir)) == Enum.sort(other)
      assert uninstall(args, tmp) == {none(dir), 0}
      assert Enum.sort(files_under(dir)) == Enum.sort(other)
    end
  end

  test "uninstall removes what is left of a partial installation", %{tmp_dir: tmp} do
    files = ~w(bin/expipe lib/expipe/ebin/expipe.app lib/expipe/ebin/Elixir.Expipe.beam
               lib/expipe/ebin/Elixir.Expipe.CLI.beam lib/expipe/libexec/expipe-oneshot
               lib/expipe/libexec/expipe-runtime share/expipe/expipe.plugin.zsh
               share/expipe/LICENSE)

    for {args, dir} <- targets(tmp) do
      for file <- files do
        file = Path.join(dir, file)
        File.mkdir_p!(Path.dirname(file))
        File.write!(file, "x")
        assert {file, uninstall(args, tmp)} == {file, {@done, 0}}
        assert files_under(dir) == []
        for name <- ~w(lib share), do: refute(File.exists?(Path.join([dir, name, "expipe"])))
      end

      # A dangling symlink, and directories without files.
      File.ln_s!("../lib/expipe/libexec/expipe-oneshot", Path.join(dir, "bin/expipe"))
      assert uninstall(args, tmp) == {@done, 0}
      assert File.ls!(Path.join(dir, "bin")) == []

      File.mkdir_p!(Path.join(dir, "lib/expipe/ebin"))
      assert uninstall(args, tmp) == {@done, 0}
      refute File.exists?(Path.join(dir, "lib/expipe"))
      assert uninstall(args, tmp) == {none(dir), 0}
    end
  end

  test "uninstall that fails does not say that it is done", %{tmp_dir: tmp} do
    for {args, dir} <- targets(tmp) do
      # Not a file: `rm` fails, for root too.
      make(["install" | args], tmp)
      cli = Path.join(dir, "bin/expipe")
      File.rm!(cli)
      File.mkdir!(cli)
      assert {out, status} = uninstall(args, tmp)
      assert status != 0
      assert out =~ cli
      refute out =~ "Done"
      File.rmdir!(cli)

      # Directories in which nothing can be removed. `share` is not one that
      # expipe writes to, but share/expipe is removed from it.
      for name <- ["lib/expipe/ebin", "share"], System.cmd("id", ["-u"]) != {"0\n", 0} do
        make(["install" | args], tmp)
        readonly = Path.join(dir, name)
        File.chmod!(readonly, 0o555)
        on_exit(fn -> File.chmod(readonly, 0o755) end)
        assert {out, status} = uninstall(args, tmp)
        assert status != 0
        assert out =~ readonly
        refute out =~ "Done"
        File.chmod!(readonly, 0o755)
      end

      assert uninstall(args, tmp) == {@done, 0}
      assert files_under(dir) == []
    end
  end

  test "the instructions are not buried, and a quote in the prefix", %{tmp_dir: tmp} do
    prefix = Path.join(tmp, "it's")
    out = make(["install", "PREFIX=#{prefix}"], tmp)
    refute out =~ ~r/install -m|rm -f|expipe-oneshot/
    assert make(["install", "PREFIX=#{prefix}", "V=1"], tmp) =~ "install -m 755"
    assert make(["-n", "install", "PREFIX=#{prefix}"], tmp) =~ "install -m 755"

    # The printed line works when it is pasted: `.` is `source` in sh.
    assert [_, file] = Regex.run(~r/^  source (.*)$/m, out)
    script = "printf '%s' #{file}"
    assert {name, 0} = System.cmd("/bin/sh", ["-c", script])
    assert name == Path.join(prefix, "share/expipe/expipe.plugin.zsh")

    refute make(["uninstall", "PREFIX=#{prefix}"], tmp) =~ "rm -f"
    assert files_under(prefix) == []
  end

  test "without Elixir the build says what is missing", %{tmp_dir: tmp} do
    copy = checkout(tmp)
    none = Path.join(tmp, "no-such-mix")

    for target <- ~w(build install) do
      args = [target, "MIX=#{none}", "EXPIPE_NATIVE=0", "PREFIX=#{tmp}/prefix"]
      assert {out, status} = try_make(args, tmp, copy)
      assert status != 0
      assert out =~ "expipe: '#{none}' not found; install Elixir 1.18 or newer"
    end

    refute File.exists?(Path.join(tmp, "prefix"))
  end

  test "an old checkout, where bin/expipe was a tracked script", %{tmp_dir: tmp} do
    copy = checkout(tmp)
    built = Path.join(copy, "bin/expipe")
    File.mkdir_p!(Path.dirname(built))
    File.write!(built, "#!/bin/sh\necho 'v0.1 launcher'\n")
    File.chmod!(built, 0o755)
    prefix = Path.join(tmp, "prefix")

    # Without `make build` in between.
    make(["install", "PREFIX=#{prefix}", "EXPIPE_NATIVE=0"], tmp, copy)
    assert call(Path.join(prefix, "bin/expipe"), ["String.upcase()"], tmp) == {"AB\n", 0}
  end

  test "damaged and moved installations", %{tmp_dir: tmp} do
    prefix = Path.join(tmp, "prefix")
    make(["install", "PREFIX=#{prefix}"], tmp)

    # Moved as a whole it still works.
    moved = Path.join(tmp, "moved")
    File.rename!(prefix, moved)
    cli = Path.join(moved, "bin/expipe")
    ebin = Path.join(Expipe.ProcessCase.physical_path(moved), "lib/expipe/ebin")
    assert call(cli, ["String.upcase()"], tmp) == {"AB\n", 0}

    # Any module that is gone, or that this Erlang cannot load. The list comes
    # from the build, so that a new module cannot be forgotten.
    beams =
      for file <- File.ls!(ebin),
          String.ends_with?(file, ".beam") and not (file =~ "Elixir.Expipe.Runtime"),
          do: file

    assert "Elixir.Expipe.Eval.beam" in beams and length(beams) >= 6

    message =
      "expipe: the compiled code in #{ebin} is incomplete or was built for a newer " <>
        "Erlang/OTP than #{System.otp_release()}; build and install expipe again"

    # The CLI cuts its messages, the launcher does not. Below a long path, as in
    # a deep checkout, the CLI's message is the cut one.
    "expipe: " <> text = message
    messages = [message, "expipe: " <> Expipe.CLI.format_message(text)]

    for beam <- beams, damage <- [:missing, :unloadable] do
      file = Path.join(ebin, beam)
      code = File.read!(file)
      # Without this file the launcher itself says that there is no code.
      cli? = beam == "Elixir.Expipe.CLI.beam"

      unless cli? and damage == :missing do
        if damage == :missing, do: File.rm!(file), else: File.write!(file, "not a beam file")
        assert {out, status} = call(cli, ["then(fn _ -> IO.puts(:evaluated) end)"], tmp)
        assert {beam, damage, status} == {beam, damage, 127}
        assert Enum.any?(String.split(out, "\n"), &(&1 in messages)), "#{beam} #{damage}: #{out}"
        refute out =~ "evaluated"
        File.write!(file, code)
      end
    end

    File.rm!(Path.join(ebin, "Elixir.Expipe.CLI.beam"))

    assert call(cli, ["String.upcase()"], tmp) ==
             {"expipe: compiled code not found in #{ebin}; install expipe again\n", 127}

    File.rm_rf!(Path.join(moved, "lib/expipe/libexec"))
    assert {out, status} = call(cli, ["String.upcase()"], tmp)
    assert status in [126, 127]

    # Without the native client bin/expipe is itself the missing launcher.
    unless match?({:ok, _}, File.read_link(cli)) do
      assert out =~ "expipe: cannot find the launcher expipe-oneshot; "
      assert out =~ "install expipe again"
    end
  end

  # A copy of the running Elixir made of links, without the JSON module.
  defp old_elixir(tmp) do
    real = :code.lib_dir(:elixir) |> to_string() |> Path.join("../..") |> Path.expand()
    old = Path.join(tmp, "old-elixir")
    ebin = Path.join(old, "lib/elixir/ebin")
    File.mkdir_p!(ebin)
    File.cp_r!(Path.join(real, "bin"), Path.join(old, "bin"))

    for app <- File.ls!(Path.join(real, "lib")), app != "elixir" do
      File.ln_s!(Path.join([real, "lib", app]), Path.join([old, "lib", app]))
    end

    for file <- File.ls!(Path.join(real, "lib/elixir/ebin")), file != "Elixir.JSON.beam" do
      File.ln_s!(Path.join([real, "lib/elixir/ebin", file]), Path.join(ebin, file))
    end

    "#{old}/bin:#{System.get_env("PATH")}"
  end

  # The calls of one session with the resident runtime, then its end.
  defp session(cli, expressions, dir, path) do
    runtime = Expipe.RuntimeClient.runtime_dir()

    on_exit(fn ->
      Enum.each(Expipe.RuntimeClient.vms(runtime), &Expipe.RuntimeClient.kill/1)
      File.rm_rf!(runtime)
    end)

    script = ~S"""
    cli=$1; shift
    export EXPIPE_SESSION_PID=$$ EXPIPE_START_TIMEOUT=40 EXPIPE_DEBUG=1
    for expression; do printf '[1]' | "$cli" "$expression"; done 2>&1
    "$cli" --runtime status | grep '^requests='
    "$cli" --runtime stop
    """

    System.cmd("/bin/sh", ["-c", script, "sh", cli | expressions],
      cd: dir,
      env: [
        {"HOME", dir},
        {"EXPIPE_EBIN", nil},
        {"LC_ALL", "C"},
        {"PATH", path},
        {"EXPIPE_SOCKET", Path.join(runtime, "s.sock")}
      ]
    )
  end

  test "the check for damaged code loads no compiler modules in a good call", %{tmp_dir: tmp} do
    # A stand-in for Expipe.CLI prints what is loaded when main/1 starts.
    ebin = Path.join(tmp, "ebin")
    File.mkdir_p!(ebin)

    source = """
    defmodule Expipe.CLI do
      def one_shot(argv) do
        :io.format("~0p~n", [argv])
        for {m, _} <- :code.all_loaded(), do: :io.format("~s~n", [m])
        :erlang.halt(0)
      end
    end
    """

    File.write!(Path.join(tmp, "cli.ex"), source)
    {_, 0} = System.cmd("elixirc", ["-o", ebin, "cli.ex"], cd: tmp, stderr_to_stdout: true)

    env = [{"EXPIPE_EBIN", ebin}, {"HOME", tmp}, {"LC_ALL", "C"}]
    launcher = Path.join(@root, "libexec/expipe-oneshot")
    plain = ["-pa", ebin, "-e", "Expipe.CLI.one_shot(System.argv())", "--", "x"]
    erl = ["--erl", "+Bd +fnu -kernel standard_io_encoding latin1"]
    assert {expected, 0} = System.cmd("elixir", erl ++ plain, env: env)
    assert {actual, 0} = System.cmd(launcher, ["x"], env: env)
    [argv | expected] = String.split(expected, "\n", trim: true)
    assert [^argv | actual] = String.split(actual, "\n", trim: true)
    assert "elixir_expand" in expected

    # To compile any call of a function of :erlang, here apply/3 and element/2,
    # Elixir asks elixir_utils whether it is an operator. Elixir 1.20 has loaded
    # this small module by then in every call, Elixir 1.18 has not.
    allowed = if Version.match?(System.version(), "< 1.20.0"), do: ["elixir_utils"], else: []

    # The launcher evaluates a call of os:set_signal/2 before Elixir starts. Elixir
    # evaluates every expression in the same way, so these come only earlier, too.
    allowed = allowed ++ ["otp_internal", "sets"]
    assert (actual -- expected) -- allowed == []
    assert expected -- actual == []
  end

  test "an Elixir without the JSON module is reported as too old", %{tmp_dir: tmp} do
    prefix = Path.join(tmp, "prefix")
    make(["install", "PREFIX=#{prefix}"], tmp)

    assert call(Path.join(prefix, "bin/expipe"), ["String.upcase()"], tmp, old_elixir(tmp)) ==
             {"expipe: Elixir #{System.version()} is too old; install Elixir 1.18 or newer " <>
                "and make sure it comes first on PATH\n", 127}
  end

  @tag :native_build
  test "a warm call with an Elixir without JSON does not wait for a runtime", %{tmp_dir: tmp} do
    prefix = Path.join(tmp, "prefix")
    make(["install", "PREFIX=#{prefix}"], tmp)
    cli = Path.join(prefix, "bin/expipe")
    calls = ["String.upcase()", "json()"]

    # The start timeout is 40 seconds, above the limit of this test.
    {time, {out, 0}} = :timer.tc(fn -> session(cli, calls, tmp, old_elixir(tmp)) end, :second)
    assert time < 30

    assert ["[1]", "expipe: ** (UndefinedFunctionError) " <> rest, "requests=2"] =
             String.split(out, "\n", trim: true)

    assert rest =~ "JSON"
  end

  @tag :native_build
  test "ELIXIR_PATH: one-shot and warm calls see the caller's PATH", %{tmp_dir: tmp} do
    prefix = Path.join(tmp, "prefix")
    pinned = Path.join(tmp, "pinned")
    File.mkdir_p!(pinned)
    File.ln_s!(System.find_executable("elixir"), Path.join(pinned, "elixir"))
    make(["install", "PREFIX=#{prefix}", "ELIXIR_PATH=#{pinned}"], tmp)
    cli = Path.join(prefix, "bin/expipe")
    path = System.get_env("PATH")

    calls = [
      ~S[then(fn _ -> System.get_env("PATH") end)],
      ~S[then(fn _ -> System.find_executable("elixir") end)],
      ~S[then(fn _ -> System.get_env("EXPIPE_PATH") end)]
    ]

    expected = [path, System.find_executable("elixir"), "nil"]
    assert Enum.map(calls, &call(cli, [&1], tmp)) == Enum.map(expected, &{&1 <> "\n", 0})
    assert {out, 0} = session(cli, calls, tmp, path)
    assert String.split(out, "\n", trim: true) == expected ++ ["requests=3"]
  end

  @tag :native_build
  test "with and without ELIXIR_PATH, one-shot and warm calls see the caller's environment",
       %{tmp_dir: tmp} do
    tmp = Expipe.ProcessCase.physical_path(tmp)
    pinned = Path.join(tmp, "pinned & proper")
    File.mkdir_p!(pinned)
    # Leaves a mark, so that the test knows which Elixir ran.
    script =
      ~s(#!/bin/sh\n: >>"$HOME/pinned-ran"\n) <>
        ~s(exec "#{System.find_executable("elixir")}" "$@"\n)

    File.write!(Path.join(pinned, "elixir"), script)
    File.chmod!(Path.join(pinned, "elixir"), 0o755)

    for {name, options} <- [{"plain", []}, {"configured", ["ELIXIR_PATH=#{pinned}"]}] do
      prefix = Path.join(tmp, name)
      make(["install", "PREFIX=#{prefix}" | options], tmp)
      cli = Path.join(prefix, "bin/expipe")
      runtime = Expipe.RuntimeClient.runtime_dir()

      on_exit(fn ->
        Enum.each(Expipe.RuntimeClient.vms(runtime), &Expipe.RuntimeClient.kill/1)
        File.rm_rf!(runtime)
      end)

      base = %{
        "PATH" => plain_path(Path.join(tmp, "tools")),
        "HOME" => tmp,
        "LC_ALL" => "C",
        "EXPIPE_START_TIMEOUT" => "40",
        "EXPIPE_SOCKET" => Path.join(runtime, "s.sock")
      }

      for args <- [["--one-shot"], []], value <- env_values() do
        env = if value, do: Map.put(base, "EXPIPE_PATH", value), else: base
        seen = Map.put(env, "PWD", tmp)
        assert {name, args, env_seen(cli, args, tmp, env)} == {name, args, {seen, seen}}
        ran = File.rm(Path.join(tmp, "pinned-ran")) == :ok
        # A warm call starts an Elixir only if it is the first one.
        if args != [] or value == nil, do: assert({name, ran} == {name, options != []})
      end

      # All warm calls went to one VM.
      status = Expipe.RuntimeClient.status(base["EXPIPE_SOCKET"])
      assert status["requests"] == Integer.to_string(length(env_values()))
    end
  end

  describe "packaging/homebrew" do
    @homebrew Path.join(@root, "packaging/homebrew")

    defp formula(script, args, env \\ []) do
      System.cmd("/bin/sh", [Path.join(@homebrew, script) | args],
        env: env,
        stderr_to_stdout: true
      )
    end

    test "the template cannot be mistaken for a formula, the filled one has no gaps" do
      template = File.read!(Path.join(@homebrew, "expipe.rb"))
      sha = String.duplicate("0a", 32)
      url = "https://example.invalid/expipe-1.2.3.tar.gz"
      assert template =~ ~r/^  raise ".*is a template/m
      for name <- ~w(URL SHA256 VERSION REVISION), do: assert(template =~ ~s("@#{name}@"))

      assert {out, 0} = formula("fill-formula.sh", [url, sha, "1.2.3"])
      refute out =~ ~r/@[A-Z0-9]+@|template without|TEMPLATE|revision/
      # `brew audit` rejects a version line if the URL says the same.
      assert out =~ ~s(  url "#{url}"\n  sha256 "#{sha}"\n)
      assert out =~ "\n# Formula of a release.\n"
      refute out =~ "LOCAL TEST"
      # `brew style` wants this form.
      assert out =~ "formula_opt_bin(name)"
      refute out =~ "Formula["

      tag = "https://example.invalid/archive/refs/tags/v1.2.3-rc.1.tar.gz"
      assert {out, 0} = formula("fill-formula.sh", [tag, sha, "1.2.3-rc.1", "2"])
      assert out =~ ~s(  url "#{tag}"\n  sha256 "#{sha}"\n)
      assert out =~ "\n  revision 2\n"

      for other <- [
            "https://example.invalid/latest.tar.gz",
            "https://example.invalid/v1.2.3/expipe.tar.gz",
            "https://example.invalid/v1.2.3.zip"
          ] do
        assert {out, 0} = formula("fill-formula.sh", [other, sha, "1.2.3"])
        assert out =~ ~s(  url "#{other}"\n  version "1.2.3"\n  sha256 "#{sha}"\n)
      end

      latest = "https://example.invalid/latest.tar.gz"

      for args <- [
            [],
            [url, sha],
            [url, "0a", "1.2.3"],
            [url, String.duplicate("X", 64), "1.2.3"],
            [url, sha, "v1.2.3"],
            [url, sha, "@VERSION@"],
            [url, sha, "1.2.3", "x"],
            [url, sha, "1.2.3", "1234567890"],
            # Upper-case digits, a letter outside of ASCII, and empty parts.
            [url, String.upcase(sha), "1.2.3"],
            [latest, sha, "1.2.3ä"],
            [latest, sha, "1.2.3.."],
            [latest, sha, "1.2.3."],
            [latest, sha, "1..3"],
            [latest, sha, "1.2.3-"],
            [latest, sha, "1.2.3-.1"],
            [latest, sha, "1.2.3-rc..1"],
            # The file name in the address says another version.
            [url, sha, "9.9.9"],
            [url, sha, "1.2.3-rc.1"],
            [tag, sha, "1.2.3"],
            ["https://example.invalid/v1.2.3.zip", sha, "1.2.4"],
            ["@URL@", sha, "1.2.3"],
            ["file:///a b.tar.gz", sha, "1.2.3"]
          ],
          locale <- ["de_DE.UTF-8", "en_US.UTF-8"] do
        assert {"fill-formula: " <> _, 2} =
                 formula("fill-formula.sh", args, [{"LC_ALL", locale}])
      end

      # Each bad value is named by a message of its own, and printed as it is.
      for {args, message} <- [
            {[latest, sha, "1.2.3.."], "a part of it is empty: 1.2.3.."},
            {[tag, sha, "1.2.3"],
             "VERSION is 1.2.3, but the file name in the URL says 1.2.3-rc.1"},
            {[url, sha, "1.2.3", String.duplicate("9", 23)], "at most 9 digits"},
            {[url, sha, ~S(1.2.3\n)], ~S(bad VERSION: 1.2.3\n)}
          ] do
        assert {out, 2} = formula("fill-formula.sh", args)
        assert out =~ message
        refute out =~ "integer"
      end

      assert {out, 0} = formula("fill-formula.sh", [url, sha, "1.2.3", "123456789"])
      assert out =~ "\n  revision 123456789\n"
      assert {out, 0} = formula("fill-formula.sh", [url, sha, "1.2.3", "0"])
      refute out =~ "revision"
    end

    test "make-tap.sh release: the complete tap, only for an https address", %{tmp_dir: tmp} do
      dir = Path.join(tmp, "homebrew-expipe")
      sha = String.duplicate("0a", 32)
      url = "https://example.invalid/archive/refs/tags/v1.2.3.tar.gz"

      for args <- [
            [],
            ["publish", dir, url, sha, "1.2.3"],
            ["release", dir, url, sha],
            ["release", dir, url, "0a", "1.2.3"],
            ["release", dir, "file:///x/expipe-1.2.3.tar.gz", sha, "1.2.3"]
          ] do
        assert {_, 2} = formula("make-tap.sh", args)
        refute File.exists?(dir)
      end

      # The second time as in the clone of the repository, for the next release.
      for revision <- [[], ["1"]] do
        assert {out, 0} = formula("make-tap.sh", ["release", dir, url, sha, "1.2.3" | revision])
        assert List.last(String.split(out, "\n", trim: true)) == dir

        files = files_under(dir) |> Enum.map(&Path.relative_to(&1, dir)) |> Enum.sort()

        assert files -- [".git/HEAD"] == [
                 ".github/scripts/install-test.sh",
                 ".github/scripts/pty-session.py",
                 ".github/workflows/install.yml",
                 "Formula/expipe.rb",
                 "LICENSE",
                 "README.md"
               ]

        assert formula("fill-formula.sh", [url, sha, "1.2.3" | revision]) ==
                 {File.read!(Path.join(dir, "Formula/expipe.rb")), 0}

        for {file, source} <- [
              {"LICENSE", "LICENSE"},
              {"README.md", "packaging/homebrew/tap/README.md"}
            ] do
          assert File.read!(Path.join(dir, file)) == File.read!(Path.join(@root, source))
        end

        File.mkdir_p!(Path.join(dir, ".git"))
        File.write!(Path.join(dir, ".git/HEAD"), "x")
      end

      # A formula that only works here cannot get into that clone.
      assert {"make-tap: " <> message, 2} = formula("make-tap.sh", ["local", dir])
      assert message =~ "not for publication"

      # Files of others stay.
      other = Path.join(tmp, "other")
      File.mkdir_p!(other)
      File.write!(Path.join(other, "README.md"), "x")

      assert {"make-tap: neither empty nor a tap" <> _, 2} =
               formula("make-tap.sh", ["release", other, url, sha, "1.2.3"])

      assert File.read!(Path.join(other, "README.md")) == "x"
    end

    # The step of the tap's install test that types into a Zsh, as it stands in the
    # script, against `make install` in place of `brew install`. The script looks for
    # any runtime of the machine; the pgrep of this test sees only its own.
    unless System.find_executable("python3") && System.find_executable("bash") do
      @tag skip: "needs python3 and bash"
    end

    @tag :native_build
    test "install-test.sh of the tap: the typed lines with the installed plugin", %{tmp_dir: tmp} do
      prefix = Path.join(tmp, "prefix")
      make(["install", "PREFIX=#{prefix}"], tmp)

      scripts = Path.join(@homebrew, "tap/.github/scripts")
      text = File.read!(Path.join(scripts, "install-test.sh"))
      assert [_, helpers] = Regex.run(~r/^(passed=0 .*?)^step "environment"/ms, text)
      assert [_, typed] = Regex.run(~r/^(step "plugin in .*?)^step "uninstall"/ms, text)
      script = Path.join(tmp, "typed.sh")
      File.write!(script, ["set -u\nhere=$1 prefix=$2\n", helpers, typed, "exit $failed\n"])

      # Short, because the address of a socket is limited.
      run = Expipe.RuntimeClient.runtime_dir()
      File.mkdir_p!(run)
      on_exit(fn -> File.rm_rf!(run) end)

      bin = Path.join(tmp, "bin")
      File.mkdir_p!(bin)

      File.write!(Path.join(bin, "pgrep"), """
      #!/bin/sh
      ps -A -ww -o command= | grep 'beam.*[E]xpipe' | grep -F '#{run}/'
      """)

      File.chmod!(Path.join(bin, "pgrep"), 0o755)

      names = ~w(EXPIPE_EBIN EXPIPE_BIN EXPIPE_KEY EXPIPE_IDLE_TIMEOUT)

      env =
        Enum.map(names, &{&1, nil}) ++
          [
            {"HOME", tmp},
            {"TMPDIR", run},
            {"EXPIPE_START_TIMEOUT", Expipe.ProcessCase.start_timeout()},
            # The Zsh of this test reads the startup files of the system. Ubuntu's runs
            # compinit, which asks a question if others may write to a directory of fpath, as
            # on GitHub's runners. The answer would be the first key of the first typed line.
            {"skip_global_compinit", "1"},
            {"PATH", Enum.join([bin, Path.join(prefix, "bin"), System.get_env("PATH")], ":")}
          ]

      {out, status} =
        System.cmd("bash", [script, scripts, prefix], cd: tmp, env: env, stderr_to_stdout: true)

      assert status == 0, out
      assert out =~ ~r/^runtime: running, process \d+, 3 calls$/m
      assert length(Regex.scan(~r/^ok   /m, out)) == length(Regex.scan(~r/^check /m, typed))
      assert File.ls!(run) == []
    end

    # The container run copies the checkout without .git.
    unless System.find_executable("git") && File.exists?(Path.join(@root, ".git")) do
      @tag skip: "needs git and a git checkout"
    end

    test "local-formula.sh: a real archive with its checksum", %{tmp_dir: tmp} do
      env = [{"TMPDIR", tmp}]
      assert {_, 2} = formula("local-formula.sh", ["--revision", "x"], env)
      assert File.ls!(tmp) == []
      assert {out, 0} = formula("local-formula.sh", ["--revision", "1", "HEAD"], env)
      file = out |> String.split("\n", trim: true) |> List.last()
      dir = Path.dirname(file)
      assert Path.dirname(dir) == Expipe.ProcessCase.physical_path(tmp)
      assert Path.basename(dir) =~ ~r/^expipe-formula\./
      formula = File.read!(file)

      assert [_, archive, version] =
               Regex.run(~r|url "file://(.*/expipe-(.*)\.tar\.gz)"|, formula)

      assert version == @version

      # Homebrew reads 0.1.0-rc.2 from expipe-0.1.0-rc.2.dev.tar.gz, so only a development
      # version is written down; `brew audit` rejects the line for the others.
      if @version =~ ~r/dev$/,
        do: assert(formula =~ ~s(\n  version "#{@version}"\n)),
        else: refute(formula =~ ~r/^  version/m)

      sha = :crypto.hash(:sha256, File.read!(archive)) |> Base.encode16(case: :lower)
      assert formula =~ ~s(sha256 "#{sha}"\n)
      assert formula =~ "revision 1\n"
      assert formula =~ "\n# LOCAL TEST FORMULA, not for publication"

      {list, 0} = System.cmd("tar", ["-tzf", archive])
      assert "expipe-#{version}/Makefile" in String.split(list, "\n")

      assert {"local-formula: no such commit" <> _, 2} =
               formula("local-formula.sh", ["nope"], env)

      # The same as a tap, in one directory and marked as a test.
      tap = Path.join(tmp, "tap")
      assert {_, 2} = formula("make-tap.sh", ["local", tap, "nope"])
      refute File.exists?(tap)
      assert {_, 0} = formula("make-tap.sh", ["local", tap, "--revision", "1", "HEAD"])
      assert File.read!(Path.join(tap, "README.md")) =~ "Local test tap, not for publication"
      formula = File.read!(Path.join(tap, "Formula/expipe.rb"))
      assert [_, archive] = Regex.run(~r|url "file://(.*)"|, formula)
      assert String.starts_with?(archive, Expipe.ProcessCase.physical_path(tap) <> "/")
      assert File.exists?(archive)

      sha = String.duplicate("0a", 32)
      release = ["release", tap, "https://example.invalid/v1.2.3.tar.gz", sha, "1.2.3"]
      assert {"make-tap: " <> message, 2} = formula("make-tap.sh", release)
      assert message =~ "local test tap"
    end
  end
end
