defmodule Expipe.MakeTapTest do
  # packaging/homebrew/make-tap.sh writes the files of the Homebrew tap into a directory
  # that the caller names. A wrong name must not cost anybody a file: every
  # refusal here compares the whole tree before and after, with contents and modes.
  # Needs git, and neither brew nor a network.
  use ExUnit.Case, async: true

  @moduletag :tmp_dir
  unless System.find_executable("git"), do: @moduletag(skip: "needs git")

  @root Path.expand("../..", __DIR__)
  @make_tap "packaging/homebrew/make-tap.sh"
  @sha String.duplicate("0a", 32)
  @url "https://example.invalid/archive/refs/tags/v1.2.3.tar.gz"
  @release [@url, @sha, "1.2.3"]
  @newer ["https://example.invalid/archive/refs/tags/v1.3.0.tar.gz", @sha, "1.3.0"]
  # The three files that every tap has, and the ones that taps of 0.1.0-rc.1 can lack.
  @files ["Formula/expipe.rb", "LICENSE", "README.md"]
  @workflow [
    ".github/scripts/install-test.sh",
    ".github/scripts/pty-session.py",
    ".github/workflows/install.yml"
  ]
  # In the order in which the script names them.
  @listed [List.last(@workflow) | Enum.drop(@workflow, -1)]
  @scripts tl(@listed)
  @all @workflow ++ @files
  @texts @all -- ["Formula/expipe.rb"]
  # The tap as it was published for 0.1.0-rc.1, with a README that was changed by hand.
  @published Path.join(@root, "test/homebrew/tap-0.1.0-rc.1")

  # Nobody is refused by a mode who may do everything.
  @root_user match?({"0\n", 0}, System.cmd("id", ["-u"]))

  # LC_ALL is not set here: the scripts must not depend on the locale of the user.
  defp env(tmp, extra \\ []) do
    [
      {"HOME", tmp},
      {"TMPDIR", scratch(tmp)},
      {"GIT_CONFIG_GLOBAL", "/dev/null"},
      {"GIT_CONFIG_NOSYSTEM", "1"}
      | for(name <- ~w(GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE), do: {name, nil})
    ] ++ extra
  end

  # The temporary files of the script go here, so that a test sees what is left of them.
  defp scratch(tmp) do
    dir = Path.join(tmp, "scratch")
    File.mkdir_p!(dir)
    dir
  end

  defp make_tap(args, tmp, opts \\ []) do
    script = Keyword.get(opts, :script, Path.join(Keyword.get(opts, :root, @root), @make_tap))
    umask = Keyword.get(opts, :umask, "022")

    System.cmd("/bin/sh", ["-c", "umask #{umask}; exec /bin/sh \"$@\"", "sh", script | args],
      cd: Keyword.get(opts, :cd, tmp),
      env: env(tmp, Keyword.get(opts, :env, [])),
      stderr_to_stdout: true
    )
  end

  defp release(dir, tmp, args \\ @release, opts \\ []),
    do: make_tap(["release", dir | args], tmp, opts)

  defp git(dir, args, tmp) do
    identity = ["-c", "user.name=Test", "-c", "user.email=test@example.invalid"]
    result = System.cmd("git", identity ++ args, cd: dir, env: env(tmp), stderr_to_stdout: true)
    assert {out, 0} = result
    out
  end

  # A command that the script finds before the real one. `body` can call "$real".
  defp fake(tmp, name, body) do
    bin = Path.join(tmp, "bin")
    File.mkdir_p!(bin)
    file = Path.join(bin, name)
    File.write!(file, "#!/bin/sh\nreal=#{System.find_executable(name)}\n" <> body)
    File.chmod!(file, 0o755)
    {"PATH", bin <> ":" <> System.get_env("PATH")}
  end

  defp repository(dir, tmp) do
    File.mkdir_p!(dir)
    git(dir, ["init", "-q"], tmp)
    dir
  end

  defp mode(path), do: Bitwise.band(File.lstat!(path).mode, 0o777)

  defp commit(dir, tmp) do
    git(dir, ["add", "-A"], tmp)
    git(dir, ["commit", "-qm", "state"], tmp)
  end

  defp write(dir, files) do
    for {path, text} <- files do
      file = Path.join(dir, path)
      File.mkdir_p!(Path.dirname(file))
      File.write!(file, text)
    end

    dir
  end

  # Every entry below `dir`, links not followed: type, mode, and content or target.
  defp tree(dir) do
    case File.ls(dir) do
      {:ok, names} -> names |> Enum.sort() |> Enum.flat_map(&entry(Path.join(dir, &1)))
      {:error, reason} -> reason
    end
  end

  defp entry(path) do
    stat = File.lstat!(path)

    case stat.type do
      :directory -> [{path, :directory, stat.mode} | tree(path)]
      :symlink -> [{path, :symlink, File.read_link!(path)}]
      :regular -> [{path, stat.mode, File.read!(path)}]
      type -> [{path, type, stat.mode}]
    end
  end

  # Refused with a message of its own, and nothing below `tmp` is different.
  defp assert_refused(args, tmp, pattern, opts \\ []) do
    scratch(tmp)
    before = tree(tmp)
    {out, status} = make_tap(args, tmp, opts)
    assert tree(tmp) == before, "changed by #{inspect(args)}:\n#{out}"
    assert status == 2, "status #{status} for #{inspect(args)}:\n#{out}"
    assert out =~ pattern
    out
  end

  defp assert_tap(dir, tmp, [url, sha, version | revision]) do
    formula = File.read!(Path.join(dir, "Formula/expipe.rb"))
    assert formula =~ "\n# Formula of a release.\n"
    assert formula =~ ~s(  url "#{url}"\n)
    assert formula =~ ~s(  sha256 "#{sha}"\n)
    assert url =~ version

    case revision do
      [] -> refute formula =~ ~r/^  revision/m
      [n] -> assert formula =~ "\n  revision #{n}\n"
    end

    for file <- @texts, do: assert({file, read(dir, file)} == {file, template(file)})

    names = for {path, mode, _} <- tree(dir), is_integer(mode), do: Path.relative_to(path, dir)
    assert Enum.reject(names, &String.starts_with?(&1, ".git/")) |> Enum.sort() == @all
    assert File.ls!(scratch(tmp)) == []
  end

  defp read(dir, file), do: File.read!(Path.join(dir, file))

  defp template("LICENSE"), do: read(@root, "LICENSE")
  defp template(file), do: read(Path.join(@root, "packaging/homebrew/tap"), file)

  # A clone of the published tap, as the maintainer has it.
  defp published(tmp, name \\ "published") do
    dir = Path.join(tmp, name)
    File.cp_r!(@published, dir)
    repository(dir, tmp)
    commit(dir, tmp)
    dir
  end

  # The same as the script of 0.1.0-rc.1 wrote it, which knew no workflow.
  defp without_workflow(tmp) do
    dir = Path.join(tmp, "tap")
    File.cp_r!(@published, dir)
    File.rm_rf!(Path.join(dir, ".github"))
    repository(dir, tmp)
    commit(dir, tmp)
    dir
  end

  # A checkout with one commit, as in a repository whose history starts with a release.
  defp checkout(tmp) do
    copy = Path.join(tmp, "checkout")
    File.mkdir_p!(copy)

    for name <- ~w(LICENSE README.md mix.exs packaging) do
      File.cp_r!(Path.join(@root, name), Path.join(copy, name))
    end

    git(copy, ["init", "-q"], tmp)
    commit(copy, tmp)
    assert git(copy, ["rev-list", "--count", "HEAD"], tmp) == "1\n"
    copy
  end

  describe "files of others" do
    test "an unrelated repository keeps its files", %{tmp_dir: tmp} do
      dir = write(Path.join(tmp, "project"), %{"README.md" => "mine", "LICENSE" => "mine too"})
      File.chmod!(Path.join(dir, "LICENSE"), 0o600)
      git(dir, ["init", "-q"], tmp)

      assert_refused(["release", dir | @release], tmp, "neither empty nor a tap")
      commit(dir, tmp)
      assert_refused(["release", dir | @release], tmp, "neither empty nor a tap")
    end

    test "Formula/expipe.rb proves nothing", %{tmp_dir: tmp} do
      for {text, n} <- Enum.with_index(["", "class Expipe < Formula\nend\n", "x"]) do
        dir = write(Path.join(tmp, "tap#{n}"), %{"Formula/expipe.rb" => text})
        assert_refused(["release", dir | @release], tmp, "neither empty nor a tap")
        write(dir, %{"README.md" => "mine", "LICENSE" => "mine"})
        assert_refused(["release", dir | @release], tmp, "neither empty nor a tap")
        git(dir, ["init", "-q"], tmp)
        commit(dir, tmp)
        assert_refused(["release", dir | @release], tmp, "neither empty nor a tap")
      end
    end

    test "one foreign file among those of a tap is enough", %{tmp_dir: tmp} do
      mit = "MIT License\n\nCopyright (c) 2026 Somebody Else\n"

      other =
        "class Expipe < Formula\n  homepage \"https://example.invalid/patsch1/expipe\"\nend\n"

      for {file, text} <- [
            {"README.md", "# Homebrew tap for expipe\n"},
            {"LICENSE", mit},
            {"Formula/expipe.rb", other}
          ] do
        dir = Path.join(tmp, "with-" <> Path.basename(file))
        assert {_, 0} = release(dir, tmp)
        write(dir, %{file => text})
        assert_refused(["release", dir | @newer], tmp, file)
        # Neither does it help that the file is committed.
        git(dir, ["init", "-q"], tmp)
        commit(dir, tmp)
        assert_refused(["release", dir | @newer], tmp, file)
      end
    end

    test "an incomplete tap is not a tap", %{tmp_dir: tmp} do
      for file <- @files do
        dir = Path.join(tmp, "without-" <> Path.basename(file))
        assert {_, 0} = release(dir, tmp)
        File.rm!(Path.join(dir, file))
        assert_refused(["release", dir | @newer], tmp, "it has no file #{file}")
      end
    end

    unless @root_user do
      test "a file that cannot be read", %{tmp_dir: tmp} do
        dir = Path.join(tmp, "tap")
        assert {_, 0} = release(dir, tmp)
        license = Path.join(dir, "LICENSE")
        File.chmod!(license, 0)
        {out, status} = release(dir, tmp, @newer)
        assert {mode(license), status} == {0, 2}
        assert out =~ "LICENSE cannot be read"
        File.chmod!(license, 0o644)
        assert_tap(dir, tmp, @release)
      end
    end

    test "a tap without one of the lines that identify it", %{tmp_dir: tmp} do
      for {file, line} <- [
            {"README.md", ~r/^<!-- Generated by .*\n/m},
            {"LICENSE", ~r/^MIT License\n/m},
            {"LICENSE", ~r/^Copyright .*\n/m},
            {"Formula/expipe.rb", ~r/^class Expipe < Formula\n/m},
            {"Formula/expipe.rb", ~r/^  homepage .*\n/m},
            {"Formula/expipe.rb", ~r/^# Generated by .*\n/m}
          ] do
        dir = Path.join(tmp, "tap")
        File.rm_rf!(dir)
        assert {_, 0} = release(dir, tmp)
        text = File.read!(Path.join(dir, file))
        assert [_] = Regex.scan(line, text)
        write(dir, %{file => String.replace(text, line, "")})
        # Committed, so that only the missing line is a reason.
        repository(dir, tmp)
        commit(dir, tmp)
        assert_refused(["release", dir | @newer], tmp, ~r/#{file} is not/)
      end
    end

    test "a README that only quotes the line of the script", %{tmp_dir: tmp} do
      dir = Path.join(tmp, "tap")
      assert {_, 0} = release(dir, tmp)
      [marker | _] = String.split(File.read!(Path.join(dir, "README.md")), "\n")
      write(dir, %{"README.md" => "I use this: #{marker} ok\nmine\n"})
      repository(dir, tmp)
      commit(dir, tmp)
      assert_refused(["release", dir | @newer], tmp, "README.md is not from make-tap.sh")
    end

    test "any other file, hidden or not", %{tmp_dir: tmp} do
      for name <- ["notes.txt", ".hidden", "\n"] do
        dir = write(Path.join(tmp, "dir#{:erlang.phash2(name)}"), %{name => "x"})
        assert_refused(["release", dir | @release], tmp, "neither empty nor a tap")
        assert_refused(["local", dir], tmp, "neither empty nor a tap")
      end
    end

    test "a repository with commits is not fresh, nor is a broken one", %{tmp_dir: tmp} do
      dir = write(Path.join(tmp, "project"), %{"a" => "x"})
      git(dir, ["init", "-q"], tmp)
      commit(dir, tmp)
      File.rm!(Path.join(dir, "a"))
      assert_refused(["release", dir | @release], tmp, "neither empty nor a tap")

      # The same with an empty index, so that only the commit tells.
      git(dir, ["rm", "-q", "a"], tmp)
      git(dir, ["commit", "-qm", "empty"], tmp)
      assert File.ls!(dir) == [".git"]
      assert git(dir, ["ls-files"], tmp) == ""
      assert_refused(["release", dir | @release], tmp, "not a new one")

      broken = write(Path.join(tmp, "broken"), %{".git/HEAD" => "x"})
      assert_refused(["release", broken | @release], tmp, "neither empty nor a tap")
    end
  end

  describe "a repository that is not new" do
    # The only copy of the file is in the index.
    defp staged(dir, tmp) do
      repository(dir, tmp)
      write(dir, %{"a" => "x"})
      git(dir, ["add", "a"], tmp)
      File.rm!(Path.join(dir, "a"))
      dir
    end

    test "because a file is staged", %{tmp_dir: tmp} do
      dir = staged(Path.join(tmp, "project"), tmp)
      assert_refused(["release", dir | @release], tmp, "not a new one")
    end

    test "also if the environment names another index", %{tmp_dir: tmp} do
      dir = staged(Path.join(tmp, "project"), tmp)
      env = [{"GIT_INDEX_FILE", Path.join(tmp, "no-index")}]
      assert_refused(["release", dir | @release], tmp, "not a new one", env: env)
    end

    test "because .git is a link to another one", %{tmp_dir: tmp} do
      other = repository(Path.join(tmp, "other"), tmp)
      dir = write(Path.join(tmp, "dir"), %{})
      File.mkdir_p!(dir)
      File.ln_s!(Path.join(other, ".git"), Path.join(dir, ".git"))
      assert_refused(["release", dir | @release], tmp, "not a new one")
    end
  end

  describe "symbolic links" do
    test ".. after a link means what it means to ls", %{tmp_dir: tmp} do
      File.mkdir_p!(Path.join(tmp, "real/in"))
      File.ln_s!("real/in", Path.join(tmp, "l"))
      # A tap at the place that the text of the path seems to name.
      assert {_, 0} = release(Path.join(tmp, "n"), tmp)

      for {given, args} <- [
            {"l/../n", @release},
            {"l/../n", @newer},
            {Path.join(tmp, "l") <> "/../n", @release}
          ] do
        assert {out, 0} = release(given, tmp, args)
        assert List.last(String.split(out, "\n", trim: true)) == given
        assert_tap(Path.join(tmp, "real/n"), tmp, args)
        assert_tap(Path.join(tmp, "n"), tmp, @release)
      end
    end

    test "the target", %{tmp_dir: tmp} do
      File.mkdir_p!(Path.join(tmp, "empty"))
      link = Path.join(tmp, "link")
      File.ln_s!("empty", link)

      for dir <- [link, link <> "/", link <> "/.", "link"], kind <- ["release", "local"] do
        args = if kind == "release", do: @release, else: []
        assert_refused([kind, dir | args], tmp, "symbolic link")
      end

      dangling = Path.join(tmp, "dangling")
      File.ln_s!("nowhere", dangling)
      assert_refused(["release", dangling | @release], tmp, "symbolic link")
      assert_refused(["release", Path.join(dangling, "tap") | @release], tmp, "not a directory")
    end

    test "Formula and each of the three files", %{tmp_dir: tmp} do
      for name <- ["Formula" | @files] do
        dir = Path.join(tmp, "tap-" <> Path.basename(name))
        assert {_, 0} = release(dir, tmp)
        # The link leads to the very file, so that only the link is wrong.
        aside = Path.join(tmp, "aside-" <> Path.basename(name))
        File.rename!(Path.join(dir, name), aside)
        File.ln_s!(aside, Path.join(dir, name))
        assert_refused(["release", dir | @newer], tmp, "#{name} is a symbolic link")

        File.rm!(Path.join(dir, name))
        File.ln_s!("nowhere", Path.join(dir, name))
        assert_refused(["release", dir | @newer], tmp, "#{name} is a symbolic link")
      end
    end

    test "another name of the same file keeps the old content", %{tmp_dir: tmp} do
      dir = Path.join(tmp, "tap")
      assert {_, 0} = release(dir, tmp)
      other = Path.join(tmp, "other.rb")
      File.ln!(Path.join(dir, "Formula/expipe.rb"), other)
      old = File.read!(other)
      assert {_, 0} = release(dir, tmp, @newer)
      assert_tap(dir, tmp, @newer)
      assert File.read!(other) == old
    end
  end

  describe "arguments" do
    test "bad ones change nothing", %{tmp_dir: tmp} do
      dir = Path.join(tmp, "new")
      tap = Path.join(tmp, "tap")
      assert {_, 0} = release(tap, tmp)

      for args <- [[], ["release"], ["local"], ["release", ""], ["local", ""], ["--help"]] do
        assert_refused(args, tmp, "make-tap: ")
      end

      assert_refused(["release", "" | @release], tmp, "empty")

      for dir <- [dir, tap],
          args <- [
            ["publish", dir | @release],
            ["", dir | @release],
            ["release", dir],
            ["release", dir, @url],
            ["release", dir, @url, @sha],
            ["release", dir | @release] ++ ["1", "extra"],
            ["release", dir | @release] ++ [""],
            ["release", dir | @release] ++ ["x"],
            ["release", dir | @release] ++ ["-1"],
            ["release", dir | @release] ++ ["08"],
            ["release", dir | @release] ++ ["00"],
            ["release", dir | @release] ++ ["1.5"],
            ["release", dir | @release] ++ ["1234567890"],
            ["release", dir | @release] ++ [String.duplicate("9", 23)],
            ["release", dir, "", @sha, "1.2.3"],
            ["release", dir, "https://", @sha, "1.2.3"],
            ["release", dir, "http://example.invalid/v1.2.3.tar.gz", @sha, "1.2.3"],
            ["release", dir, "file:///x/expipe-1.2.3.tar.gz", @sha, "1.2.3"],
            ["release", dir, "https://example.invalid/a b", @sha, "1.2.3"],
            ["release", dir, ~S(https://example.invalid/"#{x}), @sha, "1.2.3"],
            ["release", dir, @url, "", "1.2.3"],
            ["release", dir, @url, "0a", "1.2.3"],
            ["release", dir, @url, String.upcase(@sha), "1.2.3"],
            ["release", dir, @url, @sha, ""],
            ["release", dir, @url, @sha, "v1.2.3"],
            ["release", dir, @url, @sha, "1.2"],
            # Not the version in the address.
            ["release", dir, @url, @sha, "9.9.9"],
            ["local", dir, ""],
            ["local", dir, "--revision"],
            ["local", dir, "--revision", ""],
            ["local", dir, "HEAD", "extra"]
          ] do
        assert_refused(args, tmp, ~r/^(make-tap|fill-formula|local-formula): /m)
      end
    end

    test "ranges of characters are the same in every locale", %{tmp_dir: tmp} do
      dir = Path.join(tmp, "new")
      latest = "https://example.invalid/latest.tar.gz"

      # A locale that the machine does not have has no effect.
      for locale <- ["de_DE.UTF-8", "en_US.UTF-8", "C"],
          {args, message} <- [
            {[@url, String.upcase(@sha), "1.2.3"], "SHA256 must be"},
            {[latest, @sha, "1.2.3ä"], "bad VERSION"},
            {["https://example.invalid/ä", @sha, "1.2.3"], "URL has characters"}
          ] do
        assert_refused(["release", dir | args], tmp, message, env: [{"LC_ALL", locale}])
      end

      for locale <- ["de_DE.UTF-8", "en_US.UTF-8"] do
        dir = Path.join(tmp, "Größe-" <> locale)
        assert {_, 0} = release(dir, tmp, @release, env: [{"LC_ALL", locale}])
        assert_tap(dir, tmp, @release)
      end
    end

    test "the name of the directory is printed as it is", %{tmp_dir: tmp} do
      for name <- [~S(x\ny), ~S(a\c b), "-n", "-e"] do
        assert {out, 0} = release(name, tmp)
        assert String.ends_with?(out, "(release)\n#{name}\n")
        assert_tap(Path.join(tmp, name), tmp, @release)
        write(tmp, %{Path.join(name, "mine") => "x", Path.join(name, "README.md") => "x"})
        assert assert_refused(["release", name | @release], tmp, "nor a tap") =~ "/#{name} ("
      end

      for name <- ["tap\n", "a\nb", "\n/tap"] do
        assert_refused(["release", Path.join(tmp, name) | @release], tmp, "has a line break")
      end
    end

    test "CDPATH leads to no other checkout", %{tmp_dir: tmp} do
      root = checkout(tmp)
      other = Path.join(tmp, "other")
      File.mkdir_p!(Path.join(other, "packaging/homebrew"))
      dir = Path.join(tmp, "tap")
      opts = [script: @make_tap, cd: root, env: [{"CDPATH", other}]]
      assert {_, 0} = release(dir, tmp, @release, opts)
      assert_tap(dir, tmp, @release)
    end

    test "the root directory", %{tmp_dir: tmp} do
      for dir <- ["/", "//", "/."] do
        assert_refused(["release", dir | @release], tmp, "root directory")
      end
    end

    unless @root_user do
      test "a directory that cannot be entered is named", %{tmp_dir: tmp} do
        dir = Path.join(tmp, "closed")
        File.mkdir_p!(dir)
        File.chmod!(dir, 0)
        {out, status} = release(dir, tmp)
        File.chmod!(dir, 0o755)
        assert status == 2
        assert out =~ "make-tap: cannot enter #{dir}\n"
        assert File.ls!(dir) == []
      end
    end

    test "bad ones of a local tap that need the checkout", %{tmp_dir: tmp} do
      root = checkout(tmp)
      dir = Path.join(tmp, "new/tap")
      opts = [root: root]
      assert_refused(["local", dir, "nope"], tmp, "no such commit", opts)
      assert_refused(["local", dir, "--revision", "x"], tmp, "REVISION must be a number", opts)
      assert_refused(["local", dir <> " b"], tmp, "characters that need encoding", opts)
    end

    test "the target is a file, or below one", %{tmp_dir: tmp} do
      file = Path.join(tmp, "file")
      File.write!(file, "mine")

      for dir <- [file, Path.join(file, "tap"), Path.join(file, "a/b")] do
        assert_refused(["release", dir | @release], tmp, "not a directory")
        assert_refused(["local", dir], tmp, "not a directory")
      end
    end

    test "a missing part of the path with ..", %{tmp_dir: tmp} do
      dir = Path.join(tmp, "missing") <> "/../tap"
      assert_refused(["release", dir | @release], tmp, "..")
    end
  end

  describe "the source checkout" do
    test "is no target, nor is a directory inside it", %{tmp_dir: tmp} do
      root = checkout(tmp)
      File.mkdir_p!(Path.join(root, "empty"))
      File.ln_s!(root, Path.join(tmp, "alias"))

      for dir <- [
            root,
            Path.join(root, "packaging/homebrew/tap"),
            Path.join(root, "empty"),
            Path.join(root, "new/tap"),
            Path.join(tmp, "alias/new")
          ] do
        assert_refused(["release", dir | @release], tmp, "source checkout", root: root)
        assert_refused(["local", dir], tmp, ~r/source checkout|git repository/, root: root)
      end

      assert_refused(["release", "." | @release], tmp, "source checkout", root: root, cd: root)

      # Another spelling is the same directory where the file system ignores the case.
      other_case = Path.join(tmp, "CHECKOUT")

      if File.exists?(other_case) do
        for dir <- [other_case, Path.join(other_case, "empty"), Path.join(other_case, "new")] do
          assert_refused(["release", dir | @release], tmp, "source checkout", root: root)
        end
      end

      # The tests of this repository work below tmp/, which git ignores.
      File.mkdir_p!(Path.join(root, "tmp"))
      assert {_, 0} = release(Path.join(root, "tmp/tap"), tmp, @release, root: root)
    end
  end

  describe "a new release tap" do
    test "in a directory that does not exist, also below a missing one", %{tmp_dir: tmp} do
      for path <- ["tap", "a/b c/tap", "with-slash/"] do
        dir = Path.join(tmp, path)
        assert {out, 0} = release(dir, tmp)
        assert List.last(String.split(out, "\n", trim: true)) == dir
        assert_tap(dir, tmp, @release)
      end

      assert {_, 0} = release("-relative", tmp)
      assert_tap(Path.join(tmp, "-relative"), tmp, @release)
    end

    test "in an empty directory and in a fresh repository", %{tmp_dir: tmp} do
      dir = Path.join(tmp, "empty")
      File.mkdir_p!(dir)
      assert {_, 0} = release(dir, tmp)
      assert_tap(dir, tmp, @release)

      dir = Path.join(tmp, "fresh")
      File.mkdir_p!(dir)
      git(dir, ["init", "-q"], tmp)
      assert {_, 0} = release(dir, tmp, @release ++ ["2"])
      assert_tap(dir, tmp, @release ++ ["2"])
    end

    test "can be read by everybody, whatever the umask is", %{tmp_dir: tmp} do
      dir = Path.join(tmp, "tap")

      for umask <- ["077", "000"], args <- [@release, @newer] do
        assert {_, 0} = release(dir, tmp, args, umask: umask)
        for file <- @all, do: assert({file, mode(Path.join(dir, file))} == {file, 0o644})

        for name <- ["Formula", ".github", ".github/scripts", ".github/workflows"],
            do: assert({name, mode(Path.join(dir, name))} == {name, 0o755})

        # The next run repairs an old one.
        File.chmod!(Path.join(dir, "Formula"), 0o700)
        for file <- @all, do: File.chmod!(Path.join(dir, file), 0o600)
      end
    end

    test "the formula names the version if Homebrew would read another one", %{tmp_dir: tmp} do
      for {version, named?} <- [
            {"0.1.0", false},
            {"0.1.0-rc.2", false},
            {"0.1.0-rc.2.dev", true},
            {"0.1.1-dev", true}
          ],
          name <- ["v#{version}", "expipe-#{version}"] do
        dir = Path.join(tmp, name)
        args = ["https://example.invalid/#{name}.tar.gz", @sha, version]
        assert {_, 0} = release(dir, tmp, args)

        assert {name, read(dir, "Formula/expipe.rb") =~ ~s(\n  version "#{version}"\n)} ==
                 {name, named?}

        # And the script recognizes its own formula afterwards.
        assert {_, 0} = release(dir, tmp, args)
      end
    end

    test "the formula is Ruby", %{tmp_dir: tmp} do
      dir = Path.join(tmp, "tap")
      assert {_, 0} = release(dir, tmp, ["https://example.invalid/latest.tgz", @sha, "1.2.3"])
      formula = Path.join(dir, "Formula/expipe.rb")
      assert File.read!(formula) =~ ~s(\n  version "1.2.3"\n)

      if ruby = System.find_executable("ruby") do
        assert {_, 0} = System.cmd(ruby, ["-c", formula], stderr_to_stdout: true)
      end
    end
  end

  describe "an existing release tap" do
    test "gets a newer release, committed or not", %{tmp_dir: tmp} do
      dir = Path.join(tmp, "tap")
      assert {_, 0} = release(dir, tmp)
      assert {_, 0} = release(dir, tmp, @release ++ ["1"])
      assert_tap(dir, tmp, @release ++ ["1"])

      git(dir, ["init", "-q"], tmp)
      # Not committed, but exactly what the script writes: nothing can be lost.
      assert {_, 0} = release(dir, tmp)
      assert_tap(dir, tmp, @release)
      commit(dir, tmp)
      assert {_, 0} = release(dir, tmp, @newer)
      assert_tap(dir, tmp, @newer)
      assert git(dir, ["status", "--porcelain"], tmp) == " M Formula/expipe.rb\n"
      commit(dir, tmp)

      clone = Path.join(tmp, "clone")
      git(tmp, ["clone", "-q", dir, clone], tmp)
      assert {_, 0} = release(clone, tmp, @newer ++ ["1"])
      assert_tap(clone, tmp, @newer ++ ["1"])
    end

    test "is recognized with the texts of another version, if committed", %{tmp_dir: tmp} do
      dir = Path.join(tmp, "tap")
      assert {_, 0} = release(dir, tmp)
      git(dir, ["init", "-q"], tmp)

      for file <- @files do
        path = Path.join(dir, file)

        File.write!(
          path,
          String.replace(File.read!(path), ~r/^.*(pipes|sublicense,|desc) .*$/m, "other")
        )
      end

      write(dir, %{"NOTES.txt" => "kept"})
      assert_refused(["release", dir | @newer], tmp, "not committed")
      commit(dir, tmp)
      other = Map.new(["README.md", "LICENSE"], &{&1, read(dir, &1)})

      # The formula is new, the texts stay as somebody has made them.
      assert {out, 0} = release(dir, tmp, @newer)
      assert out =~ "kept README.md and LICENSE"
      assert git(dir, ["status", "--porcelain"], tmp) == " M Formula/expipe.rb\n"
      for {file, text} <- other, do: assert(read(dir, file) == text)

      # They are replaced on request only.
      assert {out, 0} = make_tap(["release", "--update-texts", dir | @newer], tmp)
      refute out =~ "kept"
      assert File.read!(Path.join(dir, "NOTES.txt")) == "kept"
      File.rm!(Path.join(dir, "NOTES.txt"))
      assert_tap(dir, tmp, @newer)
    end

    # What the message says has to work.
    test "says how to go on with a changed file that git does not have", %{tmp_dir: tmp} do
      for {file, n} <- Enum.with_index(["README.md", hd(@workflow)]) do
        dir = Path.join(tmp, "tap#{n}")
        assert {_, 0} = release(dir, tmp)
        git(dir, ["init", "-q"], tmp)
        # Everything but this file is in the last commit.
        text = read(dir, file)
        File.rm!(Path.join(dir, file))
        commit(dir, tmp)
        write(dir, %{file => text <> "\n# mine\n"})

        out = assert_refused(["release", dir | @newer], tmp, "#{file} has changes")
        refute out =~ "checkout HEAD"
        assert [_, command] = Regex.run(~r/`(git add [^`]*)`/, out)
        assert {_, 0} = System.cmd("/bin/sh", ["-c", command], cd: dir, env: env(tmp))
        commit(dir, tmp)
        assert {out, 0} = release(dir, tmp, @newer)
        assert out =~ "kept #{file}"
      end
    end

    test "with changes that would be lost is refused", %{tmp_dir: tmp} do
      dir = Path.join(tmp, "tap")

      for file <- @all do
        File.rm_rf!(dir)
        assert {_, 0} = release(dir, tmp)
        path = Path.join(dir, file)
        original = File.read!(path)

        # Without a repository there is no other copy at all.
        File.write!(path, original <> "\n# mine\n")
        assert_refused(["release", dir | @newer], tmp, file)
        assert_refused(["release", "--update-texts", dir | @newer], tmp, file)
        File.write!(path, original)

        git(dir, ["init", "-q"], tmp)
        commit(dir, tmp)
        File.write!(path, original <> "\n# mine\n")
        out = assert_refused(["release", dir | @newer], tmp, "not committed")
        assert out =~ file
        assert out =~ "commit"

        # In the index it is not safe yet, and git can be told not to look.
        git(dir, ["add", file], tmp)
        assert_refused(["release", dir | @newer], tmp, "not committed")
        git(dir, ["update-index", "--assume-unchanged", file], tmp)
        assert_refused(["release", dir | @newer], tmp, "not committed")
        git(dir, ["update-index", "--no-assume-unchanged", file], tmp)

        commit(dir, tmp)
        assert {_, 0} = release(dir, tmp, @newer)

        # A formula is what this script is for; a change of another file stays.
        if file != "Formula/expipe.rb" do
          assert read(dir, file) == original <> "\n# mine\n"
          assert {_, 0} = make_tap(["release", "--update-texts", dir | @newer], tmp)
        end

        assert_tap(dir, tmp, @newer)
      end
    end
  end

  # test/homebrew/tap-0.1.0-rc.1 has the files of the public repository, unchanged.
  describe "the published tap of 0.1.0-rc.1" do
    @rc1 [
      "https://github.com/patsch1/expipe/archive/refs/tags/v0.1.0-rc.1.tar.gz",
      "fea1362e288a7e19f88d88578680e447426bb97a45e064e07f22e2621e9ad52b",
      "0.1.0-rc.1"
    ]
    @rc2 [
      "https://github.com/patsch1/expipe/archive/refs/tags/v0.1.0-rc.2.tar.gz",
      @sha,
      "0.1.0-rc.2"
    ]

    # So the scripts of its install test, which have changed since, do not get there without
    # --update-texts. The release procedure asks for it and compares them.
    test "gets a new formula and nothing else", %{tmp_dir: tmp} do
      dir = published(tmp)
      assert {out, 0} = release(dir, tmp, @rc2)
      assert out =~ "kept README.md, #{Enum.join(@scripts, " and ")}, which"
      for file <- @scripts, do: refute(read(dir, file) == template(file))
      assert git(dir, ["status", "--porcelain"], tmp) == " M Formula/expipe.rb\n"

      # Of the formula only what belongs to the release.
      diff = git(dir, ["diff", "--unified=0", "--", "Formula"], tmp)
      changed = for "+  " <> line <- String.split(diff, "\n"), do: line
      assert changed == [~s(url "#{hd(@rc2)}"), ~s(sha256 "#{@sha}")]
    end

    test "is the same after a run for the same version", %{tmp_dir: tmp} do
      dir = published(tmp)
      assert {_, 0} = release(dir, tmp, @rc1)
      assert git(dir, ["status", "--porcelain"], tmp) == ""

      assert {_, 0} = release(dir, tmp, @rc1 ++ ["1"])
      assert git(dir, ["diff", "--stat"], tmp) =~ "1 file changed, 1 insertion(+)"
    end

    test "gets the texts of this version on request", %{tmp_dir: tmp} do
      dir = published(tmp)
      assert {out, 0} = make_tap(["release", "--update-texts", dir | @rc2], tmp)
      refute out =~ "kept"
      assert_tap(dir, tmp, @rc2)
      for file <- @scripts, do: assert(read(dir, file) == template(file))
    end

    # What the script of 0.1.0-rc.1 wrote had no workflow.
    test "is accepted without the workflow, which it gets", %{tmp_dir: tmp} do
      dir = without_workflow(tmp)
      assert {out, 0} = release(dir, tmp, @rc2)
      assert out =~ "added #{hd(@listed)}, "
      refute out =~ "deleted"
      for file <- @workflow, do: assert(read(dir, file) == template(file))
      assert git(dir, ["diff", "--name-only"], tmp) == "Formula/expipe.rb\n"
    end

    test "the workflow file of this version is the one that was tested there" do
      file = hd(@listed)
      assert read(@published, file) == template(file)
    end
  end

  describe "the workflow files" do
    test "that were changed in the tap stay, and those of others too", %{tmp_dir: tmp} do
      dir = published(tmp)
      mine = %{hd(@listed) => "# mine\n", ".github/workflows/other.yml" => "name: Other\n"}
      write(dir, mine)
      commit(dir, tmp)
      assert {out, 0} = release(dir, tmp, @newer)
      assert out =~ "kept README.md, #{hd(@listed)}, #{Enum.join(@scripts, " and ")}, which"
      for {file, text} <- mine, do: assert(read(dir, file) == text)

      assert {_, 0} = make_tap(["release", "--update-texts", dir | @newer], tmp)
      assert read(dir, hd(@listed)) == template(hd(@listed))
      assert read(dir, ".github/workflows/other.yml") == "name: Other\n"
    end

    test "deleted with a commit stay deleted, and are named", %{tmp_dir: tmp} do
      for {gone, n} <- Enum.with_index([@listed, [hd(@listed)], tl(@listed)]) do
        dir = published(tmp, "tap#{n}")
        git(dir, ["rm", "-q", "--" | gone], tmp)
        commit(dir, tmp)
        # Later commits, also on a branch that was merged, hide nothing.
        git(dir, ["switch", "-q", "-c", "side", "HEAD^"], tmp)
        write(dir, %{"NOTES.txt" => "x"})
        commit(dir, tmp)
        git(dir, ["merge", "-q", "--no-edit", "-"], tmp)

        assert {out, 0} = release(dir, tmp, @newer)
        assert out =~ ~r/left out #{Regex.escape(hd(gone))}.*deleted.*--update-texts/s
        refute out =~ "added"
        for file <- gone, do: refute(File.exists?(Path.join(dir, file)))
        # No empty directories either, which git would not show.
        assert File.exists?(Path.join(dir, ".github")) == (gone != @listed)
        assert git(dir, ["status", "--porcelain"], tmp) == " M Formula/expipe.rb\n"

        assert {out, 0} = make_tap(["release", "--update-texts", dir | @newer], tmp)
        assert out =~ "added"
        for file <- @workflow, do: assert(read(dir, file) == template(file))
      end
    end

    # A shallow clone does not know that they were deleted.
    test "that come back without a word of the history are named", %{tmp_dir: tmp} do
      dir = published(tmp)
      git(dir, ["rm", "-q", "--" | @workflow], tmp)
      commit(dir, tmp)
      clone = Path.join(tmp, "clone")
      git(tmp, ["clone", "-q", "--depth", "1", "file://" <> dir, clone], tmp)
      assert {out, 0} = release(clone, tmp, @newer)
      assert out =~ ~r/added #{Regex.escape(hd(@listed))}, .*last commit/s
    end

    test "deleted without a commit are a change that would be lost", %{tmp_dir: tmp} do
      dir = published(tmp)
      File.rm!(Path.join(dir, hd(@workflow)))
      assert_refused(["release", dir | @newer], tmp, "#{hd(@workflow)} was deleted")
    end

    test "and their directories are no links and nothing else", %{tmp_dir: tmp} do
      for {name, n} <-
            Enum.with_index([".github", ".github/scripts", ".github/workflows"] ++ @workflow) do
        dir = published(tmp, "tap#{n}")
        path = Path.join(dir, name)
        aside = Path.join(tmp, "aside#{n}")
        File.rename!(path, aside)
        File.ln_s!(aside, path)
        assert_refused(["release", dir | @newer], tmp, "#{name} is a symbolic link")
        File.rm!(path)
        # A file in the place of a directory, and the other way round.
        if name in @workflow, do: File.mkdir!(path), else: File.write!(path, "x")
        assert_refused(["release", dir | @newer], tmp, "#{name} is not a")
      end
    end

    test "are taken back after a failure, with their directories", %{tmp_dir: tmp} do
      path =
        fake(tmp, "mv", """
        for last; do :; done
        case $last in
          */Formula/expipe.rb) [ -e "#{tmp}/failed" ] || { : > "#{tmp}/failed"; exit 1; } ;;
        esac
        exec "$real" "$@"
        """)

      dir = without_workflow(tmp)
      before = tree(dir)
      assert {out, 2} = release(dir, tmp, @newer, env: [path])
      assert File.exists?(Path.join(tmp, "failed"))
      assert out =~ "is as it was before"
      assert tree(dir) == before
    end
  end

  describe "a failure half-way" do
    test "while the files are made", %{tmp_dir: tmp} do
      root = checkout(tmp)
      tap = Path.join(tmp, "tap")
      assert {_, 0} = release(tap, tmp, @release, root: root)
      # Committed, so that the files are accepted without the script that is broken now.
      git(tap, ["init", "-q"], tmp)
      commit(tap, tmp)
      fill = Path.join(root, "packaging/homebrew/fill-formula.sh")
      File.write!(fill, "echo 'class Expipe'\necho 'fill-formula: broken' >&2\nexit 2\n")

      for dir <- [tap, Path.join(tmp, "a/new")],
          args <- [["release", dir | @newer], ["local", dir]] do
        assert_refused(args, tmp, ~r/broken|not for publication/, root: root)
      end
    end

    test "while they are put in place", %{tmp_dir: tmp} do
      # An mv that fails for the last file, when the others are there already.
      path =
        fake(tmp, "mv", """
        for last; do :; done
        case $last in
          */Formula/expipe.rb) [ -e "#{tmp}/failed" ] || { : > "#{tmp}/failed"; exit 1; } ;;
        esac
        exec "$real" "$@"
        """)

      root = checkout(tmp)
      tap = Path.join(tmp, "tap")
      local = Path.join(tmp, "local")
      empty = Path.join(tmp, "empty")
      assert {_, 0} = release(tap, tmp)
      assert {_, 0} = make_tap(["local", local], tmp, root: root)
      File.mkdir_p!(empty)

      for args <- [
            ["release", tap | @newer],
            ["release", empty | @newer],
            ["release", Path.join(tmp, "a/new") | @newer],
            # The archive is taken back, too.
            ["local", local, "--revision", "1"],
            ["local", empty],
            ["local", Path.join(tmp, "a/new")]
          ] do
        scratch(tmp)
        before = tree(tmp)
        assert {out, 2} = make_tap(args, tmp, root: root, env: [path])
        assert File.exists?(Path.join(tmp, "failed")), out
        File.rm!(Path.join(tmp, "failed"))
        assert tree(tmp) == before, out
        assert out =~ ~r/^make-tap: failed; .* is as it was before$/m
      end
    end

    test "by a signal", %{tmp_dir: tmp} do
      # Sent by the second mv, when one file is in place.
      path =
        fake(tmp, "mv", """
        echo x >> "#{tmp}/count"
        [ "$(grep -c x "#{tmp}/count")" -ne 3 ] || kill -s "$SIGNAL" "$PPID"
        exec "$real" "$@"
        """)

      tap = Path.join(tmp, "tap")
      assert {_, 0} = release(tap, tmp)

      for signal <- ["HUP", "INT", "TERM"], heeded?(signal) do
        before = tree(tmp)
        {out, status} = release(tap, tmp, @newer, env: [path, {"SIGNAL", signal}])
        File.rm!(Path.join(tmp, "count"))
        assert {signal, status} == {signal, 2}, out
        assert tree(tmp) == before, out
        assert out =~ "make-tap: failed; "
      end
    end

    # A shell cannot trap a signal that was ignored when it started, as with nohup.
    defp heeded?(signal) do
      script = "trap 'exit 7' #{signal}; kill -s #{signal} $$; exit 0"
      match?({_, 7}, System.cmd("/bin/sh", ["-c", script]))
    end

    test "an archive directory with the name of the new one stays", %{tmp_dir: tmp} do
      # Names from mktemp do not repeat, so this one makes them repeat.
      path =
        fake(tmp, "mktemp", """
        case $2 in
          */expipe-formula.*) mkdir "${2%.*}.same" && echo "${2%.*}.same" ;;
          *) exec "$real" "$@" ;;
        esac
        """)

      opts = [root: checkout(tmp), env: [path]]
      dir = Path.join(tmp, "tap")
      assert {_, 0} = make_tap(["local", dir], tmp, opts)
      assert_refused(["local", dir], tmp, "expipe-formula.same exists; try again", opts)
    end

    unless @root_user do
      test "because a directory is read-only", %{tmp_dir: tmp} do
        tap = Path.join(tmp, "parent/tap")
        assert {_, 0} = release(tap, tmp)
        parent = Path.dirname(tap)

        for {closed, dir, message} <- [
              {parent, tap, "cannot make the lock next to"},
              {parent, Path.join(parent, "new"), "cannot make the lock next to"},
              {parent, Path.join(parent, "a/new"), "cannot make the lock next to"},
              {tap, tap, "failed; "},
              {Path.join(tap, "Formula"), tap, "failed; "}
            ] do
          File.chmod!(closed, 0o555)
          before = tree(tmp)
          {out, status} = release(dir, tmp, @newer)
          unchanged = tree(tmp) == before
          File.chmod!(closed, 0o755)
          assert {status, unchanged} == {2, true}, out
          assert out =~ message
          assert out =~ ~r/is unchanged|is as it was before/
        end

        assert_tap(tap, tmp, @release)
      end
    end
  end

  describe "two runs at the same time" do
    # Starts both and gives their results. `:then` is called when one of them has ended.
    defp both(dirs, tmp, opts) do
      {ended, opts} = Keyword.pop(opts, :then, fn -> :ok end)

      Enum.zip(dirs, [@release, @newer])
      |> Enum.map(fn {dir, args} ->
        Task.async(fn ->
          result = release(dir, tmp, args, opts)
          ended.()
          result
        end)
      end)
      |> Task.await_many(30_000)
    end

    # The tap is complete and from the run that succeeded; nothing else is left.
    defp assert_one_run(dir, tmp, results) do
      wins = for {{_, 0}, args} <- Enum.zip(results, [@release, @newer]), do: args
      for {out, 2} <- results, do: assert(out =~ ~r/^make-tap: .*(another run|the lock)/m)
      formulas = for args <- wins, do: formula(args)
      assert File.read!(Path.join(dir, "Formula/expipe.rb")) in formulas
      assert_tap(dir, tmp, Enum.find(wins, &(formula(&1) == formula_of(dir))))
      assert Enum.filter(File.ls!(Path.dirname(dir)), &(&1 =~ "lock")) == []
      length(wins)
    end

    defp formula_of(dir), do: File.read!(Path.join(dir, "Formula/expipe.rb"))

    defp formula(args) do
      script = Path.join(@root, "packaging/homebrew/fill-formula.sh")
      {out, 0} = System.cmd("/bin/sh", [script | args])
      out
    end

    test "exactly one succeeds, if the other comes while it writes", %{tmp_dir: tmp} do
      # The run that gets to its first mv waits there until the other one has ended.
      go = Path.join(tmp, "go")

      path =
        fake(tmp, "mv", """
        i=0
        while [ ! -e "#{go}" ]; do
          i=$((i + 1))
          [ $i -lt 200 ] || exit 1
          sleep 0.05
        done
        exec "$real" "$@"
        """)

      File.mkdir_p!(Path.join(tmp, "links"))
      File.ln_s!(tmp, Path.join(tmp, "links/here"))

      # On an existing tap (the second time), a new one, and one with two names.
      for name <- ["tap", "tap", "a/b/new", "tap"] do
        dir = Path.join(tmp, name)
        dirs = [dir, Path.join([tmp, "links/here", name])]
        opts = [env: [path], then: fn -> File.write!(go, "") end]
        results = both(dirs, tmp, opts)
        File.rm!(go)
        assert assert_one_run(dir, tmp, results) == 1, inspect(results)
      end
    end

    test "a success is complete, however they meet", %{tmp_dir: tmp} do
      for n <- 1..12 do
        dir = Path.join(tmp, if(rem(n, 2) == 0, do: "tap", else: "new#{n}/tap"))
        results = both([dir, dir], tmp, [])
        assert assert_one_run(dir, tmp, results) in 1..2, inspect(results)
      end
    end

    test "a lock that was left behind is explained", %{tmp_dir: tmp} do
      dir = Path.join(tmp, "tap")
      assert {_, 0} = release(dir, tmp)
      lock = Path.join(tmp, ".tap.make-tap-lock")
      File.mkdir!(lock)
      out = assert_refused(["release", dir | @newer], tmp, "another run is writing")
      assert [_, command] = Regex.run(~r/remove the lock with: (rmdir .*)$/m, out)
      assert {_, 0} = System.cmd("/bin/sh", ["-c", command])
      refute File.exists?(lock)
      assert {_, 0} = release(dir, tmp, @newer)
      assert_tap(dir, tmp, @newer)
    end
  end

  describe "a local test tap" do
    test "holds an archive of the only commit and is replaced by the next", %{tmp_dir: tmp} do
      root = checkout(tmp)
      File.write!(Path.join(root, "uncommitted"), "x")
      dir = Path.join(tmp, "taps/homebrew-expipe")

      for revision <- [[], ["--revision", "1"], ["--revision", "2", "HEAD"]] do
        assert {out, 0} = make_tap(["local", dir | revision], tmp, root: root)

        assert out =~
                 ~r/^make-tap: wrote README.md, LICENSE, .* and Formula\/expipe.rb \(local\)$/m

        formula = File.read!(Path.join(dir, "Formula/expipe.rb"))
        assert formula =~ "\n# LOCAL TEST FORMULA, not for publication"
        assert File.read!(Path.join(dir, "README.md")) =~ "Local test tap, not for publication"

        case revision do
          [] -> refute formula =~ ~r/^  revision/m
          [_, n | _] -> assert formula =~ "\n  revision #{n}\n"
        end

        assert [_, archive] = Regex.run(~r|url "file://(.*)"|, formula)
        assert String.starts_with?(archive, Expipe.ProcessCase.physical_path(dir) <> "/")
        sha = :crypto.hash(:sha256, File.read!(archive)) |> Base.encode16(case: :lower)
        assert formula =~ ~s(sha256 "#{sha}"\n)
        {list, 0} = System.cmd("tar", ["-tzf", archive])
        assert list =~ ~r|^expipe-[^/]+/mix.exs$|m
        refute list =~ "uncommitted"
        assert File.ls!(scratch(tmp)) == []
      end
    end

    test "is never in a repository and never mixed with a release", %{tmp_dir: tmp} do
      root = checkout(tmp)
      opts = [root: root]
      local = Path.join(tmp, "local")
      release = Path.join(tmp, "release")
      fresh = Path.join(tmp, "fresh")
      File.mkdir_p!(fresh)
      git(fresh, ["init", "-q"], tmp)
      assert_refused(["local", fresh], tmp, "not for publication", opts)

      assert {_, 0} = make_tap(["local", local], tmp, opts)
      assert {_, 0} = release(release, tmp, @release, opts)
      assert_refused(["release", local | @release], tmp, "local test tap", opts)
      assert_refused(["local", release], tmp, "release tap", opts)

      for dir <- [local, release] do
        git(dir, ["init", "-q"], tmp)
        commit(dir, tmp)
        assert_refused(["local", dir], tmp, "not for publication", opts)
      end

      assert_refused(["release", local | @release], tmp, "local test tap", opts)

      # Also if only one of the files tells: here the formula, then the README.
      mixed = Path.join(tmp, "mixed")
      assert {_, 0} = make_tap(["local", mixed], tmp, opts)
      write(mixed, %{"README.md" => File.read!(Path.join(release, "README.md"))})
      repository(mixed, tmp)
      commit(mixed, tmp)
      assert_refused(["release", mixed | @newer], tmp, "local test tap", opts)

      write(release, %{"README.md" => File.read!(Path.join(local, "README.md"))})
      commit(release, tmp)
      assert_refused(["release", release | @newer], tmp, "local test tap", opts)
    end
  end

  test "the usage text says which targets are accepted", %{tmp_dir: tmp} do
    {out, 2} = make_tap([], tmp)
    assert out =~ "release [--update-texts] DIR URL SHA256 VERSION [REVISION]"
    assert out =~ "local DIR [--revision N] [COMMIT]"
    assert out =~ "never written into a git repository"
    assert out =~ "never into a local test tap"
  end
end
