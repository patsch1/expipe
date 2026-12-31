defmodule Expipe.RuntimeParityTest do
  # The same calls through the resident runtime, the one-shot launcher and
  # Expipe.CLI.run/2 must give the same bytes on stdout and stderr and the
  # same exit status.
  use Expipe.RuntimeCase, async: true

  import Expipe.ParityCases

  alias Expipe.ProcessCase

  @moduletag :tmp_dir
  @moduletag timeout: 120_000

  defp direct(args, input) do
    {:ok, out} = StringIO.open("")
    {:ok, err} = StringIO.open("")
    status = Expipe.CLI.run(args, stdin: fn -> {:ok, input} end, stdout: out, stderr: err)
    %{status: status, out: elem(StringIO.contents(out), 1), err: elem(StringIO.contents(err), 1)}
  end

  test "Expipe.CLI.run/2 and the runtime agree", %{socket: s} do
    pid = start_runtime(s)

    # Once only: this VM keeps the modules that an expression defines.
    expected = for {args, input} <- cases(), do: normalize(direct(args, input(input)))

    # Twice, so that a second identical call is covered too.
    for _ <- 1..2, {{args, input}, expected} <- Enum.zip(cases(), expected) do
      assert {args, normalize(call(s, args, input(input)))} == {args, expected}
    end

    assert %{"os_pid" => ^pid} = status(s)
  end

  test "the one-shot launcher and the runtime agree", %{socket: s, tmp_dir: d} do
    pid = start_runtime(s)
    cases = command_cases()

    one_shot =
      cases
      |> Task.async_stream(fn {args, input} -> ProcessCase.pipe(d, input(input), args) end,
        timeout: 60_000,
        max_concurrency: 4
      )
      |> Enum.map(fn {:ok, result} -> normalize(result) end)

    for _ <- 1..2, {{args, input}, expected} <- Enum.zip(cases, one_shot) do
      assert {args, normalize(call(s, args, input(input)))} == {args, expected}
    end

    assert %{"os_pid" => ^pid} = status(s)
  end

  test "U02 suggestions show no argument and no stack trace, one-shot and warm",
       %{socket: s, tmp_dir: d} do
    start_runtime(s)

    for args <- [["Enum.frequences()"], ["then(&String.lenght(&1))"]] do
      one_shot = ProcessCase.pipe(d, "secret-input", args)
      warm = call(s, args, "secret-input")

      for %{status: 1, out: "", err: err} <- [one_shot, warm] do
        assert err =~ ~r{^expipe: .* is undefined or private\. Did you mean: \* \w+/\d[^\n]*\n$}
        refute err =~ "secret"
        refute err =~ ~r/\.(erl|ex):\d/
      end

      assert one_shot.status == 1 and warm.status == 1
    end
  end

  test "U13 no error of json() shows what it has read, one-shot and warm",
       %{socket: s, tmp_dir: d} do
    start_runtime(s)

    for input <- [~S("\uSECR"), "1e999912345678901234567890", "secret", ~S({"a": "\uSECR"})],
        # The second one adds the crash report of a process, the others hand the exception on.
        expression <- [
          "json()",
          "then(fn x -> Task.await(Task.async(fn -> json(x) end)) end)",
          "then(fn x -> try do json(x) rescue e -> exit(e) end end)",
          "then(fn x -> try do json(x) rescue e -> exit({:error, e}) end end)",
          "then(fn x -> try do json(x) rescue e -> exit({:shutdown, {e, __STACKTRACE__}}) end end)",
          "then(fn x -> try do json(x) rescue e -> raise ErlangError, original: e end end)",
          "then(fn x -> try do json(x) rescue e -> throw(e) end end)"
        ] do
      one_shot = ProcessCase.pipe(d, input, [expression])

      for %{status: status, out: out, err: err} <- [one_shot, eval(s, expression, input)] do
        assert {input, status, out} == {input, 1, ""}
        assert err =~ "JSON.DecodeError"
        refute err =~ "lib/json.ex"
        refute err =~ ~r/secr|99991234/i
      end
    end
  end

  # The report of a process that ended is still queued in :logger_proxy when
  # the expression returns: the proxy is held up until after that.
  test "a crash report still on its way to the log is not lost", %{socket: s, tmp_dir: d} do
    start_runtime(s)

    expr = """
    then(fn _ ->
      me = self()

      hold = fn state ->
        send(me, :held)
        Process.sleep(300)
        state
      end

      spawn(fn -> :sys.replace_state(:logger_proxy, hold) end)
      receive do: (:held -> :ok)
      pid = spawn(fn -> raise "late" end)
      ref = Process.monitor(pid)
      receive do: ({:DOWN, ^ref, _, _, _} -> 1)
    end)
    """

    expected = %{
      status: 0,
      out: "1\n",
      err: "expipe: [error] Process #PID<> raised an exception: ** (RuntimeError) late\n"
    }

    assert normalize(ProcessCase.pipe(d, "", [expr])) == expected
    assert normalize(eval(s, expr)) == expected
  end

  # A monitor can fire before the emulator has handed the report to
  # :logger_proxy. Nothing can hold it up there, so this makes many calls;
  # without the wait for it in Expipe.Log.flush/0 about one in twenty had no
  # report. Not more than 500: the log handler drops events above 500 a second.
  test "a crash report is there as soon as the process has ended", %{socket: s, tmp_dir: d} do
    start_runtime(s)

    expr = """
    then(fn _ ->
      pid = spawn(fn -> raise "ended" end)
      ref = Process.monitor(pid)
      receive do: ({:DOWN, ^ref, _, _, _} -> 1)
    end)
    """

    expected = %{
      status: 0,
      out: "1\n",
      err: "expipe: [error] Process #PID<> raised an exception: ** (RuntimeError) ended\n"
    }

    for _ <- 1..5, do: assert(normalize(ProcessCase.pipe(d, "", [expr])) == expected)
    for _ <- 1..200, do: assert(normalize(eval(s, expr)) == expected)
  end

  test "stdout and stderr arrive in the order they were written", %{socket: s} do
    start_runtime(s)

    expr =
      ~s|then(fn _ -> for i <- 1..50, do: (IO.write("o\#{i}"); IO.write(:stderr, "e\#{i}")); "" end)|

    assert %{status: 0, frames: frames} = eval(s, expr)
    expected = Enum.flat_map(1..50, &[out: "o#{&1}", err: "e#{&1}"]) ++ [out: "\n"]
    assert frames == expected
  end

  test "output frames are bounded and complete", %{socket: s} do
    start_runtime(s)
    data = String.duplicate("0123456789abcdef", 20_000)

    assert %{status: 0, frames: frames} =
             eval(s, "then(fn x -> IO.write(:stderr, x); x end)", data)

    assert Enum.all?(frames, fn {_, chunk} -> byte_size(chunk) in 1..65_536 end)
    assert for({:err, chunk} <- frames, into: "", do: chunk) == data
    assert for({:out, chunk} <- frames, into: "", do: chunk) == data <> "\n"
  end
end
