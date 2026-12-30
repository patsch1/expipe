defmodule Expipe.CITest do
  # Which checks CI runs for a change (scripts/ci-changes.sh), and which tests it
  # runs if only documents changed (scripts/doc-tests.sh).
  use ExUnit.Case, async: true

  @moduletag :tmp_dir

  @root Path.expand("../..", __DIR__)
  @changes Path.join(@root, "scripts/ci-changes.sh")
  @doc_tests Path.join(@root, "scripts/doc-tests.sh")

  @docs %{"docs" => "true", "sanitize" => "false", "compat" => "false"}
  @normal %{@docs | "docs" => "false"}
  @sanitize %{@normal | "sanitize" => "true"}
  @compat %{@normal | "compat" => "true"}
  @everything %{@sanitize | "compat" => "true"}

  defp sh(script, args, dir) do
    env = [
      {"HOME", dir},
      {"GIT_CONFIG_GLOBAL", "/dev/null"},
      {"GIT_CONFIG_NOSYSTEM", "1"}
      | for(name <- ~w(GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE), do: {name, nil})
    ]

    System.cmd("/bin/sh", ["-ec", script, "sh" | args], cd: dir, env: env, stderr_to_stdout: true)
  end

  defp parse({out, 0}) do
    Map.new(Regex.scan(~r/^(\w+)=(\w+)$/m, out), fn [_, name, value] -> {name, value} end)
  end

  defp classify(paths, tmp) do
    File.write!(Path.join(tmp, "paths"), Enum.map(paths, &(&1 <> "\n")))
    parse(sh(~S(sh "$1" < paths), [@changes], tmp))
  end

  describe "the checks for a list of paths" do
    for {name, paths, expected} <- [
          {"prose", ["README.md"], @docs},
          {"several documents", ["CHANGELOG.md", "docs/demo/demo.gif", "LICENSE"], @docs},
          {"a document next to code", ["packaging/homebrew/README.md"], @docs},
          {"an executable example", ["docs/COOKBOOK.md"], @docs},
          {"the CLI", ["lib/expipe/eval.ex"], @normal},
          {"the native client", ["client/expipe.c"], @sanitize},
          {"the build of the client", ["scripts/build-client.sh"], @sanitize},
          {"the tests of the client", ["test/expipe/client_test.exs"], @sanitize},
          {"the plugin", ["expipe.plugin.zsh"], @compat},
          {"the compatibility suite", ["test/compat/manifest"], @compat},
          {"helpers of the compatibility suite", ["test/zsh/runtime.test.zsh"], @compat},
          {"client and plugin", ["client/expipe.c", "expipe.plugin.zsh"], @everything},
          {"the harness of the Zsh tests", ["test/zsh/lib.zsh"], @everything},
          {"the runner of the Zsh tests", ["test/zsh/run.zsh"], @everything},
          {"the helpers of the ExUnit tests", ["test/support/runtime_case.ex"], @everything},
          {"the Makefile", ["Makefile"], @everything},
          {"mix.exs", ["mix.exs"], @everything},
          {"the workflow", [".github/workflows/ci.yml"], @everything},
          {"a document of GitHub", [".github/pull_request_template.md"], @everything},
          {"the rules", ["scripts/ci-changes.sh"], @everything},
          {"the choice of the document tests", ["scripts/doc-tests.sh"], @everything},
          {"the container script", ["scripts/container-test.sh"], @everything},
          {"the start of the ExUnit tests", ["test/test_helper.exs"], @everything},
          {"the download of the plugins", ["scripts/fetch-compat.sh"], @compat},
          {"data of a test", ["test/fixtures/cookbook/app.log"], @normal},
          {"data of a test", ["test/fixtures/notes.md"], @normal},
          {"data of a Zsh test", ["test/zsh/fixtures/input.md"], @normal},
          {"data of the compatibility suite", ["test/compat/input.md"], @compat},
          {"a source", ["lib/expipe/template.md"], @normal},
          {"a source", ["client/notes.md"], @sanitize},
          {"next to the launchers", ["libexec/LICENSE.md"], @normal},
          {"next to the scripts", ["scripts/README.md"], @normal},
          {"next to the benchmark", ["bench/README.md"], @normal},
          {"the container", ["test/container/Containerfile"], @everything},
          {"packaging", ["packaging/homebrew/expipe.rb"], @normal},
          {"a launcher", ["libexec/expipe-oneshot"], @normal},
          {"a Zsh test", ["test/zsh/editor.test.zsh"], @normal},
          {"a document and code", ["README.md", "lib/expipe/eval.ex"], @normal},
          {"code and a document", ["lib/expipe/eval.ex", "docs/SPEC.md"], @normal},
          {"an unknown directory", ["new/thing.txt"], @normal},
          {"a file that only looks like a document", ["docs.ex"], @normal},
          {"a file that only looks like a document", ["LICENSES.ex"], @normal},
          {"a path that Git quotes", [~S("docs/a\tb.md")], @everything},
          {"nothing", [], @everything}
        ] do
      test "#{name}: #{Enum.join(paths, ", ")}", %{tmp_dir: tmp} do
        assert classify(unquote(paths), tmp) == unquote(Macro.escape(expected))
      end
    end

    test "a last line without its end counts", %{tmp_dir: tmp} do
      assert parse(sh(~S(printf 'README.md\nclient/x.h' | sh "$1"), [@changes], tmp)) == @sanitize
    end
  end

  describe "the checks for two commits" do
    unless System.find_executable("git"), do: @describetag(skip: "needs git")

    setup %{tmp_dir: tmp} do
      {_, 0} =
        sh(
          ~S"""
          git init -q .
          git config user.name Test
          git config user.email test@example.invalid
          mkdir docs client lib
          seq 50 > client/a.c; seq 60 99 > lib/a.ex; echo a > docs/a.md
          git add -A; git commit -qm start; git tag start
          """,
          [],
          tmp
        )

      :ok
    end

    # The output of the script for the commit that `change` makes.
    defp commit(change, tmp, base \\ "start") do
      {_, 0} = sh(change <> "\ngit add -A; git commit -qm change", [], tmp)
      parse(sh(~S(sh "$1" "$2" HEAD), [@changes, base], tmp))
    end

    test "a changed document", %{tmp_dir: tmp} do
      assert commit("echo b > docs/a.md", tmp) == @docs
    end

    test "a name that is not ASCII", %{tmp_dir: tmp} do
      assert commit("echo b > docs/ä.md", tmp) == @docs
    end

    test "a deleted file counts", %{tmp_dir: tmp} do
      assert commit("git rm -q client/a.c", tmp) == @sanitize
    end

    test "a renamed file counts by its old and its new name", %{tmp_dir: tmp} do
      assert commit("git mv lib/a.ex docs/a.ex", tmp) == @normal
      assert commit("git mv client/a.c docs/a.c", tmp, "HEAD^") == @sanitize
    end

    test "all commits of a push count", %{tmp_dir: tmp} do
      assert commit("echo b >> client/a.c", tmp) == @sanitize
      assert commit("echo b > docs/a.md", tmp) == @sanitize
    end

    test "the first parent of a merge is its base", %{tmp_dir: tmp} do
      {_, 0} =
        sh(
          ~S"""
          git switch -qc topic; echo b > docs/a.md; git commit -qam topic
          git switch -q -; echo b >> client/a.c; git commit -qam base
          git merge -q --no-edit topic
          """,
          [],
          tmp
        )

      assert parse(sh(~S(sh "$1" HEAD^1 HEAD), [@changes], tmp)) == @docs
    end

    test "without a usable base everything is checked", %{tmp_dir: tmp} do
      zeros = String.duplicate("0", 40)

      for base <- ["", zeros, "nope", "--help", "HEAD"] do
        assert parse(sh(~S(sh "$1" "$2" HEAD), [@changes, base], tmp)) == @everything, base
      end
    end
  end

  describe "the tests that read a document" do
    defp doc_tests(kind, root), do: sh(~S(sh "$1" "$2" "$3"), [@doc_tests, kind, root], root)

    defp tree(tmp, files) do
      for {path, text} <- files do
        file = Path.join(tmp, path)
        File.mkdir_p!(Path.dirname(file))
        File.write!(file, text)
      end
    end

    test "the ones of this repository are found" do
      assert {exunit, 0} = doc_tests("exunit", @root)
      assert {zsh, 0} = doc_tests("zsh", @root)

      for name <- ~w(version upgrade) do
        assert "test/expipe/#{name}_test.exs" in String.split(exunit)
      end

      for name <- ~w(K01_cookbook_format W_cookbook_real_examples) do
        assert "test_#{name}" in String.split(zsh)
      end
    end

    test "a new one is found, a comment does not count", %{tmp_dir: tmp} do
      tree(tmp, %{
        "test/expipe/a_test.exs" => ~s|File.read!("NEW.md")\n|,
        "test/expipe/b_test.exs" => ~s|  # see docs/SPEC.md\n:erlang.md5("heredocs")\n|,
        "test/expipe/c_test.exs" => ~s|Path.join(@root, "docs")\n|,
        "test/zsh/a.test.zsh" =>
          "typeset d=$T_REPO/docs/NEW\ntest_A_one() { : }\ntest_B() {\n}\n",
        "test/zsh/b.test.zsh" => "# docs/SPEC.md\ntest_C() { : }\n"
      })

      assert doc_tests("exunit", tmp) ==
               {"test/expipe/a_test.exs\ntest/expipe/c_test.exs\n", 0}

      assert doc_tests("zsh", tmp) == {"test_A_one\ntest_B\n", 0}
    end

    test "a document in a fixture is an error, whatever its name", %{tmp_dir: tmp} do
      for path <- ["test/zsh/fixtures/fake-cli", "test/fixtures/data/a list.txt"] do
        dir = Path.join(tmp, Path.basename(path))
        tree(dir, %{path => "#!/bin/sh\ncat docs/USAGE.md\n"})
        assert {"doc-tests: " <> message, 1} = doc_tests("exunit", dir)
        assert message =~ path
      end
    end

    test "a document in a helper, or computed test names, are an error", %{tmp_dir: tmp} do
      for path <- ~w(test/support/a.ex test/zsh/lib.zsh test/compat/a.test.zsh) do
        dir = Path.join(tmp, Path.basename(path))
        tree(dir, %{path => ~s(read "README.md"\n)})
        assert {"doc-tests: " <> message, 1} = doc_tests("exunit", dir)
        assert message =~ path
      end

      file = "test/zsh/a.test.zsh"
      tree(tmp, %{file => "cat README.md\nfunctions[test_$n]=x\n"})
      assert {"doc-tests: " <> message, 1} = doc_tests("zsh", tmp)
      assert message =~ file
    end
  end
end
