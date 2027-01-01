defmodule Expipe.CLI do
  @moduledoc """
  Command-line entry point: argument parsing, orchestration and exit codes.

      expipe [--check] [--] EXPRESSION
      expipe [--check] '|>' EXPRESSION

  The second form means the same as `--`. The Zsh plugin writes it to the
  shell history, where the marker shows that the line editor quoted the
  expression.

  `run/2` is the pure core, used by tests and by the resident runtime
  (`Expipe.Runtime`); `one_shot/1` wires it to the real standard streams and
  halts the VM with the exit code.

  Exit codes: 0 success; 1 input, compile, evaluation or output error;
  2 usage error, empty expression or syntax error; 3 with `--check` for a
  result of `false` or `nil`; 141 (128 + SIGPIPE) when
  the reader of stdout went away. The launcher uses 127 when it cannot find
  `elixir` or the compiled code, and 1 for a closed stdout or a directory on
  stdin. The native client, never this module, uses 69: resident runtime lost
  (never retried). SIGTERM kills the VM (143 in a shell).
  """

  alias Expipe.{Eval, Helpers, Input, Log, Render}

  @version Mix.Project.config()[:version]

  # Diagnostics are bounded so that an exception message quoting a huge term
  # cannot dump the input to the terminal.
  @max_message_chars 300
  @max_diagnostics 20

  # Exit code of --check for a result that is false or nil.
  @check_failed 3

  # Exit code of the launcher, too, when it finds no Elixir or no code.
  @broken 127

  @usage """
  Usage: expipe [--] EXPRESSION
         expipe --check [--] EXPRESSION

  Reads all of standard input as one UTF-8 string and evaluates

      input |> EXPRESSION

  in Elixir. A string result is printed as plain text with a final newline;
  any other value is printed with inspect/2.

  Helpers:
    lines()    split on LF or CRLF; keeps blank lines; "" gives []
    json()     decode one JSON document (string keys)
    to_json()  encode a value as JSON

  Options:
    --check    exit with status 3 if the result is false or nil
    --help     print this help and exit
    --version  print the version and exit
    --         end of options; the next argument is the expression
    '|>'       same as --; the form written by the Zsh plugin

  Resident runtime (handled by the native client):
    --one-shot                    evaluate on a fresh VM
    --runtime status|start|stop   show, start or stop this session's VM

  Exit status: 0 success, 1 input/compile/runtime/output error,
  2 usage or syntax error, 3 result false or nil with --check,
  69 resident runtime lost (never retried), 127 elixir or compiled code
  not found, 141 the reader of standard output went away.

  Example:
    printf 'a\\nb\\na\\n' | expipe 'lines() |> Enum.uniq() |> Enum.join(",")'
  """

  @doc "The version of expipe."
  @spec version() :: String.t()
  def version, do: @version

  @doc """
  Runs the CLI on the real standard streams and halts with the exit code.

  The input is on the descriptor that `__EXPIPE_STDIN` tells. The launcher starts
  only code that has this function, because the standard input of the VM is empty.
  """
  @spec one_shot([String.t()]) :: no_return()
  def one_shot(argv), do: start(argv, &passed_input/0)

  @doc """
  The same with the input as the VM's standard input. Launchers of 0.1.0-rc.1
  call this. `make install` replaces the launchers after the code.
  """
  @spec main([String.t()]) :: no_return()
  def main(argv), do: start(argv, &standard_input/0)

  defp start(argv, input) do
    # The launcher starts the VM in the trusted ebin directory, because the
    # code path contains "." (see libexec/expipe-oneshot). Remove "." before
    # changing to the caller's directory so no module can be loaded from there.
    :code.del_path(~c".")
    check_elixir()
    restore_env()
    restore_cwd()
    # Only a launcher that knows --check gives the input to a check; an older one can
    # stand in front of this code while expipe is being installed.
    check? = System.get_env("__EXPIPE_CHECK") == "1"
    System.delete_env("__EXPIPE_CHECK")
    # Diagnostics are UTF-8 regardless of locale.
    _ = :io.setopts(:standard_error, encoding: :unicode)
    io = input.()
    # The VM would treat SIGTERM as a request for an orderly shutdown with
    # status 0 and a notice; die from the signal like any Unix command.
    # The launcher does the same some milliseconds earlier. This one also counts for
    # a VM that was started in another way.
    _ = :os.set_signal(:sigterm, :default)

    code =
      guard(:stderr, fn ->
        # Logger output goes to stderr, bounded like any other diagnostic.
        Log.configure()
        run(argv, [check: check?] ++ io)
      end)

    # Let the log handler write anything still queued before the VM stops.
    if code != @broken, do: Log.flush()
    System.halt(code)
  end

  # The options of run/2 for the input, and the encoding of the output.
  defp passed_input do
    number = System.get_env("__EXPIPE_STDIN")
    System.delete_env("__EXPIPE_STDIN")
    _ = :io.setopts(:standard_io, binary: true, encoding: :unicode)

    # Not documented; Expipe.Input calls it.
    if not function_exported?(:prim_file, :file_desc_to_ref, 2) do
      print_line(
        :standard_error,
        "Erlang/OTP #{System.otp_release()} cannot pass on standard input " <>
          "in the way expipe needs; use Erlang/OTP 26 to 29"
      )

      System.halt(@broken)
    end

    # Without a number standard input is closed.
    [stdin: fn -> if number, do: Input.read({:fd, number}), else: {:ok, ""} end]
  end

  # Standard output shares its encoding with standard input, so it must stay latin1
  # (raw bytes, set by that launcher) until Input.read/1 has read everything and
  # switches it. What is printed without reading, --help and --version, is ASCII.
  defp standard_input do
    System.delete_env("__EXPIPE_STDIN")
    []
  end

  # JSON came with Elixir 1.18. A look at the file does not load the module.
  defp check_elixir do
    if :code.where_is_file(~c"Elixir.JSON.beam") == :non_existing do
      print_line(
        :standard_error,
        "Elixir #{System.version()} is too old; install Elixir 1.18 or newer " <>
          "and make sure it comes first on PATH"
      )

      System.halt(@broken)
    end
  end

  # The caller's values of the variables that the launcher and the scripts that
  # start the VM change (see libexec/expipe-oneshot).
  defp restore_env do
    saved =
      for {"__EXPIPE_SAVED_" <> name = carrier, value} <- System.get_env(), into: %{} do
        if put_back?(name, carrier, value), do: System.put_env(name, value)
        System.delete_env(carrier)
        {name, value}
      end

    # Set on the way here, but not by the caller. Without __EXPIPE_CWD the
    # launcher was not involved.
    if System.get_env("__EXPIPE_CWD") do
      for name <- ["PATH", "OLDPWD", "ELIXIR_ERL_OPTIONS"], not is_map_key(saved, name) do
        System.delete_env(name)
      end
    end
  end

  # In bash the variable SHELLOPTS is always set, but not always exported.
  defp put_back?("SHELLOPTS", _, _), do: System.get_env("SHELLOPTS") != nil
  defp put_back?("PATH", carrier, value), do: utf8?(carrier, value)
  defp put_back?(_, _, _), do: true

  # The VM reads a value that is not UTF-8 as Latin-1 and would set it as UTF-8.
  # Programs would not be found in such a PATH, so it stays as it is, with the
  # directories in front that serve to start the VM. Only a program can tell
  # such a value from one that has the same characters in UTF-8.
  defp utf8?(carrier, value) do
    chars = String.to_charlist(value)

    if Enum.any?(chars, &(&1 > 127)) and Enum.all?(chars, &(&1 < 256)) do
      {bytes, _} = System.cmd("/bin/sh", ["-c", ~s(printf %s "$#{carrier}")])
      String.valid?(bytes)
    else
      true
    end
  end

  defp restore_cwd do
    case System.get_env("__EXPIPE_CWD") do
      nil ->
        :ok

      dir ->
        pwd = System.get_env("__EXPIPE_PWD", dir)
        System.delete_env("__EXPIPE_CWD")
        System.delete_env("__EXPIPE_PWD")

        case File.cd(dir) do
          :ok ->
            System.put_env("PWD", pwd)

          {:error, reason} ->
            print_line(:standard_error, "cannot enter #{dir}: #{:file.format_error(reason)}")
            System.halt(1)
        end
    end
  end

  @doc """
  Like `run/2`, but anything that escapes it is reported as one diagnostic
  line and exit code 1. Elixir's own handler would print the stacktrace with
  arguments, which may contain input data.
  """
  @spec run_guarded([String.t()], keyword()) :: non_neg_integer()
  def run_guarded(argv, io \\ []) do
    guard(Keyword.get(io, :stderr, :stderr), fn -> run(argv, io) end)
  end

  # Errors of the expression do not get here. An undefined function of expipe
  # means that one of its modules is missing or cannot be loaded.
  defp guard(stderr, fun) do
    fun.()
  catch
    kind, reason ->
      with {:error, :undef, [{module, _, _, _} | _]} <- {kind, reason, __STACKTRACE__},
           "Elixir.Expipe." <> _ <- Atom.to_string(module) do
        print_line(
          stderr,
          "the compiled code in #{Path.dirname(:code.which(__MODULE__))} is incomplete or was " <>
            "built for a newer Erlang/OTP than #{System.otp_release()}; " <>
            "build and install expipe again"
        )

        @broken
      else
        _ ->
          print_line(stderr, Exception.format_banner(kind, reason, __STACKTRACE__))
          1
      end
  end

  @doc """
  Runs the CLI and returns the exit code.

  Options: `:stdin` (a zero-arity function returning `{:ok, binary}` or
  `{:error, reason}`), `:stdout` and `:stderr` (IO devices), and `check: false` to refuse
  `--check`, because the input might have been withheld. Standard input
  is read only after the arguments and the expression's syntax are valid.
  """
  @spec run([String.t()], keyword()) :: non_neg_integer()
  def run(argv, io \\ []) do
    stdout = Keyword.get(io, :stdout, :stdio)
    stderr = Keyword.get(io, :stderr, :stderr)
    stdin = Keyword.get(io, :stdin, fn -> Input.read(:stdio) end)

    case parse_args(argv) do
      :help ->
        IO.write(stdout, @usage)
        0

      :version ->
        IO.write(stdout, "expipe #{@version}\n")
        0

      {:usage, message} ->
        IO.write(stderr, [
          "expipe: ",
          message,
          "\nUsage: expipe [--] EXPRESSION\nTry 'expipe --help' for more information.\n"
        ])

        2

      {:ok, expression, check?} ->
        if check? and not Keyword.get(io, :check, true),
          do: refuse_check(stderr),
          else: execute(expression, check?, stdin, stdout, stderr)
    end
  end

  defp refuse_check(stderr) do
    print_line(
      stderr,
      "--check does not work with the launcher that has started this call, which is from an " <>
        "older version; the installation is incomplete, install expipe again"
    )

    2
  end

  # without_expression in libexec/expipe-oneshot must stay in step with this: it
  # withholds standard input from calls that are answered without an expression.
  defp parse_args(argv, check? \\ false) do
    case argv do
      [] -> {:usage, "missing EXPRESSION"}
      ["--check" | rest] -> parse_args(rest, true)
      [marker | rest] when marker in ["--", "|>"] -> expression(rest, check?)
      ["--help" | _] -> :help
      ["--version" | _] -> :version
      ["-" <> _ = option | _] -> {:usage, "unknown option #{format_message(option)}"}
      args -> expression(args, check?)
    end
  end

  defp expression([], _), do: {:usage, "missing EXPRESSION"}
  defp expression([_, _ | _], _), do: {:usage, "expected exactly one EXPRESSION argument"}

  defp expression([expression], check?) do
    if String.trim(expression) == "",
      do: {:usage, "empty EXPRESSION"},
      else: {:ok, expression, check?}
  end

  defp execute(expression, check?, stdin, stdout, stderr) do
    with {:parse, {:ok, parsed}} <- {:parse, Eval.parse(expression)},
         # Every call needs these two. If one is missing, the call fails here,
         # before the input is read and the expression runs.
         _ = {Helpers.__info__(:module), Render.__info__(:module)},
         {:input, {:ok, data}} <- {:input, stdin.()},
         {:input, {:ok, input}} <- {:input, Input.validate(data)},
         {:eval, {:ok, value, warnings}} <- {:eval, Eval.eval(parsed, input)},
         {:render, {:ok, output}} <- {:render, render(value)} do
      print_diagnostics(stderr, warnings)
      status = write_output(stdout, output, stderr)
      if check? and status == 0 and value in [false, nil], do: @check_failed, else: status
    else
      {:parse, {:error, :syntax, diags}} ->
        print_failure(stderr, expression, :syntax, diags)
        2

      {:input, {:error, reason}} ->
        print_line(stderr, Input.format_error(reason))
        1

      {:eval, {:error, class, diags}} ->
        print_failure(stderr, expression, class, diags)
        1

      {:render, {:error, message}} ->
        print_line(stderr, "cannot render result: " <> message)
        1
    end
  end

  # A reader that goes away (`expipe ... | head -c 1`) makes the stdout IO
  # server terminate. Exit quietly with 141 (128 + SIGPIPE), the status a
  # Unix filter killed by SIGPIPE reports, without printing the data that
  # Elixir's default error report would include. Other write errors exit 1.
  # A closed stdout (`>&-`) is caught by the launcher: the VM would reopen
  # descriptor 1 on /dev/null and every write would succeed.
  defp write_output(device, output, stderr) do
    IO.write(device, output)
    0
  catch
    _kind, _reason ->
      if Log.io_error(:stdout) == :epipe do
        141
      else
        print_line(stderr, "cannot write to standard output")
        1
      end
  end

  defp render(value) do
    {:ok, Render.render(value)}
  rescue
    exception -> {:error, Exception.message(exception)}
  end

  defp print_failure(device, expression, class, diags) do
    case Eval.shell_hints(expression, class, diags) do
      [] ->
        print_diagnostics(device, diags)

      hints ->
        print_diagnostics(device, Eval.shorten(diags))
        print_diagnostics(device, hints)
    end
  end

  defp print_diagnostics(device, diags) do
    {shown, hidden} = Enum.split(diags, @max_diagnostics)
    Enum.each(shown, &print_line(device, format_diagnostic(&1)))

    if hidden != [] do
      print_line(device, "#{length(hidden)} more diagnostics not shown")
    end
  end

  defp format_diagnostic(%{label: label, message: message, position: position}) do
    location =
      case position do
        {line, column} -> "#{line}:#{column}: "
        line when is_integer(line) -> "#{line}: "
        nil -> ""
      end

    label = if label, do: label <> ": ", else: ""
    location <> label <> message
  end

  defp print_line(device, message) do
    IO.write(device, ["expipe: ", format_message(message), ?\n])
  end

  @doc """
  Makes a diagnostic message safe and short: invalid UTF-8 is inspected,
  runs of whitespace become one space, other control characters are escaped
  as `\\xHH`, and the text is cut after #{@max_message_chars} characters with
  an ellipsis.
  """
  @spec format_message(term()) :: String.t()
  def format_message(message) do
    message =
      if is_binary(message) and String.valid?(message), do: message, else: inspect(message)

    {kept, rest} = take_codepoints(message, @max_message_chars, [])
    text = kept |> Enum.reverse() |> sanitize([]) |> IO.iodata_to_binary() |> String.trim()
    if rest == "", do: text, else: text <> "…"
  end

  defp take_codepoints(rest, 0, acc), do: {acc, rest}

  defp take_codepoints(<<c::utf8, rest::binary>>, n, acc),
    do: take_codepoints(rest, n - 1, [c | acc])

  defp take_codepoints(rest, _n, acc), do: {acc, rest}

  defp sanitize([], acc), do: Enum.reverse(acc)

  defp sanitize([c | rest], acc) when c in [?\s, ?\t, ?\n, ?\r, ?\v, ?\f] do
    {_, rest} = Enum.split_while(rest, &(&1 in [?\s, ?\t, ?\n, ?\r, ?\v, ?\f]))
    sanitize(rest, [?\s | acc])
  end

  defp sanitize([c | rest], acc) when c < 0x20 or c == 0x7F or c in 0x80..0x9F,
    do: sanitize(rest, ["\\x" <> Base.encode16(<<c>>) | acc])

  defp sanitize([c | rest], acc), do: sanitize(rest, [<<c::utf8>> | acc])
end
