defmodule Expipe.Runtime.SessionTest do
  # How the runtime finds out that a process has ended. With real runtimes:
  # runtime_test.exs and test/zsh/runtime.test.zsh, case W12.
  use ExUnit.Case, async: true

  alias Expipe.Runtime.{Session, Settings}

  defp sleeper do
    port = Port.open({:spawn_executable, "/bin/sleep"}, [:exit_status, args: ["600"]])
    {:os_pid, pid} = Port.info(port, :os_pid)
    # Once it has been collected, the number may belong to another process.
    on_exit(fn -> if ours?(pid), do: kill(pid) end)
    {pid, port}
  end

  defp ours?(pid) do
    {out, _} = System.cmd("ps", ["-o", "args=", "-p", "#{pid}"], stderr_to_stdout: true)
    String.trim(out) == "/bin/sleep 600"
  end

  defp kill(pid), do: System.cmd("kill", ["-KILL", "#{pid}"], stderr_to_stdout: true)

  test "W12 a process is there until it has ended" do
    {pid, port} = sleeper()
    refute Session.gone?(pid)
    if File.exists?("/bin/kill"), do: assert(Session.signalable?("#{pid}") == true)
    kill(pid)
    assert_receive {^port, {:exit_status, _}}, 5_000
    assert Session.gone?(pid)
    if File.exists?("/bin/kill"), do: assert(Session.signalable?("#{pid}") == false)
    refute_received {_, {:data, _}}
  end

  test "W12 the watch ends normally with the process, not before" do
    Process.flag(:trap_exit, true)
    {pid, _} = sleeper()
    watch = Session.start_link(pid, 20)
    refute_receive {:EXIT, ^watch, _}, 500
    kill(pid)
    assert_receive {:EXIT, ^watch, :normal}, 5_000
  end

  test "W12 only a certain answer counts" do
    own = System.pid()
    refute Session.gone?(1, fn _ -> true end)
    refute Session.gone?(1, fn _ -> :unknown end)
    # A check that does not even find this VM says nothing.
    refute Session.gone?(1, fn _ -> false end)
    refute Session.gone?(1, fn pid -> if pid == own, do: :unknown, else: false end)
    assert Session.gone?(1, fn pid -> pid == own end)
  end

  test "W12 settings" do
    assert %{session_pid: nil, session_check_s: 5} = Settings.read(%{})
    env = %{"EXPIPE_SESSION_PID" => "123", "EXPIPE_SESSION_CHECK" => "2"}
    assert %{session_pid: 123, session_check_s: 2} = Settings.read(env)
    env = %{"EXPIPE_SESSION_PID" => "0", "EXPIPE_SESSION_CHECK" => "0"}
    assert %{session_pid: nil, session_check_s: 5} = Settings.read(env)
    # Longer than any Erlang timer.
    assert %{session_check_s: s} = Settings.read(%{"EXPIPE_SESSION_CHECK" => "99999999999"})
    assert s * 1000 < 4_294_967_296
  end
end
