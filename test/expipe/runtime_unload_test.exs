defmodule Expipe.RuntimeUnloadTest do
  # After a call the runtime unloads the modules that the expression defined, and no
  # others. A VM of its own, because the test stops the code server for a moment.
  use Expipe.RuntimeCase, async: true

  alias Expipe.ProcessCase

  @moduletag :tmp_dir

  # Erlang's code server first makes a module usable and then notes where it came
  # from. The script loads modules from disk until it has stopped the code server
  # between the two.
  @script ~S"""
  [dir] = System.argv()
  server = Process.whereis(:code_server)

  source = fn name ->
    for text <- ["-module(#{name}).", "-export([f/0]).", "f() -> receive stop -> ok end."] do
      {:ok, tokens, _} = :erl_scan.string(String.to_charlist(text))
      {:ok, form} = :erl_parse.parse_form(tokens)
      form
    end
  end

  names = for n <- 1..200, do: :"synthetic_#{n}"

  for name <- names do
    {:ok, ^name, code} = :compile.forms(source.(name))
    File.write!(Path.join(dir, "#{name}.beam"), code)
  end

  true = :code.add_patha(String.to_charlist(dir))
  Code.ensure_loaded!(Expipe.Runtime.Connection)
  before = :erlang.loaded()
  Code.compile_string("defmodule Synthetic.FromExpression do end")

  between? = fn name -> :erlang.module_loaded(name) and :code.is_loaded(name) == false end

  caught =
    Enum.find(names, fn name ->
      spawn(fn -> Code.ensure_loaded(name) end)
      Enum.find(Stream.repeatedly(fn -> :erlang.module_loaded(name) end), & &1)
      :erlang.suspend_process(server)
      between?.(name) || (:erlang.resume_process(server) && false)
    end)

  IO.puts("caught: #{caught != nil}")
  user = spawn(caught, :f, [])
  {pid, monitor} = spawn_monitor(fn -> Expipe.Runtime.Connection.unload(before, nil, & &1) end)
  # It waits for the code server.
  waits? = fn -> Process.info(pid, :status) == {:status, :waiting} end
  Enum.find(Stream.repeatedly(waits?), & &1)
  true = between?.(caught)
  :erlang.resume_process(server)
  receive do {:DOWN, ^monitor, _, _, reason} -> IO.puts("unload: #{reason}") end

  IO.puts("module from disk: #{:erlang.module_loaded(caught)}")
  IO.puts("process that uses it: #{Process.alive?(user)}")
  IO.puts("module of the expression: #{:erlang.module_loaded(Synthetic.FromExpression)}")
  """

  test "a module that is just being loaded from disk stays", %{tmp_dir: dir} do
    args = ["-pa", ProcessCase.ebin(), "-e", @script, "--", dir]
    assert {out, 0} = System.cmd("elixir", args, stderr_to_stdout: true)

    assert out == """
           caught: true
           unload: normal
           module from disk: true
           process that uses it: true
           module of the expression: false
           """
  end

  # What counts is which modules are loaded, not how many. In a VM of its own, because
  # the loaded modules belong to all tests of this one. PREPARE loads the modules a, b
  # and c; EXCHANGE is what a call does, with the number of modules that it adds.
  @identities ~S"""
  [dir] = System.argv()
  load = fn name, file ->
    {:ok, ^name, code} = :compile.forms([{:attribute, 1, :module, name}])
    {:module, ^name} = :code.load_binary(name, String.to_charlist(file), code)
  end
  drop = fn name -> :code.purge(name); true = :code.delete(name); :code.purge(name) end
  there = Path.join(dir, "there.beam")
  File.write!(there, "")
  Code.ensure_loaded!(Expipe.Runtime.Connection)
  names = [:syn_a, :syn_b, :syn_c, :syn_new1, :syn_new2, :syn_new3, :syn_there, :syn_gone]

  exchange = fn title, removed, added ->
    for name <- names, :erlang.module_loaded(name), do: drop.(name)
    for name <- [:syn_a, :syn_b, :syn_c], do: load.(name, "")
    # Once without an exchange, so that everything it needs is loaded.
    Expipe.Runtime.Connection.unload([:none | :erlang.loaded()], 0, & &1)
    before = :erlang.loaded()
    for name <- removed, do: drop.(name)
    for {name, file} <- added, do: load.(name, file)
    change = length(:erlang.loaded()) - length(before)
    renewed = Expipe.Runtime.Connection.unload(before, 0, & &1 + 1)
    now = :erlang.loaded()
    left = for name <- names, name in now, do: name
    others = Enum.reject(before, &(&1 in names)) -- now
    IO.puts("#{title}: #{change}, #{renewed} looked at, #{inspect(left)}, #{inspect(others)} lost")
  end

  # Twice: the first round loads what the script itself needs.
  for round <- 1..2 do
    if round == 2, do: IO.puts("---")
    gone = Path.join(dir, "gone.beam")
    exchange.("nothing", [], [])
    exchange.("one for one", [:syn_a], syn_new1: "")
    exchange.("two for two", [:syn_a, :syn_b], syn_new1: "", syn_new2: "")
    exchange.("three for one", [:syn_a], syn_new1: "", syn_new2: "", syn_new3: "")
    exchange.("one for three", [:syn_a, :syn_b, :syn_c], syn_new1: "")
    exchange.("files", [:syn_a, :syn_b], syn_there: there, syn_gone: gone)
    exchange.("the same again", [:syn_a], syn_a: "")
  end
  """

  test "modules are compared by name, whatever their number", %{tmp_dir: dir} do
    args = ["-pa", ProcessCase.ebin(), "-e", @identities, "--", dir]
    assert {out, 0} = System.cmd("elixir", args, stderr_to_stdout: true)
    [_, out] = String.split(out, "---\n")

    assert out == """
           nothing: 0, 0 looked at, [:syn_a, :syn_b, :syn_c], [] lost
           one for one: 0, 1 looked at, [:syn_b, :syn_c], [] lost
           two for two: 0, 2 looked at, [:syn_c], [] lost
           three for one: 2, 3 looked at, [:syn_b, :syn_c], [] lost
           one for three: -2, 1 looked at, [], [] lost
           files: 0, 2 looked at, [:syn_c, :syn_there], [] lost
           the same again: 0, 0 looked at, [:syn_a, :syn_b, :syn_c], [] lost
           """
  end

  describe "the next call finds no module" do
    # Every one of these counts as loaded from a file for Erlang.
    @load """
    load = fn name, file ->
      {:ok, tokens, _} = :erl_scan.string(~c"-module(\#{name}).")
      {:ok, form} = :erl_parse.parse_form(tokens)
      {:ok, ^name, code} = :compile.forms([form])
      {:module, ^name} = :code.load_binary(name, String.to_charlist(file), code)
    end
    """

    test "from a file that is gone, except of the installation", %{socket: s, tmp_dir: dir} do
      pid = start_runtime(s)
      there = Path.join(dir, "there.beam")
      File.write!(there, "")

      # Files that an upgrade has removed since they were loaded look like this. The
      # directories with the code are not changed, or there would be a new runtime.
      expression = """
      then(fn _ ->
        #{@load}
        erlang = Path.dirname(:code.lib_dir(:kernel))
        elixir = Path.dirname(:code.lib_dir(:elixir))
        own = Path.dirname(:code.which(Expipe.CLI))
        load.(:syn_erlang, erlang <> "/gone-1.0/ebin/syn_erlang.beam")
        load.(:syn_elixir, elixir <> "/gone/ebin/syn_elixir.beam")
        load.(:syn_own, own <> "/syn_own.beam")
        load.(:syn_there, #{inspect(there)})
        load.(:syn_gone, #{inspect(Path.join(dir, "gone.beam"))})
        load.(:syn_beside, own <> "-2/syn_beside.beam")
        load.(:syn_relative, "syn_relative.beam")
        :loaded
      end)
      """

      names = ~w(syn_erlang syn_elixir syn_own syn_there syn_gone syn_beside syn_relative)a
      assert %{status: 0, out: ":loaded\n", err: ""} = eval(s, expression)
      loaded = "then(fn _ -> Enum.filter(#{inspect(names)}, &:erlang.module_loaded/1) end)"

      assert %{status: 0, out: "[:syn_erlang, :syn_elixir, :syn_own, :syn_there]\n", err: ""} =
               eval(s, loaded)

      assert %{"os_pid" => ^pid} = status(s)
    end

    test "that was compiled into a directory which is removed again", %{socket: s, tmp_dir: d} do
      pid = start_runtime(s)

      expression = """
      then(fn _ ->
        dir = #{inspect(Path.join(d, "build"))}
        File.mkdir!(dir)
        File.write!(dir <> "/mm.erl", "-module(mm). -export([f/0]). f() -> 1.")
        {:ok, :mm} = :compile.file(String.to_charlist(dir <> "/mm.erl"), outdir: String.to_charlist(dir))
        {:module, :mm} = :code.load_abs(String.to_charlist(dir <> "/mm"))
        File.rm_rf!(dir)
        :mm.f()
      end)
      """

      assert %{status: 0, out: "1\n"} = eval(s, expression)
      ensure = "then(fn _ -> Code.ensure_loaded?(:mm) end)"
      assert %{status: 0, out: "false\n", err: ""} = eval(s, ensure)
      assert %{"os_pid" => ^pid} = status(s)
    end

    test "that took the place of another one", %{socket: s} do
      pid = start_runtime(s)
      # Modules of Erlang that nothing here uses. The next call would load them again.
      load =
        "then(fn _ -> :code.ensure_modules_loaded([:digraph, :dets, :pool, :zip, :queue]) end)"

      # Defines a module and removes as many of the others as were added. The compiler
      # of Elixir adds some of its own. Gives the change in the number of modules.
      swap = """
      then(fn _ ->
        n = length(:erlang.loaded())
        defmodule(Swapped, do: def(f, do: 1))
        more? = fn _ -> length(:erlang.loaded()) > n end
        for name <- [:digraph, :dets, :pool, :zip, :queue], more?.(name) do
          :code.purge(name)
          :code.delete(name)
          # Only then does the list of loaded modules not have it any more.
          :code.purge(name)
        end
        {Swapped.f(), length(:erlang.loaded()) - n}
      end)
      """

      # The first call may load more, for example the compiler. The runtime keeps that.
      assert %{status: 0, err: ""} = eval(s, swap)

      # A module that is still there in the second round would also give a warning.
      for _ <- 1..2 do
        assert %{status: 0, out: ":ok\n", err: ""} = eval(s, load)
        assert %{status: 0, out: "{1, 0}\n", err: ""} = eval(s, swap)
        there = "then(fn _ -> Code.ensure_loaded?(Swapped) end)"
        assert %{status: 0, out: "false\n", err: ""} = eval(s, there)
      end

      assert %{"os_pid" => ^pid} = status(s)
    end

    test "that it would report as redefined", %{socket: s} do
      pid = start_runtime(s)

      expression = """
      then(fn _ ->
        {:module, name, code, _} = defmodule(Ee1, do: def(f, do: 1))
        {:module, ^name} = :code.load_binary(name, ~c"/nonexistent/Ee1.beam", code)
        name.f()
      end)
      """

      for _ <- 1..2, do: assert(%{status: 0, out: "1\n", err: ""} = eval(s, expression))
      assert %{"os_pid" => ^pid} = status(s)
    end
  end
end
