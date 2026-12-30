defmodule Expipe.RuntimeToolchainTest do
  # W20: Elixir, Erlang or expipe is upgraded while a shell stays open. Every
  # test has a copy of the running Elixir and Erlang, which it can remove.
  use Expipe.RuntimeCase, async: true

  import Expipe.BlockedCase,
    only: [assert_ends: 2, prompt_ms: 0, forced_ms: 0, raw_call: 0]

  alias Expipe.ProcessCase

  @moduletag :tmp_dir
  @moduletag :native_build
  @moduletag timeout: 180_000

  @secret "SYNTHETIC-MARKER-7e02"

  # The expressions in the tests avoid what the compiler needs further modules
  # for (ranges, `for`, `try`, `<>` with a variable), so that they do run.
  #
  # Appends to the file `ran` and then needs a module that no earlier call has
  # loaded.
  @expression ~S'''
  then(fn x -> File.write!("ran", "x", [:append]); Date.from_iso8601!(x) |> Date.to_string() end)
  '''

  setup %{tmp_dir: d, socket: s} do
    copy = Path.join(d, "toolchain")
    copy_toolchain(copy)
    ebin = Path.join(d, "ebin")
    cp(ProcessCase.ebin(), ebin)
    path = "#{copy}/bin:#{System.get_env("PATH")}"

    %{
      copy: copy,
      ebin: ebin,
      env: [{"EXPIPE_SOCKET", s}, {"PATH", path}, {"EXPIPE_EBIN", ebin}]
    }
  end

  # bin/ has the two programs to put on PATH.
  defp copy_toolchain(copy) do
    root = to_string(:code.root_dir())
    elixir = :code.lib_dir(:elixir) |> to_string() |> Path.join("../..") |> Path.expand()
    for dir <- ~w(bin otp/lib elixir/lib), do: File.mkdir_p!(Path.join(copy, dir))
    for part <- ["bin", "releases"], do: cp(Path.join(root, part), Path.join([copy, "otp", part]))

    for erts <- Path.wildcard(Path.join(root, "erts-*")),
        do: cp(erts, Path.join([copy, "otp", Path.basename(erts)]))

    for app <- [:kernel, :stdlib, :compiler, :crypto] do
      dir = to_string(:code.lib_dir(app))
      cp(dir, Path.join([copy, "otp/lib", Path.basename(dir)]))
    end

    cp(Path.join(elixir, "bin"), Path.join(copy, "elixir/bin"))

    for app <- ["elixir", "logger"],
        do: cp(Path.join([elixir, "lib", app]), Path.join([copy, "elixir/lib", app]))

    erl = Path.join(copy, "bin/erl")
    File.write!(erl, "#!/bin/sh\nERL_ROOTDIR='#{copy}/otp' exec '#{copy}/otp/bin/erl' \"$@\"\n")
    File.chmod!(erl, 0o755)
    File.ln_s!("../elixir/bin/elixir", Path.join(copy, "bin/elixir"))
  end

  # Without links to the original.
  defp cp(from, to), do: {_, 0} = System.cmd("cp", ["-RL", from, to])

  defp cli(c, expression, input),
    do: ProcessCase.pipe(c.tmp_dir, input, ["|>", expression], env: c.env)

  defp ran(c) do
    case File.read(Path.join(c.tmp_dir, "ran")) do
      {:ok, text} -> byte_size(text)
      _ -> 0
    end
  end

  # Part of an expression: records which VM evaluates it and whether `modules` are
  # loaded, at a moment when what is not loaded cannot be loaded any more.
  defp witness(modules) do
    loaded =
      Enum.map_join(modules, ", ", &"{#{inspect(&1)}, :erlang.module_loaded(#{inspect(&1)})}")

    ~s'File.write!("witness", :erlang.term_to_binary({:os.getpid(), [#{loaded}]}))'
  end

  # The test's own conditions: the runtime PID evaluated the expression, not a
  # one-shot VM after a refusal, and had none of the modules in question.
  defp assert_witness(c, pid, result) do
    seen =
      case File.read(Path.join(c.tmp_dir, "witness")) do
        {:ok, data} -> :erlang.binary_to_term(data)
        error -> error
      end

    report = """
    pid and loaded modules in the VM that evaluated: #{inspect(seen)}
    pid of the runtime: #{pid}
    result: #{inspect(result, printable_limit: 2_000)}
    log of the runtime: #{inspect(File.read(c.socket <> ".log"))}
    left of the toolchain: #{inspect(File.ls(c.copy))}
    Elixir #{System.version()}, OTP #{System.otp_release()}, #{:erlang.system_info(:system_architecture)}
    """

    with {evaluated_by, modules} when is_list(evaluated_by) <- seen do
      assert to_string(evaluated_by) == pid, "not evaluated by the runtime\n" <> report
      loaded = for {module, true} <- modules, do: module

      assert loaded == [],
             "loaded already, so the test shows nothing: #{inspect(loaded)}\n" <> report
    else
      _ -> flunk("the expression did not run\n" <> report)
    end

    report
  end

  # A runtime of the copy that has served a call.
  defp start_copy(c) do
    pid = start_runtime(c.socket, c.env)
    root = "then(fn _ -> Enum.join([:code.root_dir(), :code.lib_dir(:elixir)], \" \") end)"
    assert %{status: 0, out: out, err: ""} = cli(c, root, "")
    # Otherwise the test would not test anything.
    assert [otp, elixir] = String.split(out)
    assert String.starts_with?(otp, c.copy) and String.starts_with?(elixir, c.copy)
    pid
  end

  defp changed_at(path), do: File.stat!(path, time: :posix).ctime

  # Waits until a change of c.ebin gives it another time than the one that the
  # runtime has seen, and returns that one. The times have a resolution of one second.
  # The clock of the system does not tell when the next one has begun: Linux takes the
  # times of files from a clock that is behind by up to a timer tick, so that a change
  # just after the second can still get the old one. A file next to c.ebin does tell.
  defp await_later_second(c) do
    seen = changed_at(c.ebin)
    probe = Path.join(c.tmp_dir, "file-clock")

    assert wait(fn ->
             File.write!(probe, "x")
             changed_at(probe) > seen
           end)

    seen
  end

  defp assert_new_runtime(c, old) do
    assert %{status: 0, out: "ABC\n", err: ""} = cli(c, "String.upcase()", "abc")
    assert %{"os_pid" => new, "requests" => "1"} = status(c.socket)
    assert new != old
    assert gone?(old)
  end

  defp assert_bounded(err) do
    lines = String.split(err, "\n", trim: true)
    # 20 log events and the notice, the error, the two lines about the runtime.
    assert length(lines) <= 24
    # "expipe: ", 300 characters, of which one can be escaped here, and "…".
    for line <- lines, do: assert(String.length(line) <= 312 and line =~ ~r/\Aexpipe: /)
    refute err =~ @secret
    refute err =~ "CRASH"
    refute err =~ ~r/\.(erl|ex):\d/
    lines
  end

  describe "W20 between two calls" do
    for {name, paths} <- [
          {"Elixir and Erlang are removed", ["toolchain"]},
          {"Elixir is removed", ["toolchain/elixir", "toolchain/bin/elixir"]},
          {"Erlang is removed", ["toolchain/otp", "toolchain/bin/erl"]}
        ] do
      @paths paths
      test "#{name}: the next call works, the one after has a new runtime", c do
        pid = start_copy(c)
        for path <- @paths, do: File.rm_rf!(Path.join(c.tmp_dir, path))

        assert %{status: 0, out: "2026-12-28\n", err: ""} = cli(c, @expression, "2026-12-28")
        assert ran(c) == 1
        assert File.ls!(c.dir) == []
        assert_new_runtime(c, pid)
      end
    end

    test "another version under the same path is used from the next call on", c do
      pid = start_copy(c)
      new = Path.join(c.tmp_dir, "new")
      copy_toolchain(new)
      File.write!(Path.join(new, "elixir/lib/elixir/version-marker"), "new")
      # As a version manager does it. The files in `new` name its final place.
      File.rm_rf!(c.copy)
      File.rename!(new, c.copy)
      erl = Path.join(c.copy, "bin/erl")
      File.write!(erl, erl |> File.read!() |> String.replace(new, c.copy))

      marker =
        ~S'then(fn _ -> File.read(Path.join(:code.lib_dir(:elixir), "version-marker")) end)'

      assert %{status: 0, out: "{:ok, \"new\"}\n", err: ""} = cli(c, marker, "")
      assert_new_runtime(c, pid)
      assert %{status: 0, out: "{:ok, \"new\"}\n", err: ""} = cli(c, marker, "")
      assert %{"requests" => "2"} = status(c.socket)
    end

    test "moved away as a whole: the first call that needs a file fails, the next works", c do
      pid = start_copy(c)
      File.rename!(c.copy, Path.join(c.tmp_dir, "aside"))

      expression =
        ~s'then(fn x -> File.write!("ran", "x", [:append]); #{witness([Date])}; Date.from_iso8601!(x) end)'

      result = cli(c, expression, @secret)
      report = assert_witness(c, pid, result)
      assert %{status: 69, out: "", err: err} = result, report
      assert [_, _, _] = assert_bounded(err)
      assert ran(c) == 1
      assert_new_runtime(c, pid)
    end

    test "a newly installed expipe is used from the next call on", c do
      pid = start_copy(c)
      seen = await_later_second(c)
      # As `make install` does it.
      for file <- Path.wildcard(Path.join(c.ebin, "Elixir.Expipe*.beam")) do
        code = File.read!(file)
        File.rm!(file)
        File.write!(file, code)
      end

      assert changed_at(c.ebin) > seen
      assert %{status: 0, out: "2026-12-28\n", err: ""} = cli(c, @expression, "2026-12-28")
      assert ran(c) == 1
      assert_new_runtime(c, pid)
    end

    test "with the old files in place the runtime stays, also with a new PATH", c do
      pid = start_copy(c)
      c = %{c | env: List.keystore(c.env, "PATH", 0, {"PATH", System.get_env("PATH")})}
      assert %{status: 0, out: "2026-12-28\n", err: ""} = cli(c, @expression, "2026-12-28")
      assert %{"os_pid" => ^pid, "requests" => "2"} = status(c.socket)
    end

    test "a refused request reads no input, and the runtime ends", c do
      pid = start_copy(c)
      File.rm_rf!(c.copy)
      assert %{"os_pid" => ^pid} = status(c.socket)
      assert {:refused, 4, message} = open(c.socket, ["--", @expression], cwd: c.tmp_dir)
      assert message == "a directory with the code of Elixir, Erlang or expipe was changed"
      assert gone?(pid)
      assert ran(c) == 0
      assert File.ls!(c.dir) == []
    end
  end

  describe "W20 during a call" do
    setup c, do: %{env: [{"EXPIPE_KEEP_LOG", "1"} | c.env]}

    # More than a pipe holds (16 pages, which can have 64 KB each).
    @padding 2_000_000
    # Part of an expression: `x` without the padding.
    @cut "x = binary_part(x, #{@padding}, byte_size(x) - #{@padding})"

    # The producer removes the toolchain once the runtime has accepted the call.
    # The client reads its input only after that, and until it reads, the producer
    # cannot write all of the padding. (`busy=1` says less: the runtime takes the
    # slot first, then looks at the directories, then accepts.)
    defp upgrade(c, expression, remove \\ "") do
      script = ~S"""
      { printf "%${4}s" ''; rm -rf "$2"; printf %s "$3"; } | "$L" '|>' "$1"
      """

      args = [expression, Path.join(c.copy, remove), @secret, "#{@padding}"]
      ProcessCase.sh(script, args, dir: c.tmp_dir, env: c.env)
    end

    for {name, remove, module, body} <- [
          {"an unloaded module", "", Date, "Date.from_iso8601!(x)"},
          {"an unloaded Erlang module", "", :digraph, ":digraph.vertices(x)"},
          {"an unloaded exception", "elixir", TryClauseError, ":erlang.error({:try_clause, x})"},
          {"an unloaded protocol implementation", "elixir", String.Chars.Float, "to_string(1.5)"},
          {"crashing processes", "elixir", Date,
           "Enum.each(List.duplicate(1, 30), fn _ -> spawn(fn -> Date.from_iso8601!(x) end) end); " <>
             "Process.sleep(200); Task.await(Task.async(fn -> Date.from_iso8601!(x) end))"}
        ] do
      @remove remove
      @module module
      @body body
      test "#{name}: bounded messages, exit 69, evaluated once, then a new runtime", c do
        pid = start_copy(c)

        expression =
          ~s'then(fn x -> File.write!("ran", "x", [:append]); #{witness([@module])}; #{@cut}; #{@body} end)'

        result = upgrade(c, expression, @remove)
        report = assert_witness(c, pid, result)
        assert %{status: 69, out: "", err: err} = result, report

        assert err |> assert_bounded() |> Enum.take(-2) == [
                 "expipe: a directory with the code of the running Elixir, Erlang or expipe " <>
                   "was changed during the call; the next call starts a new runtime",
                 "expipe: resident runtime lost; the expression may have run, not retried"
               ]

        assert ran(c) == 1
        File.rm_rf!(c.copy)
        assert_new_runtime(c, pid)
      end
    end

    # Nothing was removed or replaced here. The message must be true all the same.
    test "a new file or time of a code directory: 69 if the call fails, one-shot if not", c do
      for {change, n} <- [{"touch", 1}, {"touch .DS_Store", 2}] do
        pid = start_copy(c)
        seen = await_later_second(c)
        path = if n == 1, do: c.ebin, else: Path.join(c.ebin, ".DS_Store")

        expression =
          ~s'then(fn _ -> {_, 0} = System.cmd("touch", [#{inspect(path)}]); raise "boom" end)'

        result = cli(c, expression, "")
        assert changed_at(c.ebin) > seen
        assert %{status: 69, out: "", err: err} = result
        assert ["expipe: ** (RuntimeError) boom", changed, _] = assert_bounded(err), change
        assert changed =~ "a directory with the code"
        assert gone?(pid)

        pid = start_copy(c)
        seen = await_later_second(c)
        # Not the same file again: that would leave its directory as it is.
        {_, 0} = System.cmd("touch", [if(n == 1, do: path, else: path <> ".2")])
        assert changed_at(c.ebin) > seen
        assert_new_runtime_after_one_shot(c, pid)
        terminate(c.socket)
        assert wait(fn -> vms(c.dir) == [] end)
      end
    end

    # Status 3 is a result, not a failure that missing code could have caused.
    test "U10 a failed check keeps its status although the code directory was changed", c do
      start_copy(c)
      seen = await_later_second(c)
      expression = ~s'then(fn _ -> {_, 0} = System.cmd("touch", [#{inspect(c.ebin)}]); false end)'

      assert ProcessCase.pipe(c.tmp_dir, "", ["--check", expression], env: c.env) ==
               %{status: 3, out: "false\n", err: ""}

      assert changed_at(c.ebin) > seen
    end

    defp assert_new_runtime_after_one_shot(c, pid) do
      expression = "then(fn x -> #{witness([])}; String.upcase(x) end)"
      assert %{status: 0, out: "ABC\n", err: ""} = cli(c, expression, "abc")
      # The runtime refused the call. Without that it has no reason to end.
      {evaluated_by, []} =
        c.tmp_dir |> Path.join("witness") |> File.read!() |> :erlang.binary_to_term()

      log = File.read!(c.socket <> ".log")
      assert to_string(evaluated_by) != pid, "evaluated by the runtime, log:\n" <> log
      assert log =~ "os_pid=#{pid} event=stopped reason=code_changed\n"
      assert gone?(pid)
      assert vms(c.dir) == []
      assert_new_runtime(c, pid)
    end

    test "log events stay bounded and do not show the arguments of a failed call", c do
      pid = start_copy(c)
      agent = "then(fn x -> {:ok, pid} = Agent.start(fn -> x end); Agent.stop(pid) end)"
      assert %{status: 0} = cli(c, agent, "")

      expression = """
      then(fn x ->
        #{witness([Date])}
        #{@cut}
        Enum.each([1, 2, 3], fn _ -> spawn(fn -> Date.from_iso8601!(x) end) end)
        {:ok, pid} = Agent.start(fn -> x end)
        spawn(fn -> Agent.get(pid, fn _ -> Date.from_iso8601!(x) end) end)
        Process.sleep(100)
        require Logger
        Logger.error(String.pad_trailing("\\e", 500_000, "long "))
        :done
      end)
      """

      result = upgrade(c, expression, "elixir")
      report = assert_witness(c, pid, result)
      assert %{status: 0, out: ":done\n", err: err} = result, report
      lines = assert_bounded(err)
      assert Enum.count(lines, &(&1 =~ "[error] Process #PID<")) == 3
      assert Enum.count(lines, &(&1 =~ "[error] GenServer #PID<")) == 1
      assert Enum.count(lines, &(&1 =~ "[error] \\x1Blong long")) == 1
      assert length(lines) == 5
    end

    test "a call that needs only loaded modules succeeds; the next one recovers", c do
      pid = start_copy(c)
      result = upgrade(c, "then(fn x -> #{witness([])}; #{@cut}; String.downcase(x) end)")
      report = assert_witness(c, pid, result)
      assert %{status: 0, out: out, err: ""} = result, report
      assert out == String.downcase(@secret) <> "\n"
      assert %{status: 0, out: "2026-12-28\n", err: ""} = cli(c, @expression, "2026-12-28")
      assert ran(c) == 1
      assert_new_runtime(c, pid)
    end
  end

  # W19 and W20 at the same time.
  describe "W20 with blocked files" do
    setup %{tmp_dir: d} do
      fifo = Path.join(d, "fifo")
      {_, 0} = System.cmd("mkfifo", [fifo])
      %{fifo: fifo}
    end

    # Fails without the file server. For an exception Elixir asks it for the
    # working directory, so that such a call waits until its client ends.
    @killed "Process.exit(self(), :kill)"

    # The expression blocks the file server, says so with the file `blocked`,
    # waits until the toolchain is gone and goes on with `last`. It has asked
    # everything once before, because loading code needs files, too, and it raises
    # nothing, not even to catch it (see @killed).
    defp call_blocked_and_upgraded(c, last) do
      expression = """
      then(fn _ ->
        File.write!("ran", "x", [:append])
        server = Process.whereis(:file_server_2)
        reads? = fn ->
          Process.info(server, :current_function) == {:current_function, {:prim_file, :read_file_nif, 1}}
        end
        [false] = Enum.take(Stream.repeatedly(reads?), 1)
        spawn(fn -> File.read(#{inspect(c.fifo)}) end)
        Enum.find(Stream.repeatedly(reads?), & &1)
        :ok = :file.write_file("blocked", "", [:raw])
        gone? = fn -> match?({:error, _}, :file.read_file_info(#{inspect(c.copy)}, [:raw])) end
        Enum.find(Stream.repeatedly(gone?), & &1)
        #{last}
      end)
      """

      call = Task.async(fn -> cli(c, expression, @secret) end)
      assert wait(fn -> File.exists?(Path.join(c.tmp_dir, "blocked")) end)
      File.rm_rf!(c.copy)
      Task.await(call, 30_000)
    end

    test "a call that fails: exit 69, the VM ends without the deadline", c do
      pid = start_copy(c)
      File.write!(c.socket <> ".lock", "")

      assert %{status: 69, out: "", err: err} =
               call_blocked_and_upgraded(c, @killed)

      assert [_, changed, _] = assert_bounded(err)
      assert changed =~ "was changed during the call"
      assert ran(c) == 1
      assert_ends(pid, prompt_ms())
      assert File.ls!(c.dir) == []
      assert_new_runtime(c, pid)
    end

    test "a call that succeeds keeps its result, and the VM is replaced", c do
      pid = start_copy(c)
      assert %{status: 0, out: "done\n", err: ""} = call_blocked_and_upgraded(c, ~s("done"))
      assert ran(c) == 1
      assert_ends(pid, prompt_ms())
      assert File.ls!(c.dir) == []
      assert_new_runtime(c, pid)
    end

    test "every thread for file calls is blocked and the call fails: no word of an upgrade", c do
      pid = start_copy(c)

      expression = """
      then(fn _ ->
        File.write!("ran", "x", [:append])
        answers? = #{raw_call()}
        [{:ok, _}] = Enum.take(Stream.repeatedly(answers?), 1)
        for _ <- 1..:erlang.system_info(:dirty_io_schedulers),
            do: spawn(fn -> :file.open(#{inspect(c.fifo)}, [:raw, :read]) end)
        Enum.find(Stream.repeatedly(answers?), &(!&1))
        #{@killed}
      end)
      """

      assert %{status: 69, out: "", err: err} = cli(c, expression, "")

      assert err ==
               "expipe: ** (exit) killed\n" <>
                 "expipe: resident runtime lost; the expression may have run, not retried\n"

      assert ran(c) == 1
      assert_ends(pid, forced_ms())
      assert_new_runtime(c, pid)
    end

    test "a refusal while the file server does not answer removes all files", c do
      c = %{c | env: [{"EXPIPE_KEEP_LOG", "1"} | c.env]}
      pid = start_copy(c)
      # Suspended, it answers the question whether it lives, but no request.
      assert %{status: 0} = cli(c, "then(fn _ -> :sys.suspend(:file_server_2) end)", "")
      assert %{"os_pid" => ^pid} = status(c.socket)
      File.write!(c.socket <> ".lock", "")
      File.rm_rf!(c.copy)

      assert %{status: 0, out: "2026-12-28\n", err: ""} = cli(c, @expression, "2026-12-28")
      assert ran(c) == 1
      assert_ends(pid, prompt_ms())
      log = c.socket <> ".log"
      assert File.ls!(c.dir) == [Path.basename(log)]
      assert File.read!(log) =~ ~r/event=stopped reason=code_changed\n\z/
      assert_new_runtime(c, pid)
    end

    test "no answer about the directories: an error stays an error, the next call one-shot", c do
      pid = start_copy(c)
      expression = ~s|then(fn _ -> :sys.suspend(Expipe.Runtime.Toolchain); raise "boom" end)|
      assert %{status: 1, out: "", err: err} = cli(c, expression, "")
      assert err == "expipe: ** (RuntimeError) boom\n"
      assert %{status: 0, out: "2026-12-28\n", err: ""} = cli(c, @expression, "2026-12-28")
      assert ran(c) == 1
      assert_new_runtime(c, pid)
    end
  end

  # With all files in place, so that a request for code is seen and not only its
  # failure. Which modules are loaded anyway depends on the versions.
  test "W20 the runtime needs no further code to replace itself", c do
    pid = start_copy(c)

    # The process that is left behind is the reason to replace the VM. It writes
    # down what the code server is asked for.
    expression = ~S"""
    then(fn _ ->
      # The runtime leaves the directory after the call.
      path = Path.absname("requests")
      note = fn text -> :ok = :file.write_file(path, text, [:raw, :append]) end
      note.(:io_lib.format("~p~n", [:start]))
      parent = self()
      spawn(fn ->
        # Loads what is used below, so that this process asks for nothing later.
        Enum.each(Stream.take(Stream.repeatedly(fn -> {:a, ~c"b", "c"} end), 1), fn term ->
          :io_lib.format("~p~n", [term])
        end)
        :erlang.trace(Process.whereis(:code_server), true, [:receive])
        send(parent, :ready)
        own = [parent, self()]
        next = fn ->
          receive do
            {:trace, _, :receive, {:code_call, pid, request}} -> {pid in own, request}
            _ -> {true, nil}
          end
        end
        Enum.each(Stream.repeatedly(next), fn {own?, request} ->
          own? || note.(:io_lib.format("~p~n", [request]))
        end)
      end)
      receive do :ready -> :done end
    end)
    """

    assert %{status: 0, out: ":done\n", err: ""} = cli(c, expression, "")
    assert gone?(pid)
    assert File.read!(Path.join(c.tmp_dir, "requests")) == "start\n"
    assert_new_runtime(c, pid)
  end

  test "W20 all of expipe is loaded at the start", c do
    start_copy(c)

    missing = ~S'''
    then(fn _ ->
      dir = Path.dirname(:code.which(Expipe.Runtime))
      for "Elixir.Expipe." <> _ = file <- File.ls!(dir),
          module = String.to_atom(Path.rootname(file)),
          :code.is_loaded(module) == false,
          do: module
    end)
    '''

    assert %{status: 0, out: "[]\n"} = cli(c, missing, "")
  end
end
