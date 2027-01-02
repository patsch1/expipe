defmodule Expipe.Runtime do
  @moduledoc """
  The resident runtime: one BEAM that evaluates the expressions of one shell
  session, so that a call does not have to boot a VM.

  `libexec/expipe-runtime` starts the VM and calls `main/1`. The protocol,
  the context model and the lifecycle are described in `docs/PROTOCOL.md`.

    * `Expipe.Runtime.Server` owns the listening socket and the single
      execution slot, and decides when the VM ends
    * `Expipe.Runtime.Connection` handles one client connection
    * `Expipe.Runtime.Device` is an IO device that writes to a client
    * `Expipe.Runtime.Context` applies and restores directory and environment
    * `Expipe.Runtime.Protocol` encodes and decodes frames
    * `Expipe.Runtime.Endpoint` creates and removes the socket file
    * `Expipe.Runtime.Session` notices when the shell is gone
    * `Expipe.Runtime.Toolchain` notices when the code on disk has changed
    * `Expipe.Runtime.Settings` reads the limits from the environment

  Everything process-wide (code path, logging, IO routing) is set up here,
  once. The processes run as an application that is defined at boot, not in
  `expipe.app`: `:init.stop/0` then shuts them down in order, and neither the
  one-shot CLI nor Mix ever starts them.
  """

  use Application

  alias Expipe.Log
  alias Expipe.Runtime.{Context, Device, Endpoint, Server, Settings, Toolchain}

  @connections Expipe.Runtime.Connections

  # More simultaneous connections than any shell session needs; further ones
  # are closed without a reply, which makes the client run one-shot.
  @max_connections 64

  @doc "VM entry point. Arguments: the socket path and the effective user id."
  @spec main([String.t()]) :: no_return()
  def main([socket, uid]) do
    # The VM booted in the trusted ebin directory because the code path
    # contains "."; see libexec/expipe-runtime. The directory changes with
    # every request, so no relative entry (ERL_LIBS) may stay either.
    for dir <- :code.get_path(), Path.type(dir) != :absolute, do: :code.del_path(dir)
    :ok = :file.set_cwd(~c"/")
    System.argv([])
    start = System.get_env("EXPIPE_START_ID")
    settings = Settings.read()
    settings = %{settings | build: Toolchain.verified(settings.build)}
    for name <- ["EXPIPE_START_ID", "EXPIPE_START_BUILD"], do: System.delete_env(name)
    Context.save_baseline()

    socket = Endpoint.new(socket, String.to_integer(uid), settings.keep_log, start)

    spec =
      {:application, :expipe_runtime,
       description: ~c"expipe resident runtime",
       applications: [:kernel, :stdlib, :elixir],
       mod: {__MODULE__, {socket, settings}}}

    :ok = :application.load(spec)
    # Permanent: when the supervisor gives up, the VM ends.
    :ok = :application.start(:expipe_runtime, :permanent)
    Process.sleep(:infinity)
  end

  @impl true
  def start(_type, {endpoint, settings}) do
    children = [
      Toolchain,
      Supervisor.child_spec({Device, name: :user}, id: :user),
      Supervisor.child_spec({Device, name: :standard_error}, id: :standard_error),
      %{id: :logging, start: {__MODULE__, :configure_logging, []}},
      {Task.Supervisor, name: @connections, max_children: @max_connections},
      {Server, endpoint: endpoint, settings: settings, connections: @connections}
    ]

    # No restarts: a VM in an unknown state is replaced, not repaired.
    Supervisor.start_link(children, strategy: :one_for_all, max_restarts: 0)
  end

  @doc false
  # After the devices: the log handler writes to the :standard_error device.
  def configure_logging do
    Log.configure()
    :ignore
  end
end
