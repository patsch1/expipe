defmodule Expipe.ProcessCaseTest do
  # Not async: the test changes the working directory of this VM, which every
  # other test shares.
  use ExUnit.Case, async: false

  alias Expipe.ProcessCase

  @moduletag :tmp_dir

  test "the paths of the helpers do not depend on the working directory", %{tmp_dir: d} do
    paths = fn -> {ProcessCase.root(), ProcessCase.launcher(), ProcessCase.ebin()} end
    assert File.cd!(d, paths) == paths.()
    assert File.regular?(Path.join(ProcessCase.ebin(), "Elixir.Expipe.CLI.beam"))
  end

  test "sh/3 gives a start of the runtime more time, and a test can change it", %{tmp_dir: d} do
    script = ~S(echo "$EXPIPE_START_TIMEOUT")
    assert ProcessCase.sh(script, [], dir: d).out == ProcessCase.start_timeout() <> "\n"
    env = [{"EXPIPE_START_TIMEOUT", "1"}]
    assert ProcessCase.sh(script, [], dir: d, env: env).out == "1\n"
  end
end
