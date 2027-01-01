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

  # dbg/0, dbg/1 and dbg/2 are defined below.
  import Kernel, except: [dbg: 0, dbg: 1, dbg: 2]

  alias Expipe.Helpers

  @file_name "expipe"
  @var :expipe_input_q7x2
  @prefix "#{@var} |> "
  @shift String.length(@prefix)

  # Bounds of shell_hints/3.
  @max_operators 12
  @max_hint_bytes 4096

  # Bounds of json_hint/2.
  @max_json_bytes 262_144
  @min_text_bytes 64

  # Bound of without_input/1.
  @max_elements 100_000

  # `join` and `json` have 0.83, `line` and `lines` 0.93.
  @similar 0.9

  @enforce_keys [:quoted]
  defstruct [:quoted, warnings: []]

  @type position :: {pos_integer(), pos_integer()} | pos_integer() | nil
  # `undefined` is the source of a call without arguments that failed because there is no
  # such module, as the VM reports it.
  @type diagnostic :: %{
          optional(:undefined) => String.t(),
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
        quoted = quoted |> Macro.prewalk(&name_input/1) |> plain_dbg()
        {:ok, %__MODULE__{quoted: quoted, warnings: Enum.map(diags, &from_compiler/1)}}

      {:error, {meta, message, token}} ->
        {:error, :syntax, [syntax_error(meta, message, token, @shift)]}
    end
  end

  # The context is not this module: a variable of the module whose macro is expanded
  # counts as one of the macro's own, also if it stands in the argument of dbg/1.
  defp name_input({@var, meta, nil}), do: {:input, meta, @var}
  defp name_input(node), do: node

  # Macro.dbg/3 prints some color codes whatever the output is, unless the option
  # syntax_colors is []. The macros below make [] the default where Elixir has colors
  # switched off. A call of dbg in the expression gets the metadata that a call in a
  # `quote` has where these macros are imported, so it means them, and its source is
  # shown as before. Nothing else is changed: no setting of the VM, no import that a
  # module or other code would see, and no module that the expression defines.
  defp plain_dbg(quoted) do
    own? = fn node -> match?({name, _, [_ | _]} when name in [:import, :use], node) end
    if quoted |> Macro.prewalker() |> Enum.any?(own?), do: quoted, else: mark_dbg(quoted)
  end

  @dbg_imports for arity <- 0..2, do: {arity, __MODULE__}

  defp mark_dbg({name, _, [_ | _]} = node) when name in [:quote, :defmodule], do: node

  # A plain capture of an imported macro works only for one of Kernel. With another
  # argument than &1 and &2 it is an ordinary anonymous function.
  defp mark_dbg({:&, meta, [{:/, _, [{:dbg, dbg_meta, context}, arity]}]})
       when is_atom(context) and arity in 1..2 do
    args = for n <- 1..arity, do: {:&, meta, [n]}
    mark_dbg({:&, meta, [{:dbg, dbg_meta, args}]})
  end

  defp mark_dbg({:&, meta, [{:dbg, dbg_meta, [{:&, _, [1]} = code]}]}),
    do: {:&, meta, [mark_dbg({:dbg, dbg_meta, [code, []]})]}

  defp mark_dbg({:&, meta, [{:dbg, dbg_meta, [{:&, _, [1]} = code, {:&, _, [2]} = options]}]}),
    do: {:&, meta, [mark_dbg({:dbg, dbg_meta, [code, {:__block__, [], [options]}]})]}

  # `|> dbg` without parentheses is a call, although it is parsed as a variable. Elixir
  # keeps its metadata when it puts the left side in.
  defp mark_dbg({:|>, meta, [left, {:dbg, dbg_meta, context}]}) when is_atom(context),
    do: {:|>, meta, [mark_dbg(left), {:dbg, marked(dbg_meta), context}]}

  defp mark_dbg({:dbg, meta, args}) when is_list(args),
    do: {:dbg, marked(meta), mark_dbg(args)}

  defp mark_dbg({form, meta, args}), do: {mark_dbg(form), meta, mark_dbg(args)}
  defp mark_dbg({left, right}), do: {mark_dbg(left), mark_dbg(right)}
  defp mark_dbg(list) when is_list(list), do: Enum.map(list, &mark_dbg/1)
  defp mark_dbg(other), do: other

  defp marked(meta), do: [context: __MODULE__, imports: @dbg_imports] ++ meta

  @doc false
  defmacro dbg, do: dbg_call(quote(do: binding()), [], __CALLER__)

  @doc false
  defmacro dbg(code, options \\ []), do: dbg_call(code, options, __CALLER__)

  # What this returns has no reference to this module.
  defp dbg_call(code, options, %{module: nil}) do
    if Application.get_env(:elixir, :dbg_callback) == {Macro, :dbg, []},
      do: quote(do: Kernel.dbg(unquote(code), unquote(plain(options)))),
      else: quote(do: Kernel.dbg(unquote(code), unquote(options)))
  end

  defp dbg_call(code, options, _),
    do: quote(do: Kernel.dbg(unquote(code), unquote(options)))

  defp plain(options) do
    quote do
      case unquote(options) do
        options ->
          if IO.ANSI.enabled?(),
            do: options,
            else: Keyword.put_new(options, :syntax_colors, [])
      end
    end
  end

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
    code = {:__block__, [], [quote(do: import(Helpers, warn: false)), quoted]}
    binding = [{{:input, @var}, input}]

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
          {:error, :compile, diags ++ optional(fn -> helper_hints(diags) end)}
        else
          # banner/3 never adds a stacktrace or Exception.blame/3 details
          # such as the arguments of a FunctionClauseError.
          banner = banner(kind, suggest(exception), stacktrace)

          hints = optional(fn -> hints(exception, stacktrace, input) end)

          error =
            Map.merge(error(nil, unprefix(banner), nil), undefined(kind, reason, stacktrace))

          {:error, :runtime, diags ++ [error | hints]}
        end
    end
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

  # An UndefinedFunctionError that the expression raises itself is no :undef of the VM.
  defp undefined(:error, :undef, [{mod, fun, [], _} | _]) do
    if Code.ensure_loaded?(mod),
      do: %{},
      else: %{undefined: inspect(mod) <> "." <> Atom.to_string(fun)}
  end

  defp undefined(_, _, _), do: %{}

  # A hint is an extra. If making it fails, the error is still shown.
  defp optional(hints) do
    hints.()
  catch
    _, _ -> []
  end

  defp hints(%Protocol.UndefinedError{protocol: Enumerable, value: value}, _, _input)
       when is_binary(value) do
    message = "a string is not a list; divide it first, for example with lines() or json()"
    [hint(message)]
  end

  # Only for an error that the decoder itself has raised, and only if the input itself
  # was decoded: about any other text nothing is known.
  defp hints(%JSON.DecodeError{data: input, offset: offset}, [{JSON, _, _, _} | _], input)
       when is_integer(offset) and offset in 0..byte_size(input)//1 do
    case json_hint(input, offset) do
      nil -> []
      message -> [hint(message)]
    end
  end

  defp hints(_, _, _), do: []

  # For a misspelled name of a helper, with the arity that the helper has.
  defp helper_hints(diags) do
    names = for {name, 1} <- Helpers.__info__(:functions), do: Atom.to_string(name)

    for %{severity: :error, message: message} <- diags,
        [_, wrong] <- [Regex.run(~r/\Aundefined function (\w+[!?]?)\/1 /, message)],
        best = Enum.max_by(names, &String.jaro_distance(&1, wrong)),
        String.jaro_distance(best, wrong) >= @similar,
        uniq: true,
        do: hint("did you mean #{best}()?")
  end

  @doc false
  # What the input of a failed json() looks like, or nil if that is not clear. `offset`
  # is the place where the decoder stopped. Nothing is decoded again, the hint never
  # quotes the input, and only the first bytes of it are looked at. SPEC.md, section 4,
  # has the rules.
  @spec json_hint(String.t(), non_neg_integer()) :: String.t() | nil
  def json_hint("", _),
    do: "the input is empty; did the command before the pipe print anything?"

  def json_hint(input, offset) do
    seen = binary_part(input, 0, min(byte_size(input), @max_json_bytes))
    all? = byte_size(seen) == byte_size(input)
    start = skip_blank(seen)

    cond do
      start == "" and all? ->
        "the input has only blank characters; did the command before the pipe print anything?"

      # Too little of the text is within the bound.
      not all? and byte_size(start) < @min_text_bytes ->
        nil

      # Cut off, as far as anybody can tell.
      offset == byte_size(input) ->
        nil

      start =~ ~r/\A<(?:!doctype\s+html|html)\b/i ->
        "the input looks like HTML, for example an error page, not like JSON"

      text?(start) ->
        "the input starts with text, not with JSON; for text use lines()"

      true ->
        documents_hint(seen, start, offset, all?)
    end
  end

  # The start of text that cannot be the start of a JSON document, also not of one
  # with a mistake in it: a word other than true, false and null; a number that goes
  # on like a date, a time, an address or a sentence, but not like the next JSON value
  # or a broken exponent; a dash without a number; a log level or a date in brackets;
  # another visible character. Quotes and what stands between the parts of a document
  # do not count, nor does a byte order mark.
  defp text?(<<c, _::binary>> = start) when c in ?a..?z or c in ?A..?Z,
    do: hd(Regex.run(~r/\A[a-z]+/i, start)) not in ["true", "false", "null"]

  defp text?(<<?-, c, _::binary>> = start) when c not in ?0..?9,
    do: start =~ ~r/\A-[ \t]*[^\s\d]/

  defp text?(<<c, _::binary>> = start) when c in ?0..?9 or c == ?- do
    start =~ ~r/\A-?\d+(?:\.\d+){2}/ or
      start =~
        ~r/\A(?>-?[\d.]+(?:[eE][+-]?\d+)?)(?![eE](?:[+\-\s]|\z))[ \t]*(?!(?:true|false|null)\b)[^\s\d.,\]}\[{"]/
  end

  defp text?("[" <> _ = start),
    do: start =~ ~r/\A\[(?:\d{4}-\d\d-\d\d|[a-z]+\][ \t]*[^\s,\]}])/i

  defp text?(<<c::utf8, _::binary>>) do
    c > ?\s and c not in ~c({}],:"') and c not in 0x7F..0x9F and c != 0xFEFF and
      String.trim(<<c::utf8>>) != ""
  end

  # Two complete documents, one after the other. What follows them does not matter.
  defp documents_hint(seen, start, offset, all?) do
    with {:ok, rest} <- skip_document(start),
         ^offset <- byte_size(seen) - byte_size(rest),
         second = skip_blank(rest),
         {:ok, tail} <- skip_document(second) do
      first_line = binary_part(seen, 0, byte_size(seen) - byte_size(second))
      second_line = binary_part(second, 0, byte_size(second) - byte_size(tail))
      kinds = {kind(start), kind(second)}

      cond do
        # Each on a line of its own, and nothing else on the two lines.
        match?({kind, kind}, kinds) and one_line_feed?(first_line, offset) and
          :binary.match(second_line, "\n") == :nomatch and line_ends?(tail, all?) ->
          "the input appears to have one JSON document per line; use lines() |> Enum.map(&json/1)"

        kinds |> Tuple.to_list() |> Enum.all?(&(&1 in [:object, :array])) ->
          "the input appears to contain several JSON documents; json() decodes exactly one"

        true ->
          nil
      end
    else
      _ -> nil
    end
  end

  defp kind("{" <> _), do: :object
  defp kind("[" <> _), do: :array
  defp kind("\"" <> _), do: :string
  defp kind(_), do: :scalar

  # The text up to the second document has one line feed, behind the first document.
  defp one_line_feed?(text, offset),
    do: match?([{at, 1}] when at >= offset, :binary.matches(text, "\n"))

  defp line_ends?(tail, all?) do
    case skip_line_blank(tail) do
      "\n" <> _ -> true
      rest -> rest == "" and all?
    end
  end

  # {:ok, rest} behind one complete JSON value at the start of the text, else :error.
  # This only finds the end; it builds no value. `open` has the arrays and objects around
  # the present place, the innermost first. It rather says :error than that something
  # is JSON which the decoder refuses.
  defp skip_document(text), do: skip_value(text, [])

  defp skip_value(text, open) do
    case skip_blank(text) do
      "{" <> rest ->
        case skip_blank(rest) do
          "}" <> rest -> skip_more(rest, open)
          rest -> skip_key(rest, [:object | open])
        end

      "[" <> rest ->
        case skip_blank(rest) do
          "]" <> rest -> skip_more(rest, open)
          rest -> skip_value(rest, [:array | open])
        end

      "\"" <> rest ->
        with {:ok, rest} <- skip_string(rest), do: skip_more(rest, open)

      "true" <> rest ->
        skip_more(rest, open)

      "false" <> rest ->
        skip_more(rest, open)

      "null" <> rest ->
        skip_more(rest, open)

      rest ->
        with {:ok, rest} <- skip_number(rest), do: skip_more(rest, open)
    end
  end

  defp skip_more(rest, []), do: {:ok, rest}

  defp skip_more(rest, [kind | outer] = open) do
    case {kind, skip_blank(rest)} do
      {:array, "," <> rest} -> skip_value(rest, open)
      {:array, "]" <> rest} -> skip_more(rest, outer)
      {:object, "," <> rest} -> skip_key(rest, open)
      {:object, "}" <> rest} -> skip_more(rest, outer)
      _ -> :error
    end
  end

  defp skip_key(text, open) do
    with "\"" <> rest <- skip_blank(text),
         {:ok, rest} <- skip_string(rest),
         ":" <> rest <- skip_blank(rest) do
      skip_value(rest, open)
    else
      _ -> :error
    end
  end

  defguardp is_hex(c) when c in ?0..?9 or c in ?a..?f or c in ?A..?F

  defp skip_string("\"" <> rest), do: {:ok, rest}
  defp skip_string(<<?\\, c, rest::binary>>) when c in ~c("\\/bfnrt), do: skip_string(rest)

  # Two halves of one character.
  defp skip_string(<<"\\u", d, a, b, c, "\\u", e, f, g, h, rest::binary>>)
       when d in ~c(dD) and a in ~c(89abAB) and is_hex(b) and is_hex(c) and
              e in ~c(dD) and f in ~c(cdefCDEF) and is_hex(g) and is_hex(h),
       do: skip_string(rest)

  defp skip_string(<<"\\u", a, b, c, d, rest::binary>>)
       when is_hex(a) and is_hex(b) and is_hex(c) and is_hex(d) and
              not (a in ~c(dD) and b not in ?0..?7),
       do: skip_string(rest)

  defp skip_string(<<c, rest::binary>>) when c >= ?\s and c != ?\\, do: skip_string(rest)
  defp skip_string(_), do: :error

  defp skip_number("-" <> rest), do: skip_unsigned(rest)
  defp skip_number(text), do: skip_unsigned(text)

  defp skip_unsigned(text) do
    {digits, rest} = if match?("0" <> _, text), do: skip_digits(text, 1), else: skip_digits(text)
    {decimals, rest} = skip_part(rest, ~c(.), false)
    {exponent, rest} = skip_part(rest, ~c(eE), true)

    cond do
      digits == 0 or decimals == 0 or exponent == 0 -> :error
      # The decoder could refuse it. The largest float has 309 digits, and some versions
      # of Elixir have a limit of about that many for integers. This is far below both, so
      # it does not depend on the version: at most 200 digits and an exponent of two.
      digits > 200 or (exponent || 0) > 2 -> :error
      true -> {:ok, rest}
    end
  end

  # The number of digits behind one of the characters `marks`, or nil without such a part.
  defp skip_part(<<mark, rest::binary>> = text, marks, sign?) do
    cond do
      mark not in marks -> {nil, text}
      sign? and rest =~ ~r/\A[+-]/ -> rest |> binary_part(1, byte_size(rest) - 1) |> skip_digits()
      true -> skip_digits(rest)
    end
  end

  defp skip_part("", _, _), do: {nil, ""}

  defp skip_digits(text, max \\ :infinity, count \\ 0)

  defp skip_digits(<<c, rest::binary>>, max, count) when c in ?0..?9 and count < max,
    do: skip_digits(rest, max, count + 1)

  defp skip_digits(rest, _, count), do: {count, rest}

  defp skip_line_blank(<<c, rest::binary>>) when c in ~c( \t\r), do: skip_line_blank(rest)
  defp skip_line_blank(rest), do: rest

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

  def shell_hints(source, class, diags),
    do: optional(fn -> make_shell_hints(source, class, diags) end)

  defp make_shell_hints(source, class, diags) do
    if (operators(source, class, diags) ++ commands(source, class, diags))
       |> Enum.sort()
       |> Enum.take(-@max_operators)
       |> Enum.any?(&complete?(binary_part(source, 0, &1))) do
      [hint(shell_hint())]
    else
      []
    end
  end

  # The offsets of redirections, pipes and `&` that look like those of a shell.
  defp operators(source, :runtime, diags) do
    # `> README.md` compiles: a call of the function md/0 of the module README.
    alternatives =
      for %{undefined: call} <- diags,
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
  # The helpers of expipe are known in any case.
  defp commands(_source, :runtime, _diags), do: []

  defp commands(source, class, diags) do
    call =
      ~r/(?=(?:&&|\|\||;)\s*([a-z_]\w*)(?:-\w+)*[ \t]+(?!(?:and|or|in|not|when|do)\b)(?:[\w"'$]|[-.~\/][^\s]))/

    for [{offset, _}, {start, length}] <- Regex.scan(call, source, return: :index),
        name = binary_part(source, start, length),
        not name?(Helpers.__info__(:functions), name) and unknown?(name, class, diags),
        do: offset
  end

  defp unknown?(name, :compile, diags),
    do: Enum.any?(diags, &String.starts_with?(&1.message, "undefined function #{name}/"))

  defp unknown?(name, :syntax, _diags) do
    known =
      Kernel.__info__(:functions) ++
        Kernel.__info__(:macros) ++ Kernel.SpecialForms.__info__(:macros)

    not name?(known, name)
  end

  defp name?(functions, name),
    do: Enum.any?(functions, fn {known, _} -> Atom.to_string(known) == name end)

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

  # A path can have characters that a diagnostic changes, and it can be too long for one.
  # A changed path would be the wrong one, so the line must pass the formatter as it is.
  defp shell_hint do
    line = shell_hint(command())
    if Expipe.CLI.format_message(line) == line, do: line, else: shell_hint("PATH_OF_EXPIPE")
  end

  defp shell_hint(command) do
    "everything after |> is Elixir; to continue in the shell use: " <>
      "COMMAND | #{command} 'ELIXIR' > FILE"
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

  @doc false
  # The value with every JSON.DecodeError in it, at any depth, as it may be shown. The
  # decoder quotes a wrong escape sequence and a number that is too large, whatever their
  # length, and `data` is all that was decoded. The other messages have a byte as a number,
  # a number of digits, or only a position. The frames of a stack trace can hold arguments, so none stays.
  #
  # A part of the value that is not reached within @max_elements is not shown either. That
  # is far behind the 300 characters of a message, unless a map has so many entries.
  @spec without_input(term()) :: term()
  def without_input(%JSON.DecodeError{} = exception), do: cleaned(exception)

  # Each field for itself, so that the exception is still one, whatever its fields have.
  def without_input(%_{} = exception) when is_exception(exception),
    do: :maps.map(fn _, value -> cleaned(value) end, exception)

  def without_input(value), do: cleaned(value)

  defp cleaned(value), do: value |> clean(@max_elements) |> elem(0)

  # Returns the value and how many elements may still be looked at.
  defp clean(value, left)
       when not is_tuple(value) and not is_map(value) and not is_list(value),
       do: {value, left - 1}

  defp clean([], left), do: {[], left}
  defp clean(_, left) when left <= 0, do: {:not_shown, 0}

  defp clean(%JSON.DecodeError{} = exception, left) do
    message =
      case exception.message do
        "unexpected sequence " <> _ ->
          "unexpected sequence at position (byte offset) #{inspect(exception.offset)}"

        message ->
          message
      end

    {%{exception | message: message, data: :not_shown}, left - 1}
  end

  defp clean(map, left) when is_map(map) and map_size(map) > left, do: {:not_shown, 0}

  defp clean(map, left) when is_map(map) do
    case clean_items(Map.to_list(map), left - 1, []) do
      {pairs, left} when left > 0 -> {Map.new(pairs), left}
      _ -> {:not_shown, 0}
    end
  end

  defp clean(tuple, left) when is_tuple(tuple) and tuple_size(tuple) > left, do: {:not_shown, 0}

  defp clean(tuple, left) when is_tuple(tuple) do
    {items, left} = clean_items(Tuple.to_list(tuple), left - 1, [])
    {List.to_tuple(items), left}
  end

  defp clean([first | _] = list, left) do
    if stack_entry?(first) and stacktrace?(list),
      do: {:not_shown, left - 1},
      else: clean_items(list, left, [])
  end

  defp clean_items([], left, done), do: {Enum.reverse(done), left}

  defp clean_items([item | rest], left, done) when left > 0 do
    {item, left} = clean(item, left)
    clean_items(rest, left, [item | done])
  end

  defp clean_items([_ | _], _, done), do: {Enum.reverse([:not_shown | done]), 0}

  # The end of an improper list.
  defp clean_items(tail, left, done) do
    {tail, left} = clean(tail, left)
    {List.foldl(done, tail, &[&1 | &2]), left}
  end

  defp exit_message({reason, {mod, fun, args}})
       when is_atom(mod) and is_atom(fun) and is_list(args) do
    args = if List.improper?(args), do: [:not_shown], else: Enum.map(args, &without_input/1)

    "exited in: " <>
      Exception.format_mfa(mod, fun, args) <> "\n    ** (EXIT) " <> exit_message(reason)
  end

  defp exit_message({reason, stacktrace} = exit) when is_list(stacktrace) do
    if stacktrace?(stacktrace) and (is_exception(reason) or stacktrace != []) do
      exception = :error |> Exception.normalize(reason, stacktrace) |> without_input()
      "an exception was raised:\n    " <> Exception.format_banner(:error, exception, stacktrace)
    else
      exit |> without_input() |> Exception.format_exit()
    end
  end

  defp exit_message(reason), do: reason |> without_input() |> Exception.format_exit()

  defp stacktrace?([]), do: true
  defp stacktrace?([entry | rest]), do: stack_entry?(entry) and stacktrace?(rest)
  defp stacktrace?(_), do: false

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
