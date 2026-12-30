defmodule Expipe.MakefileTest do
  # Which Zsh the targets of the Makefile start. The Makefile runs in a
  # directory of its own with stubs in place of Mix and of the scripts, so that no
  # target builds anything or runs the suite that this test is a part of. The
  # stub of the test runner and of the smoke test prints what it was started with.
  use ExUnit.Case, async: true

  @moduletag :tmp_dir

  @root Path.expand("../..", __DIR__)
  @targets ~w(test-zsh test-editor test test-compat smoke)
  # A command-line variable of an outer make would arrive in MAKEFLAGS.
  @clean for name <- ~w(ZSH EXPIPE_ZSH EXPIPE_TEST_ZSH MAKEFLAGS MFLAGS MAKELEVEL MAKEOVERRIDES
                        GNUMAKEFLAGS EXPIPE_TEST_REQUIRE_REAL),
             do: {name, nil}

  setup %{tmp_dir: tmp} do
    report = """
    print -r -- "ran=${0:t} version=$ZSH_VERSION"
    print -r -- "runner=$EXPIPE_TEST_MARK"
    print -r -- "under-test=$EXPIPE_TEST_ZSH"
    print -r -- "ZSH=${ZSH-(unset)}"
    """

    for {path, text} <- [
          {"test/zsh/run.zsh", report},
          {"scripts/smoke.zsh", report},
          {"scripts/build-client.sh", ""},
          {"scripts/fetch-compat.sh", ""},
          {"client/expipe.c", ""}
        ] do
      file = Path.join(tmp, path)
      File.mkdir_p!(Path.dirname(file))
      File.write!(file, text)
    end

    File.cp!(Path.join(@root, "Makefile"), Path.join(tmp, "Makefile"))
    :ok
  end

  defp make(tmp, target, args, env) do
    {out, status} =
      System.cmd("make", ["-s", target, "MIX=true" | args],
        cd: tmp,
        env: @clean ++ [{"HOME", tmp} | env],
        stderr_to_stdout: true
      )

    assert status == 0, "make #{target} #{Enum.join(args, " ")} failed:\n#{out}"
    assert out =~ ~r/^ran=(run|smoke)\.zsh version=\d/m, out
    Map.new(Regex.scan(~r/^([\w-]+)=(.*)$/m, out), fn [_, name, value] -> {name, value} end)
  end

  # An executable that leaves a mark and goes on as the Zsh on PATH.
  defp marked_zsh(tmp, path) do
    file = Path.join(tmp, path)
    File.mkdir_p!(Path.dirname(file))

    File.write!(file, """
    #!/bin/sh
    EXPIPE_TEST_MARK='#{path}' exec zsh "$@"
    """)

    File.chmod!(file, 0o755)
    file
  end

  defp oh_my_zsh(tmp, name) do
    dir = Path.join(tmp, name)
    File.mkdir_p!(Path.join(dir, "lib"))
    File.write!(Path.join(dir, "oh-my-zsh.sh"), "")
    dir
  end

  test "the ZSH of Oh My Zsh is not run and arrives unchanged", %{tmp_dir: tmp} do
    default = System.find_executable("zsh")

    values = [
      nil,
      oh_my_zsh(tmp, ".oh-my-zsh"),
      oh_my_zsh(tmp, "oh my zsh"),
      Path.join(tmp, "does-not-exist")
    ]

    for zsh <- values, target <- @targets do
      result = make(tmp, target, [], [{"ZSH", zsh}])
      assert result["under-test"] == default, target
      assert result["ZSH"] == (zsh || "(unset)"), target
    end
  end

  test "EXPIPE_ZSH runs the tests and is the shell under test", %{tmp_dir: tmp} do
    other = marked_zsh(tmp, "other zsh/zsh")
    omz = {"ZSH", oh_my_zsh(tmp, ".oh-my-zsh")}

    for target <- @targets do
      for {args, env} <- [{["EXPIPE_ZSH=#{other}"], [omz]}, {[], [omz, {"EXPIPE_ZSH", other}]}] do
        result = make(tmp, target, args, env)
        assert result["runner"] == "other zsh/zsh", target
        assert result["under-test"] == other, target
      end
    end
  end

  test "a name in EXPIPE_ZSH is looked up on PATH", %{tmp_dir: tmp} do
    other = marked_zsh(tmp, "bin2/zsh-other")
    path = {"PATH", Path.dirname(other) <> ":" <> System.get_env("PATH")}
    result = make(tmp, "test-editor", ["EXPIPE_ZSH=zsh-other"], [path])
    assert result["runner"] == "bin2/zsh-other"
    assert result["under-test"] == other
  end

  test "EXPIPE_TEST_ZSH selects another shell under test", %{tmp_dir: tmp} do
    other = marked_zsh(tmp, "other/zsh")

    for {args, env} <- [
          {["EXPIPE_TEST_ZSH=/of/its/own"], []},
          {[], [{"EXPIPE_TEST_ZSH", "/of/its/own"}]}
        ] do
      result = make(tmp, "test-zsh", ["EXPIPE_ZSH=#{other}" | args], env)
      assert result["runner"] == "other/zsh"
      assert result["under-test"] == "/of/its/own"
    end
  end

  test "ZSH on the command line works as before, EXPIPE_ZSH goes first", %{tmp_dir: tmp} do
    old = marked_zsh(tmp, "old/zsh")
    new = marked_zsh(tmp, "new/zsh")
    result = make(tmp, "test-editor", ["ZSH=#{old}"], [])
    assert {result["runner"], result["under-test"]} == {"old/zsh", old}
    result = make(tmp, "test-editor", ["ZSH=#{old}", "EXPIPE_ZSH=#{new}"], [])
    assert {result["runner"], result["under-test"]} == {"new/zsh", new}
  end

  test "make ci and ci-docs fail if the native client was not built", %{tmp_dir: tmp} do
    tests = Path.join(tmp, "scripts/doc-tests.sh")
    File.write!(tests, "echo a-test\n")
    ci = &System.cmd("make", ["-s", &1, "MIX=true"], cd: tmp, env: @clean, stderr_to_stdout: true)

    for {target, ran} <- [{"ci", "ran=smoke.zsh"}, {"ci-docs", "ran=run.zsh"}] do
      File.write!(Path.join(tmp, "scripts/build-client.sh"), "mkdir -p bin; : > bin/expipe\n")
      assert {out, 0} = ci.(target)
      assert out =~ ran

      File.write!(Path.join(tmp, "scripts/build-client.sh"), "ln -sf nowhere bin/expipe\n")
      assert {out, status} = ci.(target)
      assert status != 0
      assert out =~ "the native client was not built"
      refute out =~ "ran="
      File.rm!(Path.join(tmp, "bin/expipe"))
    end
  end

  for zsh <- ~w(/bin/zsh /usr/bin/zsh /opt/homebrew/bin/zsh /usr/local/bin/zsh),
      File.exists?(zsh) do
    test "with #{zsh}", %{tmp_dir: tmp} do
      {version, 0} = System.cmd(unquote(zsh), ["-fc", "print -rn -- $ZSH_VERSION"])
      result = make(tmp, "test-editor", ["EXPIPE_ZSH=#{unquote(zsh)}"], [])
      assert result["version"] == nil
      assert result["ran"] == "run.zsh version=#{version}"
      assert result["under-test"] == unquote(zsh)
    end
  end
end
