# The resident runtime in the interactive shell: real plugin, real native
# client, real VM. W marks the cases of the warm path. A session made by
# _w_session has `expipe` on PATH and its own short runtime directory, because
# the address of a socket is limited to about 100 bytes. The runner ends VMs
# that a failed test leaves behind.

# _w_session [t_session option...]
_w_session() {
  [[ -z $T_REAL_SKIP ]] || t_skip "$T_REAL_SKIP"
  [[ -n $T ]] || t_tmp
  t_install_spy
  [[ -e $T/bin/expipe ]] || ln -s $T_REAL_BIN $T/bin/expipe
  T_RT=$(mktemp -d /tmp/xw.XXXXXX) || t_fail "mktemp"
  _t_own $T_RT
  _w_path
  t_session -b - -p "$REPLY" -r "export XDG_RUNTIME_DIR=$T_RT" \
    -a 'print -r -- "$EXPIPE_SOCKET" > $T/ctl/socket; print -r -- $$ > $T/ctl/pid' "$@"
  W_SOCKET=$(<$T/ctl/socket)
}
typeset -g T_RT W_SOCKET
_w_path() {
  REPLY=$T/bin:${commands[elixir]:h}
  [[ -n ${commands[erl]} && ${commands[erl]:h} != ${commands[elixir]:h} ]] && REPLY+=:${commands[erl]:h}
  REPLY+=:/usr/bin:/bin
}

# What the VM says about itself -> W_INFO; status 1 if there is none.
typeset -gA W_INFO
_w_info() {
  local out
  out=$(EXPIPE_SOCKET=$W_SOCKET $T_REAL_BIN --runtime status 2>/dev/null) || { W_INFO=(); return 1 }
  W_INFO=(${(@s:=:)${(f)out}})
}
_w_running() { _w_info || t_fail "no runtime: $1" }
_w_no_vm()   { _t_vms $T_RT && t_fail "a VM is running: $1"; return 0 }
_w_until() {  # seconds message command...
  local -F deadline=$(( EPOCHREALTIME + $1 ))
  local what=$2; shift 2
  until "$@"; do
    (( EPOCHREALTIME > deadline )) && t_fail "timeout: $what"
    _t_drain 2
  done
}
_w_gone() { ! _t_vms $T_RT }
# After a call that was cut off: its VM is free again, or has ended. Until then the VM
# refuses a call, which then runs one-shot and starts no VM. A VM that ends gives up the
# slot and removes its socket in one step, so one that says it is not busy either stays
# or is out of the way of the next start already.
_w_settled() { { _w_info && [[ $W_INFO[busy] == 0 ]] } || _w_gone }
_w_clean() { local -a left=($T_RT/expipe-*/*(ND)); (( ! $#left )) && _w_gone }

# Run a line at the prompt; its output (stdout and stderr) must be $2, the
# statuses $3 ("<$?>|<pipestatus>").
_w_run() {  # line output [statuses]
  _t_drain 1; T_OUT=
  t_run "$1"
  _w_output
  t_eq "$REPLY" "$2" "output of: $1"
  t_last_status; t_eq "$REPLY" "${3:-0|0 0}" "statuses of: $1"
}
# Output of the last command: between the line and the mark before the prompt.
_w_output() {
  _t_drain 0
  local s=${T_OUT#*$'\r\r\n'}
  s=${s%%$'\e[1m\e[7m'*}
  REPLY=${s//$'\r'/}
}

# Several shells in one test: switch between them. Each has its own T.
typeset -gA W_SHELLS
typeset -g W_NOW=
_w_use() {
  local v
  for v in T T_FD T_OUT T_NAME T_DUMPS T_RT W_SOCKET; do
    W_SHELLS[$W_NOW.$v]=${(P)v}
    if [[ $v == T_NAME ]]; then T_NAME=${W_SHELLS[$1.$v]:-expipe_$1}
    elif [[ $v == T_DUMPS ]]; then T_DUMPS=${W_SHELLS[$1.$v]:-0}
    else : ${(P)v::=${W_SHELLS[$1.$v]}}; fi
  done
  W_NOW=$1
}

test_W01_real_warm_acceptance_cases() {
  t_tmp
  print -rn -- '{"items":[{"status":{"phase":"Running"}},{"status":{"phase":"Failed"}},{"status":{"phase":"Running"}}]}' > $T/work/pods.json
  head -c 4194304 /dev/zero | tr '\0' a > $T/work/big
  _w_session
  local -a cases=(
    "printf '  ab  ' |> String.trim() |> String.upcase()" $'AB\n'
    "printf 'a\\r\\n\\r\\nb\\n' |> lines()" $'["a", "", "b"]\n'
    "printf '' |> lines()" $'[]\n'
    "printf '1\\n2\\n' |> lines() |> Enum.map(&String.to_integer/1) |> Enum.sum()" $'3\n'
    "printf '[65,66]' |> json()" $'[65, 66]\n'
    "printf 'äöü\\n' |> String.upcase()" $'ÄÖÜ\n'
    "printf 'x' |> String.replace(\"x\", \"a |> b\")" $'a |> b\n'
    "printf 'a1b2' |> String.replace(~r/[0-9]/, \"\")" $'ab\n'
    "printf '42' |> String.to_integer() |> then(fn x -> x + 1 end)" $'43\n'
    'cat pods.json |> json() |> get_in(["items"]) |> Enum.count(&(&1["status"]["phase"] == "Running"))' $'2\n'
    'cat big |> byte_size()' $'4194304\n'
    "printf '%s' 'left |> right' |> String.upcase()" $'LEFT |> RIGHT\n'
    "printf '%s' \"\$(printf 'x |> y')\" |> String.length()" $'6\n'
    "printf '%s\\n' 'raise(\"unexpected\")' '\$(touch NO)' '#{1+1}' |> lines() |> Enum.join(\",\")" $'raise("unexpected"),$(touch NO),#{1+1}\n'
  )
  local line out
  for line out in $cases; do _w_run "$line" "$out"; done
  _w_run "printf 'a\\nb\\na\\n' | sort |> lines() |> Enum.uniq() |> Enum.join(\",\")" $'a,b\n' '0|0 0 0'
  _w_run 'printf x |> Enum.map(' \
    $'expipe: 1:9: syntax error: missing terminator: )\n' '2|0 2'
  _w_run 'printf x |> String.nope()' \
    $'expipe: ** (UndefinedFunctionError) function String.nope/1 is undefined or private\n' '1|0 1'
  _w_run 'status7-producer |> String.upcase()' $'producer-notice\nABC\n' '0|7 0'
  t_run 'setopt pipefail'
  _w_run 'status7-producer |> String.upcase()' $'producer-notice\nABC\n' '7|7 0'
  _w_running "after the cases"
  t_eq ${W_INFO[requests]} $(( $#cases / 2 + 5 )) "every call went to the VM"
  [[ -e $T/work/NO ]] && t_fail "input was evaluated"
  return 0
}

# One VM serves all calls, and a warm call starts the client and nothing else.
test_W02_real_same_vm_no_new_processes() {
  _w_session
  # Names the compiled code, so that other launchers, below, are not another build.
  t_run "export EXPIPE_EBIN=${(qq)T_REPO}/_build/prod/lib/expipe/ebin"
  _w_run 'printf abc |> String.upcase()' $'ABC\n'
  _w_running "after the first call"
  local vm=${W_INFO[os_pid]}
  # From now on every start of these programs leaves a trace.
  local c
  for c in elixir erl beam.smp mix sh expipe-oneshot expipe-runtime; do
    print -rl -- '#!/bin/sh' "echo \$0 >> ${(qq)T}/started; exit 99" > $T/bin/$c
    chmod +x $T/bin/$c
  done
  # The client can start only its two launchers; it would find these.
  t_run 'export EXPIPE_LIBEXEC=$T/bin; rehash; whence -p elixir erl sh > found'
  t_file found; t_eq "$REPLY" "$T/bin/elixir"$'\n'"$T/bin/erl"$'\n'"$T/bin/sh"$'\n' "the traps are in front of PATH"
  local -i i
  for i in {1..20}; do _w_run "printf $i |> String.to_integer() |> then(& &1 * 2)" $(( i * 2 ))$'\n'; done
  # The process table during a warm call, as the expression sees it.
  t_run 'printf x |> then(fn _ -> {out, 0} = System.cmd("/bin/ps", ["-A", "-o", "pid=,ppid=,stat=,command="]); File.write!("table", out); "" end)'
  t_file table
  local -A parent
  local -a f mine
  local row pid
  for row in ${(f)REPLY}; do
    f=(${=row})
    [[ $f[3] == Z* ]] && continue
    parent[$f[1]]=$f[2]
    [[ $f[2] == $(<$T/ctl/pid) ]] && mine+=("$f[1] ${${f[4]}:t}")
  done
  t_eq "${mine#* }" expipe "children of the shell during a warm call"
  for pid in ${(k)parent}; do
    [[ ${parent[$pid]} == ${mine[1]%% *} ]] && t_fail "the client has a child process"
  done
  [[ -e $T/started ]] && t_fail "a warm call started: $(<$T/started)"
  _w_running "at the end"
  t_eq "${W_INFO[os_pid]} ${W_INFO[requests]}" "$vm 22" "the same VM, all calls"
}

# The key starts the runtime while the user types; typing |> does not.
test_W03_real_key_prewarms() {
  _w_session -r 'sleep 60 & print -r -- $! > $T/ctl/bg'
  t_run 'echo ordinary'
  t_type 'printf abc |> String.upcase()'; t_settle 1.5
  _w_no_vm "typing |> by hand started it"
  t_eq "$(ls -A $T_RT)" '' "nothing is written before the first call"
  # The key in the Elixir part inserts the next stage and starts nothing either.
  t_type '§'; t_settle 1.5
  _w_no_vm "a later stage started it"
  t_eq "$(ls -A $T_RT)" '' "nothing is written for a later stage"
  t_expect_buffer 'printf abc |> String.upcase() |> '
  t_type $'\C-U'
  T_OUT=
  t_type 'printf abc§'
  _w_until 20 "socket after the key" test -S $W_SOCKET
  t_type 'String.upcase()'; t_settle 0.3
  t_expect_buffer 'printf abc |> String.upcase()'
  _t_drain 1
  [[ $T_OUT == *$'\n'* || $T_OUT == *'['<->']'* ]] && t_fail "something was printed: ${(V)T_OUT}"
  _w_until 20 "the VM answers" _w_info
  local vm=${W_INFO[os_pid]}
  t_eq ${W_INFO[requests]} 0 "nothing was evaluated yet"
  _w_run '' $'ABC\n'
  _w_running "after Enter"
  t_eq "${W_INFO[os_pid]} ${W_INFO[requests]}" "$vm 1" "the call used the prewarmed VM"
  t_run 'jobs > j; print -r -- $! >> j'
  t_file j; [[ $REPLY == '[1]'*'sleep 60'$'\n'$(<$T/ctl/bg)$'\n' ]] || t_fail "jobs or \$! changed: $REPLY"
  # With a running VM the key does nothing; without one, once in 10 seconds.
  t_run 'expipe --runtime stop'
  t_type $'printf abc§\C-U'; t_settle 1
  _w_no_vm "second start within 10 seconds"
  t_run '_expipe_woken=$(( _expipe_woken - 10 ))'
  t_run 'true | (exit 7) | (exit 3)'
  t_type $'printf abc§\C-U'
  _w_until 20 "a start after 10 seconds" _w_info
  t_run 'print -r -- "$?|$pipestatus" > s'
  t_file s; t_eq "$REPLY" $'3|0 7 3\n' "statuses of the last command"
  t_run 'kill %1'
}

test_W04_real_first_use_and_one_shot() {
  _w_session
  t_run 'export EXPIPE_ONESHOT=1'
  t_type 'printf abc§String.upcase()'; _w_run '' $'ABC\n'
  t_run 'unset EXPIPE_ONESHOT'
  _w_run "printf abc | expipe --one-shot '|>' 'String.upcase()'" $'ABC\n'
  _w_no_vm "one-shot calls started it"
  t_eq "$(ls -A $T_RT)" '' "one-shot calls leave no runtime directory"
  _w_run 'printf abc |> String.upcase()' $'ABC\n'
  _w_running "after the first call"
  t_eq ${W_INFO[requests]} 1 "the first call already used it"
  local st
  t_run 'expipe-zsh status > st'
  t_file st
  [[ $REPLY == *$'\ncli version: '$W_INFO[version]$'\nruntime version: '$W_INFO[version]$'\nsession: '$W_SOCKET$'\nruntime: running, process '${W_INFO[os_pid]}$', 1 calls\n' ]] ||
    t_fail "status: $REPLY"
}

# Two terminals at the same time share nothing.
test_W05_real_two_shells() {
  local s
  local -A vm
  for s in a b; do
    _w_use $s
    t_tmp
    mkdir $T/work/sub
    print -rn -- "file-$s" > $T/work/data; print -rn -- "sub-$s" > $T/work/sub/data
    _w_session -r "export MARK=mark-$s ONLY_${(U)s}=1"
  done
  local seen='then(fn x -> Enum.join([x, File.read!("data"), System.get_env("MARK", "none"), System.get_env("ONLY_A", "-"), System.get_env("ONLY_B", "-")], " ") end)'
  local -A only=(a '1 -' b '- 1')
  for s in a b; do
    _w_use $s
    _w_run "printf $s |> $seen" "$s file-$s mark-$s $only[$s]"$'\n'
    _w_running "shell $s"; vm[$s]=${W_INFO[os_pid]}
  done
  [[ $vm[a] != $vm[b] ]] || t_fail "both shells use one VM"
  # Both VMs busy at the same moment.
  local -A n
  for s in a b; do
    _w_use $s; _t_drain 1; T_OUT=
    t_ready_count; n[$s]=$REPLY
    t_type "printf $s |> tap(fn _ -> Process.sleep(700) end) |> $seen"$'\r'
  done
  for s in b a; do
    _w_use $s; t_wait_ready $(( n[$s] + 1 )); _w_output
    t_eq "$REPLY" "$s file-$s mark-$s $only[$s]"$'\n' "simultaneous call in shell $s"
  done
  # A change in one shell shows there at once and nowhere else.
  _w_use a; t_run 'cd sub'
  local -A where=(a sub b file)
  for s in b a; do
    _w_use $s
    _w_run "printf $s |> $seen" "$s $where[$s]-$s mark-$s $only[$s]"$'\n'
  done
  _w_use b; t_run 'export MARK=changed'
  _w_use a; t_run 'unset MARK ONLY_A'
  _w_run "printf a |> $seen" $'a sub-a none - -\n'
  _w_use b
  _w_run "printf b |> $seen" $'b file-b changed - 1\n'
  # State that an expression leaves in its VM.
  _w_run 'printf secret-b |> tap(&:persistent_term.put(:w05, &1))' $'secret-b\n'
  _w_use a
  _w_run 'printf x |> then(fn _ -> :persistent_term.get(:w05, "nothing") end)' $'nothing\n'
  for s in a b; do
    _w_use $s; _w_running "shell $s at the end"
    t_eq ${W_INFO[os_pid]} $vm[$s] "shell $s kept its VM"
  done
  # Leaving one shell does not touch the other's VM.
  _w_use a; t_exit; _w_until 10 "VM of shell a ends" _w_gone
  _w_use b; _w_running "after the other shell has gone"
  t_eq ${W_INFO[os_pid]} $vm[b] "same VM"
}

test_W06_real_ctrl_c() {
  local other
  _w_use b; _w_session
  _w_run 'printf abc |> String.upcase()' $'ABC\n'
  _w_running "other shell"; other=${W_INFO[os_pid]}
  _w_use a; _w_session
  _w_run 'printf abc |> String.upcase()' $'ABC\n'
  local line='printf x |> then(fn _ -> File.write!("running", ""); Process.sleep(30_000); File.write!("finished", "") end)'
  local -i n
  local -F t0
  for line in "$line" 'sleep 30 |> String.upcase()'; do
    t_ready_count; n=$REPLY
    t_type "$line"$'\r'
    if [[ $line == printf* ]]; then _w_until 20 "the expression runs" test -e $T/work/running
    else t_settle 0.5; fi
    t0=$EPOCHREALTIME
    t_type $'\C-C'
    t_wait_ready $(( n + 1 ))
    (( EPOCHREALTIME - t0 < 1.5 )) || t_fail "prompt returned after $(( EPOCHREALTIME - t0 ))s"
    t_last_status; [[ $REPLY == 130\|* ]] || t_fail "status after ^C: $REPLY"
    _w_run 'printf next |> String.upcase()' $'NEXT\n'
    t_type $'\e[A\e[A'; t_expect_buffer "$line"; t_type $'\e>\C-U'
  done
  _w_running "the next call is warm again"
  [[ -e $T/work/finished ]] && t_fail "the interrupted expression went on"
  _w_use b
  _w_run 'printf abc |> String.upcase()' $'ABC\n'
  _w_running "other shell"
  t_eq "${W_INFO[os_pid]} ${W_INFO[requests]}" "$other 2" "the other shell's VM is untouched"
}

# With |> everything after the operator is Elixir, so a command behind the
# expression needs the explicit CLI.
test_W07_real_reader_closes_early() {
  _w_session
  _w_run 'printf abc |> String.upcase()' $'ABC\n'
  local -F t0=$EPOCHREALTIME
  # SIGPIPE ends a stock filter with 141 as well.
  _w_run 'printf "line\n" | yes | head -n 1' $'y\n' '0|0 141 0'
  _w_run "printf 'line\\n' | expipe 'String.duplicate(2_000_000)' | head -n 1" $'line\n' '0|0 141 0'
  t_run 'setopt pipefail'
  _w_run "printf 'line\\n' | expipe 'String.duplicate(2_000_000)' | head -n 1" $'line\n' '141|0 141 0'
  t_run 'unsetopt pipefail'
  (( EPOCHREALTIME - t0 < 8 )) || t_fail "took $(( EPOCHREALTIME - t0 ))s"
  # The runtime replaces a VM whose request was cancelled. A call before that VM has
  # given up its slot would run one-shot and start none.
  _w_until 5 "the runtime has settled after the cancelled calls" _w_settled
  _w_run 'printf abc |> String.upcase()' $'ABC\n'
  _w_running "after the cancelled calls"
}

test_W08_real_crash_recovery() {
  _w_session
  _w_run 'printf abc |> String.upcase()' $'ABC\n'
  _w_running; local vm=${W_INFO[os_pid]}
  kill -KILL $vm
  _w_until 10 "the VM is gone" _w_gone
  [[ -S $W_SOCKET ]] || t_fail "expected a stale socket"
  # Served by a new VM, which the client starts in place of the dead one.
  _w_run 'printf def |> String.upcase()' $'DEF\n'
  _w_running "the call has started a new VM"
  [[ ${W_INFO[os_pid]} != $vm ]] || t_fail "the same process?"
  t_eq ${W_INFO[requests]} 1 "the call after the crash went to the new VM"
  vm=${W_INFO[os_pid]}
  _w_run 'printf ghi |> String.upcase()' $'GHI\n'
  _w_running; t_eq "${W_INFO[os_pid]} ${W_INFO[requests]}" "$vm 2" "warm again"
  # Killed while it evaluates: an error, no second evaluation.
  _w_run 'printf x |> then(fn _ -> File.write!("runs", "x", [:append]); System.cmd("/bin/kill", ["-KILL", System.pid()]); Process.sleep(9_000) end)' \
    $'expipe: resident runtime lost; the expression may have run, not retried\n' '69|0 69'
  t_file runs; t_eq "$REPLY" x "evaluated once"
  _w_run 'printf jkl |> String.upcase()' $'JKL\n'
}

# A VM evaluates one expression at a time; a second call runs one-shot.
test_W09_real_busy() {
  _w_session -r 'export EXPIPE_DEBUG=1'
  _w_run 'printf abc |> String.upcase()' $'ABC\n'
  _w_running; local vm=${W_INFO[os_pid]}
  t_run "printf slow | expipe 'then(fn x -> File.write!(\"started\", \"\"); Enum.find_value(1..3000, fn _ -> Process.sleep(10); File.exists?(\"go\") end); String.upcase(x) end)' > bg 2>&1 &"
  _w_until 20 "the background call runs" test -e $T/work/started
  _w_running; t_eq ${W_INFO[busy]} 1 "slot taken"
  t_run 'printf abc |> String.upcase() |> tap(&File.write!("fg", &1))'
  t_visible 'expipe: one-shot: the runtime refused the request (code 2)'
  t_file fg; t_eq "$REPLY" ABC "result of the second call"
  t_run 'touch go; wait'
  t_file bg; t_eq "$REPLY" $'SLOW\n' "result of the background call"
  _w_run 'printf abc |> String.upcase()' $'ABC\n'
  _w_running; t_eq "${W_INFO[os_pid]} ${W_INFO[requests]}" "$vm 3" "the VM served the others"
}

# The runtime cannot be used or started: the same lines work without it.
test_W10_real_unavailable() {
  _w_session -r 'export EXPIPE_DEBUG=1'
  mkdir -m 755 ${W_SOCKET:h}
  _w_run 'printf abc |> String.upcase()' \
    $'expipe: one-shot: the runtime directory is open to other users\nABC\n'
  _w_no_vm "in an unsafe directory"
  chmod 700 ${W_SOCKET:h}
  # A launcher that fails: one attempt, then a pause.
  mkdir $T/libexec
  cp $T_REPO/libexec/expipe-oneshot $T/libexec/
  print -rl -- '#!/bin/sh' 'echo x >> "$T/starts"; exit 1' > $T/libexec/expipe-runtime
  chmod +x $T/libexec/*
  t_run "export T EXPIPE_LIBEXEC=\$T/libexec EXPIPE_EBIN=${(qq)T_REPO}/_build/prod/lib/expipe/ebin"
  _w_run 'printf abc |> String.upcase()' $'expipe: one-shot: the runtime launcher failed\nABC\n'
  _w_run 'printf abc |> String.upcase()' \
    $'expipe: one-shot: a start of the runtime failed less than 60 seconds ago\nABC\n'
  t_eq "$(<$T/starts)" x "one attempt"
  t_run 'expipe-zsh status > st'
  t_file st; [[ $REPLY == *$'\nruntime: not running (a start failed less than a minute ago)\n' ]] || t_fail "status: $REPLY"
  t_run 'unset EXPIPE_LIBEXEC EXPIPE_EBIN; expipe --runtime start'
  _w_run 'printf abc |> String.upcase()' $'ABC\n'
  _w_running "after the repair"
}

# A build without the native client: bin/expipe is the one-shot launcher.
test_W11_real_no_client() {
  [[ -z $T_REAL_SKIP ]] || t_skip "$T_REAL_SKIP"
  t_tmp
  mkdir -p $T/co/bin
  ln -s $T_REPO/libexec $T_REPO/_build $T/co/
  ln -s ../libexec/expipe-oneshot $T/co/bin/expipe
  ln -s $T/co/bin/expipe $T/bin/expipe
  _w_session
  t_eq "$W_SOCKET" '' "no session is exported"
  t_run 'printenv EXPIPE_SOCKET EXPIPE_SESSION_PID > env; expipe-zsh status > st'
  t_file env; t_eq "$REPLY" '' "environment"
  t_file st; [[ $REPLY == *$'\nsession: off (the CLI is a script, not the native client)\n' ]] || t_fail "status: $REPLY"
  t_type 'printf abc§String.upcase()'; t_settle 1
  _w_run '' $'ABC\n'
  _w_run "printf 'äöü\\n' |> String.upcase()" $'ÄÖÜ\n'
  _w_run 'printf x |> Enum.map(' $'expipe: 1:9: syntax error: missing terminator: )\n' '2|0 2'
  _w_no_vm "without the native client"
  t_eq "$(ls -A $T_RT)" '' "no runtime directory"
  # The native client is installed later: the next |> line finds it.
  [[ ${T_REAL_BIN:A:t} == expipe-oneshot ]] && return 0
  ln -sf $T_REAL_BIN $T/bin/expipe
  _w_run 'printf abc |> String.upcase()' $'ABC\n'
  t_run 'print -r -- $EXPIPE_SOCKET > sock'; W_SOCKET=$(<$T/work/sock)
  _w_running "with the client"
  t_eq ${W_INFO[requests]} 1 "that call was warm"
}

test_W12_real_stops_with_the_shell() {
  local how
  for how in exit unload hangup signals booting; do
    T= T_FD=
    # The exit hook must do it: the runtime itself would look only in an hour.
    _w_session -r 'export EXPIPE_SESSION_CHECK=3600'
    if [[ $how == booting ]]; then
      # The shell ends before the VM that the key has started can answer.
      t_type $'printf abc§\C-U'
      _w_until 5 "the client starts the VM" test -e $W_SOCKET.lock
      [[ -S $W_SOCKET ]] && t_log "note: the VM was ready already"
    else
      _w_run 'printf abc |> String.upcase()' $'ABC\n'
      _w_running "before $how"
    fi
    case $how in
      (exit)
        t_type $'exit 3\r'
        local -F t0=$EPOCHREALTIME
        while zpty -t $T_NAME; do _t_drain 1; (( EPOCHREALTIME - t0 < 5 )) || t_fail "the shell hangs"; done
        (( EPOCHREALTIME - t0 < 1 )) || t_fail "exit took $(( EPOCHREALTIME - t0 ))s"
        _t_ended; zpty -d $T_NAME ;;
      (unload)
        t_run 'expipe-zsh unload'
        _w_until 10 "VM ends after unload" _w_gone
        t_run 'unset EXPIPE_SESSION_CHECK; print -rl -- ${(k)functions[(I)*expipe*]} ${(k)parameters[(I)(_expipe*|EXPIPE_*)]} ${(k)widgets[(I)*expipe*]} $zshexit_functions > left'
        t_file left; t_eq "${REPLY//$'\n'/}" '' "nothing of the plugin is left"
        t_exit ;;
      (hangup) _t_hangup $T; _t_ended; zpty -d $T_NAME ;;
      (signals)
        # A closing terminal sends SIGHUP up to three times, to the shell and
        # its jobs. Here every one after the first hits the shell in its exit
        # hook and the subshell that is about to stop the VM.
        print -r -- '_hit() {
          (( $(wc -l < hups) < 2 )) || return 0
          print >> hups; sh -c "kill -HUP $$ \$PPID"; sleep 1
        }
        functions[_expipe_manage]=${functions[_expipe_manage]/trap /_hit; trap }' > $T/work/hit.zsh
        : > $T/work/hups
        t_run '. ./hit.zsh'
        _t_hangup $T; _t_ended; zpty -d $T_NAME; T_FD=
        _w_until 10 "signals are sent" eval '(( $(wc -l < $T/work/hups) == 2 ))' ;;
      (booting) t_exit ;;
    esac
    T_FD=
    _w_until 15 "VM and files are gone after $how" _w_clean
  done
}

# End the shell of this session so that its exit hook cannot do its work. How it
# ends does not matter here. (Zsh 5.9 can also crash by itself when it is hung up
# while a pipeline runs in the foreground, with and without the plugin.)
_w_kill_shell() {  # signal...
  t_dies
  local pid=$(<$T/ctl/pid) s
  for s in "$@"; do kill -$s $pid 2>/dev/null; done
  _w_until 5 "the shell is gone" eval "! kill -0 $pid 2>/dev/null"
  zpty -d $T_NAME
  T_FD=
}

# No exit hook, or one that a further signal may have ended: the runtime
# notices by itself that its shell is gone.
test_W12_real_shell_is_killed() {
  local how
  for how in KILL 'HUP HUP' 'HUP HUP HUP' 'HUP KILL' booting; do
    T= T_FD=
    _w_session -r 'export EXPIPE_SESSION_CHECK=1'
    if [[ $how == booting ]]; then
      t_type $'printf abc§\C-U'
      _w_until 5 "the client starts the VM" test -e $W_SOCKET.lock
      _w_kill_shell KILL
      # The client that is starting the VM lives on until the VM answers.
      _w_until 10 "the VM of the killed shell" test -S $W_SOCKET
    else
      _w_run 'printf abc |> String.upcase()' $'ABC\n'
      _w_running "before $how"
      t_eq "${W_INFO[session_pid]}" $(<$T/ctl/pid) "the shell that the VM watches"
      [[ -S $W_SOCKET && -e $W_SOCKET.lock ]] || t_fail "no socket or lock file before $how"
      _w_kill_shell ${=how}
    fi
    _w_until 4 "VM and files are gone after $how" _w_clean
  done
}

# The terminal goes away while an expression runs: it is cancelled, as with any
# other end of the client, and nothing runs twice.
test_W12_real_shell_is_killed_during_a_call() {
  _w_session -r 'export EXPIPE_SESSION_CHECK=1'
  _w_run 'printf abc |> String.upcase()' $'ABC\n'
  t_type 'printf x |> then(fn _ -> File.write!("runs", "x", [:append]); Process.sleep(4_000); File.write!("finished", "") end)'$'\r'
  _w_until 20 "the expression runs" test -e $T/work/runs
  _w_kill_shell KILL
  _w_until 4 "VM and files are gone" _w_clean
  t_settle 4
  t_file runs; t_eq "$REPLY" x "evaluated once"
  [[ -e $T/work/finished ]] && t_fail "the expression went on"
  _w_clean || t_fail "something started a VM again"
}

# A shell that is stopped, or in the background of another one, is not gone.
test_W12_real_stopped_shell_keeps_its_runtime() {
  _w_session -r 'export EXPIPE_SESSION_CHECK=1'
  local outer=$W_SOCKET vm inner_vm pid=$(<$T/ctl/pid)
  _w_run 'printf abc |> String.upcase()' $'ABC\n'
  _w_running; vm=${W_INFO[os_pid]}
  kill -STOP $pid
  t_settle 3.5
  _w_running "the shell is stopped"
  kill -CONT $pid
  _w_run 'printf def |> String.upcase()' $'DEF\n'
  _w_running; t_eq "${W_INFO[os_pid]} ${W_INFO[requests]}" "$vm 2" "same VM after SIGCONT"
  # A second interactive shell inside, suspended into the background.
  t_ready_count; local -i n=$REPLY
  t_type ${(qq)T_ZSH}$' -d -i\r'; t_wait_ready $(( n + 1 ))
  local inner=$(<$T/ctl/socket)
  [[ $inner != $outer ]] || t_fail "the inner shell has the session of the outer one"
  _w_run 'printf ghi |> String.upcase()' $'GHI\n'
  W_SOCKET=$inner; _w_running "inner shell"; inner_vm=${W_INFO[os_pid]}
  t_run 'kill -STOP $$'
  t_settle 3.5
  _w_running "the inner shell is in the background"; t_eq ${W_INFO[os_pid]} $inner_vm "inner VM"
  W_SOCKET=$outer; _w_running "outer shell"; t_eq ${W_INFO[os_pid]} $vm "outer VM"
  kill -KILL $(<$T/ctl/pid)
  _w_until 4 "the socket of the inner shell is gone" eval "[[ ! -e $inner && ! -e $inner.lock ]]"
  _w_run 'printf jkl |> String.upcase()' $'JKL\n'
  _w_running; t_eq "${W_INFO[os_pid]} ${W_INFO[requests]}" "$vm 3" "the outer shell is still warm"
}

test_W12_real_two_shells_one_is_killed() {
  local s
  local -A vm
  for s in a b; do
    _w_use $s
    _w_session -r 'export EXPIPE_SESSION_CHECK=1'
    _w_run 'printf abc |> String.upcase()' $'ABC\n'
    _w_running "shell $s"; vm[$s]=${W_INFO[os_pid]}
  done
  _w_use a; _w_kill_shell KILL
  _w_until 4 "VM and files of the killed shell are gone" _w_clean
  _w_use b
  t_settle 2.5
  _w_run 'printf def |> String.upcase()' $'DEF\n'
  _w_running "the other shell"
  t_eq "${W_INFO[os_pid]} ${W_INFO[requests]}" "$vm[b] 2" "the other shell is still warm"
}

# An expression that reads a FIFO nobody writes to blocks Erlang's file server.
# The VM ends all the same: with the call, with the shell and with `stop`. The
# second process of the expression makes the file when the server is blocked.
_w_block() {
  [[ -p $T/work/fifo ]] || mkfifo $T/work/fifo
  t_type 'printf x |> then(fn _ -> File.write!("runs", "x", [:append]); spawn(fn -> Enum.find(Stream.repeatedly(fn -> try do :sys.get_state(:file_server_2, 500); false catch :exit, _ -> true end end), & &1); :file.write_file("blocked", "", [:raw]) end); File.read("fifo") end)'$'\r'
  _w_until 20 "the file server is blocked" test -e $T/work/blocked
  rm $T/work/blocked
}
_w_ended() { ! kill -0 $1 2>/dev/null }

test_W19_real_blocked_file_server() {
  _w_session
  _w_run 'printf abc |> String.upcase()' $'ABC\n'
  _w_running; local vm=${W_INFO[os_pid]}
  local -i n
  # Ctrl+C: the next call has a new VM.
  t_ready_count; n=$REPLY
  _w_block
  t_type $'\C-C'; t_wait_ready $(( n + 1 ))
  t_last_status; [[ $REPLY == 130\|* ]] || t_fail "status after ^C: $REPLY"
  _w_until 2.5 "the VM is gone after ^C" _w_ended $vm
  _w_run 'printf def |> String.upcase()' $'DEF\n'
  _w_running; [[ ${W_INFO[os_pid]} != $vm ]] || t_fail "the same process?"
  vm=${W_INFO[os_pid]}
  # `stop` while the client is still there.
  _t_drain 1; T_OUT=; t_ready_count; n=$REPLY
  _w_block
  t_eq "$(EXPIPE_SOCKET=$W_SOCKET $T_REAL_BIN --runtime stop 2>&1; print $?)" 0 "stop"
  _w_until 8 "the VM is gone after stop" _w_ended $vm
  t_wait_ready $(( n + 1 )); _w_output
  t_eq "$REPLY" $'expipe: resident runtime lost; the expression may have run, not retried\n' "output"
  t_last_status; t_eq "$REPLY" '69|0 69' "statuses"
  t_file runs; t_eq "$REPLY" xx "each line evaluated once"
  _w_run 'printf ghi |> String.upcase()' $'GHI\n'
  _w_running "after stop"
}

test_W19_real_shell_ends_while_the_file_server_is_blocked() {
  local how
  for how in KILL HUP; do
    T= T_FD=
    _w_session -r 'export EXPIPE_SESSION_CHECK=1'
    _w_run 'printf abc |> String.upcase()' $'ABC\n'
    _w_block
    _w_kill_shell $how
    _w_until 4 "VM and files are gone after $how" _w_clean
    t_file runs; t_eq "$REPLY" x "evaluated once"
  done
}

# A runtime that is there but does not answer is not reported as absent.
test_W19_real_status_of_a_silent_runtime() {
  _w_session
  _w_run 'printf abc |> String.upcase()' $'ABC\n'
  _w_running; local vm=${W_INFO[os_pid]}
  kill -STOP $vm
  t_run 'expipe-zsh status > st; expipe --runtime status > st2 2>&1; print -r -- $? >> st2'
  kill -CONT $vm
  t_file st; [[ $REPLY == *$'\nruntime: not answering\n' ]] || t_fail "status: $REPLY"
  t_file st2; [[ $REPLY != *'not running'* && $REPLY == *$'\n1\n' ]] || t_fail "client: $REPLY"
  t_run 'expipe-zsh status > st'
  t_file st; [[ $REPLY == *$'\nruntime: running, process '$vm$', 1 calls\n'* ]] || t_fail "status: $REPLY"
}

# Zsh runs the exit hooks also in a subshell that calls `exit`. Only the end of
# the interactive shell itself stops its runtime, and that at once. The runtime
# would look for its shell only in an hour, so the hook alone decides here.
test_W18_real_exit_in_a_subshell_keeps_the_runtime() {
  _w_session -r 'export EXPIPE_SESSION_CHECK=3600' -r 'f() { ( exit 1 ) }'
  _w_run 'printf abc |> String.upcase()' $'ABC\n'
  _w_running; local vm=${W_INFO[os_pid]} pid=$(<$T/ctl/pid) line z=${(qq)T_ZSH}
  local -i n=1
  for line in '(exit 3)' ': $(exit 3)' 'x=$(exit 3)' f '{ exit 0 } &' 'wait' \
      '{ exit 1 } | cat' 'true | { exit 1 } | cat' 'cat <(exit 2)' 'echo a > >(exit 2)' \
      'cat =(exit 2)' '( : $(exit 1); exit 2 )' 'coproc { exit 1 }' \
      '( TRAPTERM() { exit 4 }; sh -c "kill -TERM \$PPID"; sleep 1 )' \
      "$z -c 'exit 3'" "$z -d -ic 'exit 3'"; do
    t_run "$line"
    # A stop would work in the background.
    t_settle 0.3
    _w_running "after: $line"
    t_eq ${W_INFO[os_pid]} $vm "the same VM after: $line"
    _w_run 'printf abc |> String.upcase()' $'ABC\n'
    _w_running "after a call after: $line"
    t_eq "${W_INFO[os_pid]} ${W_INFO[requests]}" "$vm $(( ++n ))" "warm after: $line"
  done
  # The inner interactive shell has written its own number there.
  print -r -- $pid > $T/ctl/pid
  t_exit
  _w_until 10 "VM and files are gone after the end of input" _w_clean
}

test_W18_real_every_real_exit_stops_the_runtime() {
  local how
  for how in 'f() { exit 3 }; f' 'true | exit 3' 'TRAPUSR1() { exit 3 }; kill -USR1 $$' '(exit 1); exit' logout; do
    T= T_FD=
    _w_session -r 'export EXPIPE_SESSION_CHECK=3600'
    _w_run 'printf abc |> String.upcase()' $'ABC\n'
    _w_running "before: $how"
    if [[ $how == logout ]]; then
      # `exec zsh` is not the end of the session: the same process, the same VM.
      local vm=${W_INFO[os_pid]}
      t_ready_count; local -i n=$REPLY
      t_type "exec ${(qq)T_ZSH} -l -d -i"$'\r'; t_wait_ready $(( n + 1 ))
      _w_run 'printf abc |> String.upcase()' $'ABC\n'
      _w_running "after exec"
      t_eq "${W_INFO[os_pid]} ${W_INFO[requests]}" "$vm 2" "the same VM after exec"
    fi
    # After an exit in a function only the first hook runs, that of the plugin.
    [[ $how != *'() { exit 3 }'* ]] || t_dies
    t_type "$how"$'\r'
    _w_until 5 "the shell ends: $how" eval '! zpty -t $T_NAME'
    _t_ended; zpty -d $T_NAME; T_FD=
    _w_until 10 "VM and files are gone after: $how" _w_clean
  done
}

# Elixir and Erlang are upgraded while the shell stays open: the session runs on a
# copy of both, which is then removed. PATH goes on to the installed ones.
test_W20_real_upgrade_in_an_open_shell() {
  t_tmp
  local copy=$T/tc otp elixir app dir
  otp=$(elixir -e 'IO.write(:code.root_dir())') || t_fail "no root directory"
  elixir=$(elixir -e 'IO.write(Path.expand(Path.join(:code.lib_dir(:elixir), "../..")))')
  mkdir -p $copy/bin $copy/otp/lib $copy/elixir/lib
  cp -RL $otp/bin $otp/releases $otp/erts-* $copy/otp || t_fail "copy of Erlang"
  for app in kernel stdlib compiler crypto; do
    for dir in $otp/lib/$app-*(/N); do cp -RL $dir $copy/otp/lib; done
  done
  cp -RL $elixir/bin $copy/elixir && cp -RL $elixir/lib/{elixir,logger} $copy/elixir/lib ||
    t_fail "copy of Elixir"
  print -rl -- '#!/bin/sh' "ERL_ROOTDIR=$copy/otp exec $copy/otp/bin/erl \"\$@\"" > $copy/bin/erl
  chmod +x $copy/bin/erl
  ln -s ../elixir/bin/elixir $copy/bin/elixir
  _w_session -r "path=($copy/bin \$path)"
  local date='then(fn x -> File.write!("ran", "x", [:append]); Date.from_iso8601!(x).year end)'
  _w_run 'printf "" |> then(fn _ -> to_string(:code.root_dir()) end)' $copy/otp$'\n'
  _w_running "on the copy"; local vm=${W_INFO[os_pid]}

  # Between two calls: nothing is noticed, and the call after has a new VM.
  cp -R $copy $copy.again; rm -rf $copy
  _w_run "printf 2026-12-28 |> $date" $'2026\n'
  t_file ran; t_eq "$REPLY" x "evaluated once"
  _w_run 'printf abc |> String.upcase()' $'ABC\n'
  _w_running "after the upgrade"
  [[ ${W_INFO[os_pid]} != $vm ]] || t_fail "the old VM still serves"
  t_eq ${W_INFO[requests]} 1 "the new VM serves the second call"

  # During a call: the producer is the upgrade.
  t_run 'expipe --runtime stop'
  mv $copy.again $copy
  _w_run 'printf "" |> then(fn _ -> to_string(:code.root_dir()) end)' $copy/otp$'\n'
  _w_running "on the copy again"; vm=${W_INFO[os_pid]}
  # The client reads only after the runtime has accepted the call, and until then
  # the producer cannot write more than a pipe holds.
  print -rl -- '#!/bin/sh' "printf '%2000000s' ''" \
    "rm -rf ${(qq)copy}; printf SYNTHETIC-MARKER" > $T/bin/upgrade
  chmod +x $T/bin/upgrade
  _t_drain 1; T_OUT=
  # Records the VM that evaluates, and that Date is not loaded by then.
  date='then(fn x -> File.write!("ran", "x", [:append]); '
  date+='File.write!("witness", [:os.getpid(), " ", :erlang.atom_to_binary(:erlang.module_loaded(Date))]); '
  date+='Date.from_iso8601!(binary_part(x, 2_000_000, byte_size(x) - 2_000_000)).year end)'
  t_run "upgrade |> $date"
  _w_output
  local shown=$REPLY
  t_file witness; t_eq "$REPLY" "$vm false" "evaluated by the runtime, Date not loaded; output: $shown"
  REPLY=$shown
  local -a lines=(${(f)REPLY})
  t_eq $#lines 3 "three lines: $REPLY"
  [[ $lines[1] == 'expipe: ** (UndefinedFunctionError) function Date.from_iso8601!/1 is undefined'* ]] ||
    t_fail "first line: $lines[1]"
  [[ $lines[2] == 'expipe: a directory with the code of the running Elixir, Erlang or expipe was changed'* ]] ||
    t_fail "second line: $lines[2]"
  t_eq "$lines[3]" 'expipe: resident runtime lost; the expression may have run, not retried'
  t_last_status; t_eq "$REPLY" '69|0 69' "statuses of the interrupted call"
  t_file ran; t_eq "$REPLY" xx "evaluated once more, not twice"
  _w_run 'printf abc |> String.upcase()' $'ABC\n'
  _w_running "after the second upgrade"
  [[ ${W_INFO[os_pid]} != $vm ]] || t_fail "the old VM still serves"
}

# Two builds and one session. A build is a copy in the layout of `make install`.
_w_build() {  # DIR [VERSION, only as `expipe.app` tells it]
  local lib=$T/$1/lib/expipe
  mkdir -p $T/$1/bin $lib
  cp ${T_REAL_BIN:A} $T/$1/bin/expipe
  cp -R $T_REPO/libexec $lib/libexec
  cp -R $T_REPO/_build/prod/lib/expipe/ebin $lib/ebin
  [[ -z $2 ]] || { sed "s/{vsn,[^}]*}/{vsn,\"$2\"}/" $lib/ebin/expipe.app > $T/app && mv $T/app $lib/ebin/expipe.app }
}
typeset -g _w_which='printf "" |> then(fn _ -> to_string(:code.which(Expipe.CLI)) end)'
_w_answers() {  # DIR: the build that evaluates the next line
  _w_run "$_w_which" $T/$1/lib/expipe/ebin/Elixir.Expipe.CLI.beam$'\n'
}
_w_status() { t_run 'expipe-zsh status > st'; t_file st }

test_W24_real_another_build_is_selected() {
  [[ -z $T_REAL_SKIP ]] || t_skip "$T_REAL_SKIP"
  t_tmp
  _w_build one; _w_build two; _w_build three 9.9.9
  ln -s $T/one/bin/expipe $T/bin/expipe
  _w_session
  _w_answers one; _w_running "first build"
  local vm=$W_INFO[os_pid] version=$W_INFO[version] n
  _w_status; [[ $REPLY != *warning* ]] || t_fail "no difference yet: $REPLY"

  # EXPIPE_BIN, the same version. The status asks and changes nothing.
  t_run "export EXPIPE_BIN=$T/two/bin/expipe"
  _w_status
  [[ $REPLY == *$'\ncli: '$T/two/bin/expipe$'\n'*$'\ncli version: '$version$'\nruntime version: '$version$'\nwarning: the runtime belongs to another build than the CLI: '$T/one/lib/expipe/ebin$'\n'*" $T/two/bin/expipe --runtime stop"$'\nsession: '$W_SOCKET$'\nruntime: running, process '$vm$', 1 calls\n' ]] ||
    t_fail "status after the switch: $REPLY"
  _w_running "after status"; t_eq $W_INFO[os_pid] $vm "status leaves the runtime alone"
  _w_answers two; _w_answers two
  _w_running "second build"; [[ $W_INFO[os_pid] != $vm ]] || t_fail "the old VM still serves"
  t_eq $W_INFO[ebin] $T/two/lib/expipe/ebin "the runtime of the second build"
  _w_status; [[ $REPLY != *warning* ]] || t_fail "no difference any more: $REPLY"

  # PATH, another version.
  t_run "unset EXPIPE_BIN; path=($T/three/bin \$path)"
  _w_status
  [[ $REPLY == *$'\ncli version: 9.9.9\nruntime version: '$version$'\nwarning: '* ]] || t_fail "status: $REPLY"
  # The command that it recommends works as it is printed.
  n=${${(M)${(f)REPLY}:#  to end it,*}##*: }
  t_eq "$n" "$T/three/bin/expipe --runtime stop" "recommendation"
  t_run "$n"; _w_until 5 "the runtime has ended" _w_gone
  _w_answers three; _w_running "third build"
  t_eq "$W_INFO[ebin] $W_INFO[requests]" "$T/three/lib/expipe/ebin 1" "the first call is warm"

  # EXPIPE_LIBEXEC selects the launchers, and with them the code beside them.
  t_run "export EXPIPE_LIBEXEC=$T/two/lib/expipe/libexec"
  _w_status
  [[ $REPLY == *$'\ncli version: '$version$'\n'*$'\nwarning: '* ]] || t_fail "other launchers: $REPLY"
  _w_answers two; _w_answers two; _w_running "code of the second build"
  t_eq $W_INFO[ebin] $T/two/lib/expipe/ebin "the client of the third build runs it"
  _w_status; [[ $REPLY != *warning* ]] || t_fail "the runtime is that of these launchers: $REPLY"
  t_run 'unset EXPIPE_LIBEXEC'

  # And back, by PATH.
  t_run 'path=("${(@)path[2,-1]}")'
  _w_answers one; _w_answers one; _w_running "first build again"
  t_eq $W_INFO[ebin] $T/one/lib/expipe/ebin "the runtime of the first build"
}

# The plugin calls the client by the path that PATH or EXPIPE_BIN gives. Here the directory
# `bin` in it is a link, and another build is beside the link.
test_W24_real_the_directory_bin_is_a_link() {
  [[ -z $T_REAL_SKIP ]] || t_skip "$T_REAL_SKIP"
  t_tmp; _w_build one; _w_build two
  rm -r $T/two/bin; ln -s $T/one/bin $T/two/bin
  mkdir $T/alone; ln -s $T/one/bin $T/alone/bin
  _w_session -r "path=($T/two/bin \$path)"
  _w_answers one; _w_running "through the link"
  local vm=$W_INFO[os_pid] name
  t_eq $W_INFO[ebin] $T/one/lib/expipe/ebin "the runtime"
  for name in alone one two; do t_run "path[1]=$T/$name/bin"; _w_answers one; done
  _w_running "after all"; t_eq "$W_INFO[os_pid] $W_INFO[requests]" "$vm 4" "one runtime for all"
  _w_status; [[ $REPLY != *warning* ]] || t_fail "nothing differs: $REPLY"
}

# If the client knows no build of its own, ending the runtime does not help. What the status
# says instead does.
test_W24_real_status_if_the_launchers_disagree() {
  [[ -z $T_REAL_SKIP ]] || t_skip "$T_REAL_SKIP"
  t_tmp; _w_build one; mkdir $T/empty
  # A checkout in which `ebin` has only one of the two modules.
  mkdir -p $T/tree/bin $T/tree/_build/prod/lib/expipe $T/tree/ebin
  cp ${T_REAL_BIN:A} $T/tree/bin/expipe; cp -R $T_REPO/libexec $T/tree
  cp -R $T_REPO/_build/prod/lib/expipe/ebin $T/tree/_build/prod/lib/expipe
  : > $T/tree/ebin/Elixir.Expipe.Runtime.beam
  _w_session -r "export EXPIPE_BIN=$T/one/bin/expipe"
  _w_answers one; _w_running "first build"
  local vm=$W_INFO[os_pid] var advice
  # Without the module of the one-shot launcher nothing can run, otherwise only the runtime.
  local none=$'\nwarning: the compiled code of the CLI is missing or incomplete, so every call fails\n'
  local why=$'\nwarning: the compiled code of the CLI is incomplete or in two directories, so no call uses the runtime\n'
  for var in EXPIPE_EBIN EXPIPE_LIBEXEC; do
    t_run "export $var=$T/empty"
    _w_status
    [[ $REPLY == *$none"  to use the runtime: unset $var"$'\nsession: '$W_SOCKET$'\nruntime: running, process '$vm$', '*$' calls\n' ]] ||
      t_fail "$var: $REPLY"
    advice=${${(M)${(f)REPLY}:#  to use the runtime: *}#*: }
    t_run "$_w_which > out"; t_last_status
    [[ $REPLY == 127\|* ]] || t_fail "$var, status of a call: $REPLY"
    t_run "$advice"
    _w_answers one; _w_running "after the advice"; t_eq $W_INFO[os_pid] $vm "the runtime is used again"
  done
  t_run "export EXPIPE_BIN=$T/tree/bin/expipe"
  _w_status
  [[ $REPLY == *$why"  to use the runtime: remove the directory $T/tree/ebin"$'\nsession: '* ]] || t_fail "checkout: $REPLY"
  _w_run "$_w_which" $T/tree/_build/prod/lib/expipe/ebin/Elixir.Expipe.CLI.beam$'\n'
  rm -r $T/tree/ebin
  _w_status; [[ $REPLY == *'warning: the runtime belongs to another build'* ]] || t_fail "after the advice: $REPLY"
  rm $T/tree/_build/prod/lib/expipe/ebin/Elixir.Expipe.Runtime.beam
  _w_status
  [[ $REPLY == *$why"  to use the runtime: run 'make clean build' in $T/tree"$'\nsession: '* ]] || t_fail "incomplete checkout: $REPLY"
  rm $T/one/lib/expipe/ebin/Elixir.Expipe.Runtime.beam
  t_run "EXPIPE_BIN=$T/one/bin/expipe"
  _w_status
  [[ $REPLY == *$why$'  to use the runtime: install expipe again\nsession: '* ]] || t_fail "installation: $REPLY"
  _w_answers one
  rm $T/one/lib/expipe/ebin/Elixir.Expipe.CLI.beam
  _w_status
  [[ $REPLY == *$none$'  to use the runtime: install expipe again\nsession: '* ]] || t_fail "no code: $REPLY"
}

# The warning says what the next call would get, also when version and directory are
# the same, and whatever the name of the directory is.
test_W24_real_status_compares_as_a_call_does() {
  [[ -z $T_REAL_SKIP ]] || t_skip "$T_REAL_SKIP"
  local name vm why refused=$'expipe: one-shot: the runtime refused the request'
  for name in plain 'p=1' $'line\nfeed'; do
    T= T_FD=
    t_tmp; _w_build $name
    ln -s $T/$name/bin/expipe $T/bin/expipe
    _w_session -r 'export EXPIPE_DEBUG=1'
    _w_run 'printf abc |> String.upcase()' $'ABC\n'; _w_running "$name"; vm=$W_INFO[os_pid]
    _w_status; [[ $REPLY != *warning* ]] || t_fail "nothing has changed: $REPLY"
    chmod 700 $T/$name/bin/expipe
    # The runtime does not tell a directory whose name would break its answer.
    why='the runtime belongs to another build than the CLI'
    [[ $name != plain ]] || why='the client of this runtime was replaced or changed after the start'
    _w_status; [[ $REPLY == *$'\nwarning: '$why$'\n'*$'\nruntime: running, process '$vm$', 1 calls\n' ]] ||
      t_fail "a changed client: $REPLY"
    _w_run 'printf abc |> String.upcase()' $refused$' (code 7): it belongs to another build\nABC\n'
    _w_run 'printf abc |> String.upcase()' $'ABC\n'; _w_running "$name again"; vm=$W_INFO[os_pid]
    sleep 1.1     # the resolution of the times that the runtime compares
    : > $T/$name/lib/expipe/ebin/new
    _w_status; [[ $REPLY == *$'\nwarning: a directory with the code of this runtime was changed'*$'\nruntime: running, process '$vm$', 1 calls\n' ]] ||
      t_fail "changed code: $REPLY"
    _w_run 'printf abc |> String.upcase()' $refused$' (code 4): a directory with the code of Elixir, Erlang or expipe was changed\nABC\n'
    t_exit
  done
}

# After an upgrade a shell that is open still has the plugin of 0.1.0-rc.1. It divides
# the answer of the runtime at every `=`.
test_W24_real_plugin_of_rc1_reads_the_status() {
  [[ -z $T_REAL_SKIP ]] || t_skip "$T_REAL_SKIP"
  t_tmp; _w_build 'p=1'
  ln -s $T/p=1/bin/expipe $T/bin/expipe
  T_PLUGIN=$T_ROOT/fixtures/plugin-0.1.0-rc.1.zsh _w_session
  _w_run 'printf abc |> String.upcase()' $'ABC\n'; _w_running "new runtime"
  t_run 'expipe-zsh status > st 2>&1; print -r -- $? >> st'
  t_file st
  [[ $REPLY == *$'\nsession: '$W_SOCKET$'\nruntime: running, process '$W_INFO[os_pid]$', 1 calls\n0\n' && $REPLY != *'cli version'* ]] ||
    t_fail "status of the old plugin: $REPLY"
}

# The shell of another session keeps its runtime.
test_W24_real_other_shells_keep_their_runtime() {
  [[ -z $T_REAL_SKIP ]] || t_skip "$T_REAL_SKIP"
  t_tmp
  _w_build one; _w_build two
  ln -s $T/one/bin/expipe $T/bin/expipe
  local two=$T/two/bin/expipe
  W_NOW=a; _w_session
  _w_answers one; _w_running "shell a"; local vm=$W_INFO[os_pid]
  _w_use b
  _w_session
  _w_run 'printf abc |> String.upcase()' $'ABC\n'
  t_run "export EXPIPE_BIN=$two"
  _w_run 'printf abc |> String.upcase()' $'ABC\n'
  _w_run 'printf abc |> String.upcase()' $'ABC\n'
  _w_running "shell b"; t_eq $W_INFO[ebin] ${two:h:h}/lib/expipe/ebin "shell b has the other build"
  _w_use a
  _w_answers one; _w_running "shell a again"
  t_eq "$W_INFO[os_pid] $W_INFO[requests]" "$vm 2" "the runtime of shell a"
}

# The shell leaves a runtime that is still starting. The `elixir` of these tests
# holds every boot until the test lets it go on: boot N makes the directory
# boot.N and waits for the file go.N. The runtime itself would look for its shell
# only in an hour, so nothing but the stop ends it.
_w_gated_session() {  # [t_session option...]
  [[ -z $T_REAL_SKIP ]] || t_skip "$T_REAL_SKIP"
  t_tmp
  mkdir $T/gate
  print -r -- '#!/bin/sh
case "$*" in *Expipe.Runtime.main*) ;; *) exec '${(qq)commands[elixir]}' "$@" ;; esac
g='${(qq)T}'/gate n=1
until mkdir "$g/boot.$n" 2>/dev/null; do n=$((n + 1)); done
echo $$ > "$g/boot.$n/pid"
i=0
until [ -e "$g/go.$n" ]; do
  [ -d "$g" ] && [ $i -lt 1200 ] || exit 1
  i=$((i + 1)); sleep 0.05
done
exec '${(qq)commands[elixir]}' "$@"' > $T/bin/elixir
  chmod +x $T/bin/elixir
  _w_session -r 'export EXPIPE_SESSION_CHECK=3600 EXPIPE_KEEP_LOG=1' "$@"
}
_w_booting() { _w_until 10 "boot $1 begins" test -s $T/gate/boot.$1/pid }
_w_boots() { local -a all=($T/gate/boot.*(N)); REPLY=$#all }
# What the VMs have said about their start and end, for all sessions of the test.
_w_events() {
  local -a files=($T_RT/expipe-*/*.log(N))
  reply=()
  (( ! $#files )) || reply=(${${(M)${(f)"$(cat $files)"}:#*event=*}##*event=})
}
_w_said() { _w_events; (( $#reply >= $1 )) }
# Lets the boots go on. All of them must end without having served.
_w_release_all() {
  local -i n i
  local REPLY
  _w_boots; n=$REPLY
  for (( i = 1; i <= n; i++ )); do : > $T/gate/go.$i; done
  _w_until 20 "the boots end" _w_said $n
  _w_boots; t_eq $REPLY $n "no further VM was launched"
  t_eq "${(j:|:)${(@u)reply}}" 'not_started reason=session_stopped' "what the VMs say"
  _w_until 5 "VM and files are gone" _w_only_logs
}
_w_only_logs() { local -a left=($T_RT/expipe-*/^*.log(ND)); (( ! $#left )) && _w_gone }

test_W21_real_unload_during_a_start() {
  local how
  local -i n
  for how in key interrupted slow; do
    T= T_FD=
    _w_gated_session
    [[ $how != slow ]] || t_run 'export EXPIPE_START_TIMEOUT=1'
    if [[ $how == interrupted ]]; then
      t_ready_count; n=$REPLY
      t_type $'printf abc |> String.upcase()\r'
      _w_booting 1
      t_type $'\C-C'; t_wait_ready $(( n + 1 ))
      t_last_status; [[ $REPLY == 130\|* ]] || t_fail "status after ^C: $REPLY"
    else
      t_type $'printf abc§\C-U'
      _w_booting 1
      [[ $how != slow ]] || _w_until 10 "the start gives up" test -e $W_SOCKET.nostart
    fi
    t_run 'expipe-zsh unload'
    # The stop is over before the boot goes on.
    _w_until 15 "lock and marker are gone: $how" _w_only_logs
    _w_release_all
    t_exit
  done
}

# The stop overtakes the client that the key has just started.
test_W21_real_unload_before_the_start_has_begun() {
  _w_gated_session
  print -r -- '_hold() { [[ $1 != start ]] || until [[ -e $T/work/client-go ]]; do sleep 0.02; done }
  functions[_expipe_manage]=${functions[_expipe_manage]/\$1 --runtime/_hold \$what; \$1 --runtime}' > $T/work/hold.zsh
  t_run '. ./hold.zsh'
  t_type $'printf abc§\C-U'
  t_run 'expipe-zsh unload'
  t_settle 0.5     # a stop that does not wait would be over
  : > $T/work/client-go
  _w_booting 1
  _w_until 15 "the lock is gone" _w_only_logs
  _w_release_all
  t_exit
}

# Loaded again and used at once: another session, which the old stop leaves alone.
test_W21_real_reload_during_a_start() {
  _w_gated_session -r 'export EXPIPE_START_TIMEOUT=60'
  local old=$W_SOCKET vm
  local -i n
  t_type $'printf abc§\C-U'
  _w_booting 1
  t_ready_count; n=$REPLY
  t_type "expipe-zsh unload; source ${(qq)T_PLUGIN}; print -r -- \$EXPIPE_SOCKET > sock"$'\r'
  t_wait_ready $(( n + 1 ))
  _t_drain 1; T_OUT=
  t_type $'printf abc |> String.upcase()\r'
  _w_booting 2
  t_file sock; W_SOCKET=${REPLY%$'\n'}
  [[ -n $W_SOCKET && $W_SOCKET != $old ]] || t_fail "the same socket: $W_SOCKET"
  : > $T/gate/go.2
  t_wait_ready $(( n + 2 )); _w_output
  t_eq "$REPLY" $'ABC\n' "the call after loading again"
  _w_running "the new session"; vm=${W_INFO[os_pid]}
  : > $T/gate/go.1
  _w_until 20 "the old VM ends" _w_said 2
  t_eq "${(j:|:)${(@o)reply}}" 'not_started reason=session_stopped|started reason=none' "what the VMs say"
  _w_run 'printf def |> String.upcase()' $'DEF\n'
  _w_running; t_eq "${W_INFO[os_pid]} ${W_INFO[requests]}" "$vm 2" "still the same VM"
  _t_vms $T_RT; t_eq "$reply" $vm "the only VM"
  t_exit
  _w_until 10 "VM and files are gone" _w_only_logs
}

test_W21_real_load_and_unload_cycles() {
  _w_gated_session
  local -i i
  for i in 1 2 3; do
    t_type $'printf abc§\C-U'
    _w_booting $i
    t_run "expipe-zsh unload; source ${(qq)T_PLUGIN}"
  done
  t_run 'expipe-zsh unload'
  _w_until 15 "all locks are gone" _w_only_logs
  _w_release_all
  t_exit
}

test_W21_real_shell_ends_during_a_start() {
  local how
  for how in exit hangup; do
    T= T_FD=
    _w_gated_session
    t_type $'printf abc§\C-U'
    _w_booting 1
    if [[ $how == exit ]]; then t_exit; else _t_hangup $T; _t_ended; zpty -d $T_NAME; T_FD=; fi
    _w_until 15 "the lock is gone after $how" _w_only_logs
    _w_release_all
  done
}

# The history contract and the editor with a live VM behind every line.
test_W13_real_history_and_editor() {
  _h_sentinel
  _w_session -r 'setopt banghist histignorespace'
  local quoting='printf '\''{}'\'' |> JSON.decode!() |> then(fn _ -> "$USER $(touch NO) '\''quoted'\'' ! &1" end)'
  _w_run "$quoting" $'$USER $(touch NO) \'quoted\' ! &1\n'
  t_type $'\e[A'; t_expect_buffer "$quoting"; t_type $'\e>\C-U'
  _w_run ' printf hidden |> String.upcase()' $'HIDDEN\n'
  _w_run 'printf abc |> String.upcase' $'ABC\n'
  local low="printf abc | expipe '|>' 'String.upcase'"
  _w_run 'r' "$low"$'\nABC\n' '0|0'
  _w_run 'fc -s' "$low"$'\nABC\n' '0|0'
  _w_run 'fc -e true' "$low"$'\nABC\n' '0|0'
  t_run '!!'; _w_output; [[ $REPLY == *$'\nABC\n' ]] || t_fail "!!: $REPLY"
  t_last_status; t_eq "$REPLY" '0|0 0' "status of !!"
  t_type $'\e[A'; t_expect_buffer 'printf abc |> String.upcase'
  t_type '() |> String.reverse()'; _w_run '' $'CBA\n'
  t_refused 'printf x && printf y |> String.upcase' 'not supported before |>'
  t_refused 'printf "$(printf x |> String.upcase)"' 'inside a command substitution'
  _h_sentinel_check
  _w_running; t_eq ${W_INFO[requests]} 8 "all of them were warm"
  t_exit
  t_history_file
  [[ "${(F)reply}" == *hidden* ]] && t_fail "HIST_IGNORE_SPACE: ${(F)reply}"
  t_eq "$reply[1]" "${quoting%%\|>*}| expipe '|>' ${(qq)quoting#*\|> }" "history file, first entry"
  t_eq "$reply[-1]" "printf abc | expipe '|>' 'String.upcase() |> String.reverse()'" "history file, last entry"
}

# A line of three stages typed with the key, twice, in one VM.
test_W13_real_key_in_stages() {
  _w_session
  t_run '_t_made() { print x >> made; printf abc }'
  local line='_t_made |> String.upcase() |> String.reverse() |> String.replace("B", "§")'
  t_type '_t_made§String.upcase()§String.reverse()§String.replace("B", "§")'
  t_expect_buffer "$line"
  _w_run '' $'C§A\n'
  t_type $'\e[A'; t_expect_buffer "$line"
  _w_run '' $'C§A\n'
  t_file made; t_eq "$REPLY" $'x\nx\n' "the producer ran once per Enter"
  _w_running "after two calls"; t_eq ${W_INFO[requests]} 2 "both calls were warm"
  t_run 'fc -ln -1 > last'
  t_file last; t_eq "$REPLY" "_t_made | expipe '|>' ${(qq)line#*\|> }"$'\n' "generated command"
}

# What loading exports, and when it does not. No VM is needed here.
test_W14_real_session_export() {
  local uid=$EUID
  # An inherited session is replaced; loading writes nothing.
  _w_session -r '[[ -e $T/ctl/pid ]] || export EXPIPE_SOCKET=/tmp/other.sock EXPIPE_SESSION_PID=1'
  [[ $W_SOCKET == $T_RT/expipe-$uid/$(<$T/ctl/pid)-[0-9a-f](#c8).sock ]] || t_fail "socket: $W_SOCKET"
  t_run 'printenv EXPIPE_SESSION_PID > pid'; t_file pid; t_eq "$REPLY" $(<$T/ctl/pid)$'\n' "session process"
  t_eq "$(ls -A $T_RT)" '' "loading writes no file"
  # `exec zsh` keeps the process and with it the session.
  t_ready_count; local -i n=$REPLY
  t_type $'exec '${(qq)T_ZSH}$' -d -i\r'; t_wait_ready $(( n + 1 ))
  t_eq "$(<$T/ctl/socket)" $W_SOCKET "the same socket after exec"
  # Someone else's value is neither used nor removed.
  t_run 'EXPIPE_SOCKET=/tmp/mine.sock; expipe-zsh status > st; expipe-zsh unload; print -r -- ${EXPIPE_SOCKET-} ${EXPIPE_SESSION_PID-} > env'
  t_file st; [[ $REPLY == *'session: off (EXPIPE_SOCKET or EXPIPE_SESSION_PID was changed in this shell)'* ]] || t_fail "status: $REPLY"
  t_file env; t_eq "$REPLY" $'/tmp/mine.sock\n' "unload leaves foreign values"
  t_exit
  # Off, and why.
  local -a off=(
    'export EXPIPE_ONESHOT=1' 'EXPIPE_ONESHOT is set'
    "export XDG_RUNTIME_DIR=\$T/$(printf 'x%.0s' {1..80}); mkdir -p \$XDG_RUNTIME_DIR" 'the socket path would have * bytes, more than 100: *'
    'export EXPIPE_BIN=$T/bin/spy' 'the CLI is a script, not the native client'
    'export EXPIPE_BIN=/nowhere/expipe' 'no CLI'
  )
  local rc reason
  for rc reason in $off; do
    T= T_FD=
    _w_session -r 'export EXPIPE_SOCKET=/tmp/other.sock EXPIPE_SESSION_PID=1' -r "$rc"
    t_eq "$W_SOCKET" '' "no session with: $rc"
    t_run 'expipe-zsh status > st'
    t_file st; [[ $REPLY == *$'\nsession: off ('${~reason}$')\n' ]] || t_fail "status with $rc: $REPLY"
    t_run 'printenv EXPIPE_SESSION_PID > pid'; t_file pid; t_eq "$REPLY" '' "inherited session with: $rc"
    t_exit
  done
  # XDG_RUNTIME_DIR that cannot be used, TMPDIR with slashes at the end.
  local short dir
  for dir in /nowhere relative /; do
    T= T_FD=
    t_tmp; short=$(mktemp -d /tmp/xw.XXXXXX); _t_own $short
    _w_session -r "export XDG_RUNTIME_DIR=$dir TMPDIR=$short//"
    [[ $W_SOCKET == $short/expipe-$uid/* ]] || t_fail "TMPDIR: $W_SOCKET"
    t_exit
  done
}

# Loading, a warm call, the exit hook of others and unload, under the options
# that change how Zsh reads the plugin.
test_W15_real_unusual_options() {
  _w_session -r 'setopt ksh_arrays sh_word_split no_unset warn_create_global warn_nested_var err_return glob_subst sh_glob rc_quotes csh_junkie_quotes extended_glob ksh_glob; alias -g -- "|=| "; unalias -m "*"' \
    -r '_other() { print -n bye > $T/ctl/bye }; zshexit_functions=(_other); options=("${(@kv)options[@]}")'
  [[ -n $W_SOCKET ]] || t_fail "no session"
  t_type 'printf abc§String.upcase()'; _w_run '' $'ABC\n' '0|0'     # KSH_ARRAYS
  _w_running
  t_run 'echo x'; _w_output
  t_visible $'\nx\n'
  t_screen; [[ $REPLY == *_expipe* ]] && t_fail "a message of the plugin: $REPLY"
  t_exit
  _w_until 10 "VM ends" _w_gone
  t_eq "$(<$T/ctl/bye)" bye "the exit hook of others ran"
}

# A user's ERR trap, on the paths that only the native client takes: the key
# starts the runtime, a warm call, status, and unload while it runs.
test_W15_real_err_trap() {
  _w_session -r '_t_err() { print -r -- "${(j: < :)funcstack[2,-1]}" >> $T/err }; TRAPZERR() { _t_err }'
  t_type 'printf abc§String.upcase()'; _w_run '' $'ABC\n' '0|0 0'
  _w_running "after the first call"
  _w_run 'printf abc |> String.upcase()' $'ABC\n'
  t_run 'expipe-zsh status'; t_visible 'runtime: running'
  t_run 'expipe-zsh unload'
  _w_until 10 "VM ends" _w_gone
  t_run 'true'
  [[ ! -e $T/err ]] || t_fail "the trap ran: $(<$T/err)"
  t_run 'false'; t_eq "$(<$T/err)" 'TRAPZERR' "the user's own command"
}
