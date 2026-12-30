defmodule Expipe.ProcessCase do
  @moduledoc """
  Helpers for process-level tests that run the real `bin/expipe` in a real OS
  pipeline: the native client, or the one-shot launcher in a build without a C
  compiler. The launcher is pointed at the test build through `EXPIPE_EBIN`,
  and every child gets a temporary HOME.
  """

  # Read once, when this file is loaded: Mix resolves the path of the build
  # against the current directory.
  @root Path.expand("..", __DIR__)
  @ebin Mix.Project.compile_path()

  def root, do: @root
  def launcher, do: Path.join(@root, "bin/expipe")
  def ebin, do: @ebin

  @doc """
  `dir` without symbolic links. It is found in a child process: the working
  directory of this VM belongs to all tests that run at the same time.
  """
  def physical_path(dir) do
    {path, 0} = System.cmd("/bin/pwd", ["-P"], cd: dir)
    String.trim_trailing(path, "\n")
  end

  @doc """
  `EXPIPE_START_TIMEOUT` for calls of the real client that start a runtime. The 5
  seconds of the product are within reach of a busy machine, and the call would then
  run one-shot. Below the time limit of a test, so that a runtime that does not come
  up is still reported by the test itself.

  It covers the time until the runtime listens. A runtime that listens and has not
  answered a request after 2 seconds, for example because its warm-up takes that long,
  still makes the call run one-shot (`the runtime did not answer in time`): that limit
  of the client has no setting.
  """
  def start_timeout, do: "40"

  @doc """
  Runs `script` with `/bin/sh -c` in `dir`. Positional parameters are `args`;
  `$L` is the launcher. Stderr of the whole script is captured separately.
  Returns `%{out: binary, err: binary, status: integer}`.
  """
  def sh(script, args \\ [], opts \\ []) do
    dir = Keyword.fetch!(opts, :dir)
    err_file = Path.join(dir, ".stderr-#{System.unique_integer([:positive])}")

    # Later entries win, so :env overrides the defaults.
    env =
      [
        {"HOME", dir},
        {"L", launcher()},
        {"EXPIPE_EBIN", ebin()},
        {"EXPIPE_START_TIMEOUT", start_timeout()},
        {"EXPIPE_TEST_ERR", err_file},
        {"LC_ALL", Keyword.get(opts, :lc_all, "C")}
      ]
      |> Map.new()
      |> Map.merge(Map.new(Keyword.get(opts, :env, [])))
      |> Enum.to_list()

    {out, status} =
      System.cmd("/bin/sh", ["-c", ~s(exec 2>"$EXPIPE_TEST_ERR"\n) <> script, "sh" | args],
        cd: dir,
        env: env
      )

    err = File.read!(err_file)
    File.rm!(err_file)
    %{out: out, err: err, status: status}
  end

  @doc """
  Writes `data` to a fixture file in `dir` and pipes it through `cat` into the
  launcher. A call that fails before it has read its input may leave `cat` with
  a broken pipe; that message is not the launcher's and is dropped.
  """
  def pipe(dir, data, args, opts \\ []) do
    fixture = Path.join(dir, "input-#{System.unique_integer([:positive])}")
    File.write!(fixture, data)
    script = ~S(f=$1; shift; cat "$f" 2>/dev/null | "$L" "$@")
    sh(script, [fixture | args], Keyword.put(opts, :dir, dir))
  end
end

# The tests must not talk to the resident runtime of the shell they are
# started from.
for name <- ~w(EXPIPE_SOCKET EXPIPE_SESSION_PID EXPIPE_ONESHOT EXPIPE_LIBEXEC
               EXPIPE_DEBUG EXPIPE_START_TIMEOUT) do
  System.delete_env(name)
end

# bin/expipe is a build product. `make test` has made it; a plain `mix test`
# in a fresh checkout makes it here.
unless File.exists?(Expipe.ProcessCase.launcher()) do
  {_, 0} = System.cmd("make", ["client"], cd: Expipe.ProcessCase.root(), into: IO.stream())
end

cc = System.get_env("CC", "cc") |> String.split() |> List.first("cc")

no_compiler =
  if !System.find_executable(cc) do
    IO.puts("No C compiler (#{cc}): the tests of the native client are excluded.")
    [:native_client]
  end

# bin/expipe is a symlink if it was built with EXPIPE_NATIVE=0 or without a
# C compiler.
no_client =
  if match?({:ok, _}, File.read_link(Expipe.ProcessCase.launcher())) do
    IO.puts("bin/expipe is the one-shot launcher: tests of it with the runtime are excluded.")
    [:native_build]
  end

# Most tests of the runtime start BEAMs of their own, so ExUnit's default of two cases
# per core can be too much for a small machine. `mix test --max-cases` goes first.
max_cases =
  case Integer.parse(System.get_env("EXPIPE_TEST_MAX_CASES", "")) do
    {n, ""} when n > 0 -> [max_cases: n]
    _ -> []
  end

Expipe.Diagnostics.start()
ExUnit.after_suite(fn _ -> IO.puts(Expipe.Diagnostics.summary()) end)

ExUnit.start(
  [
    exclude: (no_compiler || []) ++ (no_client || []),
    formatters: [ExUnit.CLIFormatter, Expipe.Diagnostics]
  ] ++ max_cases
)
