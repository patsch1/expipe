defmodule Expipe.BlockedCase do
  @moduledoc """
  Real runtimes whose expression has blocked Erlang's file server, or the threads
  that raw file calls need, with reads from a FIFO that nobody writes to (W19).

  The expression reports itself when the read blocks: a second process of it
  prints "blocked" as soon as what it asks does not answer any more. Every wait
  has a deadline, and `Expipe.RuntimeCase` ends what a failed test leaves.
  """

  use ExUnit.CaseTemplate

  import Expipe.RuntimeCase
  import Expipe.RuntimeClient

  using do
    quote do
      use Expipe.RuntimeCase, async: true
      import Expipe.BlockedCase

      @moduletag :tmp_dir
      @moduletag timeout: 120_000
    end
  end

  # Shorter than the deadline of 3 seconds in the runtime, so that a VM which
  # ends in this time was not ended by the deadline.
  def prompt_ms, do: 2_500
  # The deadline, the probe before it and a busy machine.
  def forced_ms, do: 8_000

  @file_server "fn -> try do :sys.get_state(:file_server_2, 500); true catch :exit, _ -> false end end"
  @raw_call ~S|fn -> task = Task.async(fn -> :file.read_link_info("/", [:raw]) end); | <>
              "Task.yield(task, 500) end"
  @caller "fn -> Process.info(caller, :current_function) != " <>
            "{:current_function, {:prim_file, :open_nif, 2}} end"

  setup %{tmp_dir: tmp_dir} do
    fifo = Path.join(tmp_dir, "fifo")
    {_, 0} = System.cmd("mkfifo", [fifo])
    %{fifo: fifo}
  end

  # Runs BODY, in which `fifo` is bound, and says when ANSWERS? gives false.
  def blocking(fifo, body, answers? \\ @file_server) do
    """
    then(fn _ ->
      fifo = #{inspect(fifo)}
      caller = self()
      _ = caller
      answers? = #{answers?}
      # Once before, because loading code needs files, too.
      [_] = Enum.take(Stream.repeatedly(answers?), 1)
      spawn(fn ->
        Enum.find(Stream.repeatedly(answers?), fn answer -> !answer end)
        IO.puts("blocked")
      end)
      #{body}
    end)
    """
  end

  # Starts the request and returns when it is blocked.
  def block(socket, expression) do
    assert {:accepted, conn} = open(socket, ["--", expression])
    send_input(conn, "")
    assert {:ok, "Oblocked\n"} = :gen_tcp.recv(conn, 0, 15_000)
    conn
  end

  def child(program, args) do
    port = Port.open({:spawn_executable, program}, [:binary, :exit_status, args: args])
    command = Enum.join([program | args], " ")

    case Port.info(port, :os_pid) do
      {:os_pid, pid} ->
        # Once it has been collected, the number may belong to another process.
        on_exit(fn -> if command("#{pid}") == command, do: signal("KILL", "#{pid}") end)
        {port, "#{pid}"}

      # A program that has ended already; its exit status is in the mailbox.
      nil ->
        {port, nil}
    end
  end

  defp command(pid) do
    {out, _} = System.cmd("ps", ["-ww", "-o", "args=", "-p", pid], stderr_to_stdout: true)
    String.trim(out)
  end

  def signal(name, pid), do: System.cmd("kill", ["-" <> name, pid], stderr_to_stdout: true)

  # The FIFO has a reader, so the writer does not wait.
  def write(fifo, data), do: writer(fifo, data).()

  # A process that is there already and writes when the returned function is called.
  def writer(fifo, data) do
    script = ~S(echo ready; read -r _; printf %s "$1" > "$2")
    {port, _} = child("/bin/sh", ["-c", script, "sh", data, fifo])
    assert_receive {^port, {:data, "ready\n"}}, 10_000

    fn ->
      Port.command(port, "\n")
      assert_receive {^port, {:exit_status, 0}}, 10_000
    end
  end

  def watching(shell), do: [{"EXPIPE_SESSION_PID", shell}, {"EXPIPE_SESSION_CHECK", "1"}]

  def assert_ends(pid, ms), do: assert(wait(fn -> not alive?(pid) end, ms), "the VM lives on")

  def assert_new_runtime(socket, old) do
    assert start_runtime(socket) != old
    assert %{status: 0, out: "ABC\n"} = eval(socket, "String.upcase()", "abc")
  end

  def raw_call, do: @raw_call
  def caller, do: @caller
end
