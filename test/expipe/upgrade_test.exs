defmodule Expipe.UpgradeTest do
  # The commands of docs/INSTALL.md for an installation and an upgrade, run as they
  # are written, with a synthetic repository of an old and a new version in place of
  # the one on GitHub. A comment in front of a block marks it for this test.
  use ExUnit.Case, async: true

  @moduletag :install
  @moduletag :tmp_dir
  @moduletag timeout: 300_000

  # The image of the container run has git, so these tests run there, too.
  unless System.find_executable("git"), do: @moduletag(skip: "needs git")

  @root Path.expand("../..", __DIR__)
  @url "https://github.com/patsch1/expipe.git"
  @old "0.0.1"
  @new "0.0.2-rc.1"

  defp block(name) do
    marker = "<!-- test/expipe/upgrade_test.exs runs this block: #{name} -->\n```sh\n"
    assert [_, rest] = String.split(File.read!(Path.join(@root, "docs/INSTALL.md")), marker)
    [commands, _] = String.split(rest, "```\n", parts: 2)
    commands
  end

  defp sh(script, dir, home) do
    env = [
      {"HOME", home},
      {"GIT_CONFIG_GLOBAL", "/dev/null"},
      {"GIT_CONFIG_NOSYSTEM", "1"}
      | for(
          role <- ~w(AUTHOR COMMITTER),
          {k, v} <- [NAME: "Test", EMAIL: "test@example.invalid"]
        ) do
          {"GIT_#{role}_#{k}", v}
        end
    ]

    # `mix test` sets the first two for itself; the others would change the build.
    unset = for name <- ~w(EXPIPE_EBIN MIX_ENV MIX_BUILD_PATH EXPIPE_NATIVE), do: {name, nil}

    {out, status} =
      System.cmd("/bin/sh", ["-ec", script], cd: dir, env: unset ++ env, stderr_to_stdout: true)

    assert status == 0, "failed with status #{status}:\n#{script}\n#{out}"
    out
  end

  # A repository with a release whose module Expipe.Dropped is gone in the next one.
  defp publish(repo, version, home) do
    mix = Path.join(repo, "mix.exs")

    File.write!(
      mix,
      Regex.replace(~r/^  @version ".*"$/m, File.read!(mix), ~s(  @version "#{version}"))
    )

    sh("git add -A && git commit -qm #{version} && git tag -a v#{version} -m x", repo, home)
  end

  # The documented installation. Without `--branch` it gives a development checkout.
  defp install("release") do
    commands = block("install")
    assert [_, tag] = Regex.run(~r/^git clone --branch (v\S+) #{Regex.escape(@url)}$/m, commands)
    String.replace(commands, "--branch #{tag} ", "--branch v#{@old} ")
  end

  defp install("development"), do: String.replace(block("install"), ~r/--branch v\S+ /, "")

  for name <- ~w(release development) do
    test "the documented upgrade of a #{name} checkout", %{tmp_dir: tmp} do
      repo = Path.join(tmp, "upstream/expipe")
      checkout = Path.join(tmp, "expipe")
      File.mkdir_p!(repo)

      for path <- ~w(.gitignore LICENSE Makefile mix.exs lib client libexec scripts
                     expipe.plugin.zsh) do
        File.cp_r!(Path.join(@root, path), Path.join(repo, path))
      end

      dropped = Path.join(repo, "lib/expipe/dropped.ex")
      File.write!(dropped, "defmodule Expipe.Dropped do\nend\n")
      sh("git init -q && git symbolic-ref HEAD refs/heads/main", repo, tmp)
      publish(repo, @old, tmp)

      sh(String.replace(install(unquote(name)), @url, "upstream/expipe"), tmp, tmp)
      version = ~s("$HOME/.local/bin/expipe" --version </dev/null)
      assert sh(version, tmp, tmp) == "expipe #{@old}\n"
      beam = Path.join(tmp, ".local/lib/expipe/ebin/Elixir.Expipe.Dropped.beam")
      assert File.exists?(beam)

      File.rm!(dropped)
      publish(repo, @new, tmp)
      sh(String.replace(block(unquote(name)), "VERSION", @new), checkout, tmp)

      assert sh(version, tmp, tmp) == "expipe #{@new}\n"
      refute File.exists?(beam)
      assert sh("git status --short", checkout, tmp) == ""
    end
  end
end
