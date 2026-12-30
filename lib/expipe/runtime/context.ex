defmodule Expipe.Runtime.Context do
  @moduledoc """
  The working directory and environment of the VM.

  Both are global to the OS process, so only the holder of the execution slot
  may change them. `apply/2` sets them for a request, `restore/0` returns to
  the state recorded by `save_baseline/0` at boot, with `/` as directory.
  """

  # Owned by the running emulator, which needs them to start programs, and
  # the switch that suppresses crash dumps, which the VM reads when it crashes.
  # Neither a request nor its absence changes them.
  @protected [~c"ROOTDIR", ~c"BINDIR", ~c"EMU", ~c"PROGNAME", ~c"ERL_CRASH_DUMP_BYTES"]

  @doc "Records the current environment as the state between requests."
  @spec save_baseline() :: :ok
  def save_baseline, do: :persistent_term.put(__MODULE__, Map.new(:os.env()))

  @doc """
  Enters `cwd` and makes the environment equal to `env`, except for the
  protected names. After an error the caller must call `restore/0`.

  The VM can only set variables that are valid UTF-8. Anything else is an
  error, so that the client falls back to a fresh VM, which inherits the bytes.
  """
  @spec apply(binary(), [{binary(), binary()}]) :: :ok | {:error, String.t()}
  def apply(cwd, env) do
    with :ok <- enter(cwd),
         {:ok, target} <- decode(env, %{}) do
      change_env(target |> Map.drop(@protected) |> Map.merge(protected()))
    end
  end

  @doc """
  Back to `/` and the environment recorded at boot. Does not wait for the file
  server, which the expression may have blocked: `:file.set_cwd/1` only passes
  the call on to this function and has no `:raw` option.
  """
  @spec restore() :: :ok
  def restore do
    _ = :prim_file.set_cwd(~c"/")
    _ = change_env(:persistent_term.get(__MODULE__))
    :ok
  end

  defp enter(<<?/, _::binary>> = cwd) do
    case :file.set_cwd(cwd) do
      :ok -> :ok
      {:error, reason} -> {:error, "cannot enter the working directory: #{reason}"}
    end
  end

  defp enter(_), do: {:error, "the working directory is not an absolute path"}

  defp decode([], acc), do: {:ok, acc}

  defp decode([{name, value} | rest], acc) do
    with name when is_list(name) <- :unicode.characters_to_list(name),
         value when is_list(value) <- :unicode.characters_to_list(value) do
      # Like getenv(3), the first of several entries with one name counts.
      decode(rest, Map.put_new(acc, name, value))
    else
      _ -> {:error, "an environment variable is not valid UTF-8"}
    end
  end

  defp protected, do: Map.take(:persistent_term.get(__MODULE__), @protected)

  # The current state is read from the VM, not assumed: an expression can
  # change the environment too.
  defp change_env(target) do
    current = Map.new(:os.env())
    for {name, _} <- current, not is_map_key(target, name), do: :os.unsetenv(name)
    for {name, value} <- target, current[name] != value, do: :os.putenv(name, value)
    :ok
  rescue
    ArgumentError -> {:error, "an environment variable cannot be set"}
  end
end
