defmodule Expipe.RuntimeClientTest do
  @moduledoc "The helpers of the runtime tests: a bound must be a bound."

  use ExUnit.Case, async: true

  import Expipe.RuntimeClient, only: [wait: 1, wait: 2]

  defp ms(fun) do
    {us, result} = :timer.tc(fun)
    {div(us, 1000), result}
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
