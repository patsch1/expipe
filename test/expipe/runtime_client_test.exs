defmodule Expipe.RuntimeClientTest do
  @moduledoc "The helpers of the runtime tests: a bound must be a bound."

  use ExUnit.Case, async: true

  import Expipe.RuntimeClient, only: [wait: 1, wait: 2]

  # The clock and the unit of wait/2. With another one, such as microseconds cut off to
  # milliseconds, a wait of 500 that begins late in a millisecond can seem to take 499.
  defp ms(fun) do
    started = System.monotonic_time(:millisecond)
    result = fun.()
    {System.monotonic_time(:millisecond) - started, result}
  end

  test "wait/2 counts the time that the function takes" do
    slow = fn ->
      Process.sleep(50)
      false
    end

    {ms, result} = ms(fn -> wait(slow, 500) end)
    assert result == nil
    # The last call may begin just before the end.
    assert ms in 500..1_000
  end

  test "wait/2 returns the first truthy value, and asks at least once" do
    assert wait(fn -> :found end, 0) == :found
    assert wait(fn -> nil end, 0) == nil

    counter = :counters.new(1, [])

    third = fn ->
      :counters.add(counter, 1, 1)
      n = :counters.get(counter, 1)
      if n >= 3, do: n
    end

    assert wait(third) == 3
  end
end
