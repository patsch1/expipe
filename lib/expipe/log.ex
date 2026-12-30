defmodule Expipe.Log do
  @max_events 20

  @moduledoc """
  Logger setup for the CLI.

  Logger's default handler writes to stdout, which carries the result, and
  its reports can be long: a crash report of a process the expression
  starts quotes the failing arguments, which may be input, and adds a
  stacktrace. `configure/0` moves the handler to stderr and gives it a
  formatter that prints each event like any other diagnostic: one line,
  `expipe: [LEVEL] message`, sanitized and cut by
  `Expipe.CLI.format_message/1`, crash reports as their first line plus the
  exception banner, at most #{@max_events} events per run.

  It also installs a filter for the reports `user_drv` logs when the
  standard IO reader or writer fails (closed pipe, directory on stdin). The
  CLI reports those cases itself; the reason is kept for it.
  """

  @doc "Moves the default handler to stderr with the bounded formatter."
  @spec configure() :: :ok
  def configure do
    formatter =
      {__MODULE__,
       %{
         counter: :counters.new(1, []),
         message: Logger.Formatter.new(format: "$message", colors: [enabled: false])
       }}

    with {:ok, config} <- :logger.get_handler_config(:default),
         :ok <- :logger.remove_handler(:default) do
      config =
        config
        |> Map.drop([:id, :module])
        |> Map.merge(%{config: %{type: :standard_error}, formatter: formatter})

      :logger.add_handler(:default, :logger_std_h, config)
    end

    _ = :logger.add_primary_filter(:expipe_io, {&__MODULE__.io_filter/2, []})
    :ok
  end

  @doc """
  Waits until every event logged so far has been written. This includes the
  crash reports of processes that have already ended.

  Such a report does not come from the process itself. The emulator puts it into
  a queue of its own, from which it goes to `:logger_proxy` and then to the
  handler, and a monitor can fire before it has left that queue. So the three are
  synchronized in this order.
  """
  @spec flush() :: :ok
  def flush do
    attempt(&sync_emulator/0)
    attempt(fn -> :sys.get_status(:logger_proxy) end)
    attempt(fn -> :logger_std_h.filesync(:default) end)
  end

  # The emulator sends the answer to trace_delivered/1 through the queue that
  # also carries its log events, behind those already in it. No tracing is
  # involved. If a release does this differently, a late report can be lost, but
  # nothing else changes.
  defp sync_emulator do
    ref = :erlang.trace_delivered(:all)

    receive do
      {:trace_delivered, :all, ^ref} -> :ok
    after
      5_000 -> :ok
    end
  end

  # An expression may have stopped either process; that must not fail the run.
  defp attempt(fun) do
    _ = fun.()
    :ok
  catch
    _, _ -> :ok
  end

  @doc """
  Starts a new run in the same VM: the limit of #{@max_events} events counts
  from zero again. Handlers and levels stay as they are.
  """
  @spec reset() :: :ok
  def reset do
    case :logger.get_handler_config(:default) do
      {:ok, %{formatter: {__MODULE__, %{counter: counter}}}} -> :counters.put(counter, 1, 0)
      _ -> :ok
    end
  end

  @doc """
  The reason the standard IO reader (`:stdin`) or writer (`:stdout`)
  failed, or `nil`.
  """
  @spec io_error(:stdin | :stdout) :: term()
  def io_error(direction) do
    key = {__MODULE__, direction}
    if :persistent_term.get(key, nil) == nil, do: await_user_drv()
    :persistent_term.get(key, nil)
  end

  # On OTP 26 a failed IO request returns before user_drv logs the reason;
  # user_drv logs it and then stops, so wait for that (bounded).
  defp await_user_drv do
    with pid when is_pid(pid) <- Process.whereis(:user_drv) do
      ref = Process.monitor(pid)

      receive do
        {:DOWN, ^ref, :process, _, _} -> :ok
      after
        1_000 -> Process.demonitor(ref, [:flush])
      end
    end
  end

  @doc false
  # Logger formatter callback; runs in the process that logs.
  def format(%{level: level} = event, %{counter: counter} = config) do
    :counters.add(counter, 1, 1)

    case :counters.get(counter, 1) do
      n when n <= @max_events ->
        line(Atom.to_string(level), event, config)

      n when n == @max_events + 1 ->
        "expipe: further log messages not shown\n"

      _ ->
        ""
    end
  end

  # If this function fails, the logger prints the whole event, whatever its size.
  # So nothing here may fail, also when code can no longer be loaded.
  defp line(level, event, config) do
    ["expipe: ", Expipe.CLI.format_message("[" <> level <> "] " <> text(event, config)), ?\n]
  catch
    _, _ -> ["expipe: [", level, "] log event could not be formatted\n"]
  end

  # Reports of the logger about itself quote the event that it failed on.
  defp text(%{meta: %{internal_log_event: true}}, _config),
    do: "log event could not be processed"

  defp text(%{level: level, meta: meta} = event, %{message: {formatter, config}}) do
    text = event |> formatter.format(config) |> IO.chardata_to_string()

    case meta do
      # A crash report: keep its first line ("Task ... terminating") and the
      # exception banner; drop the stacktrace and the rest.
      %{crash_reason: {reason, stacktrace}} when is_list(stacktrace) ->
        kind = if is_exception(reason), do: :error, else: :exit
        first_line(text) <> ": " <> Expipe.Eval.banner(kind, reason, stacktrace)

      # Logger adds the reason to such a report when it translates it. If it could
      # not, the lines after the first one have the state of the process and the
      # arguments of the failed call.
      %{error_logger: %{emulator: true}} ->
        first_line(text)

      %{domain: [:otp | _]} when level == :error ->
        first_line(text)

      _ ->
        text
    end
  end

  defp first_line(text), do: text |> String.trim_leading() |> String.split("\n", parts: 2) |> hd()

  @doc false
  def io_filter(%{msg: {format, [reason]}, meta: %{mfa: {:user_drv, _, _}}}, _extra)
      when is_list(format) or is_binary(format) do
    case IO.chardata_to_string(format) do
      "Reader crashed" <> _ -> stop({__MODULE__, :stdin}, read_error(reason))
      "Writer crashed" <> _ -> stop({__MODULE__, :stdout}, reason)
      # OTP 26 logs this instead of "Writer crashed".
      "Failed to write to standard out" <> _ -> stop({__MODULE__, :stdout}, reason)
      _ -> :ignore
    end
  end

  def io_filter(_event, _extra), do: :ignore

  defp stop(key, reason) do
    :persistent_term.put(key, reason)
    :stop
  end

  # prim_tty's reader crashes with {{:case_clause, {:error, {:read, posix}}}, stack}.
  defp read_error({{_, {:error, {:read, posix}}}, _}) when is_atom(posix), do: posix
  defp read_error(reason), do: reason
end
