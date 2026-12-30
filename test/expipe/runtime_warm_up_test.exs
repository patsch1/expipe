defmodule Expipe.RuntimeWarmUpTest do
  # The warm-up makes processes crash on purpose, and no caller may see that.
  use Expipe.RuntimeCase, async: true

  alias Expipe.ProcessCase

  # A VM with the devices and the logger of the runtime. What is written to stderr
  # is noted together with who is connected at that moment. The process that crashes
  # waits before that: "after the warm-up" must not depend on luck.
  @script ~S"""
  alias Expipe.Log
  alias Expipe.Runtime.{Connection, Device}
  test = self()

  connect = fn who ->
    Device.attach(:standard_error, fn data ->
      send(test, {who, data})
      :ok
    end)
  end

  {:ok, _} = Device.start_link(name: :standard_error)
  Log.configure()
  connect.("warm-up")

  {pid, monitor} =
    spawn_monitor(fn ->
      Connection.warm_up([
        {"then(fn _ -> spawn(fn -> Process.sleep(500); NoSuch.first() end) end)", ""},
        {"then(fn _ -> spawn(fn -> spawn(fn -> Process.sleep(700); NoSuch.second() end) end) end)", ""}
      ])
    end)

  receive do {:DOWN, ^monitor, _, ^pid, reason} -> :normal = reason end
  connect.("caller")
  Process.sleep(1_000)
  Log.flush()

  print = fn print ->
    receive do
      {who, data} ->
        [name] = Regex.run(~r/NoSuch\.\w+/, data)
        IO.puts("#{who}: #{name}")
        print.(print)
    after
      0 -> :ok
    end
  end

  print.(print)
  """

  test "the warm-up ends after the reports of all processes that it started" do
    args = ["-pa", ProcessCase.ebin(), "-e", @script]
    assert {out, 0} = System.cmd("elixir", args, stderr_to_stdout: true)
    assert out == "warm-up: NoSuch.first\nwarm-up: NoSuch.second\n"
  end

  test "the first call directly after the start has an empty stderr", %{socket: s, dir: dir} do
    for _ <- 1..5 do
      assert {"", 0} = launch(s)
      # Without a question before it, so that the call waits for the warm-up.
      assert wait(fn -> File.exists?(s) end)
      assert {:ok, conn} = wait(fn -> with({:error, _} <- connect(s), do: nil) end)
      :ok = :gen_tcp.send(conn, request(["--", "then(fn _ -> Process.sleep(50) end)"]))
      assert {:ok, "A"} = :gen_tcp.recv(conn, 0, 30_000)
      assert %{status: 0, out: ":ok\n", err: ""} = result(conn, "")
      terminate(s)
      assert wait(fn -> vms(dir) == [] end)
    end
  end
end
