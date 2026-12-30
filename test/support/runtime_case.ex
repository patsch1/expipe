defmodule Expipe.RuntimeCase do
  @moduledoc """
  Tests against real daemons. Every test gets its own runtime directory under
  /tmp; every VM started for it is ended and the directory removed afterwards,
  also when the test fails. What they leave is noted before, for
  `Expipe.Diagnostics`.
  """

  use ExUnit.CaseTemplate

  alias Expipe.{Diagnostics, RuntimeClient}

  using do
    quote do
      import Expipe.RuntimeCase
      import Expipe.RuntimeClient
    end
  end

  setup context do
    dir = RuntimeClient.runtime_dir()

    test =
      Map.merge(Map.take(context, [:module, :test]), %{pid: self(), since: Diagnostics.now()})

    on_exit(fn ->
      vms = RuntimeClient.vms(dir)

      try do
        Diagnostics.collect(test, dir, vms)
      after
        Enum.each(vms, &RuntimeClient.kill/1)
        File.rm_rf!(dir)
      end
    end)

    %{dir: dir, socket: Path.join(dir, "s.sock")}
  end

  @doc "Starts a daemon and returns its OS pid."
  def start_runtime(socket, env \\ []) do
    RuntimeClient.start(socket, env)
    RuntimeClient.status(socket)["os_pid"]
  end

  @doc "Waits for the end of the VM."
  def gone?(os_pid), do: RuntimeClient.wait(fn -> not RuntimeClient.alive?(os_pid) end) == true
end
