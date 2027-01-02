defmodule Expipe.Runtime.Toolchain do
  @moduledoc """
  Notices that the files of the running Elixir, Erlang or expipe were removed
  or replaced, for example by an upgrade while the shell stays open.

  The VM loads a module when it is first used. Once its files are gone, or are
  those of another version, whatever needs a further module fails. This process
  keeps the three directories with the compiled code open and compares them with
  what they were at the start: a file that is added, removed or replaced changes
  its directory. What the runtime itself needs is loaded at the start (`load/0`).

  It is a process of its own so that a file system that does not answer delays
  nothing but the request that asks, and that only for a moment.
  """

  use GenServer

  # Shorter than the 2 seconds that a client waits before it runs one-shot, and,
  # together with the question to the file server, than the deadline of
  # `Expipe.Runtime.Server` for the cleanup after a call.
  @timeout_ms 1_000

  # Needed to report an error or to replace the VM, and not certain to be loaded
  # by the expressions of the warm-up. MapSet needs :sets, but on Elixir 1.18 not for
  # an empty set: with OTP 26 the server would first need it while it ends.
  @modules [
    Base,
    CompileError,
    ErlangError,
    File,
    MapSet,
    Process,
    UndefinedFunctionError,
    :sets
  ]

  def start_link(_opts), do: GenServer.start_link(__MODULE__, nil, name: __MODULE__)

  @doc """
  Whether a file in one of the directories was added, removed or replaced. Takes
  a few microseconds. Does not notice a directory that was moved as it is. Says yes
  also for a new time, attribute or unrelated file of the directory itself. No
  answer counts as yes: before a call is accepted that costs a new VM at most.
  """
  @spec touched?() :: boolean()
  def touched?, do: ask(:touched?, true)

  @doc """
  The same for the status, which only informs: no answer counts as no, and comes soon
  enough for a client that waits half a second.
  """
  @spec noticed?() :: boolean()
  def noticed?, do: ask(:touched?, false, 300)

  @doc """
  Also whether each directory is still found under its path. Slower, for use
  after a call that failed. No answer counts as no, because the user is told: the
  expression may have blocked all threads for file access.
  """
  @spec changed?() :: boolean()
  def changed?, do: ask(:changed?, false)

  defp ask(question, no_answer, timeout \\ @timeout_ms) do
    GenServer.call(__MODULE__, question, timeout)
  catch
    :exit, _ -> no_answer
  end

  @doc "Loads all of expipe and the modules that errors and the end of the VM need."
  @spec load() :: :ok
  def load do
    own =
      for "Elixir.Expipe." <> _ = file <- File.ls!(own_dir()),
          do: file |> Path.rootname() |> String.to_atom()

    _ = :code.ensure_modules_loaded(own ++ @modules)
    :ok
  end

  @doc """
  Whether a path belongs to the running Erlang, Elixir or expipe, with all of their
  applications. Looks at no file, so it holds also after an upgrade has removed them.
  """
  @spec installed?(charlist()) :: boolean()
  def installed?(file),
    do: Enum.any?(:persistent_term.get(__MODULE__, []), &:lists.prefix(&1, file))

  @impl true
  def init(_) do
    # Noted now: an expression can change the code path.
    libs = for app <- [:kernel, :elixir], do: app |> :code.lib_dir() |> Path.dirname()
    :persistent_term.put(__MODULE__, for(dir <- [own_dir() | libs], do: ~c"#{dir}/"))

    apps = for app <- [:kernel, :elixir], do: Path.join(:code.lib_dir(app), "ebin")

    {:ok,
     for dir <- [own_dir() | apps] do
       opened = open(dir)
       {opened, identity(opened), dir, identity(dir)}
     end}
  end

  @impl true
  def handle_call(:touched?, _from, dirs), do: {:reply, touched?(dirs), dirs}

  def handle_call(:changed?, _from, dirs) do
    moved? = Enum.any?(dirs, fn {_, _, dir, then} -> identity(dir) != then end)
    {:reply, moved? or touched?(dirs), dirs}
  end

  defp touched?(dirs),
    do: Enum.any?(dirs, fn {opened, then, _, _} -> identity(opened) != then end)

  # The path instead, if this release cannot open a directory or cannot tell
  # anything about an open one.
  defp open(dir) do
    with {:ok, opened} <- :file.open(dir, [:raw, :read, :directory]),
         true <- identity(opened) != nil do
      opened
    else
      _ -> dir
    end
  end

  # Raw: without the file server, which an expression may keep busy. The times
  # have a resolution of one second. The status change time, unlike the
  # modification time, cannot be set to an old value.
  defp identity(dir) do
    case :file.read_file_info(dir, [:raw, time: :posix]) do
      {:ok, info} ->
        stat = File.Stat.from_record(info)
        {stat.major_device, stat.inode, stat.ctime, stat.size, stat.links}

      _ ->
        nil
    end
  end

  @doc """
  The id of the build that this VM was started for, if it runs the code which that id
  names with its last two numbers, device and inode. The client looked for the code first
  and then the launcher, and a link can have been changed in between. Otherwise an id that
  no client has: this VM then refuses the first call, which runs one-shot, and ends.
  """
  @spec verified(String.t() | nil) :: String.t() | nil
  def verified(nil), do: nil

  def verified(build) do
    with [inode, device | _] <- build |> String.split("-") |> Enum.reverse(),
         {:ok, info} <- :file.read_file_info(own_dir(), [:raw]),
         stat = File.Stat.from_record(info),
         true <- same?(device, stat.major_device) and same?(inode, stat.inode) do
      build
    else
      _ -> "other code than " <> build
    end
  end

  # Erlang gives only the last 32 bits of both.
  defp same?(hex, number) do
    case Integer.parse(hex, 16) do
      {value, ""} -> rem(value, 0x1_0000_0000) == rem(number, 0x1_0000_0000)
      _ -> false
    end
  end

  @doc "The directory with the compiled code of the running expipe."
  @spec own_dir() :: Path.t()
  def own_dir, do: __MODULE__ |> :code.which() |> Path.dirname()
end
