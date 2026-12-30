defmodule Expipe.Diagnostics do
  @moduledoc """
  What a failed test leaves in the log of the run, for failures that depend on time
  and cannot be repeated on another machine.

  A process of the test VM measures how late its timers are; `summary/0` gives the
  line for the end of the run. `Expipe.RuntimeCase` collects the state of a test
  before it removes the runtime directory, and a test adds what it has measured
  with `note/1`. As a formatter of ExUnit this module prints both, but only for a
  test that failed.

  Neither environment variables nor expressions, their input or their output belong
  into a note.
  """

  use GenServer

  @table __MODULE__
  @interval_ms 100
  # A lifecycle log has two lines for each VM.
  @log_lines 20

  @doc "Starts the measurement. Called once, before the tests."
  def start do
    parent = self()

    # Not linked: it lives as long as the VM and owns the table.
    spawn(fn ->
      :ets.new(@table, [:named_table, :public, :ordered_set])
      send(parent, {@table, :ready})
      measure()
    end)

    receive do
      {@table, :ready} -> :ok
    end
  end

  defp measure do
    due = now() + @interval_ms
    :ets.insert(@table, {:due, due})
    Process.sleep(@interval_ms)
    woke = now()
    :ets.insert(@table, {{:sample, woke}, max(woke - due, 0)})
    measure()
  end

  def now, do: System.monotonic_time(:millisecond)

  @doc "One line about the whole run."
  def summary do
    late = latencies(nil)
    over = fn ms -> Enum.count(late, &(&1 > ms)) end

    "# timer latency of the test VM: max #{Enum.max(late)} ms, over 250 ms: #{over.(250)}, " <>
      "over 1 s: #{over.(1_000)}; schedulers: #{System.schedulers_online()}, " <>
      "max_cases: #{ExUnit.configuration()[:max_cases]}"
  end

  # Since a time of `now/0`, or all. With the current sleep, which may be late already.
  defp latencies(since) do
    guard = if since, do: [{:>=, :"$1", since}], else: []
    [{:due, due}] = :ets.lookup(@table, :due)
    [max(now() - due, 0) | :ets.select(@table, [{{{:sample, :"$1"}, :"$2"}, guard, [:"$2"]}])]
  end

  @doc "Notes a line for the running test. Call it in the process of the test."
  def note(text) do
    :ets.insert(@table, {{:note, self(), System.unique_integer([:monotonic])}, text})
    :ok
  end

  @doc """
  Keeps the state of a test until ExUnit reports its result. `vms` are the process
  ids of its VMs that are alive; none of them is asked anything, because one that is
  stopped would not answer.
  """
  def collect(%{module: module, test: test} = context, dir, vms) do
    lines =
      try do
        lines(context, dir, vms)
      rescue
        # A mistake here must not fail a test that passed.
        error -> ["the diagnostics failed: " <> Exception.message(error)]
      end

    :ets.insert(@table, {{:report, module, test}, lines})
    :ok
  end

  defp lines(%{pid: pid, since: since}, dir, vms) do
    files =
      case File.ls(dir) do
        {:ok, names} -> Enum.sort(names)
        {:error, reason} -> [reason]
      end

    notes = :ets.select(@table, [{{{:note, pid, :_}, :"$1"}, [], [:"$1"]}])
    :ets.match_delete(@table, {{:note, pid, :_}, :_})

    ["files in the runtime directory: " <> list(files)] ++
      Enum.flat_map(files, &log_lines(dir, &1)) ++
      ["VMs alive at the end of the test: " <> list(vms)] ++
      ["timer latency of the test VM during the test: max #{Enum.max(latencies(since))} ms"] ++
      notes
  end

  defp list([]), do: "none"
  defp list(items), do: Enum.join(items, ", ")

  defp log_lines(dir, name) do
    file = Path.join(dir, "#{name}")

    # Only a regular file: a test may have put something else there, and to read a
    # FIFO would block.
    with ".log" <- Path.extname(file),
         {:ok, %{type: :regular}} <- File.lstat(file),
         {:ok, text} <- File.read(file) do
      for line <- text |> String.split("\n", trim: true) |> Enum.take(-@log_lines),
          do: "#{name}: #{line}"
    else
      _ -> []
    end
  end

  ## Formatter. ExUnit reports a test after its on_exit callbacks.

  @impl true
  def init(_opts), do: {:ok, nil}

  @impl true
  def handle_cast({:test_finished, %ExUnit.Test{} = test}, state) do
    with [{_, lines}] <- :ets.take(@table, {:report, test.module, test.name}),
         {:failed, _} <- test.state do
      # In one write, because ExUnit's own formatter prints at the same time.
      head = "\n# diagnostics of \"#{test.name}\" (#{inspect(test.module)})\n"
      IO.puts([head | Enum.map(lines, &["#   ", &1, "\n"])])
    end

    {:noreply, state}
  end

  def handle_cast(_event, state), do: {:noreply, state}
end
