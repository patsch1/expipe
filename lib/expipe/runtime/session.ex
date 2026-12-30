defmodule Expipe.Runtime.Session do
  @moduledoc """
  Watches the shell that a resident runtime serves.

  The exit hook of the plugin stops the runtime, but a shell that is killed, or
  hung up twice in a row, may end without it. `start_link/2` starts a process
  that looks for the shell at a fixed interval and ends normally when the shell
  is gone. It has nothing to do with requests.

  The VM has no function that asks for a process of the system. With a `/proc`
  as on Linux a file tells; otherwise (macOS) `kill -0` does, a program that
  ends at once. A shell that is stopped or in the background exists. So does
  one that has ended and whose status its parent has not collected yet, and a
  process that got the number of a shell that is gone.
  """

  @kill "/bin/kill"
  @kill_timeout_ms 5_000

  @spec start_link(pos_integer(), pos_integer()) :: pid()
  def start_link(os_pid, interval_ms), do: spawn_link(fn -> watch(os_pid, interval_ms) end)

  defp watch(os_pid, interval_ms) do
    Process.sleep(interval_ms)
    if not gone?(os_pid), do: watch(os_pid, interval_ms)
  end

  @doc """
  Whether the process has ended. Only a certain answer counts: when the same
  question about this VM is not answered with yes, the way of asking is broken.

  With `kill -0`, a process that this user may not signal counts as ended, while
  `/proc` shows it. It is not the shell that started the runtime: the number was
  reused, or the shell has replaced itself with a program of another user. If
  that is wrong, it costs a new VM at the next call; a running request finishes.
  """
  @spec gone?(pos_integer(), (String.t() -> boolean() | :unknown)) :: boolean()
  def gone?(os_pid, exists? \\ &exists?/1),
    do: exists?.(to_string(os_pid)) == false and exists?.(System.pid()) == true

  defp exists?(os_pid), do: if(proc?(), do: in_proc?(os_pid), else: signalable?(os_pid))

  # Both questions to /proc are raw: without the file server, which an
  # expression may keep busy.

  # Whether /proc is there and shows the processes as this VM numbers them. The
  # target of the link /proc/self would say the same, but there is no raw call
  # that reads a link. The first field of this file is the process id.
  defp proc? do
    own = System.pid() <> " "

    with {:ok, file} <- :file.open(~c"/proc/self/stat", [:raw, :read, :binary]) do
      start = :file.read(file, byte_size(own))
      _ = :file.close(file)
      start == {:ok, own}
    else
      _ -> false
    end
  end

  defp in_proc?(os_pid) do
    case :file.read_file_info(~c"/proc/#{os_pid}", [:raw]) do
      {:ok, _} -> true
      {:error, :enoent} -> false
      _ -> :unknown
    end
  end

  @doc false
  # The working directory may be that of a request, and may be gone.
  def signalable?(os_pid) do
    options = [:exit_status, :stderr_to_stdout, args: ["-0", os_pid], cd: "/"]
    await(Port.open({:spawn_executable, @kill}, options))
  rescue
    # No such program, or no more processes or descriptors.
    _ -> :unknown
  end

  defp await(port) do
    receive do
      {^port, {:data, _}} -> await(port)
      {^port, {:exit_status, 0}} -> true
      {^port, {:exit_status, 1}} -> false
      {^port, {:exit_status, _}} -> :unknown
    after
      @kill_timeout_ms ->
        Port.close(port)
        :unknown
    end
  end
end
