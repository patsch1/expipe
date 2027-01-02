defmodule Expipe.BuildClientTest do
  # scripts/build-client.sh in a small checkout of its own. The compiler is a stub
  # where the test decides what it does; one test uses the real one.
  use ExUnit.Case, async: true

  @moduletag :tmp_dir

  @root Path.expand("../..", __DIR__)
  @native "bin/expipe: native client\n"

  setup %{tmp_dir: tmp} do
    %{dir: checkout(tmp, "checkout")}
  end

  defp checkout(tmp, name) do
    dir = Path.join(tmp, name)
    for sub <- ~w(scripts client bin libexec), do: File.mkdir_p!(Path.join(dir, sub))

    for file <- ~w(scripts/build-client.sh client/expipe.c libexec/expipe-oneshot),
        do: File.cp!(Path.join(@root, file), Path.join(dir, file))

    dir
  end

  # A compiler: BODY runs with the output file in $out.
  defp compiler(tmp, body) do
    file = Path.join(tmp, "cc-#{System.unique_integer([:positive])}")

    File.write!(file, """
    #!/bin/sh
    [ "$1" != --version ] || { echo stub; exit 0; }
    while [ "$1" != -o ]; do shift; done
    out=$2
    #{body}
    """)

    File.chmod!(file, 0o755)
    file
  end

  defp compiles(tmp, text \\ "one"), do: compiler(tmp, ~s(echo #{text} >"$out"; chmod +x "$out"))

  # BEFORE runs in the process that becomes the script, so $$ is the script's id.
  defp build(dir, env, before \\ ":") do
    script = before <> "\nexec sh scripts/build-client.sh"
    clean = for name <- ~w(CC CPPFLAGS CFLAGS LDFLAGS EXPIPE_NATIVE), do: {name, nil}
    System.cmd("sh", ["-c", script], cd: dir, env: clean ++ env, stderr_to_stdout: true)
  end

  defp bin(dir), do: dir |> Path.join("bin") |> File.ls!() |> Enum.sort()
  defp client(dir), do: Path.join(dir, "bin/expipe")

  # The name of the temporary directory was once made of the process id only, and
  # whatever had that name was removed.
  test "what others have put into bin stays", %{tmp_dir: tmp, dir: dir} do
    File.mkdir_p!(Path.join(tmp, "else"))
    File.write!(Path.join(tmp, "else/marker"), "mine")

    for {kind, make} <- [
          directory: ~S(mkdir bin/.expipe.$$; echo mine >bin/.expipe.$$/marker),
          file: ~S(echo mine >bin/.expipe.$$),
          link: ~S(ln -s ../../else bin/.expipe.$$)
        ],
        {env, line} <- [
          {[{"CC", compiles(tmp)}], "native client"},
          {[{"EXPIPE_NATIVE", "0"}], "one-shot launcher"},
          {[{"CC", compiler(tmp, "exit 1")}], "one-shot launcher"}
        ] do
      assert {out, 0} = build(dir, env, make)
      assert out =~ line
      assert ["." <> _ = name, "expipe"] = bin(dir), "#{kind}, #{line}"
      path = Path.join(dir, "bin/" <> name)

      assert File.lstat!(path).type ==
               %{directory: :directory, file: :regular, link: :symlink}[kind]

      kept = if kind == :file, do: path, else: Path.join(path, "marker")
      assert String.trim(File.read!(kept)) == "mine"
      File.rm_rf!(Path.join(dir, "bin"))
      File.mkdir!(Path.join(dir, "bin"))
    end

    assert File.read!(Path.join(tmp, "else/marker")) == "mine"
  end

  test "no directory of its own: nothing is changed or removed", %{tmp_dir: tmp, dir: dir} do
    assert build(dir, [{"CC", compiles(tmp)}]) == {@native, 0}
    other = Path.join(dir, "bin/other")
    File.mkdir!(other)
    File.write!(Path.join(other, "marker"), "mine")
    tools = Path.join(tmp, "tools")
    File.mkdir!(tools)
    path = {"PATH", tools <> ":" <> System.get_env("PATH")}
    mktemp = Path.join(tools, "mktemp")

    # It fails, also after it has named a directory that is not ours.
    for body <- ["exit 1", "echo bin/other; exit 1"] do
      File.write!(mktemp, "#!/bin/sh\n" <> body <> "\n")
      File.chmod!(mktemp, 0o755)
      assert {out, 1} = build(dir, [{"CC", compiles(tmp, "two")}, path])
      assert out =~ "expipe: cannot create a temporary directory in "
      assert bin(dir) == ["expipe", "other"]
      assert File.read!(Path.join(other, "marker")) == "mine"
      assert File.read!(client(dir)) == "one\n"
    end
  end

  test "nothing temporary is left, and the client is replaced only by another one",
       %{tmp_dir: tmp, dir: dir} do
    one = {"CC", compiles(tmp)}
    assert build(dir, [one]) == {@native, 0}
    assert bin(dir) == ["expipe"]
    number = File.stat!(client(dir)).inode
    # It was compiled under its own name, which macOS makes part of the content.
    names = compiler(tmp, ~s(basename "$out" >"$out"; chmod +x "$out"))

    assert build(dir, [one]) == {@native, 0}
    assert File.stat!(client(dir)).inode == number
    assert build(dir, [{"CC", names}]) == {@native, 0}
    assert File.read!(client(dir)) == "expipe\n"
    assert bin(dir) == ["expipe"]

    # Without a compiler that works: the launcher. The compiler may leave a part.
    for env <- [
          [{"EXPIPE_NATIVE", "0"}],
          [{"CC", compiler(tmp, ~s(echo part >"$out"; exit 1))}],
          [{"CC", "no-such-compiler"}]
        ] do
      assert {"bin/expipe: one-shot launcher" <> _, 0} = build(dir, env)
      assert File.read_link!(client(dir)) == "../libexec/expipe-oneshot"
      assert bin(dir) == ["expipe"]
    end
  end

  test "a signal while it compiles", %{tmp_dir: tmp, dir: dir} do
    assert build(dir, [{"CC", compiles(tmp)}]) == {@native, 0}

    for signal <- ~w(HUP INT TERM) do
      cc = compiler(tmp, ~s(echo two >"$out"; chmod +x "$out"; kill -#{signal} $PPID))
      assert {"", 1} = build(dir, [{"CC", cc}])
      assert bin(dir) == ["expipe"]
      assert File.read!(client(dir)) == "one\n"
    end
  end

  # Each compiler waits until the other one runs as well.
  test "two builds at the same time", %{tmp_dir: tmp, dir: dir} do
    builds =
      for {own, other} <- [{"a", "b"}, {"b", "a"}] do
        cc =
          compiler(tmp, """
          echo #{own} >"$out"; : >"#{tmp}/#{own}"; n=0
          until [ -e "#{tmp}/#{other}" ]; do n=$((n + 1)); [ $n -lt 1000 ] || exit 1; sleep 0.01; done
          chmod +x "$out"
          """)

        Task.async(fn -> build(dir, [{"CC", cc}]) end)
      end

    assert Task.await_many(builds, 30_000) == [{@native, 0}, {@native, 0}]
    assert bin(dir) == ["expipe"]
    assert File.read!(client(dir)) in ["a\n", "b\n"]
  end

  test "unusual paths of the checkout", %{tmp_dir: tmp} do
    for name <- ["with space", "-rf", "line\nfeed", "q'\"$HOME*"] do
      dir = checkout(tmp, name)
      assert build(dir, [{"CC", compiles(tmp)}]) == {@native, 0}
      # Also by its path, as another program would call it.
      script = Path.join(dir, "scripts/build-client.sh")
      assert {_, 0} = System.cmd("sh", [script], cd: tmp, env: [{"EXPIPE_NATIVE", "0"}])
      assert bin(dir) == ["expipe"]
    end
  end

  @tag :native_client
  test "the real compiler: the same source gives the same file", %{dir: dir} do
    assert build(dir, []) == {@native, 0}
    first = File.stat!(client(dir), time: :posix)
    assert build(dir, []) == {@native, 0}

    assert File.stat!(client(dir), time: :posix) == %{
             first
             | atime: File.stat!(client(dir), time: :posix).atime
           }

    assert bin(dir) == ["expipe"]

    assert {"expipe " <> _, _} =
             System.cmd(client(dir), ["--one-shot", "--version"],
               env: [{"EXPIPE_EBIN", Mix.Project.compile_path()}]
             )
  end
end
