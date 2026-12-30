defmodule Expipe.LogTest do
  use ExUnit.Case, async: true

  alias Expipe.Log

  defp config do
    %{
      counter: :counters.new(1, []),
      message: Logger.Formatter.new(format: "$message", colors: [enabled: false])
    }
  end

  defp format(event, config), do: event |> Log.format(config) |> IO.chardata_to_string()

  defp event(level, text, meta \\ %{}), do: %{level: level, msg: {:string, text}, meta: meta}

  test "an event is one bounded, sanitized diagnostic line" do
    line = format(event(:warning, "a\n\tb " <> String.duplicate("x", 10_000)), config())
    assert line =~ ~r/\Aexpipe: \[warning\] a b xxx/
    assert String.ends_with?(line, "…\n")
    assert [_] = String.split(line, "\n", trim: true)
    # "expipe: " + at most 300 characters + "…" + newline
    assert String.length(line) <= 8 + 300 + 1 + 1

    assert format(event(:info, "red \e[31mtext"), config()) ==
             "expipe: [info] red \\x1B[31mtext\n"
  end

  test "a crash report is reduced to its first line and the exception banner" do
    stacktrace = [{Some.Module, :fun, 1, [file: ~c"lib/some.ex", line: 7]}]

    text =
      "Task #PID<0.100.0> started from #PID<0.99.0> terminating\n" <>
        "** (RuntimeError) boom\n    lib/some.ex:7: Some.Module.fun/1\nFunction: x\n    Args: []"

    meta = %{crash_reason: {%RuntimeError{message: "boom"}, stacktrace}}

    assert format(event(:error, text, meta), config()) ==
             "expipe: [error] Task #PID<0.100.0> started from #PID<0.99.0> terminating: " <>
               "** (RuntimeError) boom\n"

    meta = %{crash_reason: {:killed, []}}

    assert format(
             event(:error, "GenServer #PID<0.1.0> terminating\nLast message: x", meta),
             config()
           ) ==
             "expipe: [error] GenServer #PID<0.1.0> terminating: ** (exit) killed\n"
  end

  test "a crash report whose exit reason carries an exception shows no stack frames or arguments" do
    inner = [{:erlang, :binary_to_integer, ["secret-input", :bad], [error_info: %{}]}]
    reason = {{:badarg, inner}, {Task, :await, [:task, 5000]}}
    stacktrace = [{Some.Module, :fun, 1, [file: ~c"lib/some.ex", line: 7]}]
    meta = %{crash_reason: {reason, stacktrace}}
    text = "Task #PID<0.100.0> started from #PID<0.99.0> terminating\nmore"
    line = format(event(:error, text, meta), config())

    assert line =~
             "terminating: ** (exit) exited in: Task.await(:task, 5000) " <>
               "** (EXIT) an exception was raised: ** (ArgumentError)"

    refute line =~ "secret-input"
    refute line =~ ~r/\.(erl|ex):\d/
  end

  test "at most 20 events per run, then one notice" do
    config = config()
    lines = for i <- 1..25, do: format(event(:info, "event #{i}"), config)
    assert Enum.take(lines, 20) == for(i <- 1..20, do: "expipe: [info] event #{i}\n")
    assert Enum.drop(lines, 20) == ["expipe: further log messages not shown\n", "", "", "", ""]
  end

  test "an event that cannot be formatted gives a fixed line instead of the raw event" do
    assert format(%{level: :error, msg: :not_a_message, meta: %{}}, config()) ==
             "expipe: [error] log event could not be formatted\n"
  end

  test "W20 crash reports that Logger has not translated show no arguments" do
    stack = [{Date, :from_iso8601!, ["secret-input"], []}]

    emulator = %{
      level: :error,
      msg: {~c"Error in process ~p with exit value:~n~p~n", [self(), {:undef, stack}]},
      meta: %{error_logger: %{emulator: true, tag: :error}}
    }

    assert format(emulator, config()) ==
             "expipe: [error] Error in process #{inspect(self())} with exit value:\n"

    server = %{
      level: :error,
      msg: {~c"** Generic server x terminating~n** State ~p", ["secret-input"]},
      meta: %{domain: [:otp]}
    }

    assert format(server, config()) == "expipe: [error] ** Generic server x terminating\n"

    # The logger removes a failing filter and reports it with the whole event.
    failed = %{
      level: :debug,
      msg: {:report, [logger: :removed_failing_filter, log_event: emulator]},
      meta: %{internal_log_event: true}
    }

    assert format(failed, config()) == "expipe: [debug] log event could not be processed\n"
  end

  test "the IO driver filter keeps the failure reason and drops the report" do
    meta = %{mfa: {:user_drv, :server, 3}}
    other = %{msg: {~c"Something else (~p)", [:x]}, meta: meta}
    assert Log.io_filter(other, []) == :ignore
    assert Log.io_filter(event(:error, "Writer crashed"), []) == :ignore
  end
end
