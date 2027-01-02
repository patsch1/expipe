defmodule Expipe.TapScriptsTest do
  # The install test of the Homebrew tap (packaging/homebrew/tap/.github/scripts), as
  # make-tap.sh writes it into a tap. No test here runs the real `brew`. First with stand-ins
  # for every program, to show what the script makes of a given state; then pty-session.py
  # with a real Zsh; and then both with a real installation in a temporary prefix.
  use ExUnit.Case, async: true

  alias Expipe.RuntimeClient

  @moduletag :tmp_dir
  @moduletag timeout: 300_000

  @root Path.expand("../..", __DIR__)
  @version Mix.Project.config()[:version]
  @python System.find_executable("python3") && System.find_executable("zsh")
  # @HOME@ becomes the directory that the script has made for its shell.
  @socket "@HOME@/expipe-1/42-0123abcd.sock"
  @runtime "4711 beam.smp -e Expipe.Runtime.main(System.argv()) -- #{@socket} 1"

  # A tap as the release procedure makes it.
  setup %{tmp_dir: tmp} do
    tap = Path.join(tmp, "tap")
    url = "https://example.invalid/archive/refs/tags/v1.2.3.tar.gz"
    make_tap = Path.join(@root, "packaging/homebrew/make-tap.sh")
    args = [make_tap, "release", tap, url, String.duplicate("0a", 32), "1.2.3"]
    assert {_, 0} = System.cmd("/bin/sh", args, stderr_to_stdout: true)

    prefix = Path.join(tmp, "prefix")
    bin = Path.join(tmp, "stubs")
    File.mkdir_p!(bin)
    # Short, because the address of a socket is limited.
    run = RuntimeClient.runtime_dir()
    File.mkdir_p!(run)
    File.chmod!(run, 0o700)
    on_exit(fn -> File.rm_rf!(run) end)

    program(bin, "brew", """
    # Its answer is there, so that only the status tells.
    [ "$1 $BREW_FAILS" != "list list" ] || { echo "expipe #{@version}"; exit 1; }
    [ "$1" != "$BREW_FAILS" ] || { echo "Error: stand-in" >&2; exit 1; }
    case "$1 ${2-}" in
      "--version ") echo "Homebrew (stand-in)" ;;
      "--prefix ") echo "#{prefix}" ;;
      "--prefix expipe") echo "#{prefix}/opt/expipe" ;;
      "--repository patsch1/expipe") echo "#{tap}" ;;
      "list --versions") echo "expipe #{@version}" ;;
      "uninstall expipe")
        cd "#{prefix}" && [ -z "$BREW_LEAVES" ] && rm -rf bin lib share opt || : ;;
    esac
    """)

    {:ok, prefix: prefix, bin: bin, run: run, scripts: Path.join(tap, ".github/scripts")}
  end

  defp program(dir, name, body) do
    path = Path.join(dir, name)
    File.write!(path, "#!/bin/sh\n" <> body)
    File.chmod!(path, 0o755)
  end

  defp install_test(ctx, env) do
    names = ~w(EXPIPE_EBIN EXPIPE_BIN EXPIPE_KEY EXPIPE_IDLE_TIMEOUT EXPECT_TAP_COMMIT)
    path = Enum.join([ctx.bin, Path.join(ctx.prefix, "bin"), System.get_env("PATH")], ":")

    env =
      Map.new(names, &{&1, nil})
      |> Map.merge(%{
        "HOME" => ctx.tmp_dir,
        "TMPDIR" => ctx.run,
        "PATH" => path,
        "BREW_FAILS" => "",
        "BREW_LEAVES" => "",
        "EXPIPE_START_TIMEOUT" => Expipe.ProcessCase.start_timeout()
      })
      |> Map.merge(Map.new(env))

    script = Path.join(ctx.scripts, "install-test.sh")
    opts = [cd: ctx.tmp_dir, env: env, stderr_to_stdout: true]
    {out, status} = System.cmd("bash", [script], opts)
    # Whatever happened, nothing stays behind.
    assert File.ls!(ctx.run) == [], out
    {out, status}
  end

  defp failures(out), do: for([_, name] <- Regex.scan(~r/^FAIL (.*)$/m, out), do: name)

  # --- Stand-ins for all programs ---

  # What the terminal shows if everything is right.
  defp terminal(status) do
    """
    expipe-test-1> printf 'a b c' |> String.split() |> length()
    3
    expipe-test-2> printf 'x\\ny\\nx\\n' |> lines() |> Enum.frequencies()
    %{"x" => 2, "y" => 1}
    expipe-test-3> printf '{"n":[1,2,3]}' |> json() |> Map.fetch!("n") |> Enum.sum()
    6
    expipe-test-4> expipe-zsh status | tail -n 2
    session: #{@socket}
    #{status}
    expipe-test-5> the line that looks at the process
    runtime-process-4711
    runtime-seen-42
    expipe-test-6> exit
    """
  end

  defp running(calls), do: terminal("runtime: running, process 4711, #{calls} calls")

  # Runs the script in a state: what the terminal shows, the exit status of its helper, the
  # processes that are there afterwards, and the shell code of `ps` and `expipe`.
  defp state(ctx, state \\ [], env \\ []) do
    for dir <- ~w(bin share/expipe opt/expipe/bin) do
      File.mkdir_p!(Path.join(ctx.prefix, dir))
    end

    for file <- ~w(LICENSE expipe.plugin.zsh) do
      File.write!(Path.join(ctx.prefix, "share/expipe/#{file}"), "x\n")
    end

    shown = Path.join(ctx.bin, "terminal")
    processes = Path.join(ctx.bin, "processes")
    File.write!(shown, Keyword.get(state, :terminal, running(3)))
    File.write!(processes <> ".in", Keyword.get(state, :processes, "") <> "\n")

    program(ctx.bin, "sleep", "exit 0\n")

    program(ctx.bin, "python3", """
    [ "$1" != --version ] || { echo "Python (stand-in)"; exit 0; }
    sed "s|@HOME@|$2|g" "#{processes}.in" > "#{processes}"
    sed "s|@HOME@|$2|g" "#{shown}"
    exit #{Keyword.get(state, :helper, 0)}
    """)

    ps = System.find_executable("ps") || "ps"
    program(ctx.bin, "ps", Keyword.get(state, :ps, ~s(#{ps} "$@" && cat "#{processes}"\n)))

    cli = """
    case $1 in
      --version) echo "expipe #{@version}" ;;
      'String.upcase()') echo HELLO ;;
      *frequencies*) echo '["db", "web"]' ;;
      'json()'*) echo 6 ;;
      *raise*) echo 'expipe: ** (RuntimeError) no' >&2; exit 1 ;;
    esac
    """

    cli = Keyword.get(state, :cli, "") <> cli
    # As with Homebrew: the program is in the keg, and bin has a link to it.
    keg = Path.join(ctx.prefix, "opt/expipe/bin")
    linked = Path.join(ctx.prefix, "bin/expipe")
    File.rm(linked)

    cond do
      state[:no_client] ->
        program(Path.dirname(linked), "expipe", cli)

      state[:first_on_path] ->
        program(ctx.bin, "expipe", cli)
        program(keg, "expipe", "exit 1\n")
        File.ln_s!("../opt/expipe/bin/expipe", linked)

      true ->
        program(keg, "expipe", cli)
        File.ln_s!("../opt/expipe/bin/expipe", linked)
    end

    install_test(ctx, env)
  end

  describe "install-test.sh in a given state" do
    test "three calls, served by the runtime, which has ended: success", ctx do
      assert {out, 0} = state(ctx)
      assert failures(out) == []
      assert out =~ ~r/===== result: \d+ passed, 0 failed/
    end

    @served "the resident runtime served exactly the three calls"
    @ended "no runtime of that shell is left after it has ended"
    @installed "the expipe on PATH is the installed one"
    @version_check "expipe --version is the version of the formula"
    @completed "every typed line succeeded and came to its next prompt, and exit ended the shell"

    test "a running runtime that served another number of calls: failure", ctx do
      for calls <- [0, 2, 4, 30] do
        assert {out, 1} = state(ctx, terminal: running(calls))
        assert {calls, failures(out)} == {calls, [@served]}
        assert out =~ "got:      runtime: running, process 4711, #{calls} calls"
      end
    end

    test "no runtime, no answer, or two of them: failure", ctx do
      for status <- [
            "runtime: not running",
            "runtime: not answering",
            "",
            "runtime: running, process , 3 calls",
            "runtime: running, process 4711, 3 calls\nruntime: running, process 4712, 3 calls"
          ] do
        assert {out, 1} = state(ctx, terminal: terminal(status))
        assert {status, @served in failures(out)} == {status, true}
      end
    end

    test "the terminal helper fails, with complete output: failure", ctx do
      for status <- [1, 3, 143] do
        assert {out, 1} = state(ctx, helper: status)
        assert failures(out) == [@completed]
        assert out =~ "exit status #{status}"
        # For the diagnosis: everything that the terminal showed.
        assert out =~ "expipe-test-1> printf 'a b c'"
      end
    end

    test "the runtime is still there after the shell has ended: failure", ctx do
      assert {out, 1} = state(ctx, processes: @runtime)
      assert failures(out) == [@ended]
      assert out =~ "still running: 4711"

      # Another one of the same shell is none of the expected ones either.
      assert {out, 1} = state(ctx, processes: String.replace(@runtime, "4711", "4712"))
      assert failures(out) == [@ended]
    end

    test "the list of processes fails or says nothing: failure", ctx do
      for ps <- ["exit 1\n", "echo 'ps: stand-in' >&2; exit 2\n", "exit 0\n", "echo 1 init\n"] do
        assert {out, 1} = state(ctx, ps: ps)
        assert {ps, failures(out)} == {ps, [@ended]}
        assert out =~ "could not be read"
      end
    end

    test "the session is not known: nothing can be said about its runtime", ctx do
      for session <- ["", "session: off (no CLI)\n", "session: /tmp/expipe-1/42-0123abcd.sock\n"] do
        text = String.replace(running(3), ~r/^session: .*\n/m, session)
        assert {out, 1} = state(ctx, terminal: text)
        assert failures(out) == [@ended]
      end
    end

    test "runtimes and Erlang programs of others are no confusion", ctx do
      others = """
      4712 beam.smp -e Expipe.Runtime.main(System.argv()) -- /tmp/other/expipe-1/43-0123abcd.sock 1
      4713 beam.smp -e Expipe.Runtime.main(System.argv()) -- #{String.replace(@socket, "/expipe-1", "-2/expipe-1")} 1
      4714 beam.smp -noshell -s expipe_of_somebody
      """

      assert {out, 0} = state(ctx, processes: others)
      assert failures(out) == []
      refute out =~ "471[234]"

      assert {out, 1} = state(ctx, processes: others <> @runtime)
      assert failures(out) == [@ended]
      assert out =~ "still running: 4711\n"
    end

    test "the process that was seen is not the one that served the calls: failure", ctx do
      text = String.replace(running(3), "runtime-process-4711", "runtime-process-4712")
      assert {out, 1} = state(ctx, terminal: text)
      assert ["the runtime is a process of its own" <> _] = failures(out)
    end

    test "the CLI prints the right result and fails: failure", ctx do
      assert {out, 1} = state(ctx, cli: "trap 'exit 1' EXIT\n")
      assert failures(out) == [@version_check, "a string", "several stages", "JSON"]
      assert {out, 1} = state(ctx, cli: ~s([ "$1" != --version ] || trap 'exit 1' EXIT\n))
      assert failures(out) == [@version_check]
    end

    test "another expipe comes first on PATH, and the installed one is broken: failure", ctx do
      assert {out, 1} = state(ctx, first_on_path: true)
      assert failures(out) == [@installed]
      assert out =~ "got:      #{ctx.bin}/expipe"
    end

    test "Homebrew names the version and fails: failure", ctx do
      assert {out, 1} = state(ctx, [], [{"BREW_FAILS", "list"}])
      assert out =~ "FAIL brew list --versions expipe"
      refute out =~ "===== result"
    end

    test "without the commit of the tap the script says what it does not check", ctx do
      assert {out, 0} = state(ctx)
      assert out =~ "the commit of the tap is not checked: EXPECT_TAP_COMMIT is not set"
    end

    test "a failing expression must fail because of the expression", ctx do
      for cli <- [
            ~S([ "$1" = "${1%raise*}" ] || exit 127) <> "\n",
            ~S([ "$1" = "${1%raise*}" ] || { echo 'expipe: broken' >&2; exit 1; }) <> "\n"
          ] do
        assert {out, 1} = state(ctx, cli: cli)
        assert failures(out) == ["a failing expression gives status 1 and its message"]
      end
    end

    test "a missing client is no native client", ctx do
      assert {out, 1} = state(ctx, no_client: true)

      assert failures(out) ==
               [@installed, "the native client is installed, not the fallback script"]
    end

    test "what brew uninstall leaves is found", ctx do
      assert {out, 1} = state(ctx, [], [{"BREW_LEAVES", "1"}])
      assert failures(out) == ["nothing of expipe is left"]
      assert out =~ "left: #{ctx.prefix}/bin/expipe"
    end

    # `git -C ""` is the current directory. In the workflow that is the checkout of the
    # commit under test, so the comparison would hold.
    test "Homebrew does not say where its tap or its prefix is: failure", ctx do
      for args <- [~w(init -q), ~w(-c user.name=x -c user.email=x commit -q --allow-empty -mx)] do
        assert {_, 0} = System.cmd("git", args, cd: ctx.tmp_dir, stderr_to_stdout: true)
      end

      {head, 0} = System.cmd("git", ["rev-parse", "HEAD"], cd: ctx.tmp_dir)
      commit = {"EXPECT_TAP_COMMIT", String.trim(head)}

      for command <- ["--repository", "--prefix"] do
        assert {out, 1} = state(ctx, [], [commit, {"BREW_FAILS", command}])
        refute out =~ "ok   the tap that Homebrew fetched is at the commit under test"
        refute out =~ "===== result"
        assert out =~ "FAIL brew #{command}"
      end
    end
  end

  # --- pty-session.py with a real Zsh ---

  describe "pty-session.py" do
    if !@python, do: @describetag(skip: "needs python3 and zsh")

    # Only the limit that a test waits for is short. The others are the ones of the script, and
    # no result depends on what a busy machine gets done within the short one.
    defp type(ctx, rc, lines, limits \\ "") do
      home = Path.join(ctx.run, "home")
      File.mkdir_p!(home)
      script = Path.join(ctx.scripts, "pty-session.py")
      shell = ~S(exec python3 "$@" 2>"$ERR")
      err = Path.join(ctx.tmp_dir, "err")
      env = [{"ERR", err}, {"PTY_SESSION_LIMITS", limits}]

      {out, status} =
        System.cmd("/bin/sh", ["-c", shell, "sh", script, home, rc | lines], env: env)

      # No process of the session is left. Its name is in the arguments of the marked one.
      gone = fn ->
        {list, 0} = System.cmd("ps", ["-A", "-ww", "-o", "args="])
        list != "" and not (list =~ "marked #{home}")
      end

      assert RuntimeClient.wait(gone)
      {out, File.read!(err), status}
    end

    test "every line came to its prompt and the shell ended: status 0", ctx do
      assert {out, "", 0} = type(ctx, "x=5", ["echo $((x+1))", "print -r -- last", "exit"])
      assert out =~ ~r/expipe-test-1> .*\n6\n.*expipe-test-2> .*\nlast\n.*expipe-test-3> /s
    end

    test "a prompt that does not come: the line is named, the output is there", ctx do
      assert {_, err, 1} = type(ctx, "sleep 97", ["exit"], "3 60 10")
      assert err == "pty-session: no first prompt within 3 seconds\n"

      wait = "sh -c 'sleep 97; :' marked #{ctx.run}/home"
      assert {out, err, 1} = type(ctx, ":", [wait, "exit"], "30 3 10")
      assert out =~ "expipe-test-1> "
      assert err == "pty-session: no prompt within 3 seconds after line 1: #{wait}\n"

      # An open quote: Zsh asks for more, which is another prompt.
      assert {_, err, 1} = type(ctx, ":", ["print 'a", "exit"], "30 3 10")
      assert err =~ "after line 1: print 'a\n"
    end

    # Ubuntu's startup file of Zsh looks at this; see the script.
    test "the startup files of the system ask no question", ctx do
      assert {out, "", 0} = type(ctx, ":", ["print -r -- \"<$skip_global_compinit>\"", "exit"])
      assert out =~ "\n<1>\n"
    end

    # Text that looks like the prompt, or the same prompt drawn again, is no new one.
    test "only the next prompt counts", ctx do
      assert {_, err, 1} =
               type(ctx, ":", ["print 'expipe-test-1> '; sleep 97", "exit"], "30 3 10")

      assert err =~ "no prompt within 3 seconds after line 1"
    end

    test "a shell that ends too early, or not well", ctx do
      assert {_, err, 1} = type(ctx, "exit", ["print x", "exit"])
      assert err =~ "pty-session: the shell ended before its first prompt"

      for line <- ["exit", "kill -KILL $$"] do
        assert {out, err, 1} = type(ctx, ":", ["print -r -- first", line, "print x", "exit"])
        assert out =~ "\nfirst\n"
        assert err =~ "pty-session: the shell ended after line 2: #{line}\n"
      end

      assert {_, err, 1} = type(ctx, ":", ["exit 3"])
      assert err =~ "pty-session: the shell ended with status 3"
      assert {_, err, 1} = type(ctx, ":", ["kill -KILL $$"])
      assert err =~ "pty-session: the shell was ended by signal 9"
      assert {_, err, 1} = type(ctx, ":", ["print -r -- x"], "30 60 3")
      assert err =~ "pty-session: the shell did not end within 3 seconds"
    end

    # With status 0, as if the last line had ended it.
    test "a shell that ends by itself before the last line is entered", ctx do
      rc = "zle-line-init() { (( ++_t_n == 2 )) && exit 0 }; zle -N zle-line-init"
      assert {out, err, 1} = type(ctx, rc, ["print -r -- first", "exit"])
      assert out =~ "\nfirst\n"
      assert err == "pty-session: the shell ended before line 2 was entered: exit\n"
    end

    test "a line that fails is named, and the others follow", ctx do
      lines = ["print -r -- x | (cat; exit 3)", "false", "print -r -- last", "exit"]
      assert {out, err, 1} = type(ctx, ":", lines)
      assert out =~ "\nlast\n"
      assert err == "pty-session: line 1 ended with status 0 3: #{hd(lines)}\n"
      # What a startup file leaves as its status is not that of a line.
      assert {_, "", 0} = type(ctx, "false", ["true", "exit"])
    end
  end

  # --- A real installation, a real Zsh and the real runtime ---

  describe "install-test.sh with a real installation" do
    @describetag :native_build
    if !@python, do: @describetag(skip: "needs python3 and zsh")

    setup ctx do
      env = [{"HOME", ctx.tmp_dir}, {"MIX_ENV", nil}, {"MIX_BUILD_PATH", nil}]
      args = ["-C", @root, "install", "PREFIX=#{ctx.prefix}"]
      opts = [env: [{"EXPIPE_EBIN", nil} | env], stderr_to_stdout: true]
      assert {_, 0} = System.cmd("make", args, opts)
      File.mkdir_p!(Path.join(ctx.prefix, "opt"))
      File.ln_s!("..", Path.join(ctx.prefix, "opt/expipe"))
      :ok
    end

    # The start of the runtime, as `make install` has put it there.
    defp before_start(ctx, command) do
      [path] = Path.wildcard(Path.join(ctx.prefix, "lib/expipe/**/expipe-runtime"))
      "#!/bin/sh\n" <> rest = File.read!(path)
      File.write!(path, "#!/bin/sh\n#{command}\n" <> rest)
    end

    # The 5 seconds of the product would not be enough for this start.
    test "everything passes, with a slow start and next to the runtime of another shell", ctx do
      before_start(ctx, "sleep 7")
      dir = RuntimeClient.runtime_dir()
      on_exit(fn -> File.rm_rf!(dir) end)
      socket = Path.join(dir, "other.sock")
      RuntimeClient.start(socket)
      other = RuntimeClient.status(socket)["os_pid"]
      on_exit(fn -> RuntimeClient.kill(other) end)

      assert {out, status} = install_test(ctx, [{"EXPIPE_START_TIMEOUT", nil}])
      assert {failures(out), status} == {[], 0}, out
      assert out =~ ~r/^runtime: running, process \d+, 3 calls$/m
      assert RuntimeClient.status(socket)["os_pid"] == other
    end

    test "a runtime that never comes is found out", ctx do
      before_start(ctx, "exit 1")
      assert {out, 1} = install_test(ctx, [{"EXPIPE_START_TIMEOUT", "2"}])
      assert out =~ ~r/^runtime: not running/m
      # The calls gave their results, each in a VM of its own.
      assert out =~ "ok   JSON through three stages gives 6"
      assert [@completed, @served, "the runtime is a process of its own" <> _] = failures(out)
    end

    # Two defects in one run, because it takes long. The key starts the runtime, but every
    # call runs in a VM of its own. And nothing stops the runtime at the end of the shell; it
    # would look for the shell itself later, but not soon enough here.
    test "a runtime that serves nothing and stays is found out, and ended", ctx do
      plugin = Path.join(ctx.prefix, "share/expipe/expipe.plugin.zsh")

      File.write!(
        plugin,
        ~S"""

        preexec() { [[ $1 != *'|>'* ]] || export EXPIPE_ONESHOT=1 }
        precmd() { unset EXPIPE_ONESHOT }
        zshexit_functions=()
        export EXPIPE_SESSION_CHECK=3600
        """,
        [:append]
      )

      assert {out, 1} = install_test(ctx, [])
      assert [_, pid] = Regex.run(~r/^runtime: running, process (\d+), 0 calls$/m, out)
      assert failures(out) == [@served, @ended], out
      assert out =~ "still running: #{pid}\n"
      assert RuntimeClient.wait(fn -> not RuntimeClient.alive?(pid) end)
    end
  end
end
