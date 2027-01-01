# Small tests for the harness itself. runner.test.zsh copies this file next to
# a copy of the runner and runs it there; it is not part of the suite. Most of
# these tests are wrong on purpose and must be reported as failed.

test_ok_ends_its_shell() { t_session; t_run 'echo x'; t_visible x; t_exit }

# The harness ends the shell, whatever the editor holds.
test_ok_left_open() {
  t_session
  t_visible PROMPT
  t_type $'\e[200~echo a\necho b\e[201~'
  T= T_FD= T_NAME=expipe_second
  t_session
  t_type $'true &&\r'
}

# Zsh looks for an interrupt and then waits for a key. One that arrives between
# the two is noticed only when the next key comes. The handler of a descriptor
# runs inside that wait, so an interrupt during the handler has the same effect
# every time. The test ends while the handler of the last prompt is running.
_f_interrupt_unseen() {  # t_session-argument...
  t_session "$@" \
    -r '_f_busy() { zle -F $1; exec {1}<&-; : > $T/ctl/busy; while :; do :; done }' \
    -r '_f_arm() { local fd; exec {fd}< <(print); zle -F $fd _f_busy }' \
    -r 'zle -N _f_arm; bindkey "^Xb" _f_arm'
  t_visible PROMPT
  t_type $'\C-Xb'
  local -F deadline=$(( t_clock() + T_TIMEOUT ))
  while [[ ! -e $T/ctl/busy ]]; do
    (( t_clock() > deadline )) && t_fail "the handler did not run"
    _t_drain 1
  done
}
test_unseen_interrupt() { _f_interrupt_unseen }
test_unseen_interrupt_without_the_plugin() { _f_interrupt_unseen -n }

# Shells that never get to their first prompt. The first hangs in the startup file, the
# second in a hook before the prompt, as a slow prompt framework would.
test_bad_start_hangs_in_zshrc() {
  t_session -r "sh -c 'echo \$\$ >> $F_PIDS; exec sleep 615'"
}
test_bad_start_hangs_in_a_hook() {
  local T_START_LIMIT=6
  t_session -r "_f_h() { sh -c 'echo \$\$ >> $F_PIDS; exec sleep 616' }; precmd_functions+=(_f_h)"
}
test_bad_start_ends() { t_session -r 'exit 3' }
# Slower than the limit of a step, which is 4 seconds in these tests.
_f_slow_start() { t_session -a 'sleep 5'; t_visible PROMPT }
test_slow_start_with_a_limit_of_its_own() { local T_START_LIMIT=20; _f_slow_start }
test_bad_slow_start_without_one() { _f_slow_start }
# The limit of the start is not the one of the steps after it.
test_bad_slow_step() { local T_START_LIMIT=20; t_session; t_run 'sleep 6' }

# A wall clock that somebody sets. With F_CLOCK=SECONDS, EPOCHREALTIME is no longer the
# parameter of Zsh but an expression with another clock in it, which goes on by itself and
# which SIGUSR1 steps by that many seconds. The runner and the test read it as they read
# the real one; each of them is a process with a clock of its own.
if [[ -n $F_CLOCK ]]; then
  zmodload -F zsh/datetime -p:EPOCHREALTIME
  typeset -F SECONDS
  typeset -gF F_OFFSET=0
  typeset -g EPOCHREALTIME='(SECONDS + F_OFFSET)'
  TRAPUSR1() { (( F_OFFSET += F_CLOCK )) }
fi
_f_step_soon() { ( zselect -t 100; kill -USR1 $1 ) & }    # process id; $$ is the runner
test_clock_step_seen_by_the_runner() { t_session; _f_step_soon $$; t_run 'sleep 2'; t_visible PROMPT }
test_clock_step_seen_by_a_wait() { t_session; _f_step_soon $sysparams[pid]; t_run 'sleep 2'; t_visible PROMPT }
test_bad_clock_step_and_no_end() { _f_step_soon $$; t_eq 1 1; while :; do t_settle 1; done }
test_bad_clock_step_and_no_prompt() { t_session; _f_step_soon $sysparams[pid]; t_run 'sleep 618' }
# As when a computer sleeps: for F_PAUSE seconds of the real clock the runner and the test do
# not get to look at it. What the test waits for comes only afterwards. (Not with SIGSTOP:
# Zsh reports a child that was stopped with that status, also when it has ended well.)
[[ -z $F_PAUSE ]] || TRAPUSR2() { sleep $F_PAUSE }
test_computer_sleeps() {
  TRAPUSR2() { sleep $F_PAUSE }
  t_session
  ( zselect -t 50; kill -USR2 $$ $sysparams[ppid]; sleep $F_PAUSE; zselect -t 100; print > $T/ctl/late ) &
  _t_wait_lines $T/ctl/late 1 "the line after the sleep"
  t_visible PROMPT
}

test_bad_multiline_left_in_the_editor() {
  t_session
  t_type $'\e[200~echo first\necho second\e[201~'
  t_expect_buffer $'echo first\necho second'
  t_exit
}

# Neither Ctrl+D nor a hangup ends this shell, nor its two children.
_f_stubborn() {
  t_session
  t_run "trap '' HUP TERM; setopt ignoreeof nohup; sh -c 'echo \$\$ >> pids; exec sleep 611' & sh -c 'echo \$\$ >> pids; exec sleep 612' &"
  local -F deadline=$(( t_clock() + T_TIMEOUT ))
  while _t_lines $T/work/pids; (( REPLY < 2 )); do
    (( t_clock() > deadline )) && t_fail "the children did not start"
    _t_drain 2
  done
  t_run 'echo $$ >> pids'
  cat $T/work/pids >> $F_PIDS      # the outer test looks for them
  t_visible PROMPT
}
test_bad_shell_ignores_the_end() { _f_stubborn; t_exit }
test_bad_assertion_with_a_stubborn_shell() { _f_stubborn; t_eq 1 2 "wrong on purpose" }
test_bad_never_ends() { _f_stubborn; while :; do t_settle 1; done }

# `exit` does nothing here, so the harness cannot end the shell.
test_bad_left_open_and_stuck() { t_session; t_visible PROMPT; t_run 'exit() { : }' }

# A program in the foreground that Ctrl+C does not end.
test_bad_foreground_program() {
  t_session
  t_visible PROMPT
  t_type $'sh -c \'trap "" INT HUP; echo $$ >> pids; exec sleep 613\'\r'
  local -F deadline=$(( t_clock() + T_TIMEOUT ))
  while _t_lines $T/work/pids; (( REPLY < 1 )); do
    (( t_clock() > deadline )) && t_fail "the program did not start"
    _t_drain 2
  done
  cat $T/work/pids >> $F_PIDS
}

test_bad_no_assertion() { t_session; t_run 'echo x' }
test_bad_failure_in_a_subshell() { t_eq 1 1; ( t_eq 1 2 "wrong on purpose" ); return 0 }
test_bad_leaves_early() { t_eq 1 1; exit 0 }

# A shell that did not end by itself: it crashed, or a signal killed it. The tests
# use SIGKILL: a real crash (SIGSEGV) looks the same to the runner, but macOS would
# write a crash report into the home directory of the user on every run.
_f_dies() {  # signal [t_dies]; the pty is closed when this returns
  t_session; $2; t_run 'echo x'; t_visible x
  t_type "kill -$1 \$\$"$'\r'
  local -F deadline=$(( t_clock() + T_TIMEOUT ))
  while zpty -t $T_NAME; do
    (( t_clock() > deadline )) && t_fail "the shell lives on after SIG$1"
    _t_drain 2
  done
}
test_bad_killed_in_the_last_action() { _f_dies KILL }
test_bad_crash_before_t_exit()       { _f_dies KILL; t_exit }
test_bad_crash_in_an_exit_hook() {
  t_session -a 'crash() { kill -KILL $$ }; zshexit_functions+=(crash)'
  t_visible PROMPT; t_exit
}
# The way out of the compatibility suite. Its library needs the downloaded
# plugins, so take only this function from it.
_f_c_exit() { source =(sed -n '/^c_exit() {/,/^}/p' $F_COMPAT); c_exit }
test_bad_crash_before_c_exit() { _f_dies KILL; _f_c_exit }
# A test that closes the terminal itself.
_f_closes() { zpty -d $T_NAME; T_FD= }
test_bad_closed_after_a_crash()        { _f_dies KILL; _f_closes }
test_bad_closed_then_another_session() { _f_dies KILL; _f_closes; T=; t_session; t_exit }
# The other shell of the test, and an inner shell that ends well.
test_bad_crash_of_the_first_of_two() {
  t_session; t_run "${(qq)T_ZSH} -d -i -c 'exit 0'"; t_run '(exit 0)'
  t_visible PROMPT; t_type $'kill -KILL $$\r'; t_settle 0.5
  T= T_FD= T_NAME=expipe_second
  t_session; t_visible PROMPT; t_exit
}
test_dead_on_purpose() { _f_dies KILL t_dies }
test_dead_on_purpose_with_t_exit() { _f_dies KILL t_dies; t_exit }
test_dead_exit_status() { t_session; t_visible PROMPT; t_type $'exit 3\r'; t_settle 0.5; t_exit }
test_dead_c_exit() { t_session; t_visible PROMPT; _f_c_exit; T=; t_session; t_exit }
test_dead_closed_on_purpose() { _f_dies KILL t_dies; _f_closes; T=; t_session; t_exit }
# The hook of the plugin comes first, as without the harness.
test_dead_exit_in_a_function() {
  t_session -r 'f() { exit 3 }; first() { : > $T/ctl/first }; zshexit_functions=(first)'
  t_dies; t_visible PROMPT; t_type $'f\r'; t_exit
  t_eq "$(print $T/ctl/first(N:t))" first "the first hook ran"
}
test_dead_exec() {
  t_session; t_ready_count; local -i n=$REPLY
  t_type "exec ${(qq)T_ZSH} -d -i"$'\r'; t_wait_ready $(( n + 1 )); t_visible PROMPT
}
test_dead_hangup() {
  t_session -a 'print $$ > $T/ctl/pid'; _t_hangup $T; t_visible PROMPT
}

test_bad_failure_then_skip() { ( t_eq 1 2 "wrong on purpose" ); t_skip later }
test_bad_status_of_a_skip() { t_eq 1 1; return 77 }
test_skips() { t_skip "for a reason" }
test_bad_unknown_command() { t_eq 1 1; t_visibel x 2>/dev/null; t_eq 1 1 }

# Waits to be interrupted, with a shell, a child of it and an own directory.
test_waits() {
  t_session
  local d; d=$(mktemp -d ${TMPDIR:-/tmp}/expipe-own.XXXXXX); _t_own $d
  t_run "trap '' HUP TERM; sh -c 'echo \$\$ >> pids; exec sleep 614' &"
  t_run 'echo $$ >> pids'
  local -F deadline=$(( t_clock() + T_TIMEOUT ))
  while _t_lines $T/work/pids; (( REPLY < 2 )); do
    (( t_clock() > deadline )) && t_fail "the child did not start"
    _t_drain 2
  done
  cat $T/work/pids >> $F_PIDS
  while :; do t_settle 1; done
}
