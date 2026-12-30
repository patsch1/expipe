defmodule Expipe.RuntimeEndpointTest do
  use ExUnit.Case, async: true

  alias Expipe.Runtime.Endpoint

  # Under /tmp, because the address of a socket is limited.
  setup do
    dir = Expipe.RuntimeClient.runtime_dir()
    File.mkdir!(dir)
    on_exit(fn -> File.rm_rf!(dir) end)
    File.chmod!(dir, 0o700)
    path = Path.join(dir, "s.sock")
    %{endpoint: Endpoint.new(path, File.stat!(dir).uid, true), log: path <> ".log"}
  end

  # What a VM leaves behind that was killed.
  defp leave_socket(path) do
    {:ok, listener} = :gen_tcp.listen(0, ifaddr: {:local, path})
    :gen_tcp.close(listener)
    assert File.exists?(path)
  end

  # Whether a new connection to PATH arrives at this endpoint.
  defp reached?(endpoint, path) do
    drain(endpoint.listener)

    case :gen_tcp.connect({:local, path}, 0, [], 1_000) do
      {:ok, conn} ->
        arrived? = match?({:ok, _}, :gen_tcp.accept(endpoint.listener, 100))
        :gen_tcp.close(conn)
        arrived?

      _ ->
        false
    end
  end

  # The probes of the others.
  defp drain(listener) do
    with {:ok, conn} <- :gen_tcp.accept(listener, 0) do
      :gen_tcp.close(conn)
      drain(listener)
    end
  end

  # Opens the endpoint in N processes at once. They keep the listeners until
  # they get `:done`.
  defp open_at_once(endpoint, n) do
    test = self()

    pids =
      for _ <- 1..n do
        spawn_link(fn ->
          receive do: (:go -> send(test, {self(), Endpoint.open(endpoint)}))
          receive do: (:done -> :ok)
        end)
      end

    Enum.each(pids, &send(&1, :go))
    results = for pid <- pids, do: receive(do: ({^pid, result} -> result))
    {pids, results}
  end

  describe "simultaneous starts" do
    for stale? <- [true, false] do
      test "each knows whether the socket is its own; stale one before: #{stale?}", c do
        path = c.endpoint.path

        for round <- 1..100 do
          if unquote(stale?), do: leave_socket(path)
          {pids, results} = open_at_once(c.endpoint, 4)
          open = for {:ok, endpoint} <- results, do: endpoint
          for {:error, reason} <- results, do: assert(reason == :already_running)

          # The one that clients reach, and nobody else, takes the file for its own.
          owners = Enum.filter(open, &Endpoint.ours?/1)
          assert length(owners) == 1, "round #{round}: #{length(owners)} of #{length(open)}"
          [owner] = owners
          assert reached?(owner, path)

          # The others remove nothing when they end.
          Enum.each(open -- owners, &Endpoint.close/1)
          assert reached?(owner, path)
          Endpoint.close(owner)
          assert File.ls!(Path.dirname(path)) == []
          Enum.each(pids, &send(&1, :done))
        end
      end
    end

    # In a VM of its own, whose file server is behind a process that waits for the
    # second question about the socket path. That is after the stale socket was probed
    # and before it is removed. Then it puts the socket of a faster VM there.
    @between ~S"""
    [path, uid] = System.argv()
    raw = [:raw]
    {:ok, stale} = :gen_tcp.listen(0, ifaddr: {:local, path})
    :gen_tcp.close(stale)
    {:ok, faster} = :gen_tcp.listen(0, ifaddr: {:local, path <> ".faster"})
    Code.ensure_loaded!(Expipe.Runtime.Endpoint)
    server = Process.whereis(:file_server_2)

    about? = fn request ->
      is_tuple(request) and tuple_size(request) > 1 and elem(request, 1) == path
    end

    relay = fn relay, seen ->
      receive do
        {:"$gen_call", _, request} = message ->
          seen = if about?.(request), do: seen + 1, else: seen

          if about?.(request) and seen == 2 do
            :ok = :file.delete(path, raw)
            :ok = :prim_file.rename(path <> ".faster", path)
            IO.puts("replaced before #{elem(request, 0)}")
          end

          send(server, message)
          relay.(relay, seen)
      end
    end

    relay_pid = spawn(fn -> receive do :go -> relay.(relay, 0) end end)
    Process.unregister(:file_server_2)
    Process.register(relay_pid, :file_server_2)
    send(relay_pid, :go)

    endpoint = Expipe.Runtime.Endpoint.new(path, String.to_integer(uid), false)
    result = Expipe.Runtime.Endpoint.open(endpoint)
    IO.puts(if match?({:ok, _}, result), do: "opened", else: inspect(result))
    IO.puts("faster one reached: #{match?({:ok, _}, :gen_tcp.connect({:local, path}, 0, [], 1_000)) and match?({:ok, _}, :gen_tcp.accept(faster, 1_000))}")
    """

    test "a file that was replaced after the look at the stale one stays", %{endpoint: e} do
      args = ["-pa", Expipe.ProcessCase.ebin(), "-e", @between, "--", e.path, "#{e.uid}"]
      assert {out, 0} = System.cmd("elixir", args, stderr_to_stdout: true)

      assert out == """
             replaced before read_link_info
             {:error, :already_running}
             faster one reached: true
             """
    end

    # The instant that remains: a VM has found a stale socket and removes the
    # file only after another VM has put its own there.
    test "a VM whose socket was replaced notices it and removes nothing", %{endpoint: e} do
      {:ok, first} = Endpoint.open(e)
      assert Endpoint.ours?(first)
      File.rm!(e.path)
      refute Endpoint.ours?(first)
      {:ok, second} = Endpoint.open(e)
      refute Endpoint.ours?(first)
      File.write!(e.path <> ".lock", "of the second")
      Endpoint.close(first)
      assert Endpoint.ours?(second)
      assert reached?(second, e.path)
      assert File.read!(e.path <> ".lock") == "of the second"
      Endpoint.close(second)
    end

    # Endpoint.ours?/1 relies on it. Some file systems use a number again at once.
    test "a listening socket keeps the number of its file after the removal", %{endpoint: e} do
      {:ok, open} = Endpoint.open(e)
      File.rm!(e.path)

      for _ <- 1..500 do
        leave_socket(e.path)
        refute Endpoint.ours?(open)
        File.rm!(e.path)
      end

      :gen_tcp.close(open.listener)
    end
  end

  test "the socket is private and the only file", %{endpoint: e} do
    {:ok, open} = Endpoint.open(e)
    assert Bitwise.band(File.lstat!(e.path).mode, 0o777) == 0o600
    assert File.ls!(Path.dirname(e.path)) == [Path.basename(e.path)]
    Endpoint.close(open)
  end

  test "what a VM left that was killed before its socket was in place", %{endpoint: e} do
    dir = Path.dirname(e.path)
    leave_socket(Path.join(dir, ".0AB1CD"))
    {:ok, open} = Endpoint.open(e)
    assert Endpoint.ours?(open)
    Endpoint.close(open)
    assert File.ls!(dir) == [".0AB1CD"]
  end

  # 100 bytes are what the plugin allows, 103 what fits on macOS. The directory is
  # not the one of the test, whose path can be too long.
  test "long socket paths" do
    for length <- [100, 103] do
      dir = Expipe.RuntimeClient.runtime_dir()
      File.mkdir!(dir)
      on_exit(fn -> File.rm_rf!(dir) end)
      File.chmod!(dir, 0o700)
      path = Path.join(dir, String.duplicate("s", length - byte_size(dir) - 1))
      assert byte_size(path) == length
      assert {:ok, open} = Endpoint.open(Endpoint.new(path, File.stat!(dir).uid, false))
      assert reached?(open, path)
      Endpoint.close(open)
      assert File.ls!(dir) == []
    end
  end

  defp lines(log), do: log |> File.read!() |> String.split("\n", trim: true)

  # Several VMs that start for one socket at the same moment all write here:
  # one line that it serves the socket, the others that they give up.
  describe "the lifecycle log with several writers at once" do
    test "keeps every line whole when the file is new", %{endpoint: endpoint, log: log} do
      for _round <- 1..20 do
        File.rm(log)
        reasons = for n <- 1..40, do: :"reason_#{n}"

        reasons
        |> Enum.map(&Task.async(fn -> Endpoint.log(endpoint, :not_started, &1) end))
        |> Task.await_many()

        written = lines(log)
        assert length(written) == 40

        for line <- written do
          assert line =~ ~r/\A\S+Z os_pid=\d+ event=not_started reason=reason_\d+\z/
        end

        assert written |> Enum.map(&(&1 |> String.split("=") |> List.last())) |> Enum.sort() ==
                 reasons |> Enum.map(&to_string/1) |> Enum.sort()
      end
    end

    test "adds to the lines that are there", %{endpoint: endpoint, log: log} do
      Endpoint.log(endpoint, :started)

      1..40
      |> Enum.map(fn _ -> Task.async(fn -> Endpoint.log(endpoint, :not_started, :late) end) end)
      |> Task.await_many()

      assert [first | rest] = lines(log)
      assert first =~ ~r/event=started reason=none\z/
      assert length(rest) == 40
      assert Enum.all?(rest, &(&1 =~ ~r/event=not_started reason=late\z/))
    end
  end

  test "the log starts again once it is large, and stays private", %{endpoint: e, log: log} do
    File.write!(log, String.duplicate("x", 65_536))
    Endpoint.log(e, :started)
    assert [line] = lines(log)
    assert line =~ ~r/event=started reason=none\z/
    assert Bitwise.band(File.lstat!(log).mode, 0o777) == 0o600
  end

  @tag :tmp_dir
  test "a log that is not a regular file is replaced, not followed", %{
    endpoint: e,
    log: log,
    tmp_dir: tmp_dir
  } do
    target = Path.join(tmp_dir, "elsewhere")
    File.write!(target, "kept\n")
    File.ln_s!(target, log)
    Endpoint.log(e, :started)
    assert File.read!(target) == "kept\n"
    assert File.lstat!(log).type == :regular
    assert [_] = lines(log)
  end
end
