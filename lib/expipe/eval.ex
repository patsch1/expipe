defmodule Expipe.Eval do
  @moduledoc """
  Parses, validates and evaluates an expression with the semantics of the
  source text `input |> EXPRESSION`.

  Parsing happens twice:

    1. The expression alone, to report syntax errors relative to what the
       user wrote and to reject empty input or more than one top-level
       expression before anything runs.
    2. A fixed, trusted prefix `<var> |> ` followed by the expression. This
       gives real Elixir operator precedence (`lines() |> length() == 2`
       means `(input |> lines() |> length()) == 2`). Standard input is never
       placed in source code; it is bound to `<var>` as data.

  Locations reported from the second form are shifted back so that they are
  relative to the expression. Compiler diagnostics are captured with
  `Code.with_diagnostics/2` and returned as data instead of being printed.

  The variable name is an implementation detail, not an API. In the parsed form the
  variable is called `input`, so that `dbg/2` shows that name. It has a context of
  its own, as a variable of a macro has, so an expression cannot use it by name.
  """

  alias Expipe.Helpers

  @file_name "expipe"
  @var :expipe_input_q7x2
  @prefix "#{@var} |> "
  @shift String.length(@prefix)

  # Bounds of shell_hints/3.
  @max_operators 12
  @max_hint_bytes 4096

  # `join` and `json` have 0.83, `line` and `lines` 0.93.
  @similar 0.9

  @enforce_keys [:quoted]
  defstruct [:quoted, warnings: []]

  @type position :: {pos_integer(), pos_integer()} | pos_integer() | nil
  @type diagnostic :: %{
          severity: :error | :warning | :hint,
          label: String.t() | nil,
          message: String.t(),
          position: position()
        }
  @type t :: %__MODULE__{quoted: Macro.t(), warnings: [diagnostic()]}

  @doc """
  Parses the expression. Returns `{:error, :syntax, diagnostics}` for
  syntax errors, an empty expression, or more than one top-level expression.
  """
  @spec parse(String.t()) :: {:ok, t()} | {:error, :syntax, [diagnostic()]}
  def parse(source) when is_binary(source) do
    with :ok <- check_alone(source) do
      parse_prefixed(source)
    end
  end

  @doc """
  Evaluates a parsed expression once with `input` bound as data and
  `Expipe.Helpers` imported.

  Evaluation runs in a monitored process so that exits, including exits
  propagated from linked processes the expression starts, are reported as
  errors. The result is returned, not printed.
  """
  @spec eval(t(), String.t()) ::
          {:ok, term(), [diagnostic()]} | {:error, :compile | :runtime, [diagnostic()]}
  def eval(%__MODULE__{quoted: quoted, warnings: warnings}, input) when is_binary(input) do
    parent = self()
    ref = make_ref()
    {_pid, monitor} = spawn_monitor(fn -> send(parent, {ref, eval_guarded(quoted, input)}) end)

    result =
      receive do
        {^ref, result} ->
          Process.demonitor(monitor, [:flush])
          result

        {:DOWN, ^monitor, :process, _, reason} ->
          {:error, :runtime, [error(nil, banner(:exit, reason, []), nil)]}
      end

    case result do
      {:ok, value, diags} -> {:ok, value, warnings ++ diags}
      {:error, class, diags} -> {:error, class, warnings ++ diags}
    end
  end

  defp check_alone(source) do
    case Code.string_to_quoted(source, columns: true, file: @file_name, emit_warnings: false) do
      {:ok, {:__block__, _, []}} ->
        {:error, :syntax, [error("syntax error", "empty expression", nil)]}

      # A bare top-level list such as `a; b` or `a\nb` has empty block metadata;
      # a parenthesized block `(a; b)` carries a location and is one expression.
      {:ok, {:__block__, [], [_, second | _]}} ->
        message = "expected exactly one expression, found another one"
        {:error, :syntax, [error("syntax error", message, position(second))]}

      {:ok, _} ->
        :ok

      {:error, {meta, message, token}} ->
        {:error, :syntax, [syntax_error(meta, message, token, 0)]}
    end
  end

  defp parse_prefixed(source) do
    {result, diags} =
      Code.with_diagnostics(fn ->
        Code.string_to_quoted(@prefix <> source, columns: true, file: @file_name)
      end)

    case result do
      {:ok, quoted} ->
        quoted = Macro.prewalk(quoted, &name_input/1)
        {:ok, %__MODULE__{quoted: quoted, warnings: Enum.map(diags, &from_compiler/1)}}

      {:error, {meta, message, token}} ->
        {:error, :syntax, [syntax_error(meta, message, token, @shift)]}
    end
  end

  defp name_input({@var, meta, nil}), do: {:input, meta, __MODULE__}
  defp name_input(node), do: node

  # An error of the expression is a result of eval_here/2. This is for an error
  # that cannot be described, because the code for that can no longer be loaded.
  # A crash here would be reported by the VM with the arguments of the failed call.
  defp eval_guarded(quoted, input) do
    eval_here(quoted, input)
  catch
    _, _ ->
      message = "the expression failed, and the error cannot be shown"
      {:error, :runtime, [error(nil, message, nil)]}
  end

  defp eval_here(quoted, input) do
    set_dbg_callback()
    code = {:__block__, [], [quote(do: import(Helpers, warn: false)), quoted]}
    binding = [{{:input, __MODULE__}, input}]

    {result, diags} =
      Code.with_diagnostics(fn ->
        try do
          {value, _binding} = Code.eval_quoted(code, binding, file: @file_name, line: 1)
          {:ok, value}
        catch
          kind, reason -> {:error, kind, reason, __STACKTRACE__}
        end
      end)

    diags = Enum.map(diags, &from_compiler/1)

    case result do
      {:ok, value} ->
        {:ok, value, diags}

      {:error, kind, reason, stacktrace} ->
        exception = Exception.normalize(kind, reason, stacktrace)

        if match?(%CompileError{}, exception) and Enum.any?(diags, &(&1.severity == :error)) do
          # The compiler already explained the problem; its generic
          # "cannot compile code" banner adds nothing.
          {:error, :compile, diags ++ helper_hints(diags)}
        else
          # banner/3 never adds a stacktrace or Exception.blame/3 details
          # such as the arguments of a FunctionClauseError.
          banner = banner(kind, suggest(exception), stacktrace)

          {:error, :runtime,
           diags ++ [error(nil, unprefix(banner), nil) | hints(exception, input)]}
        end
    end
  end

  # Elixir's setting for dbg/2, unless somebody has changed it.
  defp set_dbg_callback do
    if Application.get_env(:elixir, :dbg_callback) == {Macro, :dbg, []},
      do: Application.put_env(:elixir, :dbg_callback, {__MODULE__, :dbg, []})
  end

  @doc false
  # Macro.dbg/3 prints some color codes whatever the output is, unless the option
  # syntax_colors is []. This makes [] the default where Elixir has colors switched off.
  @spec dbg(Macro.t(), Macro.t(), Macro.Env.t()) :: Macro.t()
  def dbg(code, options, env),
    do: Macro.dbg(code, quote(do: unquote(__MODULE__).dbg_options(unquote(options))), env)

  @doc false
  @spec dbg_options(keyword()) :: keyword()
  def dbg_options(options) do
    if IO.ANSI.enabled?(), do: options, else: Keyword.put_new(options, :syntax_colors, [])
  end

  # Adds what Elixir knows about the missing function: names and arities of
  # similar ones, a macro, a replacement, a behaviour that expects it. Only this exception's own blame/2 is called, and without the
  # stacktrace, whose top frame holds the arguments. A missing module is left
  # out: what is suggested then depends on the modules that the VM has loaded.
  defp suggest(%UndefinedFunctionError{message: nil, module: mod, function: fun} = exception)
       when is_atom(mod) and is_atom(fun) and is_integer(exception.arity) do
    if Code.ensure_loaded?(mod),
      do: exception |> UndefinedFunctionError.blame([]) |> elem(0),
      else: exception
  catch
    # blame/2 calls behaviour_info/1 of the behaviours of the module.
    _, _ -> exception
  end

  defp suggest(exception), do: exception

  defp hints(%Protocol.UndefinedError{protocol: Enumerable, value: value}, _input)
       when is_binary(value) do
    message = "a string is not a list; divide it first, for example with lines() or json()"
    [hint(message)]
  end

  # Only if the input itself was decoded: about any other text nothing is known.
  defp hints(%JSON.DecodeError{data: input, offset: offset}, input)
       when is_integer(offset) and offset in 0..byte_size(input)//1 do
    case json_hint(input, offset) do
      nil -> []
      message -> [hint(message)]
    end
  end

  defp hints(_, _), do: []

  # For a misspelled name of a helper, with the arity that the helper has.
  defp helper_hints(diags) do
    names = for {name, 1} <- Helpers.__info__(:functions), do: Atom.to_string(name)

    for %{severity: :error, message: message} <- diags,
        [_, wrong] <- [Regex.run(~r/\Aundefined function (\w+)\/1 /, message)],
        best = Enum.max_by(names, &String.jaro_distance(&1, wrong)),
        String.jaro_distance(best, wrong) >= @similar,
        uniq: true,
        do: hint("did you mean #{best}()?")
  end

  # What the input of a failed json() looks like, or nil if that is not clear. The
  # decoder has accepted everything before `offset`. Nothing is decoded again, and
  # the hint never quotes the input. SPEC.md, section 4, has the rules.
  defp json_hint("", _),
    do: "the input is empty; did the command before the pipe print anything?"

  defp json_hint(input, offset) do
    before = binary_part(input, 0, offset)
    rest = binary_part(input, offset, byte_size(input) - offset)
    start = skip_blank(input)

    cond do
      start == "" ->
        "the input has only blank characters; did the command before the pipe print anything?"

      # Cut off, as far as anybody can tell.
      rest == "" ->
        nil

      start =~ ~r/\A<(?:!doctype\s+html|html)\b/i ->
        "the input looks like HTML, for example an error page, not like JSON"

      text?(start) ->
        "the input starts with text, not with JSON; for text use lines()"

      document_per_line?(before, rest) ->
        "the input appears to have one JSON document per line; use lines() |> Enum.map(&json/1)"

      several_documents?(before, rest) ->
        "the input appears to contain several JSON documents; json() decodes exactly one"

      true ->
        nil
    end
  end

  # The start of text that cannot be the start of a JSON document, also not of one
  # with a mistake in it: a word other than true, false and null; a number that goes
  # on like a date, a time, an address or a sentence; a dash without a number; a log
  # level or a date in brackets; another visible character. Quotes and what stands
  # between the parts of a document do not count, nor does a byte order mark.
  defp text?(<<c, _::binary>> = start) when c in ?a..?z or c in ?A..?Z,
    do: hd(Regex.run(~r/\A[a-z]+/i, start)) not in ["true", "false", "null"]

  defp text?(<<c, _::binary>> = start) when c in ?0..?9 or c == ?-,
    do: start =~ ~r/\A(?:-[^\d]|-?\d+(?:\.\d+){2}|-?[\d.]+[ \t]*[^\s\d.,\]}\[{"])/

  defp text?("[" <> _ = start),
    do: start =~ ~r/\A\[(?:\d{4}-\d\d-\d\d|[a-z]+\][ \t]*[^\s,\]}])/i

  defp text?(<<c::utf8, _::binary>>),
    do: c > ?\s and c not in ~c({}],:"') and c not in 0x7F..0x9F and c != 0xFEFF

  # The first document is on one line, and the next line has one of the same kind.
  defp document_per_line?(before, rest) do
    with true <- rest =~ ~r/\A[ \t]*\r?\n[^\s]/,
         :nomatch <- :binary.match(before, "\n") do
      line = rest |> skip_blank() |> :binary.split("\n") |> hd() |> String.trim_trailing()
      kind = kind(before)
      kind != nil and kind(line) == kind and closed?(before)
    else
      _ -> false
    end
  end

  defp kind(line) do
    case {:binary.first(line), :binary.last(line)} do
      {?{, ?}} -> :object
      {?[, ?]} -> :array
      {?", ?"} -> :string
      _ -> if line =~ ~r/\A(?:-?\d[\d.eE+-]*|true|false|null)\z/, do: :scalar
    end
  end

  defp several_documents?(before, rest) do
    match?(<<c, _::binary>> when c in [?{, ?[], skip_blank(before)) and
      match?(<<c, _::binary>> when c in [?{, ?[], skip_blank(rest)) and closed?(before)
  end

  # Whether a part of a document that the decoder has accepted ends outside all of
  # its strings, arrays and objects.
  defp closed?(json, depth \\ 0)
  defp closed?("", depth), do: depth == 0
  defp closed?(<<?", rest::binary>>, depth), do: closed_string?(rest, depth)
  defp closed?(<<c, rest::binary>>, depth) when c in [?{, ?[], do: closed?(rest, depth + 1)
  defp closed?(<<c, rest::binary>>, depth) when c in [?}, ?]], do: closed?(rest, depth - 1)
  defp closed?(<<_, rest::binary>>, depth), do: closed?(rest, depth)

  defp closed_string?(<<?\\, _, rest::binary>>, depth), do: closed_string?(rest, depth)
  defp closed_string?(<<?", rest::binary>>, depth), do: closed?(rest, depth)
  defp closed_string?(<<_, rest::binary>>, depth), do: closed_string?(rest, depth)
  defp closed_string?("", _), do: false

  # Blank as JSON has it.
  defp skip_blank(<<c, rest::binary>>) when c in ~c( \t\r\n), do: skip_blank(rest)
  defp skip_blank(rest), do: rest

  @doc """
  The hint for an expression that failed and goes on like a shell command: `[]`,
  or one diagnostic. `class` and `diags` are the kind and the errors of that
  failure. Only for use after it.

  An operator counts only if the text before it is a complete expression, so
  one inside brackets, strings, sigils or comments does not. The text after it
  must look like a file or a command, not like Elixir; SPEC.md, section 4, has
  the rule. Each operator costs a parse of the text before it, so only the last
  #{@max_operators} are looked at, and only up to #{@max_hint_bytes} bytes.
  """
  @spec shell_hints(String.t(), :syntax | :compile | :runtime, [diagnostic()]) :: [diagnostic()]
  def shell_hints(source, _class, _diags) when byte_size(source) > @max_hint_bytes, do: []

  def shell_hints(source, class, diags) do
    if (operators(source, class, diags) ++ commands(source, class, diags))
       |> Enum.sort()
       |> Enum.take(-@max_operators)
       |> Enum.any?(&complete?(binary_part(source, 0, &1))) do
      message =
        "everything after |> is Elixir; to continue in the shell use: " <>
          "COMMAND | #{command()} 'ELIXIR' > FILE"

      [hint(message)]
    else
      []
    end
  end

  # The offsets of redirections, pipes and `&` that look like those of a shell.
  defp operators(source, :runtime, diags) do
    # `> README.md` compiles: a call of the function md/0 of the module README.
    alternatives =
      for %{message: message} <- diags,
          [_, call, module] <- [
            Regex.run(~r/function ([A-Z][\w.]*)\/0 is undefined \(module ([\w.]+) is/, message)
          ],
          String.starts_with?(call, module <> "."),
          do: ~S"(?<=[\s)])>\s*" <> Regex.escape(call) <> ~S"\s*$"

    if alternatives == [], do: [], else: offsets(source, alternatives)
  end

  defp operators(source, _class, diags) do
    file = ~S"(?:(?:/|~/|\.{1,2}/|\$)[^\s()]+|[a-z_][\w/-]*(?:\.\w+)+)"
    ending = ~S"(?=\s*(?:$|[|;&<>]|\d>))"

    # `> out` could be a comparison, unless `out` is what the compiler misses.
    missing =
      for %{message: "undefined variable \"" <> rest} <- diags,
          do: rest |> String.split("\"") |> hd() |> Regex.escape()

    offsets(source, [
      ~S"(?<=[\s)])[<>]\s*" <> file <> ending,
      # No Elixir expression goes on with one of these.
      ~S"(?<=[\s)])(?:\d>[>&]?|&>>?|>>|>\||>&)\s*[\w./~$-]+" <> ending,
      ~S"(?:&&|\|\||;)\s*(?:~|\.{1,2})?/\w",
      ~S"(?<!\|)\|&?\s*(?:[a-z_][\w-]*|[~.]{0,2}/[\w./-]+)(?=\s|$)(?!.*\|>)",
      ~S"(?<=[^\s&])\s*&\s*$"
      | for(name <- missing, do: ~S"(?<=[\s)])>\s*" <> name <> ~S"\s*$")
    ])
  end

  # The operators are looked for in a lookahead, so that they may overlap.
  defp offsets(source, alternatives) do
    ("(?=" <> Enum.join(alternatives, "|") <> ")")
    |> Regex.compile!("s")
    |> Regex.scan(source, return: :index)
    |> Enum.map(fn [{offset, _} | _] -> offset end)
  end

  # The offsets of `&& WORD ARGUMENT`, `|| WORD ARGUMENT` and `; WORD ARGUMENT`. Elixir
  # has calls without parentheses, too, so WORD must be a name that it does not know:
  # the compiler has said so, or, after a syntax error, Kernel has nothing of that name.
  defp commands(_source, :runtime, _diags), do: []

  defp commands(source, class, diags) do
    call =
      ~r/(?=(?:&&|\|\||;)\s*([a-z_]\w*)(?:-\w+)*[ \t]+(?!(?:and|or|in|not|when|do)\b)(?:[\w"'$]|[-.~\/][^\s]))/

    for [{offset, _}, {start, length}] <- Regex.scan(call, source, return: :index),
        unknown?(binary_part(source, start, length), class, diags),
        do: offset
  end

  defp unknown?(name, :compile, diags),
    do: Enum.any?(diags, &String.starts_with?(&1.message, "undefined function #{name}/"))

  defp unknown?(name, :syntax, _diags) do
    known =
      Kernel.__info__(:functions) ++
        Kernel.__info__(:macros) ++ Kernel.SpecialForms.__info__(:macros)

    not Enum.any?(known, fn {known, _} -> Atom.to_string(known) == name end)
  end

  @doc """
  The errors as they are shown in front of the hint of `shell_hints/3`. For `|`,
  Elixir's message goes on with an explanation of lists and maps, which would hide it.
  """
  @spec shorten([diagnostic()]) :: [diagnostic()]
  def shorten(diags) do
    Enum.map(diags, fn
      %{message: "misplaced operator |/2" <> _} = diag ->
        %{diag | message: "misplaced operator |/2"}

      diag ->
        diag
    end)
  end

  @doc """
  How a shell can call expipe: `expipe` if `PATH` has it, else the path of the
  command that belongs to this code, as one word for a shell. If there is none,
  `expipe` again.
  """
  @spec command() :: String.t()
  def command do
    own = own_command()

    if own == nil or Enum.any?(path_dirs(), &program?(Path.join(&1, "expipe"))),
      do: "expipe",
      else: quote_word(own)
  end

  defp path_dirs, do: "PATH" |> System.get_env("") |> String.split(":", trim: true)

  # The layouts of a checkout and of an installation; see libexec/expipe-oneshot.
  defp own_command do
    root =
      case __MODULE__ |> :code.which() |> to_string() |> Path.split() |> Enum.reverse() do
        [_, "ebin", "expipe", "lib", _env, "_build" | root] -> root
        [_, "ebin", "expipe", "lib" | root] -> root
        _ -> nil
      end

    command = root && Path.join(Enum.reverse(root) ++ ["bin", "expipe"])
    if command && program?(command), do: command
  end

  # :raw, because an expression can have blocked Erlang's file server.
  defp program?(path) do
    with {:ok, info} <- :file.read_file_info(path, [:raw]),
         %{type: :regular, mode: mode} <- File.Stat.from_record(info) do
      Bitwise.band(mode, 0o111) != 0
    else
      _ -> false
    end
  end

  defp quote_word(word) do
    if word =~ ~r/\A[\w\/.+@%:,-]+\z/,
      do: word,
      else: "'" <> String.replace(word, "'", "'\\''") <> "'"
  end

  # The parentheses make an open comment at the end of the text an error.
  defp complete?(source) do
    String.trim(source) != "" and
      match?({:ok, _}, Code.string_to_quoted("(" <> source <> ")", emit_warnings: false))
  end

  @doc false
  # Exception.format_banner/3 without any stacktrace. For an exit whose
  # reason carries an exception (a crashed linked process, a failed
  # Task.await), Exception.format_exit/1 would append that process's
  # stacktrace, whose top frame can hold arguments, that is, input.
  @spec banner(:error | :exit | :throw, term(), Exception.stacktrace()) :: String.t()
  def banner(:exit, reason, _stacktrace), do: "** (exit) " <> exit_message(reason)

  def banner(kind, reason, stacktrace),
    do: Exception.format_banner(kind, without_input(reason), stacktrace)

  # The decoder quotes a wrong escape sequence and a number that is too large, whatever
  # their length. Its other messages have a byte as a number, or only a position.
  defp without_input(%JSON.DecodeError{message: "unexpected sequence " <> _} = exception) do
    message = "unexpected sequence at position (byte offset) #{inspect(exception.offset)}"
    %{exception | message: message}
  end

  defp without_input(reason), do: reason

  defp exit_message({reason, {mod, fun, args}})
       when is_atom(mod) and is_atom(fun) and is_list(args),
       do:
         "exited in: " <>
           Exception.format_mfa(mod, fun, args) <> "\n    ** (EXIT) " <> exit_message(reason)

  defp exit_message({reason, stacktrace} = exit) when is_list(stacktrace) do
    if (is_exception(reason) or stacktrace != []) and Enum.all?(stacktrace, &stack_entry?/1) do
      exception = :error |> Exception.normalize(reason, stacktrace) |> without_input()
      "an exception was raised:\n    " <> Exception.format_banner(:error, exception, stacktrace)
    else
      Exception.format_exit(exit)
    end
  end

  defp exit_message(reason), do: Exception.format_exit(reason)

  defp stack_entry?({mod, fun, arity_or_args, location})
       when is_atom(mod) and is_atom(fun) and
              (is_integer(arity_or_args) or is_list(arity_or_args)),
       do: is_list(location)

  defp stack_entry?({fun, arity_or_args, location}) when is_function(fun),
    do: (is_integer(arity_or_args) or is_list(arity_or_args)) and is_list(location)

  defp stack_entry?(_), do: false

  defp from_compiler(%{severity: severity, message: message} = diag) do
    position = if same_file?(Map.get(diag, :file)), do: shift(Map.get(diag, :position)), else: nil
    label = if severity == :warning, do: "warning", else: "error"
    message = message |> unprefix() |> complete_sentence()
    %{severity: severity, label: label, message: message, position: position}
  end

  # Elixir ends this warning with a heading for the source line that its own
  # printer adds. Here the location is at the start of the line.
  defp complete_sentence(message) when is_binary(message),
    do: String.replace(message, ~r/\s*Ambiguous pipe found at:\s*$/, "")

  defp complete_sentence(message), do: message

  # Messages such as "cannot pipe <var> |> ..." would expose the generated
  # variable; show it as `input`, the name the documentation uses.
  defp unprefix(message) when is_binary(message),
    do: String.replace(message, Atom.to_string(@var), "input")

  defp unprefix(message), do: message

  defp same_file?(nil), do: true
  defp same_file?(file), do: Path.basename(file) == @file_name

  defp syntax_error(meta, message, token, shift) do
    message =
      case message do
        {prefix, suffix} -> to_string(prefix) <> to_string(token) <> to_string(suffix)
        message -> to_string(message) <> to_string(token)
      end

    position =
      case {meta[:line], meta[:column]} do
        {line, col} when is_integer(line) and is_integer(col) -> {line, col}
        {line, _} when is_integer(line) -> line
        _ -> nil
      end

    position = shift(position, shift)

    case String.trim_trailing(message) do
      "syntax error before:" -> error(nil, "syntax error at end of expression", position)
      "syntax error" <> _ = message -> error(nil, unprefix(message), position)
      message -> error("syntax error", unprefix(message), position)
    end
  end

  defp position({_, meta, _}) when is_list(meta) do
    case {meta[:line], meta[:column]} do
      {line, col} when is_integer(line) and is_integer(col) -> {line, col}
      {line, _} when is_integer(line) -> line
      _ -> nil
    end
  end

  defp position(_), do: nil

  defp shift(position, shift \\ @shift)
  defp shift({1, col}, shift) when col > shift, do: {1, col - shift}
  # A column inside the generated prefix points at the first stage.
  defp shift({1, _col}, _shift), do: {1, 1}
  defp shift({line, col}, _shift) when is_integer(line) and line > 1, do: {line, col}
  defp shift(line, _shift) when is_integer(line) and line > 0, do: line
  defp shift(_, _shift), do: nil

  defp error(label, message, position),
    do: %{severity: :error, label: label, message: message, position: position}

  defp hint(message), do: %{severity: :hint, label: nil, message: message, position: nil}
end
