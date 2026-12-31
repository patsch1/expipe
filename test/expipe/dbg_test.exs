defmodule Expipe.DbgTest do
  # Whether Elixir has colors switched on is a setting of the whole VM, and Mix switches
  # them on at a terminal. So each test sets it, and none runs next to another one.
  use ExUnit.Case, async: false

  import ExUnit.CaptureIO

  alias Expipe.Eval

  defmodule Own do
    def dbg(x), do: IO.puts("own " <> x)
  end

  setup do
    before = Application.fetch_env(:elixir, :ansi_enabled)

    on_exit(fn ->
      case before do
        {:ok, value} -> Application.put_env(:elixir, :ansi_enabled, value)
        :error -> Application.delete_env(:elixir, :ansi_enabled)
      end
    end)

    colors(false)
  end

  defp colors(on?), do: Application.put_env(:elixir, :ansi_enabled, on?)

  defp value!(expression, input) do
    assert {:ok, parsed} = Eval.parse(expression)
    assert {:ok, value, []} = Eval.eval(parsed, input)
    value
  end

  defp output(expression, input \\ "a"),
    do: capture_io(fn -> value!(expression, input) end)

  @calls [
    "dbg()",
    "dbg(limit: 5)",
    "then(fn x -> dbg(x) end)",
    "then(fn x -> dbg(x, width: 40) end)",
    "then(fn x -> opts = [width: 40]; dbg(x, opts) end)",
    "then(&dbg/1)",
    "then(&dbg(&1))",
    "then(&dbg(&1, limit: 3))",
    "then(fn x -> (&dbg/2).(x, []) end)",
    "then(fn x -> (&dbg(&1, &2)).(x, []) end)",
    "String.trim() |> dbg() |> String.trim() |> dbg()",
    # Behind a pipe Elixir needs no parentheses.
    "dbg",
    "String.trim() |> dbg",
    "dbg |> String.trim()",
    "String.trim() |> dbg |> String.trim() |> dbg",
    "then(fn x -> x |> dbg end)",
    "then(fn x -> x |> dbg; x end)",
    "then(&(&1 |> dbg))"
  ]

  test "U16 shows the input as `input` and no color codes with colors off" do
    out = capture_io(fn -> assert value!("lines() |> dbg() |> length()", "a\nb\n") == 2 end)

    assert out =~
             ~r/^\[expipe:1: .*\]\ninput #=> "a\\nb\\n"\n\|> lines\(\) #=> \["a", "b"\]\n\n$/

    for expression <- @calls do
      out = capture_io(fn -> assert value!(expression, "a") == "a" end)
      assert out =~ ~s(#=> "a"\n)
      assert {expression, false} == {expression, out =~ "\e"}
    end

    assert output("then(fn _ -> dbg() end)") =~ "binding() #=> []"
    # The stages are shown as they were written.
    assert output("dbg() |> String.trim() |> dbg()") =~ "|> dbg() #=>"
  end

  test "U16 with colors on, dbg() has the colors of Elixir" do
    colors(true)

    for expression <- @calls do
      out = capture_io(fn -> assert value!(expression, "a") == "a" end)
      assert {expression, true} == {expression, out =~ "\e["}
    end
  end

  test "U16 colors that the expression asks for stay" do
    assert output("dbg(syntax_colors: [string: :red])") =~ ~s(\e[31m"a"\e[0m)
    assert output("then(&IO.puts(IO.ANSI.format([:red, &1], true)))") =~ "\e[31ma"
  end

  test "U16 a variable with the name dbg stays a variable" do
    assert value!("then(fn dbg -> dbg <> dbg end)", "a") == "aa"
    assert value!("then(fn dbg -> x = dbg; x |> then(&(&1 <> dbg)) end)", "a") == "aa"
    # Without a pipe and parentheses it is nothing else, as in plain Elixir.
    assert {:ok, parsed} = Eval.parse("then(fn x -> dbg; x end)")
    assert {:error, :compile, [%{message: message} | _]} = Eval.eval(parsed, "a")
    assert message =~ ~s(undefined variable "dbg")
  end

  test "U16 a dbg/1 that the expression imports itself is not replaced" do
    own = "import Kernel, except: [dbg: 1]; import Expipe.DbgTest.Own; dbg(x)"
    out = output("then(fn x -> #{own} end)")
    assert out == "own a\n"
  end

  test "U16 the setting of the VM stays, also a callback of somebody else" do
    default = Application.fetch_env!(:elixir, :dbg_callback)
    assert value!("then(fn _ -> Application.get_env(:elixir, :dbg_callback) end)", "") == default
    output("dbg()")
    assert Application.fetch_env!(:elixir, :dbg_callback) == default

    Application.put_env(:elixir, :dbg_callback, {__MODULE__, :callback, [:extra]})

    try do
      assert value!("dbg(limit: 1)", "a") == {:called, [limit: 1], :extra}
    after
      Application.put_env(:elixir, :dbg_callback, default)
    end
  end

  def callback(_code, options, _env, extra), do: {:{}, [], [:called, options, extra]}

  test "U16 a module that the expression compiles does not depend on expipe" do
    source = "defmodule Expipe.DbgTest.Compiled do def show(x), do: dbg(x) end"

    for expression <- [
          "Code.compile_string() |> hd() |> elem(1)",
          "then(fn _ -> {:module, _, beam, _} = #{source}; beam end)"
        ] do
      beam = value!(expression, source)
      module = Expipe.DbgTest.Compiled
      assert {:ok, {^module, atoms: atoms}} = :beam_lib.chunks(beam, [:atoms])
      names = for {_, atom} <- atoms, do: Atom.to_string(atom)
      assert "Elixir.Macro" in names or "Elixir.IO" in names
      assert Enum.filter(names, &(&1 =~ "Expipe" and &1 != "#{module}")) == []
      assert capture_io(fn -> apply(module, :show, [1]) end) =~ "1"
      :code.purge(module)
      :code.delete(module)
    end

    # Code in a quote is kept as data and can end up in such a module.
    refute inspect(value!("then(fn _ -> quote(do: dbg(1)) end)", "")) =~ "Expipe"
  end
end
