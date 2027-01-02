defmodule Expipe.Runtime.Settings do
  @moduledoc """
  The limits of a resident runtime and the shell it serves, read once at start
  from the environment of the process that starts it. A value that is not a
  positive integer is ignored and the default applies; for the shell that is
  none.

  `build` is the id of the build that the client which starts the VM belongs to
  (`EXPIPE_START_BUILD`), `nil` for a VM launched without the client.
  """

  @enforce_keys [:idle_timeout_s, :max_requests, :max_memory_mb, :max_atoms]
  defstruct @enforce_keys ++
              [
                session_pid: nil,
                build: nil,
                session_check_s: 5,
                first_frame_timeout_ms: 5_000,
                keep_log: false
              ]

  @type t :: %__MODULE__{
          idle_timeout_s: pos_integer(),
          max_requests: pos_integer(),
          max_memory_mb: pos_integer(),
          max_atoms: pos_integer(),
          session_pid: pos_integer() | nil,
          build: String.t() | nil,
          session_check_s: pos_integer(),
          first_frame_timeout_ms: pos_integer(),
          keep_log: boolean()
        }

  # Erlang timers take at most 2^32 - 1 milliseconds.
  @max_timer_ms 4_294_967_295

  @spec read(%{optional(String.t()) => String.t()}) :: t()
  def read(env \\ System.get_env()) do
    %__MODULE__{
      idle_timeout_s: seconds(env, "EXPIPE_IDLE_TIMEOUT", 600),
      max_requests: integer(env, "EXPIPE_MAX_REQUESTS", 10_000),
      max_memory_mb: integer(env, "EXPIPE_MAX_MEMORY_MB", 512),
      max_atoms: integer(env, "EXPIPE_MAX_ATOMS", div(:erlang.system_info(:atom_limit), 2)),
      session_pid: integer(env, "EXPIPE_SESSION_PID", nil),
      build: env["EXPIPE_START_BUILD"],
      session_check_s: seconds(env, "EXPIPE_SESSION_CHECK", 5),
      first_frame_timeout_ms:
        min(integer(env, "EXPIPE_FIRST_FRAME_TIMEOUT_MS", 5_000), @max_timer_ms),
      keep_log: env["EXPIPE_KEEP_LOG"] == "1"
    }
  end

  defp seconds(env, name, default),
    do: min(integer(env, name, default), div(@max_timer_ms, 1000))

  defp integer(env, name, default) do
    case Integer.parse(Map.get(env, name, "")) do
      {value, ""} when value > 0 -> value
      _ -> default
    end
  end
end
