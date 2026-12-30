defmodule Expipe.Runtime.Device do
  @moduledoc """
  An IO device (Erlang I/O protocol) that passes its output to a function.

  Every request gets one as group leader. Two more replace the VM's own
  `:user` and `:standard_error` for good and are attached to the request that
  holds the execution slot; what is written to them between requests is
  dropped. The caller of an output function continues only after the data was
  handed to the client's socket, which keeps the order of stdout and stderr
  and slows a producer down to the speed of the reader.

  Encodings, options, replies and prompts follow the devices of a VM started
  by the one-shot launcher. Reading gives end of file: standard input was
  consumed before the expression ran.
  """

  use GenServer

  @type sink :: (binary() -> :ok | {:error, term()})

  @doc """
  Options: `:sink`, the function that takes the output, and `:name`,
  `:user` or `:standard_error`, to take over that name.
  """
  def start_link(opts), do: GenServer.start_link(__MODULE__, opts)

  @spec attach(GenServer.server(), sink()) :: :ok
  def attach(device, sink), do: GenServer.call(device, {:attach, sink}, :infinity)

  @doc "Drops all later output. Returns after output in progress was written."
  @spec detach(GenServer.server()) :: :ok
  def detach(device), do: GenServer.call(device, {:attach, nil}, :infinity)

  @doc "Stops a device after output in progress was written."
  @spec stop(pid()) :: :ok
  def stop(device), do: GenServer.stop(device, :normal, :infinity)

  @impl true
  def init(opts) do
    name = opts[:name]
    kind = if name == :standard_error, do: :stderr, else: :stdout
    template = template(kind)

    if name do
      if Process.whereis(name), do: Process.unregister(name)
      Process.register(self(), name)
    end

    {:ok, %{kind: kind, sink: opts[:sink], opts: template, initial: template}}
  end

  # The options the VM's own device reports, with the values the one-shot CLI
  # sets. The list differs between OTP releases. It is read once at boot.
  defp template(kind) do
    key = {__MODULE__, kind}

    with nil <- :persistent_term.get(key, nil) do
      device = if kind == :stderr, do: :standard_error, else: :user
      opts = with opts when not is_list(opts) <- :io.getopts(device), do: []
      set = if kind == :stderr, do: [encoding: :unicode], else: [encoding: :unicode, binary: true]
      opts = Enum.reduce(set, opts, &put_opt/2)
      :persistent_term.put(key, opts)
      opts
    end
  end

  @impl true
  def handle_call({:attach, sink}, _from, state),
    do: {:reply, :ok, %{state | sink: sink, opts: state.initial}}

  @impl true
  def handle_info({:io_request, from, reply_as, request}, state) do
    {reply, state} = request(request, state)
    send(from, {:io_reply, reply_as, reply})
    {:noreply, state}
  end

  def handle_info(_, state), do: {:noreply, state}

  defp request({:put_chars, encoding, chars}, state), do: {put(chars, encoding, state), state}

  defp request({:put_chars, encoding, mod, fun, args}, state) do
    {:ok, apply(mod, fun, args)}
  catch
    _, _ -> {{:error, error_term(state, fun)}, state}
  else
    {:ok, chars} ->
      case put(chars, encoding, state) do
        {:error, {:put_chars, _, _}} -> {{:error, fun}, state}
        reply -> {reply, state}
      end
  end

  # Requests without an encoding are from before Unicode support.
  defp request({:put_chars, chars}, state), do: request({:put_chars, :latin1, chars}, state)

  defp request({:put_chars, mod, fun, args}, state),
    do: request({:put_chars, :latin1, mod, fun, args}, state)

  defp request({:requests, requests}, state) when is_list(requests) do
    Enum.reduce_while(requests, {:ok, state}, fn request, {_, state} ->
      case request(request, state) do
        {{:error, _}, _} = error -> {:halt, error}
        ok -> {:cont, ok}
      end
    end)
  end

  defp request(:getopts, state), do: {state.opts, state}

  defp request({:setopts, new}, state) when is_list(new) do
    new = Enum.flat_map(new, &expand/1)

    if Enum.all?(new, &valid_opt?(state.kind, &1)),
      do: {:ok, %{state | opts: Enum.reduce(new, state.opts, &put_opt/2)}},
      else: {{:error, :enotsup}, state}
  end

  # Never a terminal.
  defp request({:get_geometry, _}, state), do: {{:error, :enotsup}, state}

  defp request(request, %{kind: :stderr} = state), do: {{:error, {:request, request}}, state}

  # Reading a password needs a terminal.
  defp request({:get_password, _encoding}, state), do: {{:error, :enotsup}, state}

  # Input requests write their prompt, also at the end of the input, except
  # that OTP 26 and 27 write none when a number of characters is requested.
  defp request({:get_chars, _encoding, prompt, _n}, state) do
    if :erlang.system_info(:otp_release) in [~c"26", ~c"27"],
      do: {:eof, state},
      else: at_eof(prompt, state)
  end

  defp request({:get_line, _encoding, prompt}, state), do: at_eof(prompt, state)
  defp request({:get_until, _encoding, prompt, _m, _f, _a}, state), do: at_eof(prompt, state)

  defp request({:get_chars, prompt, n}, state),
    do: request({:get_chars, :latin1, prompt, n}, state)

  defp request({:get_line, prompt}, state), do: at_eof(prompt, state)
  defp request({:get_until, prompt, _m, _f, _a}, state), do: at_eof(prompt, state)
  defp request(_, state), do: {{:error, :request}, state}

  defp at_eof(prompt, state) do
    _ = put(:io_lib.format_prompt(prompt, :unicode), :unicode, state)
    {:eof, state}
  end

  defp put(chars, encoding, state) do
    case convert(chars, encoding, state.opts[:encoding]) do
      {:ok, data} -> if state.sink, do: state.sink.(data), else: :ok
      :error -> {:error, error_term(state, {:put_chars, encoding, chars})}
    end
  end

  defp error_term(%{kind: :stderr}, _), do: :put_chars
  defp error_term(_, term), do: term

  defp convert(chars, from, :latin1) do
    case :unicode.characters_to_list(chars, from) do
      list when is_list(list) -> {:ok, for(c <- list, into: "", do: latin1(c))}
      _ -> :error
    end
  rescue
    ArgumentError -> :error
  end

  defp convert(chars, from, _unicode) do
    case :unicode.characters_to_binary(chars, from) do
      data when is_binary(data) -> {:ok, data}
      _ -> :error
    end
  rescue
    ArgumentError -> :error
  end

  defp latin1(char) when char <= 255, do: <<char>>
  defp latin1(char), do: "\\x{" <> Integer.to_string(char, 16) <> "}"

  defp expand(option) when option in [:unicode, :utf8], do: [encoding: :unicode]
  defp expand(:latin1), do: [encoding: :latin1]
  defp expand({:encoding, :utf8}), do: [encoding: :unicode]
  defp expand(:list), do: [binary: false]
  defp expand({:list, flag}) when is_boolean(flag), do: [binary: not flag]
  defp expand(option) when is_atom(option), do: [{option, true}]
  defp expand(option), do: [option]

  defp valid_opt?(_, {:encoding, encoding}), do: encoding in [:unicode, :latin1]
  defp valid_opt?(_, {:log, level}), do: level in [:none, :output, :input, :all]
  defp valid_opt?(:stderr, {:onlcr, flag}), do: is_boolean(flag)
  defp valid_opt?(:stdout, {name, flag}) when name in [:binary, :echo], do: is_boolean(flag)
  defp valid_opt?(_, _), do: false

  # Replaces the value in place, so the order stays that of the VM's device.
  defp put_opt({name, value}, opts), do: List.keystore(opts, name, 0, {name, value})
end
