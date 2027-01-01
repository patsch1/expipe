defmodule Expipe.ParityCases do
  @moduledoc """
  Calls that must give the same stdout, stderr and exit status on every path:
  one-shot, resident runtime, native client. Each is `{arguments, input}`.
  """

  @json ~s({"items":[{"status":{"phase":"Running"}},{"status":{"phase":"Failed"}},{"status":{"phase":"Running"}}]})

  # {arguments, input}
  @cases [
    # Acceptance cases A01 to A12
    {["|>", "String.trim() |> String.upcase()"], "  ab  "},
    {["--", "lines()"], "a\r\n\r\nb\n"},
    {["lines()"], ""},
    {["lines() |> Enum.map(&String.to_integer/1) |> Enum.sum()"], "1\n2\n"},
    {["json()"], "[65,66]"},
    {[~s{lines() |> Enum.uniq() |> Enum.join(",")}], "a\na\nb\n"},
    {["String.upcase()"], "äöü\n"},
    {[~s{String.replace("x", "a |> b")}], "x"},
    {[~s{String.replace(~r/[0-9]/, "")}], "a1b2"},
    {["String.to_integer() |> then(fn x -> x + 1 end)"], "42"},
    {[
       ~s{json() |> get_in(["items"]) |> Enum.frequencies_by(& &1["status"]["phase"]) |> to_json()}
     ], @json},
    {["byte_size()"], {:repeat, "abcdefgh", 524_288}},
    {["String.upcase()"], {:repeat, "ä€b\n", 100_000}},
    # Rendering
    {["json()"], ~s({"a":[1,2.5,null,true],"b":{"c":"ä"}})},
    {["then(fn _ -> {:ok, <<255, 0>>, ~c\"abc\", %{b: 1}, self() |> is_pid()} end)"], ""},
    {["then(fn _ -> <<255>> end)"], ""},
    {["then(fn _ -> Enum.to_list(1..300) end)"], ""},
    {["then(fn _ -> \"\" end)"], ""},
    # Arguments
    {["--help"], ""},
    {["--version"], ""},
    {["--version", "more"], ""},
    {[], ""},
    {["--"], ""},
    {["|>"], ""},
    {[""], ""},
    {["|>", "  "], ""},
    {["a", "b"], ""},
    {["-x"], ""},
    {["-ä\e[31m"], ""},
    {["--one-shot"], ""},
    {["--runtime", "status"], ""},
    # Check mode (U14)
    {["--check", "json() |> Enum.all?(&(&1 > 2))"], "[1,2,3]"},
    {["--check", "|>", "then(fn _ -> nil end)"], ""},
    {["--check", "--", "String.length()"], ""},
    {["--check", "then(fn x -> false end)"], "a"},
    {["--check", "json()"], "x"},
    {["--check", "Enum.map("], ""},
    {["--check"], ""},
    {["--check", "--help"], ""},
    {["--check", "-x"], ""},
    {["-e", "lines()"], ""},
    # Syntax, compile and input errors
    {["|>", "Enum.map("], "a"},
    {["String.trim(); String.upcase()"], "a"},
    {["|>", "   lines() |> nope()  "], "a"},
    {["then(fn _ -> undefined end)"], "a"},
    {["NoSuch.f()"], "a"},
    {["String.length()"], <<"secret", 0xFF>>},
    {["json()"], "{\"a\": "},
    {["--", "-String.to_integer()"], "3"},
    # Runtime errors
    {[~s{then(fn _ -> raise "boom" end)}], "a"},
    {["then(&raise/1)"], "a\e[31mred\nb"},
    {["then(&raise/1)"], {:repeat, "ä", 100_000}},
    {[~s{json() |> Map.fetch!("missing")}], ~s({"key":"value"})},
    {["then(fn _ -> exit(:reason) end)"], ""},
    {["then(fn _ -> throw(:value) end)"], ""},
    {["then(fn _ -> Process.exit(self(), :kill) end)"], ""},
    {["then(&%Date{year: &1, month: 1, day: 1, calendar: Calendar.ISO})"], "x"},
    # Hints after a failure (U02, U03)
    {["lines() |> Enum.frequences()"], "secret-input\n"},
    {["String.lenght()"], "secret-input"},
    {["NoSuch.lenght()"], "a"},
    {["lines() |> length() > out.txt"], "a"},
    {["lines() |> length() | grep ERROR"], "a"},
    {["lines() |> length() &"], "a"},
    {["grep app"], "a b\n"},
    {["lines() | sort"], "a"},
    {["lines() |> length() && echo ok"], "a"},
    {["lines() |> length(); echo done"], "a"},
    {["lines() |> length() > Notes.txt"], "a"},
    {["line()"], "a"},
    # Hints about the input of json() (U13)
    {["json()"], ""},
    {["json()"], " \n"},
    {["json()"], "<!DOCTYPE html>\n<html></html>\n"},
    {["json()"], "2026-12-01T10:00:01Z INFO web started\n"},
    {["json()"], "[INFO] started\n"},
    {["json()"], ~s({"a":1}\n{"a":2}\n)},
    {["json()"], ~s({"a":1}\r\n{"a":2}\r\n)},
    {["json()"], ~s({"a":1} {"a":2})},
    {["json()"], ~s({"a":"x\ny"})},
    {["lines() |> Enum.map(&json/1)"], "{}\n\n"},
    # An error of json() that the expression hands on itself (U13)
    {["then(fn x -> try do json(x) rescue e -> exit(e) end end)"], ~S("\uSECR_MORE")},
    {["then(fn x -> try do json(x) rescue e -> exit({:error, e}) end end)"], ~S("\uSECR_MORE")},
    {[
       "then(fn x -> try do json(x) rescue e -> exit({:shutdown, {e, __STACKTRACE__}}) end end)"
     ], ~S("\uSECR_MORE")},
    {["then(fn x -> try do json(x) rescue e -> raise ErlangError, original: e end end)"],
     ~S("\uSECR_MORE")},
    {["then(fn x -> try do json(x) rescue e -> throw(e) end end)"], ~S("\uSECR_MORE")},
    # The settings of the VM (U16)
    {["then(fn _ -> Application.get_env(:elixir, :dbg_callback) end)"], ""},
    # Warnings
    {["then(fn x -> 1 end)"], "a"},
    {["then(fn _ -> defmodule(M, do: def(f(x), do: 1)); M.f(2) end)"], ""}
  ]

  # Output and log events of the expression itself; not comparable through
  # CLI.run/2, which uses the VM's own devices for them. Log events are written
  # asynchronously, in both modes, so no case mixes them with diagnostics.
  @io_cases [
    # The text of this error depends on how the VM was started.
    {["Enum.count()"], "1"},
    {["IO.puts()"], "hi"},
    {["then(fn _ -> IO.puts(:stderr, \"ä€\"); IO.puts(\"ä€\"); 1 end)"], ""},
    {["IO.inspect(label: \"l\")"], "a"},
    {["lines() |> dbg() |> length()"], "a\nb\n"},
    {["lines() |> dbg |> length() |> dbg"], "a\nb\n"},
    {["dbg(syntax_colors: [string: :red])"], "a"},
    {["IO.write() |> then(fn _ -> \"\" end)"], {:repeat, "0123456789abcde\n", 10_000}},
    {["then(fn _ -> IO.binwrite(<<255, 65>>); IO.binwrite(:stderr, <<255, 65>>) end)"], ""},
    {["then(fn _ -> :io.setopts(encoding: :latin1); IO.puts(\"ä€\") end)"], ""},
    {["then(fn _ -> :io.setopts(:standard_error, [:latin1]); IO.puts(:stderr, \"ä€\") end)"], ""},
    {["then(fn _ -> :io.put_chars(<<255, 65>>) end)"], ""},
    {["then(fn _ -> :io.put_chars(:standard_error, <<255, 65>>) end)"], ""},
    {["then(fn _ -> :io.put_chars(:user, \"to user\\n\") end)"], ""},
    {["then(fn _ -> :io.format(~c\"~ts ~p~n\", [\"ä\", [1, 2]]) end)"], ""},
    {["then(fn _ -> :io.format(~c\"~p~n\", []) end)"], ""},
    {["then(fn _ -> {IO.gets(\"q? \"), IO.read(:line), IO.read(:eof), IO.getn(\"n\", 2)} end)"],
     "in"},
    {[
       "then(fn _ -> {:io.read(~c\"x> \"), :io.fread(~c\"f \", ~c\"~d\"), IO.gets(:user, \"u \")} end)"
     ], "in"},
    {["then(fn _ -> {:io.request({:get_password, :unicode}), :io.request(:nonsense)} end)"], ""},
    {["then(fn _ -> IO.gets(:standard_error, \"x\") end)"], "in"},
    {["then(fn _ -> {:io.columns(), :io.rows(), :io.columns(:standard_error)} end)"], ""},
    {["then(fn _ -> {:io.setopts(foo: 1), :io.setopts(:standard_error, binary: true)} end)"], ""},
    {["then(fn _ -> {:io.setopts([:list]), :io.getopts()[:binary]} end)"], ""},
    {["then(fn _ -> {:io.getopts()[:encoding], :io.getopts()[:terminal]} end)"], ""},
    {["then(fn _ -> :io.getopts(:standard_error)[:encoding] end)"], ""},
    {[
       "then(fn _ -> require Logger; Logger.warning(\"careful\"); Logger.error(\"a\\nb\"); 1 end)"
     ], ""},
    {["then(fn _ -> require Logger; for(i <- 1..25, do: Logger.error(\"e\#{i}\")); 1 end)"], ""},
    {[
       "then(fn _ -> pid = spawn(fn -> raise \"in process\" end); ref = Process.monitor(pid); receive(do: ({:DOWN, ^ref, _, _, _} -> 1)) end)"
     ], ""},
    {[
       "then(fn _ -> {:ok, pid} = Task.start(fn -> raise \"in task\" end); ref = Process.monitor(pid); receive(do: ({:DOWN, ^ref, _, _, _} -> 1)) end)"
     ], ""},
    {["then(fn _ -> IO.ANSI.enabled?() end)"], ""},
    {["then(fn _ -> System.argv() end)"], ""}
  ]

  @doc "Calls that `Expipe.CLI.run/2` alone can answer."
  def cases, do: @cases

  @doc """
  All calls that can be made through `expipe`. Its options `--one-shot` and
  `--runtime` never reach the CLI module.
  """
  def command_cases do
    Enum.reject(@cases ++ @io_cases, fn {args, _} ->
      List.first(args) in ["--one-shot", "--runtime"]
    end)
  end

  # Set by the running emulator, by the shells that start it (bash as /bin/sh)
  # or, on macOS, by the system in every program: see docs/PROTOCOL.md, "Context
  # of a request" and "What needs one-shot".
  @vm_names ~w(BINDIR ROOTDIR EMU PROGNAME ERL_CRASH_DUMP_BYTES ERL_CRASH_DUMP_SECONDS
               _ SHLVL __CF_USER_TEXT_ENCODING)

  @env_expression ~S"""
  then(fn _ ->
    {child, 0} = System.cmd("/usr/bin/env", [])
    own = System.get_env()
    IO.puts(inspect({own, for({k, _} <- own, into: %{}, do: {k, System.get_env(k)}), child},
      limit: :infinity, printable_limit: :infinity))
    ""
  end)
  """

  @doc """
  Calls `cli` with `args` in `dir`, with exactly the environment `env` and
  `PWD`. Returns the environment that the expression sees and the one that a
  program started by it inherits, without the names that belong to the VM.
  """
  def env_seen(cli, args, dir, env) do
    # env(1) replaces the shell, so the CLI's environment is this one alone.
    script = ~S(dir=$1; shift; exec env -i PWD="$dir" "$@" </dev/null 2>&1)
    vars = for {name, value} <- env, do: name <> "=" <> value
    args = ["-c", script, "sh", dir | vars] ++ [cli | args] ++ [@env_expression]
    {out, 0} = System.cmd("/bin/sh", args, cd: dir)
    {{own, single, child}, _} = Code.eval_string(out)
    if own != single, do: raise("System.get_env/0 and /1 differ: #{inspect({own, single})}")

    # No value of these tests has a line feed.
    child =
      for line <- String.split(child, "\n", trim: true), do: String.split(line, "=", parts: 2)

    child = Map.new(child, &List.to_tuple/1)
    {Map.drop(own, @vm_names), Map.drop(child, @vm_names)}
  end

  @doc """
  A `PATH` without Erlang's own directories, which `erl` adds to that of its VM
  and which `mix test` therefore has already. `dir` gets the programs.
  """
  def plain_path(dir) do
    File.mkdir_p!(dir)

    for name <- ["elixir", "erl"] do
      file = Path.join(dir, name)
      File.write!(file, ~s(#!/bin/sh\nexec "#{System.find_executable(name)}" "$@"\n))
      File.chmod!(file, 0o755)
    end

    dir <> ":/usr/bin:/bin"
  end

  @doc "Values of a variable, `nil` for unset, that a shell could damage."
  def env_values do
    [nil, "", "example", "two  words ", ~S(it's "quoted" $HOME `x` \\ *), "a=b:c", "ä€ü"]
  end

  def input({:repeat, text, n}), do: String.duplicate(text, n)
  def input(text), do: text

  # Process identifiers differ from run to run.
  def normalize(result) do
    result
    |> Map.take([:status, :out, :err])
    |> Map.new(fn
      {:status, status} -> {:status, status}
      {key, text} -> {key, Regex.replace(~r/#PID<[\d.]+>/, text, "#PID<>")}
    end)
  end
end
