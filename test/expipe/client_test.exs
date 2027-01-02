defmodule Expipe.ClientTest do
  # The native client (client/expipe.c) against a scripted fake runtime in this
  # VM and fake launchers that count their calls. No expression is evaluated
  # here. The client is compiled for these tests with -Werror and, where the
  # compiler has it, _FORTIFY_SOURCE=3; the variable EXPIPE_TEST_CLIENT_CFLAGS
  # adds flags (make test-client-sanitize).
  use ExUnit.Case, async: false

  import Bitwise
  import Expipe.ProcessCase, only: [root: 0]

  @moduletag :native_client
  @moduletag timeout: 60_000

  @lost_before "expipe: resident runtime lost before the expression ran; input was consumed, not retried\n"
  @lost_unread "expipe: resident runtime lost before the expression ran; no input was consumed, not retried\n"
  @lost_after "expipe: resident runtime lost; the expression may have run, not retried\n"

  setup_all do
    dir = short_dir()
    on_exit(fn -> File.rm_rf!(dir) end)
    client = Path.join(dir, "expipe")
    small = Path.join(dir, "expipe-small")
    fortify = fortify_flags(dir)
    compile(client, fortify)
    compile(small, ["-DEXPIPE_MAX_PAYLOAD=8192" | fortify])
    %{client: client, small: small}
  end

  setup do
    dir = short_dir()
    on_exit(fn -> File.rm_rf!(dir) end)
    for sub <- ~w(rt libexec count work), do: File.mkdir!(Path.join(dir, sub))
    File.chmod!(Path.join(dir, "rt"), 0o700)
    ctx = %{dir: dir, socket: Path.join(dir, "rt/s.sock")}

    # Shows the arguments and that stdin is complete.
    launcher(ctx, "expipe-oneshot", ~S"""
    echo x >>"$COUNT/oneshot"
    printf 'one-shot'
    printf ' [%s]' "$@"
    printf ' '
    [ -n "${NO_CAT:-}" ] || cat
    exit "${ONESHOT_STATUS:-0}"
    """)

    launcher(ctx, "expipe-runtime", ~S"""
    echo "$*" >>"$COUNT/start"
    exit 1
    """)

    ctx
  end

  describe "a warm call" do
    test "sends directory, arguments and environment, relays stdin, stdout and stderr", ctx do
      test = self()

      runtime(ctx, fn s ->
        send(test, {:request, request(s)})
        reply(s, "A")
        send(test, {:input, read_input(s)})
        reply(s, "Oout ")
        reply(s, "O")
        reply(s, "Eerr\n")
        reply(s, "Oput\n")
        reply(s, <<"X", 0>>)
      end)

      args = ["|>", " String.upcase() ", "", "ä\n'\"$HOME"]

      # A small environment of its own: a failure must not print the real one.
      script = ~S"""
      printf 'a\nb' | env -i MARK='x=y
       z' EXPIPE_EBIN="$EXPIPE_EBIN" EMPTY= PATH=/usr/bin:/bin EXPIPE_SOCKET="$EXPIPE_SOCKET" "$C" "$@"
      """

      r = run(ctx, script, args)
      assert r == %{status: 0, out: "out put\n", err: "err\n"}

      assert_received {:request, request}
      assert request.version == 3
      # The file of the client: device, inode and the status change time in seconds and
      # nanoseconds. Then the directory of the compiled code, here that of EXPIPE_EBIN.
      own = File.stat!(ctx.client, time: :posix)
      code = File.stat!(Expipe.ProcessCase.ebin())

      assert [device, inode, seconds, _nanoseconds | rest] =
               request.build |> String.split("-") |> Enum.map(&String.to_integer(&1, 16))

      assert {device, inode, seconds} == {own.major_device, own.inode, own.ctime}
      assert rest == [code.major_device, code.inode]

      assert request.cwd == File.cd!(Path.join(ctx.dir, "work"), &File.cwd!/0)
      assert request.args == args

      assert Enum.sort(request.env) ==
               [
                 "EMPTY=",
                 "EXPIPE_EBIN=#{Expipe.ProcessCase.ebin()}",
                 "EXPIPE_SOCKET=#{ctx.socket}",
                 "MARK=x=y\n z",
                 "PATH=/usr/bin:/bin"
               ]

      assert_received {:input, "a\nb"}

      assert count(ctx, "oneshot") == 0
      assert count(ctx, "start") == 0
    end

    # A file system can give the number of a deleted file to a new one. A file that is
    # changed in place stands for that: the same number at another time.
    test "W24 the number of the client's file alone does not identify a build", ctx do
      test = self()

      runtime(ctx, fn s ->
        send(test, {:build, request(s).build})
        reply(s, "A")
        reply(s, <<"X", 0>>)
      end)

      client = Path.join(ctx.dir, "bin/expipe")
      File.mkdir!(Path.dirname(client))
      File.cp!(ctx.client, client)
      File.ln_s!(client, Path.join(ctx.dir, "bin/link"))
      # Its code is beside the launchers in `libexec`.
      File.ln_s!(Expipe.ProcessCase.ebin(), Path.join(ctx.dir, "ebin"))
      number = fn -> File.stat!(client).inode end

      build = fn name ->
        env = [
          {"C", Path.join([ctx.dir, "bin", name])},
          {"EXPIPE_EBIN", nil},
          {"EXPIPE_LIBEXEC", nil}
        ]

        assert run(ctx, ~S("$C" x), [], env: env) == %{status: 0, out: "", err: ""}
        assert_received {:build, build}
        build
      end

      {first, before} = {build.("expipe"), number.()}
      assert build.("expipe") == first
      assert build.("link") == first
      File.chmod!(client, 0o700)
      assert number.() == before
      refute build.("expipe") == first
    end

    # The client works out by itself which directory the two launchers would take. Here
    # the real launchers say it, through an `elixir` that only prints where it was started.
    test "W24 the build names the code that the launchers run", ctx do
      runtime(ctx, fn s ->
        build = request(s).build
        reply(s, "A")
        reply(s, ["O", build, "\n"])
        reply(s, <<"X", 0>>)
      end)

      tools = Path.join(ctx.dir, "tools")
      File.mkdir!(tools)
      File.write!(Path.join(tools, "elixir"), "#!/bin/sh\necho \"code $(pwd -P)\"\n")
      File.chmod!(Path.join(tools, "elixir"), 0o755)

      for name <- ~w(expipe-runtime expipe-oneshot),
          do: File.cp!(Path.join([root(), "libexec", name]), Path.join(tools, name))

      both = ~w(Runtime CLI)
      ebins = [nil, [], ["Runtime"], ["CLI"], both, :dangling, :closed, :directories]

      ways =
        [:installed, :absolute, :relative, :linked_launchers, :linked_directory] ++
          [:linked_bin, :linked_client, :dots]

      # Every state of the two directories, each in two of the ways to get there.
      states = for ebin <- ebins, built <- [nil, [], ["CLI"], both], do: {ebin, built}

      cases =
        for {{ebin, built}, i} <- Enum.with_index(states),
            way <- [:beside, Enum.at(ways, rem(i, length(ways)))],
            do: {ebin, built, way}

      # Code that nobody selects, where a path leads that is read as text only.
      decoy = fn dir ->
        File.mkdir_p!(Path.join(dir, "libexec"))

        for name <- ~w(expipe-runtime expipe-oneshot),
            do: File.ln!(Path.join(tools, name), Path.join([dir, "libexec", name]))

        code(Path.join(dir, "ebin"), both)
      end

      kinds =
        for {{ebin, built, way} = layout, i} <- Enum.with_index(cases) do
          dir = Path.join(ctx.dir, "l#{i}")
          base = if way == :installed, do: Path.join(dir, "lib/expipe"), else: dir
          for sub <- [Path.join(dir, "bin"), Path.join(base, "libexec")], do: File.mkdir_p!(sub)
          # Links, because macOS examines every new program when it is first started.
          File.ln!(ctx.client, Path.join(dir, "bin/expipe"))

          for name <- ~w(expipe-runtime expipe-oneshot),
              do: File.ln!(Path.join(tools, name), Path.join([base, "libexec", name]))

          code(Path.join(base, "ebin"), ebin)
          code(Path.join(base, "_build/prod/lib/expipe/ebin"), built)
          if rem(i, 2) == 0, do: File.write!(Path.join(base, "mix.exs"), "")

          libexec =
            case way do
              way when way in [:beside, :installed] ->
                nil

              :absolute ->
                Path.join(base, "libexec")

              :relative ->
                "../l#{i}/libexec"

              :linked_launchers ->
                File.mkdir!(Path.join(dir, "links"))

                for name <- ~w(expipe-runtime expipe-oneshot),
                    do: File.ln_s!("../libexec/#{name}", Path.join([dir, "links", name]))

                Path.join(dir, "links")

              :linked_directory ->
                File.ln_s!("../l#{i}/libexec", Path.join(dir, "link"))
                Path.join(dir, "link")

              # A link to `bin`, and one from which `..` leads back.
              :linked_bin ->
                decoy.(Path.join(dir, "decoy"))
                File.ln_s!("../bin", Path.join(dir, "decoy/bin"))
                nil

              :linked_client ->
                decoy.(Path.join(dir, "decoy"))
                File.mkdir!(Path.join(dir, "decoy/bin"))
                File.ln_s!("../../bin/expipe", Path.join(dir, "decoy/bin/expipe"))
                nil

              :dots ->
                decoy.(Path.join(dir, "decoy"))
                File.ln_s!("../bin", Path.join(dir, "decoy/link"))
                Path.join(dir, "decoy/link/../libexec")
            end

          client =
            if way in [:linked_bin, :linked_client], do: "decoy/bin/expipe", else: "bin/expipe"

          beside = if way == :linked_bin, do: Path.join(dir, "decoy/bin/../libexec")

          env = [
            {"C", Path.join(dir, client)},
            {"R", libexec || beside || Path.join(base, "libexec")},
            {"PATH", tools <> ":" <> System.get_env("PATH")},
            {"EXPIPE_LIBEXEC", libexec},
            {"EXPIPE_EBIN", nil}
          ]

          script = ~S"""
          for call in '"$R/expipe-runtime" start /nowhere' '"$R/expipe-oneshot" x' '"$C" x'; do
            eval "$call" </dev/null 2>/dev/null
            echo "status $?"
          done
          """

          %{out: out} = run(ctx, script, [], env: env)

          [warm, cold, call] =
            Regex.scan(~r/((?:code|[0-9a-f]+-).*\n)?status (\d+)\n/, out, capture: :all_but_first)

          File.chmod(Path.join(base, "ebin"), 0o700)
          refute out =~ "decoy"

          kind =
            case {warm, cold} do
              {["code " <> path, "0"], ^warm} ->
                stat = path |> String.trim_trailing("\n") |> File.stat!()
                assert [build, "0"] = call
                numbers = build |> String.trim() |> String.split("-") |> Enum.drop(4)
                numbers = for n <- numbers, do: String.to_integer(n, 16)
                assert {layout, numbers} == {layout, [stat.major_device, stat.inode]}
                :warm

              _ ->
                assert {layout, call} == {layout, cold}
                if match?({[_, "0"], [_, "0"]}, {warm, cold}), do: :differ, else: :fails
            end

          {{ebin, built}, way, kind}
        end

      assert kinds |> Enum.map(&elem(&1, 2)) |> Enum.uniq() |> Enum.sort() == [
               :differ,
               :fails,
               :warm
             ]

      # The way must not matter.
      for {state, results} <- Enum.group_by(kinds, &elem(&1, 0)),
          do: assert([{_, _, kind}, {_, _, kind}] = results, inspect({state, results}))
    end

    defp code(_dir, nil), do: :ok
    defp code(dir, :dangling), do: File.ln_s!("nowhere", dir)

    defp code(dir, :closed) do
      code(dir, ~w(Runtime CLI))
      File.chmod!(dir, 0)
    end

    defp code(dir, :directories),
      do:
        for(
          name <- ~w(Runtime CLI),
          do: File.mkdir_p!(Path.join(dir, "Elixir.Expipe.#{name}.beam"))
        )

    defp code(dir, modules) do
      File.mkdir_p!(dir)
      for name <- modules, do: File.write!(Path.join(dir, "Elixir.Expipe.#{name}.beam"), "")
    end

    test "passes the exit status through", ctx do
      runtime(ctx, fn s ->
        [status] = request(s).args
        reply(s, "A")
        read_input(s)
        reply(s, <<"X", String.to_integer(status)>>)
      end)

      for status <- [0, 1, 2, 69, 127, 141, 255] do
        assert run(ctx, ~S("$C" "$1" </dev/null), ["#{status}"]) ==
                 %{status: status, out: "", err: ""}
      end

      assert count(ctx, "oneshot") == 0
    end

    test "is used with EXPIPE_ONESHOT empty or 0 and from the session's own shell", ctx do
      runtime(ctx, &echo/1)

      for prefix <- [
            "EXPIPE_ONESHOT=",
            "EXPIPE_ONESHOT=0",
            "EXPIPE_SESSION_PID=$$",
            "EXPIPE_DEBUG=1"
          ] do
        assert run(ctx, ~s(printf abc | #{prefix} "$C" x)) == %{status: 0, out: "abc", err: ""}
      end

      assert count(ctx, "oneshot") == 0
    end

    test "moves several MiB in both directions at the same time", ctx do
      # The runtime echoes every chunk before it has seen the end of input.
      runtime(ctx, fn s ->
        request(s)
        reply(s, "A")
        reply(s, "R")
        relay_back(s)
        reply(s, <<"X", 0>>)
      end)

      data = :binary.copy(:binary.list_to_bin(Enum.to_list(0..255)), 32 * 1024)
      File.write!(Path.join(ctx.dir, "work/in"), data)
      assert %{status: 0, err: "", out: out} = run(ctx, ~S(cat in | "$C" x | cat))
      assert out == data
      assert %{status: 0, err: "", out: out} = run(ctx, ~S("$C" x <in))
      assert out == data
    end

    test "writes frames of the maximum size, after a large input", ctx do
      runtime(ctx, fn s ->
        request(s)
        reply(s, "A")
        size = byte_size(read_input(s))
        for i <- 1..6, do: reply(s, ["O", :binary.copy(<<i>>, 1024 * 1024)])
        reply(s, "E#{size}")
        reply(s, <<"X", 3>>)
      end)

      assert %{status: 3, err: "5000000", out: out} =
               run(ctx, ~S(head -c 5000000 /dev/zero | "$C" x))

      assert out == for(i <- 1..6, into: "", do: :binary.copy(<<i>>, 1024 * 1024))
    end

    test "ends on X although stdin is open: silent, busy and unread producers", ctx do
      # The runtime does not read any input.
      runtime(ctx, fn s ->
        request(s)
        reply(s, "A")
        reply(s, "Ohelp\n")
        reply(s, <<"X", 2>>)
        :gen_tcp.recv(s, 0, 5_000)
      end)

      File.write!(Path.join(ctx.dir, "work/big"), :binary.copy("x", 4_000_000))

      for script <- [
            ~S(mkfifo f; sleep 5 >f & "$C" x <f; st=$?; kill $!; exit $st),
            ~S(yes 2>/dev/null | "$C" x),
            ~S("$C" x <big)
          ] do
        {time, r} = :timer.tc(fn -> run(ctx, script) end)
        assert r == %{status: 2, out: "help\n", err: ""}, script
        assert time < 3_000_000, script
      end

      assert count(ctx, "oneshot") == 0
    end

    test "W17 the input ends with the writers of a named pipe", ctx do
      runtime(ctx, &echo/1)

      # The last one: a pipe without a name.
      for script <- [
            ~S(mkfifo f; printf abc >f & "$C" x <f),
            ~S(rm f; mkfifo f; { exec 3>f; printf abc >&3; sleep 0.3; } & "$C" x <f),
            ~S({ printf a; sleep 0.3; printf bc; } | "$C" x)
          ] do
        # A client that hangs ends with its runtime, so nothing waits for it here.
        limited = """
        { { #{script}; } >out 2>&1; : >done; } >/dev/null 2>&1 &
        n=0; until [ -e done ] || [ $n -ge 100 ]; do n=$((n + 1)); sleep 0.05; done
        cat out; rm done || echo hangs
        """

        assert run(ctx, limited) == %{status: 0, out: "abc", err: ""}, script
      end
    end

    test "is not started twice for slow input", ctx do
      runtime(ctx, &echo/1)

      assert run(ctx, ~S({ printf a; sleep 2.3; printf b; } | "$C" x)) ==
               %{status: 0, out: "ab", err: ""}
    end
  end

  # What the client has not read of a shared descriptor shows after it: `cat`
  # goes on at the offset that the client has left. The fake runtime waits for
  # events, never for time.
  describe "W17 standard input is read only when the runtime wants it" do
    setup ctx do
      File.write!(Path.join(ctx.dir, "work/in"), "data")
      :ok
    end

    test "W17 a runtime that never asks: a file, a pipe and a silent producer are left alone",
         ctx do
      runtime(ctx, fn s ->
        request(s)
        reply(s, "A")
        reply(s, "Oprobe")
        # Once this is written, the client has polled its descriptors.
        wait_for(fn -> File.read(Path.join(ctx.dir, "work/out")) == {:ok, "probe"} end)
        reply(s, <<"X", 2>>)
      end)

      for script <- [
            ~S({ "$C" x >out; echo "$?"; cat; } <in),
            ~S(cat in | { "$C" x >out; echo "$?"; cat; }),
            # The script itself holds the other end, so that no process is left.
            ~S(mkfifo f; exec 3<>f; "$C" x <&3 >out; echo "$?"; echo data >&3; read -r l <&3; printf %s "$l")
          ] do
        File.rm(Path.join(ctx.dir, "work/out"))
        assert run(ctx, script) == %{status: 0, out: "2\ndata", err: ""}, script
      end

      assert count(ctx, "oneshot") == 0
    end

    test "W17 a terminal response behind output comes before the next read", ctx do
      runtime(ctx, fn s ->
        [wanted] = request(s).args
        :inet.setopts(s, packet: 0)
        wanted = if wanted == "wanted", do: frame("R"), else: ""
        # One write, so that all of it is there when the client looks.
        :gen_tcp.send(s, [frame("A"), wanted, frame("Oout\n"), frame(<<"X", 0>>)])
        :gen_tcp.recv(s, 0, 10_000)
      end)

      for wanted <- ["not wanted", "wanted"], _ <- 1..20 do
        assert run(ctx, ~S({ "$C" "$1"; cat; } <in), [wanted]) ==
                 %{status: 0, out: "out\ndata", err: ""}
      end
    end

    test "W17 input and a terminal response that arrive together: the response wins", ctx do
      runtime(ctx, fn s ->
        [pid] = request(s).args
        reply(s, "A")
        reply(s, "R")
        reply(s, "Oready\n")
        # The client is stopped while both arrive, X first.
        wait_for(fn -> File.read(Path.join(ctx.dir, "work/out")) == {:ok, "ready\n"} end)
        {_, 0} = System.cmd("kill", ["-STOP", pid])
        reply(s, <<"X", 0>>)
        {_, 0} = System.cmd("/bin/sh", ["-c", "echo data >f"], cd: Path.join(ctx.dir, "work"))
        {_, 0} = System.cmd("kill", ["-CONT", pid])
        :gen_tcp.recv(s, 0, 10_000)
      end)

      # Consumed input would leave only the end mark.
      script = ~S"""
      rm -f f out; mkfifo f; exec 3<>f
      sh -c 'exec "$C" $$' <&3 >out; echo "$?"
      echo end >&3; read -r l <&3; echo "$l"
      """

      for _ <- 1..20, do: assert(run(ctx, script) == %{status: 0, out: "0\ndata\n", err: ""})
    end

    test "W17 a terminal response in the middle of a large input ends the reading", ctx do
      size = 8 * 1024 * 1024
      File.write!(Path.join(ctx.dir, "work/big"), :binary.copy("x", size))
      test = self()

      runtime(ctx, fn s ->
        request(s)
        reply(s, "A")
        reply(s, "R")
        first = for _ <- 1..3, do: byte_size(receive_frame(s)) - 1
        reply(s, <<"X", 2>>)
        send(test, {:received, Enum.sum(first) + drain(s, 0)})
      end)

      %{status: 0, err: "", out: out} = run(ctx, ~S({ "$C" x; echo "$?"; cat | wc -c; } <big))
      assert ["2", left] = String.split(out)
      assert_receive {:received, received}, 5_000
      # At most one chunk was read that did not reach the runtime. How much the
      # client had sent when X arrived is not fixed.
      assert (size - String.to_integer(left) - received) in 0..65_536
    end

    test "W17 a complete input is relayed once, and the descriptor is at its end", ctx do
      runtime(ctx, &echo/1)

      assert run(ctx, ~S({ "$C" x; echo "|$?|"; cat; "$C" x; } <in)) ==
               %{status: 0, out: "data|0|\n", err: ""}
    end

    test "W17 a wrong or repeated request for input counts as a lost runtime", ctx do
      runtime(ctx, fn s ->
        [frames] = request(s).args
        reply(s, "A")
        if frames == "payload", do: reply(s, "Rx"), else: reply(s, "R") && reply(s, "R")
        :gen_tcp.recv(s, 0, 10_000)
      end)

      # Nothing arrives on stdin, so the end of the input is not sent.
      for frames <- ["payload", "twice"] do
        assert run(ctx, ~S(mkfifo f 2>/dev/null; exec 3<>f; "$C" "$1" <&3), [frames]) ==
                 %{status: 69, out: "", err: @lost_unread}
      end

      assert count(ctx, "oneshot") == 0
    end
  end

  describe "one-shot instead of the runtime" do
    test "the conditions that rule the runtime out", ctx do
      test = self()
      runtime(ctx, fn _ -> send(test, :connected) end)
      long = "/tmp/" <> String.duplicate("x", 120)

      for {script, reason} <- [
            {~S(printf abc | EXPIPE_ONESHOT=1 "$C" 'a b' ''), "EXPIPE_ONESHOT is set"},
            {~S(printf abc | "$C" --one-shot 'a b' ''), "--one-shot was given"},
            {~S(printf abc | EXPIPE_SOCKET= "$C" 'a b' ''), "EXPIPE_SOCKET is not set"},
            {~S(unset EXPIPE_SOCKET; printf abc | "$C" 'a b' ''), "EXPIPE_SOCKET is not set"},
            {~S(cd ..; printf abc | EXPIPE_SOCKET=rt/s.sock "$C" 'a b' ''),
             "EXPIPE_SOCKET is not an absolute path"},
            {~s(printf abc | EXPIPE_SOCKET=#{long} "$C" 'a b' ''),
             "EXPIPE_SOCKET is too long for a socket address"},
            {~S(printf abc | EXPIPE_SESSION_PID=1 "$C" 'a b' ''),
             "not started by the interactive shell of the session"},
            {~S(printf abc | EXPIPE_SESSION_PID= "$C" 'a b' ''),
             "not started by the interactive shell of the session"},
            # A child of the session's shell, but not a direct one.
            {~S(export EXPIPE_SESSION_PID=$$; printf abc | sh -c '"$C" "$@"; exit $?' sh 'a b' ''),
             "not started by the interactive shell of the session"},
            {~S(mkdir gone; cd gone; rmdir ../gone; printf abc | "$C" 'a b' ''),
             "the working directory has no path"}
          ] do
        before = count(ctx, "oneshot")

        # A shell started in a deleted directory adds its own warning.
        assert %{status: 0, out: "one-shot [a b] [] abc", err: err} =
                 run(ctx, script, [], env: [{"EXPIPE_DEBUG", "1"}])

        assert String.starts_with?(err, "expipe: one-shot: #{reason}\n"), script
        assert count(ctx, "oneshot") == before + 1

        assert %{status: 0, out: "one-shot [a b] [] abc", err: err} = run(ctx, script)
        refute err =~ "expipe: ", script
      end

      refute_received :connected
      assert count(ctx, "start") == 0
    end

    test "closed descriptors and a directory on stdin are left to the launcher", ctx do
      test = self()
      runtime(ctx, fn _ -> send(test, :connected) end)

      for {redirect, n} <- Enum.with_index(["<&-", ">&-", "2>&-", "</"], 1) do
        # What the launcher does then is its own business; it must run.
        run(ctx, ~s("$C" x #{redirect}), [], env: [{"NO_CAT", "1"}])
        assert count(ctx, "oneshot") == n, redirect
      end

      refute_received :connected
    end

    test "a request that does not fit into one frame", ctx do
      runtime(ctx, &echo/1)
      opts = [env: [{"C", ctx.small}, {"EXPIPE_DEBUG", "1"}, {"PATH", "/usr/bin:/bin"}]]
      big = String.duplicate("x", 8192)

      assert %{status: 0, out: "one-shot [" <> _, err: err} =
               run(
                 ctx,
                 ~S(env -i PATH="$PATH" C="$C" COUNT="$COUNT" EXPIPE_SOCKET="$EXPIPE_SOCKET" EXPIPE_EBIN="$EXPIPE_EBIN" \
                     EXPIPE_LIBEXEC="$EXPIPE_LIBEXEC" EXPIPE_DEBUG=1 "$C" "$1" </dev/null),
                 [big],
                 opts
               )

      assert err ==
               "expipe: one-shot: the arguments and the environment do not fit into one frame\n"

      assert %{status: 0, out: "abc", err: ""} =
               run(
                 ctx,
                 ~S(printf abc | env -i PATH="$PATH" EXPIPE_SOCKET="$EXPIPE_SOCKET" EXPIPE_EBIN="$EXPIPE_EBIN" "$C" "$1"),
                 [String.duplicate("x", 7000)],
                 opts
               )
    end

    test "exit status, arguments and signal dispositions reach the launcher", ctx do
      launcher(ctx, "expipe-oneshot", ~S"""
      { yes 2>/dev/null; echo "$?" >"$COUNT/yes"; } | head -n 1 >/dev/null
      exit 7
      """)

      # The connection fails after the client has started to ignore SIGPIPE.
      runtime(ctx, fn _ -> :ok end)
      direct = run(ctx, ~S("$EXPIPE_LIBEXEC/expipe-oneshot"; cat "$COUNT/yes"))
      assert run(ctx, ~S("$C" x </dev/null)).status == 7
      assert File.read!(Path.join(ctx.dir, "count/yes")) == direct.out
    end

    test "a missing one-shot launcher is reported with status 127", ctx do
      File.rm!(Path.join(ctx.dir, "libexec/expipe-oneshot"))

      assert %{status: 127, out: "", err: "expipe: cannot find the launcher" <> _} =
               run(ctx, ~S("$C" --one-shot x </dev/null))
    end
  end

  describe "unsafe runtime directories and sockets are not used" do
    test "mode, symlink, other owner, other file types", ctx do
      rt = Path.join(ctx.dir, "rt")
      runtime(ctx, &echo/1)
      File.ln_s!(rt, Path.join(ctx.dir, "link"))
      File.write!(Path.join(ctx.dir, "file"), "")
      File.write!(Path.join(rt, "plain"), "")
      File.ln_s!(ctx.socket, Path.join(rt, "socket-link"))

      cases = [
        {"link/s.sock", "the runtime directory is not a directory"},
        {"file/s.sock", "the runtime directory is not a directory"},
        {"rt/plain", "the runtime socket is not a socket of this user"},
        {"rt/socket-link", "the runtime socket is not a socket of this user"}
      ]

      for {path, reason} <- cases do
        refused(ctx, Path.join(ctx.dir, path), reason)
      end

      for mode <- [0o750, 0o705, 0o701, 0o777] do
        File.chmod!(rt, mode)
        refused(ctx, ctx.socket, "the runtime directory is open to other users")
      end

      # The root directory belongs to root (and is open to others).
      refused(ctx, "/s.sock", "the runtime directory")
      assert count(ctx, "start") == 0

      File.chmod!(rt, 0o700)
      assert %{out: "abc"} = run(ctx, ~S(printf abc | "$C" x))
    end

    defp refused(ctx, socket, reason) do
      assert %{status: 0, out: "one-shot [x] abc", err: err} =
               run(ctx, ~S(printf abc | "$C" x), [],
                 env: [{"EXPIPE_SOCKET", socket}, {"EXPIPE_DEBUG", "1"}]
               )

      assert err =~ reason

      assert %{status: 1, err: err} =
               run(ctx, ~S("$C" --runtime start), [], env: [{"EXPIPE_SOCKET", socket}])

      assert err =~ reason
    end
  end

  describe "the runtime fails before it accepts" do
    test "N: silent one-shot with the whole input", ctx do
      runtime(ctx, fn s ->
        [_, code] = request(s).args
        reply(s, <<"N", String.to_integer(code), "no\e[1m thanks\n">>)
      end)

      for {code, n} <- Enum.with_index(2..7, 1) do
        script = ~S(printf abc | "$C" x "$1")

        assert run(ctx, script, ["#{code}"]) ==
                 %{status: 0, out: "one-shot [x] [#{code}] abc", err: ""}

        assert run(ctx, script, ["#{code}"], env: [{"EXPIPE_DEBUG", "1"}]).err ==
                 "expipe: one-shot: the runtime refused the request (code #{code}): no [1m thanks \n"

        assert count(ctx, "oneshot") == 2 * n
      end

      assert count(ctx, "start") == 0
    end

    test "N code 1: one-shot, and the outdated runtime is told to stop", ctx do
      test = self()

      runtime(ctx, fn s ->
        case receive_frame(s) do
          "Q" <> _ ->
            reply(s, <<"N", 1, "supported: 9">>)

          frame ->
            send(test, {:next, frame})
            reply(s, "Istopping=1\n")
        end
      end)

      assert run(ctx, ~S(printf abc | "$C" x), [], env: [{"EXPIPE_DEBUG", "1"}]) == %{
               status: 0,
               out: "one-shot [x] abc",
               err: "expipe: one-shot: the runtime refused the request (code 1): supported: 9\n"
             }

      assert_received {:next, <<"UXP", 3::16>>}
      assert count(ctx, "oneshot") == 1
    end

    # T could end a request that waits for a file, and a runtime of the client's own
    # version was started by another call since.
    test "N code 1: a runtime that is evaluating or already replaced is not told to stop", ctx do
      test = self()

      runtime(ctx, fn s ->
        case receive_frame(s) do
          "Q" <> _ ->
            reply(s, <<"N", 1, "supported: 9">>)

          <<type, _::binary>> ->
            send(test, {:next, <<type>>})
            reply(s, "I" <> File.read!(Path.join(ctx.dir, "work/info")))
        end
      end)

      for {info, asked} <- [
            {"protocol=9\nbusy=1\n", ["S"]},
            {"protocol=3\nbusy=0\n", ["S"]},
            {"protocol=9\nbusy=0\nmax_atoms=1\n", ["S", "U"]},
            {"", ["S", "U"]}
          ] do
        File.write!(Path.join(ctx.dir, "work/info"), info)

        assert run(ctx, ~S(printf abc | "$C" x)) ==
                 %{status: 0, out: "one-shot [x] abc", err: ""}

        for type <- asked, do: assert_received({:next, ^type})
        refute_received {:next, _}
      end
    end

    test "a closed connection, malformed and unexpected replies", ctx do
      runtime(ctx, fn s ->
        [_, kind] = request(s).args
        :inet.setopts(s, packet: 0)

        case kind do
          "close" -> :ok
          "partial" -> :gen_tcp.send(s, <<0, 0>>)
          "empty" -> :gen_tcp.send(s, <<0::32, "A">>)
          "huge" -> :gen_tcp.send(s, <<0xFFFFFFFF::32, "A">>)
          "long" -> :gen_tcp.send(s, <<2::32, "A", 0>>)
          "other" -> :gen_tcp.send(s, <<2::32, "X", 0>>)
          "refused" -> :gen_tcp.send(s, <<1::32, "N">>)
        end
      end)

      for {kind, n} <- Enum.with_index(~w(close partial empty huge long other refused), 1) do
        assert run(ctx, ~S(printf abc | "$C" x "$1"), [kind]) ==
                 %{status: 0, out: "one-shot [x] [#{kind}] abc", err: ""}

        assert count(ctx, "oneshot") == n
      end
    end

    test "no answer within 2 seconds", ctx do
      test = self()

      runtime(ctx, fn s ->
        request(s)
        # Nothing of stdin arrives before A, and then the connection ends.
        send(test, {:then, :gen_tcp.recv(s, 0, 10_000)})
      end)

      {time, r} =
        :timer.tc(fn -> run(ctx, ~S(printf abc | "$C" x), [], env: [{"EXPIPE_DEBUG", "1"}]) end)

      assert r.out == "one-shot [x] abc"
      assert r.err == "expipe: one-shot: the runtime did not answer in time\n"
      assert time in 1_900_000..5_000_000
      assert_receive {:then, {:error, :closed}}, 1_000
    end
  end

  describe "the runtime is lost after it accepted" do
    test "before the end of input: status 69, no second try", ctx do
      runtime(ctx, fn s ->
        request(s)
        reply(s, "A")
        reply(s, "R")
        "D" <> _ = receive_frame(s)
      end)

      script = ~S({ echo x >>"$COUNT/producer"; printf abc; sleep 1; } | "$C" x)
      assert run(ctx, script) == %{status: 69, out: "", err: @lost_before}
      assert count(ctx, "producer") == 1
      assert count(ctx, "oneshot") == 0
      assert count(ctx, "start") == 0
    end

    test "before it asked for input: status 69, stdin untouched and the message says so", ctx do
      runtime(ctx, fn s ->
        request(s)
        reply(s, "A")
      end)

      File.write!(Path.join(ctx.dir, "work/in"), "data")

      for script <- [
            ~S({ "$C" x; echo "$?"; cat; } <in),
            ~S(cat in | { "$C" x; echo "$?"; cat; })
          ] do
        assert run(ctx, script) == %{status: 0, out: "69\ndata", err: @lost_unread}
      end

      assert count(ctx, "oneshot") == 0
      assert count(ctx, "start") == 0
    end

    test "after it took a part of the input: status 69, and the message says so", ctx do
      runtime(ctx, fn s ->
        request(s)
        reply(s, "A")
        reply(s, "R")
        "Dabc" = receive_frame(s)
      end)

      # The script holds the other end, so the input does not end.
      script = ~S"""
      mkfifo f; exec 3<>f; printf abc >&3
      "$C" x <&3; echo "$?"
      echo rest >&3; read -r l <&3; echo "$l"
      """

      assert run(ctx, script) == %{status: 0, out: "69\nrest\n", err: @lost_before}
      assert count(ctx, "oneshot") == 0
    end

    test "after an observed side effect: status 69, no second try", ctx do
      runtime(ctx, fn s ->
        request(s)
        reply(s, "A")
        "abc" = read_input(s)
        bump(ctx, "effect")
        reply(s, "Opartial")
      end)

      script = ~S({ echo x >>"$COUNT/producer"; printf abc; } | "$C" x)
      assert run(ctx, script) == %{status: 69, out: "partial", err: @lost_after}
      assert count(ctx, "effect") == 1
      assert count(ctx, "producer") == 1
      assert count(ctx, "oneshot") == 0
      assert count(ctx, "start") == 0
    end

    test "protocol errors count as a lost runtime", ctx do
      frames = [
        <<0::32, "O">>,
        <<0xFFFFFFFF::32, "O">>,
        <<1::32, "X">>,
        <<3::32, "X", 0, 0>>,
        <<1::32, "A">>,
        <<2::32, "N", 2>>,
        <<10::32, "Oabc">>,
        <<1::32, "R">>
      ]

      runtime(ctx, fn s ->
        [index] = request(s).args
        reply(s, "A")
        read_input(s)
        :inet.setopts(s, packet: 0)
        :gen_tcp.send(s, Enum.at(frames, String.to_integer(index)))
      end)

      for i <- 0..(length(frames) - 1) do
        assert %{status: 69, err: @lost_after} = run(ctx, ~S("$C" "$1" </dev/null), ["#{i}"])
      end

      assert count(ctx, "oneshot") == 0
    end
  end

  describe "standard descriptors after A" do
    test "a closed reader of stdout: status 141, and the runtime sees the disconnect", ctx do
      test = self()

      runtime(ctx, fn s ->
        request(s)
        reply(s, "A")
        read_input(s)
        send(test, {:sent, flood(s)})
      end)

      script = ~S({ "$C" x </dev/null; echo "$?" >st; } | head -c 1; cat st)
      assert run(ctx, script) == %{status: 0, out: "x141\n", err: ""}
      assert_receive {:sent, {:error, _}}, 2_000
      assert count(ctx, "oneshot") == 0
    end

    test "an unreadable stdin and an unwritable stdout: status 1", ctx do
      test = self()

      runtime(ctx, fn s ->
        request(s)
        reply(s, "A")
        reply(s, "R")
        reply(s, "Oabc")
        send(test, {:frame, :gen_tcp.recv(s, 0, 5_000)})
      end)

      assert %{status: 1, err: "expipe: cannot read standard input: " <> _} =
               run(ctx, ~S("$C" x 0>wo))

      assert_receive {:frame, {:error, :closed}}, 2_000

      File.write!(Path.join(ctx.dir, "work/ro"), "")

      assert run(ctx, ~S(sleep 1 | "$C" x 1<ro)) ==
               %{status: 1, out: "", err: "expipe: cannot write to standard output\n"}

      assert count(ctx, "oneshot") == 0
    end

    test "SIGINT and SIGTERM end the client; the runtime sees the disconnect", ctx do
      test = self()

      runtime(ctx, fn s ->
        request(s)
        reply(s, "A")
        read_input(s)
        send(test, :running)
        send(test, {:then, :gen_tcp.recv(s, 0, 10_000)})
      end)

      for {signal, status} <- [{"INT", 130}, {"TERM", 143}] do
        port =
          Port.open({:spawn_executable, "/bin/sh"}, [
            :binary,
            :exit_status,
            :stderr_to_stdout,
            args: ["-c", ~S(exec "$C" x </dev/null)],
            env: for({k, v} <- env(ctx), do: {~c"#{k}", ~c"#{v}"})
          ])

        {:os_pid, pid} = Port.info(port, :os_pid)
        assert_receive :running, 5_000
        {_, 0} = System.cmd("/bin/sh", ["-c", "kill -#{signal} #{pid}"])
        assert_receive {^port, {:exit_status, ^status}}, 2_000
        assert_receive {:then, {:error, :closed}}, 2_000
        refute_received {^port, {:data, _}}
      end
    end
  end

  describe "lazy start" do
    test "starts the runtime once, detached from the pipeline, and uses it", ctx do
      File.rmdir!(Path.join(ctx.dir, "rt"))

      launcher(ctx, "expipe-runtime", ~S"""
      for fd in 0 1 2; do [ -c /dev/fd/$fd ] || echo "$fd" >>"$COUNT/leak"; done
      for fd in 3 4 5 6 7 8 9; do
        if { true >&"$fd"; } 2>/dev/null; then echo "$fd" >>"$COUNT/leak"; fi
      done
      echo "$*" >>"$COUNT/start"
      """)

      runtime_after_start(ctx, &echo/1)

      for _ <- 1..2 do
        assert run(ctx, ~S(printf abc | "$C" x 3>three 7>seven | cat)) ==
                 %{status: 0, out: "abc", err: ""}
      end

      assert File.read!(Path.join(ctx.dir, "count/start")) == "start #{ctx.socket}\n"
      assert count(ctx, "leak") == 0
      assert count(ctx, "oneshot") == 0
      assert mode(Path.join(ctx.dir, "rt")) == 0o700
      assert mode(ctx.socket <> ".lock") == 0o600
    end

    test "concurrent first calls start one runtime", ctx do
      launcher(ctx, "expipe-runtime", ~S(echo "$*" >>"$COUNT/start"))
      runtime_after_start(ctx, &echo/1, 300)

      script = ~S"""
      for i in 1 2 3 4 5 6 7 8; do printf "$i" | "$C" x >"out$i" 2>"err$i" & done
      wait
      cat out* err*
      """

      assert run(ctx, script) == %{status: 0, out: "12345678", err: ""}
      assert count(ctx, "start") == 1
      assert count(ctx, "oneshot") == 0
    end

    test "replaces a stale socket", ctx do
      stale_socket(ctx)
      launcher(ctx, "expipe-runtime", ~S([ -e "$2" ] && echo x >>"$COUNT/stale"
        echo x >>"$COUNT/start"))
      runtime_after_start(ctx, &echo/1)
      assert run(ctx, ~S(printf abc | "$C" x)) == %{status: 0, out: "abc", err: ""}
      assert count(ctx, "start") == 1
      assert count(ctx, "stale") == 0
    end

    test "a failing or missing runtime launcher: one-shot at once", ctx do
      script = ~S(printf abc | "$C" x)
      debug = [env: [{"EXPIPE_DEBUG", "1"}]]

      {time, r} = :timer.tc(fn -> run(ctx, script) end)
      assert r == %{status: 0, out: "one-shot [x] abc", err: ""}
      assert time < 3_000_000
      assert count(ctx, "start") == 1
      File.rm!(ctx.socket <> ".nostart")
      assert run(ctx, script, [], debug).err =~ "the runtime launcher failed"
      File.rm!(ctx.socket <> ".nostart")

      File.rm!(Path.join(ctx.dir, "libexec/expipe-runtime"))
      assert run(ctx, script) == %{status: 0, out: "one-shot [x] abc", err: ""}
      File.rm!(ctx.socket <> ".nostart")
      assert run(ctx, script, [], debug).err =~ "cannot find the launcher expipe-runtime"
    end

    test "a runtime that does not come up: one-shot after EXPIPE_START_TIMEOUT", ctx do
      launcher(ctx, "expipe-runtime", ~S(echo x >>"$COUNT/start"))
      opts = [env: [{"EXPIPE_START_TIMEOUT", "1"}, {"EXPIPE_DEBUG", "1"}]]
      {time, r} = :timer.tc(fn -> run(ctx, ~S(printf abc | "$C" x), [], opts) end)
      assert r.out == "one-shot [x] abc"
      assert r.err == "expipe: one-shot: the runtime did not start in time\n"
      assert time in 900_000..4_000_000
      assert count(ctx, "start") == 1
    end

    test "after a failed start, calls do not try again for 60 seconds", ctx do
      launcher(ctx, "expipe-runtime", ~S(echo x >>"$COUNT/start"))
      marker = ctx.socket <> ".nostart"
      script = ~S(printf abc | "$C" x)
      opts = [env: [{"EXPIPE_START_TIMEOUT", "1"}, {"EXPIPE_DEBUG", "1"}]]

      assert run(ctx, script, [], opts).err =~ "did not start in time"
      assert %{type: :regular, size: 0} = File.lstat!(marker)
      assert mode(marker) == 0o600

      {time, r} = :timer.tc(fn -> run(ctx, script, [], opts) end)

      assert r == %{
               status: 0,
               out: "one-shot [x] abc",
               err: "expipe: one-shot: a start of the runtime failed less than 60 seconds ago\n"
             }

      assert time < 900_000
      assert run(ctx, script) == %{status: 0, out: "one-shot [x] abc", err: ""}
      assert count(ctx, "start") == 1

      # Not before 60 seconds are over, then again; a second failure counts
      # from its own time.
      File.touch!(marker, System.os_time(:second) - 50)
      assert run(ctx, script, [], opts).err =~ "less than 60 seconds ago"
      assert count(ctx, "start") == 1
      File.touch!(marker, System.os_time(:second) - 61)
      assert run(ctx, script, [], opts).err =~ "did not start in time"
      assert count(ctx, "start") == 2
      assert run(ctx, script, [], opts).err =~ "less than 60 seconds ago"

      # A time in the future (the clock was set back) does not block.
      File.touch!(marker, System.os_time(:second) + 3_600)
      assert run(ctx, script, [], opts).err =~ "did not start in time"
      assert count(ctx, "start") == 3
    end

    test "a successful start, --runtime start and --runtime stop end the cooldown", ctx do
      marker = ctx.socket <> ".nostart"
      call = ~S(printf abc | "$C" x)
      assert run(ctx, call).out == "one-shot [x] abc"
      assert File.exists?(marker)
      assert run(ctx, ~S("$C" --runtime stop)) == %{status: 0, out: "", err: ""}
      assert File.ls!(Path.join(ctx.dir, "rt")) == []

      # `start` tries in any case. If it fails, the cooldown begins again.
      assert run(ctx, call).out == "one-shot [x] abc"
      assert count(ctx, "start") == 2
      assert run(ctx, ~S("$C" --runtime start)).status == 1
      assert count(ctx, "start") == 3
      assert File.exists?(marker)
      File.touch!(marker, System.os_time(:second) - 61)

      File.rm!(Path.join(ctx.dir, "count/start"))
      launcher(ctx, "expipe-runtime", ~S(echo x >>"$COUNT/start"))

      runtime_after_start(ctx, fn s ->
        # `--runtime start` asks whether the runtime would take a call.
        case receive_frame(s) do
          "S" <> _ ->
            reply(s, "Iprotocol=3\n")

          "Q" <> _ ->
            reply(s, "A")
            reply(s, ["O", read_input(s)])
            reply(s, <<"X", 0>>)
        end
      end)

      assert run(ctx, call) == %{status: 0, out: "abc", err: ""}
      refute File.exists?(marker)

      File.write!(marker, "")
      assert run(ctx, ~S("$C" --runtime start)).status == 0
      refute File.exists?(marker)
    end

    test "calls that waited for a failed start do not start again themselves", ctx do
      launcher(ctx, "expipe-runtime", ~S"""
      echo x >>"$COUNT/start"
      sleep 0.5
      exit 1
      """)

      script = ~S"""
      for i in 1 2 3 4; do printf "$i" | "$C" x >"out$i" & done
      wait
      cat out*
      """

      assert run(ctx, script).out == for(i <- 1..4, into: "", do: "one-shot [x] #{i}")
      assert count(ctx, "start") == 1
    end

    test "a held lock is waited for, but not forever", ctx do
      # The second call waits for the lock of the first until its own timeout.
      launcher(ctx, "expipe-runtime", ~S(echo x >>"$COUNT/start"))

      script = ~S"""
      printf a | EXPIPE_START_TIMEOUT=2 "$C" x >first &
      while [ ! -s "$COUNT/start" ]; do sleep 0.05; done
      printf b | EXPIPE_START_TIMEOUT=1 EXPIPE_DEBUG=1 "$C" x
      wait
      """

      assert run(ctx, script) == %{
               status: 0,
               out: "one-shot [x] b",
               err: "expipe: one-shot: another call is still starting the runtime\n"
             }

      assert count(ctx, "start") == 1
    end
  end

  describe "--runtime" do
    test "status prints the info block, whatever the calling process is", ctx do
      runtime(ctx, fn s ->
        <<"SXP", 3::16>> = receive_frame(s)
        reply(s, "Iprotocol=2\nbusy=0\n")
      end)

      opts = [env: [{"EXPIPE_SESSION_PID", "1"}, {"EXPIPE_ONESHOT", "1"}]]

      assert run(ctx, ~S("$C" --runtime status), [], opts) ==
               %{status: 0, out: "protocol=2\nbusy=0\nrefuses=protocol\n", err: ""}
    end

    test "status without a runtime: not running, status 1", ctx do
      not_running = %{status: 1, out: "not running\n", err: ""}
      assert run(ctx, ~S("$C" --runtime status)) == not_running
      stale_socket(ctx)
      assert run(ctx, ~S("$C" --runtime status)) == not_running
      File.rm_rf!(Path.join(ctx.dir, "rt"))
      assert run(ctx, ~S("$C" --runtime status)) == not_running
      refute File.exists?(Path.join(ctx.dir, "rt"))
      assert count(ctx, "start") == 0

      assert run(ctx, ~S(unset EXPIPE_SOCKET; "$C" --runtime status)) == %{
               status: 1,
               out: "not running\n",
               err: "expipe: no runtime session: EXPIPE_SOCKET is not set\n"
             }
    end

    test "start is idempotent and reports a failure", ctx do
      assert %{status: 1, out: "", err: "expipe: cannot start the resident runtime: " <> _} =
               run(ctx, ~S("$C" --runtime start))

      File.rm!(Path.join(ctx.dir, "count/start"))
      launcher(ctx, "expipe-runtime", ~S(echo x >>"$COUNT/start"))

      runtime_after_start(ctx, fn s ->
        "S" <> _ = receive_frame(s)
        reply(s, "Iprotocol=3\n")
      end)

      for redirect <- ["", "<&- >&- 2>&-"] do
        assert run(ctx, ~s("$C" --runtime start #{redirect})) == %{status: 0, out: "", err: ""}
      end

      assert count(ctx, "start") == 1
    end

    test "W24 start fails if the runtime that is there does not answer", ctx do
      test = self()

      runtime(ctx, fn s ->
        send(test, {:frame, binary_part(receive_frame(s), 0, 1)})
        Process.sleep(1_500)
      end)

      start = ~S("$C" --runtime start)
      failed = "expipe: cannot start the resident runtime: "
      env = [{"EXPIPE_START_TIMEOUT", "1"}]

      assert run(ctx, start, [], env: env) ==
               %{status: 1, out: "", err: failed <> "the runtime did not answer in time\n"}

      assert_received {:frame, "S"}
      refute_received {:frame, _}
    end

    test "stop waits until the socket is gone and removes the lock file", ctx do
      test = self()
      File.write!(ctx.socket <> ".lock", "")

      runtime(ctx, fn s ->
        send(test, {:frame, receive_frame(s)})
        reply(s, "Istopping=1\n")
        Process.sleep(300)
        File.rm!(ctx.socket)
      end)

      assert run(ctx, ~S("$C" --runtime stop; echo $?; [ -e "$EXPIPE_SOCKET" ] && echo there)).out ==
               "0\n"

      assert_received {:frame, <<"TXP", 3::16>>}
      assert File.ls!(Path.join(ctx.dir, "rt")) == []
    end

    test "stop removes what a killed runtime left; nothing to stop is fine", ctx do
      ok = %{status: 0, out: "", err: ""}
      assert run(ctx, ~S("$C" --runtime stop)) == ok

      for lock <- [true, false] do
        stale_socket(ctx)
        if lock, do: File.write!(ctx.socket <> ".lock", "")
        assert run(ctx, ~S("$C" --runtime stop)) == ok
        assert File.ls!(Path.join(ctx.dir, "rt")) == []
      end
    end

    test "W19 stop succeeds if the runtime has ended without removing its socket", ctx do
      test = self()
      File.write!(ctx.socket <> ".lock", "")

      spawn_link(fn ->
        {:ok, listener} = open_socket(ctx)
        send(test, :listening)
        {:ok, s} = :gen_tcp.accept(listener)
        receive_frame(s)
        reply(s, "Istopping=1\n")
        :gen_tcp.close(listener)
      end)

      assert_receive :listening, 5_000
      assert run(ctx, ~S("$C" --runtime stop)) == %{status: 0, out: "", err: ""}
      assert File.ls!(Path.join(ctx.dir, "rt")) == []
    end

    test "stop gives up after about 5 seconds", ctx do
      test = self()

      runtime(ctx, fn s ->
        send(test, {:frame, receive_frame(s)})
        reply(s, "Istopping=1\n")
      end)

      {time, r} = :timer.tc(fn -> run(ctx, ~S("$C" --runtime stop)) end)

      assert r == %{status: 1, out: "", err: "expipe: the resident runtime has not stopped yet\n"}
      assert time in 4_900_000..9_000_000
      assert File.exists?(ctx.socket)
      # One at the beginning, and one when it looks whether the runtime is still there.
      for _ <- 1..2, do: assert_received({:frame, <<"TXP", 3::16>>})
      refute_received {:frame, _}
    end

    test "usage errors exit 2", ctx do
      for args <- [[], ["restart"], ["status", "x"], [""]] do
        assert %{status: 2, out: "", err: "expipe: usage: " <> _} =
                 run(ctx, ~S("$C" --runtime "$@"), args)
      end

      assert count(ctx, "oneshot") == 0
    end
  end

  ## Fake runtime. Several processes accept on one listening socket and handle
  ## each connection themselves; all are linked to the test and end with it.

  defp runtime(ctx, handler) do
    test = self()
    spawn_link(fn -> listen(ctx, handler, test) end)
    assert_receive :listening, 5_000
  end

  # Listens once the fake launcher has been called, DELAY ms later.
  defp runtime_after_start(ctx, handler, delay \\ 50) do
    test = self()

    spawn_link(fn ->
      wait_for(fn -> count(ctx, "start") > 0 end)
      Process.sleep(delay)
      listen(ctx, handler, test)
    end)
  end

  defp listen(ctx, handler, test) do
    {:ok, listener} = open_socket(ctx)
    for _ <- 1..8, do: spawn_link(fn -> accept(listener, handler) end)
    send(test, :listening)
    Process.sleep(:infinity)
  end

  defp open_socket(ctx) do
    options = [:binary, packet: 4, active: false, backlog: 128, ifaddr: {:local, ctx.socket}]
    :gen_tcp.listen(0, options)
  end

  defp accept(listener, handler) do
    {:ok, socket} = :gen_tcp.accept(listener)
    handler.(socket)
    :gen_tcp.close(socket)
    accept(listener, handler)
  end

  defp stale_socket(ctx) do
    {:ok, listener} = open_socket(ctx)
    :ok = :gen_tcp.close(listener)
    assert File.exists?(ctx.socket)
  end

  defp receive_frame(socket) do
    case :gen_tcp.recv(socket, 0, 10_000) do
      {:ok, frame} -> frame
      # A start that finds the socket there only connects.
      {:error, reason} -> flunk("no frame: #{inspect(reason)}")
    end
  end

  defp reply(socket, frame), do: :gen_tcp.send(socket, frame)

  # For several frames in one write, with `packet: 0`.
  defp frame(payload), do: [<<byte_size(payload)::32>>, payload]

  # Size of the input that arrives until the client is gone.
  defp drain(socket, size) do
    case :gen_tcp.recv(socket, 0, 10_000) do
      {:ok, <<"D", data::binary>>} -> drain(socket, size + byte_size(data))
      {:error, _} -> size
    end
  end

  defp request(socket) do
    <<"QXP", version::16, b::32, build::binary-size(b), n::32, cwd::binary-size(n), argc::32,
      rest::binary>> = receive_frame(socket)

    {args, <<envc::32, rest::binary>>} = take(argc, rest)
    {env, ""} = take(envc, rest)
    %{version: version, build: build, cwd: cwd, args: args, env: env}
  end

  defp take(count, rest) do
    Enum.map_reduce(1..count//1, rest, fn _, <<n::32, item::binary-size(n), rest::binary>> ->
      {item, rest}
    end)
  end

  # Like the runtime, asks for the input first.
  defp read_input(socket) do
    reply(socket, "R")
    read_input(socket, [])
  end

  defp read_input(socket, acc) do
    case receive_frame(socket) do
      "Z" -> IO.iodata_to_binary(acc)
      <<"D", data::binary>> when byte_size(data) in 1..65_536 -> read_input(socket, [acc, data])
    end
  end

  defp relay_back(socket) do
    case receive_frame(socket) do
      "Z" -> :ok
      "D" <> data -> reply(socket, ["O", data]) && relay_back(socket)
    end
  end

  defp echo(socket) do
    request(socket)
    reply(socket, "A")
    reply(socket, ["O", read_input(socket)])
    reply(socket, <<"X", 0>>)
  end

  defp flood(socket) do
    case reply(socket, ["O", :binary.copy("x", 65_536)]) do
      :ok -> flood(socket)
      error -> error
    end
  end

  ## Client, launchers and counters

  defp compile(out, extra),
    do: assert(cc(extra ++ ["-o", out, Path.join(root(), "client/expipe.c")]) == {"", 0})

  # Some distributions turn _FORTIFY_SOURCE on by default. With it the compiler
  # knows the size of the buffers given to read(2) and the like and warns about
  # calls that it cannot prove to stay inside.
  defp fortify_flags(dir) do
    flags = ~w(-U_FORTIFY_SOURCE -D_FORTIFY_SOURCE=3)
    source = Path.join(dir, "fortify.c")
    File.write!(source, "#include <unistd.h>\nint main(void) { return 0; }\n")
    if cc(flags ++ ["-o", Path.join(dir, "fortify"), source]) == {"", 0}, do: flags, else: []
  end

  defp cc(args) do
    [cc | cc_args] = System.get_env("CC", "cc") |> String.split()
    more = System.get_env("EXPIPE_TEST_CLIENT_CFLAGS", "") |> String.split()
    flags = ~w(-std=c99 -O2 -Wall -Wextra -Wpedantic -Werror)
    System.cmd(cc, cc_args ++ flags ++ more ++ args, stderr_to_stdout: true)
  end

  # The address of a Unix socket is limited to about 100 bytes, which the
  # usual temporary directories can exceed.
  defp short_dir do
    dir = "/tmp/expipe-" <> Base.encode16(:crypto.strong_rand_bytes(6), case: :lower)
    File.mkdir!(dir)
    File.chmod!(dir, 0o700)
    dir
  end

  defp launcher(ctx, name, body) do
    file = Path.join([ctx.dir, "libexec", name])
    File.write!(file, "#!/bin/sh\n" <> body)
    File.chmod!(file, 0o755)
  end

  defp env(ctx) do
    [
      {"C", ctx.client},
      {"COUNT", Path.join(ctx.dir, "count")},
      {"EXPIPE_LIBEXEC", Path.join(ctx.dir, "libexec")},
      # These launchers have no compiled code beside them.
      {"EXPIPE_EBIN", Expipe.ProcessCase.ebin()},
      {"EXPIPE_SOCKET", ctx.socket}
    ]
  end

  defp run(ctx, script, args \\ [], opts \\ []) do
    env = env(ctx) ++ Keyword.get(opts, :env, [])
    Expipe.ProcessCase.sh(script, args, dir: Path.join(ctx.dir, "work"), env: env)
  end

  defp count(ctx, name) do
    case File.read(Path.join([ctx.dir, "count", name])) do
      {:ok, content} -> content |> String.split("\n", trim: true) |> length()
      {:error, :enoent} -> 0
    end
  end

  defp bump(ctx, name), do: File.write!(Path.join([ctx.dir, "count", name]), "x\n", [:append])

  defp mode(path), do: File.lstat!(path).mode &&& 0o777

  defp wait_for(fun) do
    unless fun.() do
      Process.sleep(5)
      wait_for(fun)
    end
  end
end
