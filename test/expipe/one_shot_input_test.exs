defmodule Expipe.OneShotInputTest do
  # How a one-shot call takes its input: from the caller's descriptor, at its
  # current position, and only if the expression can be parsed. The real launcher
  # and a real BEAM; every call says --one-shot, so that no runtime is involved.
  use ExUnit.Case, async: true

  import Expipe.ProcessCase

  @moduletag :tmp_dir
  @moduletag timeout: 120_000

  @syntax_error "expipe: 1:9: syntax error: missing terminator: )\n"

  # Reads exactly N bytes of standard input. `head -c` may take more.
  @skip ~S[skip() { dd bs=1 count="$1" >/dev/null 2>&1; }; ]

  defp run(script, args, opts), do: sh(@skip <> script, args, opts)

  # Without the native client, bin/expipe is a symbolic link to the launcher.
  defp native?, do: File.lstat!(launcher()).type == :regular

  describe "A15 · a call that evaluates nothing leaves its input alone" do
    # On OTP 26 and 27 the VM reads its standard input from boot on.
    for {name, expression, status, err} <- [
          {"C02 a syntax error", "Enum.map(", 2, @syntax_error},
          {"C01 a no-break space", "\u00A0", 2, :usage},
          {"C01 an em space", " \u2003 ", 2, :usage},
          {"--help", "--help", 0, ""},
          {"--version", "--version", 0, ""}
        ] do
      test "#{name}: a file, a file read in part, and a pipe", %{tmp_dir: d} do
        File.write!(Path.join(d, "in"), "line1\nline2\n")
        call = ~S("$L" --one-shot "$1" >/dev/null; echo "status=$?")

        for {script, rest} <- [
              {"{ #{call}; cat; } <in", "line1\nline2\n"},
              {"{ skip 6; #{call}; cat; } <in", "line2\n"},
              {"cat in | { #{call}; cat; }", "line1\nline2\n"},
              {"cat in | { skip 6; #{call}; cat; }", "line2\n"},
              {"mkfifo fifo; cat in >fifo & { #{call}; cat; } <fifo; rm fifo", "line1\nline2\n"}
            ] do
          r = run(script, [unquote(expression)], dir: d)
          assert {script, r.status, r.out} == {script, 0, "status=#{unquote(status)}\n" <> rest}

          case unquote(err) do
            :usage -> assert r.err =~ "expipe: empty EXPRESSION\n"
            text -> assert r.err == text
          end
        end
      end
    end

    # --check is known to the launcher and to the CLI. Both have to leave the input alone,
    # whichever of the two answers, also if it is one that nobody could read.
    test "U14 --check that evaluates nothing: a file, a pipe and a directory", %{tmp_dir: d} do
      File.write!(Path.join(d, "in"), "line1\nline2\n")
      empty = "expipe: empty EXPRESSION\n"

      for exe <- [~S("$L" --one-shot), Path.join(root(), "libexec/expipe-oneshot")],
          {args, err} <- [
            {["Enum.map("], @syntax_error},
            {["--", "Enum.map("], @syntax_error},
            {["\u00A0"], empty},
            {["--", " \u2003 "], empty},
            {[" "], empty},
            {[], "expipe: missing EXPRESSION\n"},
            {["a", "b"], "expipe: expected exactly one EXPRESSION argument\n"}
          ] do
        call = ~s(#{exe} --check "$@" >&2; echo "status=$?")

        for {script, out} <- [
              {"{ skip 6; #{call}; cat; } <in", "status=2\nline2\n"},
              {"cat in | { skip 6; #{call}; cat; }", "status=2\nline2\n"},
              {"{ #{call}; } </", "status=2\n"}
            ] do
          r = run(script, args, dir: d)
          assert {exe, args, script, r.out} == {exe, args, script, out}
          assert String.starts_with?(r.err, err)
        end
      end
    end

    # Independent of the OTP release: the VM's standard input is never the input.
    test "the VM gets the input on another descriptor, standard input is empty", %{tmp_dir: d} do
      File.mkdir!(Path.join(d, "bin"))
      File.write!(Path.join(d, "in"), "data")
      stub = Path.join(d, "bin/elixir")

      File.write!(stub, ~S"""
      #!/bin/sh
      printf '[%s]' "$(cat)"
      perl -e 'open my $f, "<&=", $ENV{__EXPIPE_STDIN} or die; print <$f>'
      """)

      File.chmod!(stub, 0o755)
      env = [{"PATH", Path.join(d, "bin") <> ":/usr/bin:/bin"}]

      for exe <- [~S("$L"), Path.join(root(), "libexec/expipe-oneshot")] do
        r = run("#{exe} --one-shot 'lines()' <in", [], dir: d, env: env)
        assert r == %{status: 0, out: "[]data", err: ""}
      end
    end
  end

  describe "A15 · the input starts where the caller's descriptor is" do
    test "a file and a pipe that were read in part", %{tmp_dir: d} do
      File.write!(Path.join(d, "in"), "line1\nline2\n")

      for script <- [
            ~S({ skip 6; "$L" --one-shot "$1"; cat; } <in),
            ~S(cat in | { skip 6; "$L" --one-shot "$1"; cat; })
          ] do
        assert run(script, ["String.upcase()"], dir: d) ==
                 %{status: 0, out: "LINE2\n", err: ""}
      end
    end

    test "U14 --check: status 3 depends on the rest of a file and of a pipe", %{tmp_dir: d} do
      File.write!(Path.join(d, "in"), "line1\nline2\n")

      for exe <- [~S("$L"), Path.join(root(), "libexec/expipe-oneshot")],
          {expression, out, status} <- [
            {~S|then(&(&1 == "line2\n"))|, "true\n", 0},
            {~S|then(&(&1 != "line2\n"))|, "false\n", 3},
            {"then(fn _ -> nil end)", "nil\n", 3}
          ],
          script <- ["{ skip 6; CALL; } <in", "cat in | { skip 6; CALL; }"] do
        script = String.replace(script, "CALL", ~s(#{exe} --one-shot --check "$1"))

        assert {script, run(script, [expression], dir: d)} ==
                 {script, %{status: status, out: out, err: ""}}
      end
    end

    test "a file at its end is empty input", %{tmp_dir: d} do
      File.write!(Path.join(d, "in"), "line1\n")

      assert run(~S({ cat; "$L" --one-shot "$1"; } <in), ["byte_size()"], dir: d) ==
               %{status: 0, out: "line1\n0\n", err: ""}
    end

    test "a file without read permission that the caller has already opened", %{tmp_dir: d} do
      File.write!(Path.join(d, "in"), "abc")

      script = ~S(exec <in; chmod 000 in; "$L" --one-shot "$1"; chmod 600 in)

      assert run(script, ["String.upcase()"], dir: d) == %{status: 0, out: "ABC\n", err: ""}
    end
  end

  # A program that holds the same open file as the call, as an event loop does.
  # KIND: pipe or socket. MODE: whether it is in non-blocking mode before the call.
  # END says what happens: `eof` closes the other end after two parts of the input;
  # `flip` sets non-blocking mode again after the first part has been taken; `TERM`,
  # `INT` and `HUP` send the signal then. Prints the status and the mode afterwards.
  @holder ~S"""
  use strict; use Fcntl; use Socket; use IO::Handle;
  my ($kind, $mode, $end, @call) = @ARGV;
  my ($r, $w);
  $kind eq 'pipe' ? pipe($r, $w) : socketpair($r, $w, AF_UNIX, SOCK_STREAM, PF_UNSPEC) or die;
  sub mode { my $f = fcntl($r, F_GETFL, 0); $f & O_NONBLOCK ? 'non-blocking' : 'blocking' }
  sub set { fcntl($r, F_SETFL, fcntl($r, F_GETFL, 0) | O_NONBLOCK) or die }
  set() if $mode eq 'non-blocking';
  my $pid = fork; defined $pid or die;
  if (!$pid) { close $w; open STDIN, '<&', $r or die; close $r; exec @call or die }
  $w->autoflush;
  print $w 'abc';
  # Until the call has taken it all, and then has asked for more.
  sub taken {
    while (1) {
      my $v = ''; vec($v, fileno($r), 1) = 1;
      last if !select($v, undef, undef, 0);
      select undef, undef, undef, 0.01;
    }
    select undef, undef, undef, 0.1;
  }
  taken();
  if ($end eq 'flip') { set() } elsif ($end ne 'eof') { kill $end, $pid }
  print $w 'def';
  taken() if $end eq 'flip';
  close $w;
  waitpid $pid, 0;
  printf "status=%d signal=%d %s\n", $? >> 8, $? & 127, mode();
  """

  defp held(d, args) do
    script = ~S(expr=$1 holder=$2; shift 2; perl -e "$holder" "$@" "$L" --one-shot "$expr")
    sh(script, ["String.upcase()", @holder | args], dir: d)
  end

  describe "A15 · input that the caller shares with other programs" do
    for kind <- ~w(pipe socket), mode <- ~w(blocking non-blocking) do
      test "a #{mode} #{kind} is read to its end and keeps its mode", %{tmp_dir: d} do
        assert held(d, [unquote(kind), unquote(mode), "eof"]) == %{
                 status: 0,
                 out: "ABCDEF\nstatus=0 signal=0 #{unquote(mode)}\n",
                 err: ""
               }
      end

      test "a #{mode} #{kind} keeps its mode when a signal ends the call", %{tmp_dir: d} do
        for {name, number} <- [{"TERM", 15}, {"INT", 2}, {"HUP", 1}] do
          assert held(d, [unquote(kind), unquote(mode), name]) == %{
                   status: 0,
                   out: "status=0 signal=#{number} #{unquote(mode)}\n",
                   err: ""
                 }
        end
      end
    end

    # A socket on Linux: see docs/TROUBLESHOOTING.md.
    test "a pipe that becomes non-blocking during the call loses nothing", %{tmp_dir: d} do
      assert held(d, ["pipe", "blocking", "flip"]) == %{
               status: 0,
               out: "ABCDEF\nstatus=0 signal=0 non-blocking\n",
               err: ""
             }
    end

    # The open file of a FIFO, held by descriptor 8 of the shell.
    test "a FIFO keeps its mode", %{tmp_dir: d} do
      set = ~S|use Fcntl; fcntl(STDIN, F_SETFL, O_NONBLOCK) or die|

      get =
        ~S|use Fcntl; print fcntl(STDIN, F_GETFL, 0) & O_NONBLOCK ? "non-blocking" : "blocking"|

      script = ~S"""
      mkfifo fifo; { printf one; sleep 1; printf two; } >fifo & exec 8<fifo
      [ -z "$2" ] || perl -e "$2" <&8
      "$L" --one-shot "$1" <&8; perl -e "$3" <&8
      """

      # On macOS only the native client can tell this mode of a FIFO.
      known? = native?() or File.exists?("/proc/version")

      for {set, mode} <- [{"", "blocking"}] ++ if(known?, do: [{set, "non-blocking"}], else: []) do
        r = run(script <> "rm fifo", ["String.upcase()", set, get], dir: d)
        assert r == %{status: 0, out: "ONETWO\n" <> mode, err: ""}
      end
    end
  end

  # A socket that keeps the borders of messages: a read that asks for less than a
  # message drops the rest of it. MODE as above; WHEN: `before` sends everything at
  # once, `later` when the call is waiting, and then each message when the one before
  # has been taken. SIZES: of the messages, the first is made of a, the second of b.
  # The socket stays open, except with `close` as the last of SIZES.
  @messages ~S"""
  use strict; use Fcntl; use Socket;
  my ($kind, $mode, $when, $sizes, @call) = @ARGV;
  my $type = $kind eq 'dgram' ? SOCK_DGRAM : SOCK_SEQPACKET;
  socketpair(my $r, my $w, AF_UNIX, $type, PF_UNSPEC) or die "socketpair: $!";
  sub mode { fcntl($r, F_GETFL, 0) & O_NONBLOCK ? 'non-blocking' : 'blocking' }
  if ($mode eq 'non-blocking') { fcntl($r, F_SETFL, fcntl($r, F_GETFL, 0) | O_NONBLOCK) or die }
  my $pid = fork; defined $pid or die;
  if (!$pid) { close $w; open STDIN, '<&', $r or die; close $r; exec @call or die }
  my $letter = 'a';
  select undef, undef, undef, 0.6 if $when eq 'later';
  for (split /,/, $sizes) {
    if ($_ eq 'close') { close $w; last }
    defined send($w, $letter++ x $_, 0) or die "send: $!";
    next if $when eq 'before';
    while (1) {
      my $v = ''; vec($v, fileno($r), 1) = 1;
      last if !select($v, undef, undef, 0);
      select undef, undef, undef, 0.01;
    }
    select undef, undef, undef, 0.05;
  }
  waitpid $pid, 0;
  printf "status=%d signal=%d %s\n", $? >> 8, $? & 127, mode();
  """

  defp messages(d, exe, args, expression \\ "then(&{byte_size(&1), :erlang.crc32(&1)})") do
    script = ~S(expr=$1 sender=$2; shift 2; perl -e "$sender" "$@" ) <> exe <> ~S( "$expr")
    sh(script, [expression, @messages | args], dir: d)
  end

  defp received(sizes) do
    data = for {n, i} <- Enum.with_index(sizes), into: "", do: String.duplicate(<<?a + i>>, n)
    inspect({byte_size(data), :erlang.crc32(data)})
  end

  # macOS has no SOCK_SEQPACKET for local sockets, and no messages above 2048 bytes.
  @linux :os.type() == {:unix, :linux}
  @kinds if(@linux, do: ~w(dgram seqpacket), else: ~w(dgram))
  @long if(@linux, do: 100_000, else: 1500)

  describe "A15 · messages" do
    for kind <- @kinds, mode <- ~w(blocking non-blocking), time <- ~w(before later) do
      test "a #{mode} #{kind} socket, messages #{time}: every byte", %{tmp_dir: d} do
        for exe <- [~S("$L" --one-shot), Path.join(root(), "libexec/expipe-oneshot")],
            # An empty message is the end, as for every program that calls read(2).
            {sizes, all} <- [{[3, 3, 0], [3, 3]}, {[@long, @long, 0], [@long, @long]}] do
          args = [unquote(kind), unquote(mode), unquote(time), Enum.join(sizes, ",")]
          r = messages(d, exe, args)

          assert {exe, sizes, r} ==
                   {exe, sizes,
                    %{
                      status: 0,
                      out: "#{received(all)}\nstatus=0 signal=0 #{unquote(mode)}\n",
                      err: ""
                    }}
        end
      end
    end

    test "an empty message ends the input", %{tmp_dir: d} do
      for kind <- @kinds,
          mode <- ~w(blocking non-blocking),
          {sizes, all} <- [{"0,3", []}, {"3,0,3", [3]}] do
        r = messages(d, ~S("$L" --one-shot), [kind, mode, "before", sizes])

        assert {mode, sizes, r.out} ==
                 {mode, sizes, "#{received(all)}\nstatus=0 signal=0 #{mode}\n"}
      end
    end

    test "U14 --check: the status depends on every message", %{tmp_dir: d} do
      for exe <- [
            ~S("$L" --one-shot --check),
            Path.join(root(), "libexec/expipe-oneshot --check")
          ],
          kind <- @kinds,
          mode <- ~w(blocking non-blocking),
          {expression, status, out} <- [
            {~S|then(&(&1 == "aaabbb"))|, 0, "true\n"},
            {~S|then(&(&1 != "aaabbb"))|, 3, "false\n"},
            {~S|then(fn "aaabbb" -> raise "all of it" end)|, 1, ""}
          ] do
        r = messages(d, exe, [kind, mode, "later", "3,3,0"], expression)

        assert {exe, mode, expression, r.out} ==
                 {exe, mode, expression, "#{out}status=#{status} signal=0 #{mode}\n"}

        assert r.err =~ "all of it" == (status == 1)
      end
    end

    if @linux do
      test "the other end of a seqpacket socket closes", %{tmp_dir: d} do
        for mode <- ~w(blocking non-blocking), time <- ~w(before later) do
          r = messages(d, ~S("$L" --one-shot), ["seqpacket", mode, time, "3,3,close"])
          assert r.out == "#{received([3, 3])}\nstatus=0 signal=0 #{mode}\n"
        end
      end
    end
  end

  describe "A15 · kinds of input" do
    test "A03 nothing: an empty file, an empty pipe, /dev/null and a closed descriptor",
         %{tmp_dir: d} do
      File.write!(Path.join(d, "empty"), "")

      for source <- ["<empty", "</dev/null", "<&-"] do
        r = run(~s["$L" --one-shot 'byte_size()' #{source}], [], dir: d)
        assert {source, r} == {source, %{status: 0, out: "0\n", err: ""}}
      end

      assert run(~S(: | "$L" --one-shot "$1"), ["byte_size()"], dir: d).out == "0\n"
    end

    test "A12 megabytes arrive byte for byte from a file, a pipe and a FIFO", %{tmp_dir: d} do
      # 10 bytes a line: reads of a power of two end inside lines and characters.
      data = String.duplicate("äöü€\n", 700_000) <> "end"
      File.write!(Path.join(d, "in"), data)
      hash = :crypto.hash(:sha256, data) |> Base.encode16()
      expr = "then(fn s -> :crypto.hash(:sha256, s) |> Base.encode16() end)"

      for script <- [
            ~S("$L" --one-shot "$1" <in),
            ~S(cat in | "$L" --one-shot "$1"),
            ~S(mkfifo fifo; cat in >fifo & "$L" --one-shot "$1" <fifo)
          ] do
        r = run(script, [expr], dir: d)
        assert {script, r} == {script, %{status: 0, out: hash <> "\n", err: ""}}
      end
    end

    test "C03 the offset of an invalid byte in a file, after megabytes", %{tmp_dir: d} do
      File.write!(Path.join(d, "in"), [String.duplicate("€", 1_000_000), 0xFF, "x"])

      assert run(~S("$L" --one-shot "$1" <in), ["byte_size()"], dir: d) == %{
               status: 1,
               out: "",
               err: "expipe: input is not valid UTF-8 (first invalid byte at offset 3000000)\n"
             }
    end

    test "NUL and other control characters are ordinary input", %{tmp_dir: d} do
      File.write!(Path.join(d, "in"), <<0, 1, 4, 26, 127, 0, ?\r, ?\n, 0>>)
      expr = "String.to_charlist()"

      for script <- [~S("$L" --one-shot "$1" <in), ~S(cat in | "$L" --one-shot "$1")] do
        assert run(script, [expr], dir: d).out == "[0, 1, 4, 26, 127, 0, 13, 10, 0]\n"
      end
    end

    # The first part is there before the VM starts, the next one while it waits.
    # The expression's process says by a file that it runs, which must not happen
    # before the end of the input.
    test "a slow producer: the input is complete when the expression runs", %{tmp_dir: d} do
      script = ~S"""
      { printf one; sleep 1; printf two; sleep 1; [ -e ran ] || printf three; } |
        "$L" --one-shot "$1"
      """

      expr = ~S|then(fn s -> File.write!("ran", ""); s end)|
      assert run(script, [expr], dir: d) == %{status: 0, out: "onetwothree\n", err: ""}
    end

    # A program that shares the pipe can have set this mode, which belongs to the
    # pipe and not to the descriptor. An empty pipe then fails with EAGAIN.
    test "a pipe in non-blocking mode loses nothing", %{tmp_dir: d} do
      nonblocking = ~S"""
      use Fcntl;
      fcntl(STDIN, F_SETFL, O_NONBLOCK) or die;
      exec @ARGV or die;
      """

      script = ~S"""
      { printf one; sleep 1; printf two; } | perl -e "$2" "$L" --one-shot "$1"
      """

      assert run(script, ["String.upcase()", nonblocking], dir: d) ==
               %{status: 0, out: "ONETWO\n", err: ""}
    end

    test "C03 a descriptor that is not open for reading", %{tmp_dir: d} do
      for target <- ["wo", "/dev/null"] do
        assert run(~s["$L" --one-shot 'lines()' 0>#{target}], [], dir: d) == %{
                 status: 1,
                 out: "",
                 err: "expipe: cannot read standard input: bad file number\n"
               }
      end
    end

    test "C03 a pipe that is open only for writing", %{tmp_dir: d} do
      assert run(~S({ "$L" --one-shot "$1" 0>&1 >&3 | cat; } 3>&1), ["lines()"], dir: d) == %{
               status: 0,
               out: "",
               err: "expipe: cannot read standard input: bad file number\n"
             }
    end

    test "C03 a directory; a usage error and a syntax error come first", %{tmp_dir: d} do
      directory = "expipe: cannot read standard input: illegal operation on a directory\n"

      for exe <- [~S("$L"), Path.join(root(), "libexec/expipe-oneshot")],
          {expression, status, err} <- [
            {"lines()", 1, directory},
            {" ", 2, "expipe: empty EXPRESSION\n"},
            {"\u00A0", 2, "expipe: empty EXPRESSION\n"},
            {" \u2003 ", 2, "expipe: empty EXPRESSION\n"},
            {"Enum.map(", 2, @syntax_error}
          ] do
        r = run(~s(#{exe} --one-shot "$1" </), [expression], dir: d)
        assert {expression, r.status, r.out} == {expression, status, ""}
        assert String.starts_with?(r.err, err)
      end
    end

    # What is left of the file counts, not its size. The limit is far more than any
    # VM needs, and far less than the size; macOS does not have this limit.
    test "the end of a huge file needs no memory for the rest", %{tmp_dir: d} do
      script = ~S"""
      perl -e 'open F, ">", "huge" or die; seek F, 1 << 40, 0 or die; print F "abc"; close F or die'
      ulimit -v 67108864 2>/dev/null
      perl -e 'open STDIN, "<", "huge" or die; sysseek STDIN, 1 << 40, 0 or die; exec @ARGV' \
        "$L" --one-shot "$1"
      rm huge
      """

      assert run(script, ["String.upcase()"], dir: d) == %{status: 0, out: "ABC\n", err: ""}
    end

    # The size of such a file is 0.
    test "a file in /proc, where there is one", %{tmp_dir: d} do
      if File.exists?("/proc/version") do
        r = run(~S("$L" --one-shot "$1" </proc/version), ["String.trim()"], dir: d)
        assert r == %{status: 0, out: File.read!("/proc/version"), err: ""}
      end
    end
  end

  describe "A15 · other descriptors" do
    @numbers Enum.to_list(3..9)

    test "those of the caller reach the expression", %{tmp_dir: d} do
      for n <- @numbers, do: File.write!(Path.join(d, "f#{n}"), "#{n}")
      expr = ~S[then(fn s -> s <> Enum.map_join(3..9, &File.read!("/dev/fd/#{&1}")) end)]

      # Without one of them, and with all: then only the client finds a number.
      for missing <- [9, 5, 3] ++ if(native?(), do: [nil], else: []) do
        given = @numbers -- [missing]
        redirections = Enum.map_join(given, " ", &"#{&1}<f#{&1}")
        expr = String.replace(expr, "3..9", inspect(given, charlists: :as_lists))
        r = run(~s(printf in: | "$L" --one-shot "$1" #{redirections}), [expr], dir: d)
        assert {missing, r} == {missing, %{status: 0, out: "in:#{Enum.join(given)}\n", err: ""}}
      end
    end

    @all_open Enum.map_join(@numbers, " ", &"#{&1}</dev/null")

    test "all of 3 to 9 in use, and nothing to evaluate: the input stays", %{tmp_dir: d} do
      File.write!(Path.join(d, "in"), "line1\nline2\n")

      for exe <- [~S("$L"), Path.join(root(), "libexec/expipe-oneshot")],
          expression <- ["Enum.map(", "\u00A0"],
          script <- ["{ CALL; cat; } <in", "cat in | { CALL; cat; }"] do
        call = ~s(#{exe} --one-shot "$1" #{@all_open}; echo "$?" >status)
        r = run(String.replace(script, "CALL", call), [expression], dir: d)
        assert {exe, script, r.out} == {exe, script, "line1\nline2\n"}
        assert File.read!(Path.join(d, "status")) in ["1\n", "2\n"]
      end
    end

    @tag :native_build
    test "all of 3 to 9 in use: the client finds another number", %{tmp_dir: d} do
      r = run(~s("$L" --one-shot "$1" 0>wo #{@all_open}), ["lines()"], dir: d)
      assert r.err == "expipe: cannot read standard input: bad file number\n"
      assert r.status == 1

      r = run(~s("$L" --one-shot "$1" 0>wo #{@all_open}), ["Enum.map("], dir: d)
      assert {r.status, r.err} == {2, @syntax_error}
    end

    # The launcher alone cannot name another one. It must not start a VM that
    # could take the input before the expression is known to be valid.
    test "all of 3 to 9 in use: the launcher alone refuses", %{tmp_dir: d} do
      File.write!(Path.join(d, "in"), "data")
      call = ~s("#{Path.join(root(), "libexec/expipe-oneshot")}" "$1")
      r = run(~s({ #{call} #{@all_open}; echo "$?"; cat; } <in), ["lines()"], dir: d)

      assert r == %{
               status: 0,
               out: "1\ndata",
               err:
                 "expipe: cannot pass on standard input: descriptors 3 to 9 are all in use; " <>
                   "close one of them, for example with 9<&-\n"
             }

      # No input is needed for these.
      for option <- ["--help", "--version"] do
        assert run(~s(#{call} >out #{@all_open} <in), [option], dir: d).status == 0
      end
    end

    test "nothing of the way the input takes is visible to the expression", %{tmp_dir: d} do
      expr = ~S"""
      then(fn _ ->
        {env, 0} = System.cmd("env", [])
        open = for n <- 3..9, match?({_, 0}, System.cmd("/bin/sh", ["-c", "true <&#{n}"], stderr_to_stdout: true)), do: n
        {env =~ "__EXPIPE_", System.get_env("__EXPIPE_STDIN"), open, IO.read(:stdio, :eof)}
      end)
      """

      # Not even if the caller has such a variable.
      for {exported, source} <- [{"", "<in"}, {"7", "<in"}, {"7", "<&-"}] do
        File.write!(Path.join(d, "in"), "data")
        script = ~s([ -z "$2" ] || export __EXPIPE_STDIN="$2"; "$L" --one-shot "$1" #{source})
        r = run(script, [expr, exported], dir: d)
        assert {source, r} == {source, %{status: 0, out: "{false, nil, [], :eof}\n", err: ""}}
      end
    end
  end

  describe "A15 · a launcher and compiled code that do not belong together" do
    # Such code would take the VM's empty standard input for the input.
    test "code that reads standard input is not started", %{tmp_dir: d} do
      previous = """
      defmodule Expipe.CLI do
        def main(_), do: IO.puts("evaluated " <> inspect(IO.read(:stdio, :eof)))
      end
      """

      ebin = Path.join(physical_path(d), "ebin")
      File.mkdir_p!(ebin)
      File.write!(Path.join(d, "previous.ex"), previous)
      assert {"", 0} = System.cmd("elixirc", ["-o", ebin, "previous.ex"], cd: d)
      File.write!(Path.join(d, "in"), "data")

      for exe <- [~S("$L"), Path.join(root(), "libexec/expipe-oneshot")] do
        script = ~s|{ #{exe} --one-shot 'byte_size()'; echo "$?"; cat; } <in|
        r = run(script, [], dir: d, env: [{"EXPIPE_EBIN", ebin}])

        # The path between the two parts has characters that are not ASCII.
        assert {r.status, r.out} == {0, "127\ndata"}
        assert r.err =~ "expipe: the compiled code in /"

        assert r.err =~
                 "/ebin is incomplete or was built for a newer Erlang/OTP than " <>
                   "#{System.otp_release()}; build and install expipe again\n"
      end
    end

    # `make install` replaces the code first and the launchers last.
    test "a launcher that passes the input as standard input still works", %{tmp_dir: d} do
      ebin = to_string(:code.lib_dir(:expipe)) <> "/ebin"
      main = "Expipe.CLI.main(System.argv())"
      options = "+Bd +fnu -kernel standard_io_encoding latin1"

      # The variable is not from this launcher then.
      for number <- ["", "7"] do
        r =
          run(
            ~S[printf 'aä' | elixir --erl "$3" -pa "$1" -e "$2" -- 'String.upcase()'],
            [ebin, main, options],
            dir: d,
            env: [{"__EXPIPE_STDIN", number}]
          )

        assert r == %{status: 0, out: "AÄ\n", err: ""}
      end
    end

    # Each module costs time in every call. The other launcher is the measure: what it
    # does not load, an ordinary call can do without.
    test "reading from the descriptor loads no further modules of Elixir", %{tmp_dir: d} do
      ebin = to_string(:code.lib_dir(:expipe)) <> "/ebin"
      options = "+Bd +fnu -kernel standard_io_encoding latin1"

      loaded = """
      then(fn "abc" -> :erlang.iolist_to_binary(
        :lists.map(fn {m, _} -> [:erlang.atom_to_binary(m), " "] end, :code.all_loaded())) end)
      """

      # As the launcher does; to change the directory loads the module File.
      directory = for name <- ["__EXPIPE_CWD", "__EXPIPE_PWD"], do: {name, physical_path(d)}

      modules = fn r ->
        assert %{status: 0, err: ""} = r
        for "Elixir." <> _ = module <- String.split(r.out), do: module
      end

      before =
        ~S[elixir --erl "$2" -pa "$1" -e "Expipe.CLI.main(System.argv())" -- "$3"]
        |> then(&run("printf abc | " <> &1, [ebin, options, loaded], dir: d, env: directory))
        |> modules.()

      assert "Elixir.Expipe.Input" in before
      File.write!(Path.join(d, "in"), "abc")

      for input <- [~S(printf abc | "$L"), ~S("$L" <in)] do
        now = modules.(run(input <> ~S( --one-shot "$1"), [loaded], dir: d))
        assert {input, now -- before} == {input, []}
      end
    end

    # The function that makes a file from a descriptor is not documented. This is
    # the real code, with another name of the same length in the tables of names.
    test "an Erlang without the function that reads a descriptor", %{tmp_dir: d} do
      ebin = Path.join(physical_path(d), "ebin")
      File.cp_r!(to_string(:code.lib_dir(:expipe)) <> "/ebin", ebin)

      for module <- ["CLI", "Input"] do
        file = Path.join(ebin, "Elixir.Expipe.#{module}.beam")
        {:ok, _, chunks} = :beam_lib.all_chunks(File.read!(file))
        {_, names} = List.keyfind(chunks, ~c"AtU8", 0)
        assert names =~ "file_desc_to_ref"
        names = String.replace(names, "file_desc_to_ref", "no_such_function")

        {:ok, code} =
          :beam_lib.build_module(List.keystore(chunks, ~c"AtU8", 0, {~c"AtU8", names}))

        File.write!(file, code)
      end

      File.write!(Path.join(d, "in"), "data")
      script = ~S|{ "$L" --one-shot 'byte_size()'; echo "$?"; cat; } <in|
      r = run(script, [], dir: d, env: [{"EXPIPE_EBIN", ebin}])

      assert r == %{
               status: 0,
               out: "127\ndata",
               err:
                 "expipe: Erlang/OTP #{System.otp_release()} cannot pass on standard input " <>
                   "in the way expipe needs; use Erlang/OTP 26 to 29\n"
             }
    end
  end
end
