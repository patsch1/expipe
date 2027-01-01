# Tests of the runner itself: when the end-to-end group runs, is skipped or
# fails the run. They start run.zsh again, but only with --probe or with a
# selection that never starts a session, and with fake CLIs; no Elixir needed.
# The harness tests do start sessions, in a copy of the runner.
# (Names must not contain "_real_", which marks the end-to-end group.)

# Run a runner in a clean environment. Sets R_OUT (stdout and stderr) and R_RC.
typeset -g R_OUT R_RC R_RUN=$T_ROOT/run.zsh R_PATH
_t_runner() {  # [VAR=value ...] -- runner-arg...
  local -a vars
  while [[ $1 != -- ]]; do vars+=("$1"); shift; done
  shift
  [[ -n $T ]] || t_tmp
  [[ -f $T/stub/elixir ]] || t_install_spy
  R_OUT=$(env -i HOME=$T/home TMPDIR=$T PATH=${R_PATH:-$T/stub:/usr/bin:/bin} \
    EXPIPE_TEST_LOCALE=$T_LOCALE EXPIPE_TEST_ZSH=$T_ZSH $vars \
    ${commands[zsh]:-$T_ZSH} $R_RUN "$@" 2>&1)
  R_RC=$?
}
_t_probe_expect() {  # status pattern ("#" is literal here)
  setopt localoptions noextendedglob
  t_eq $R_RC $1 "exit status of the runner, output: $R_OUT"
  [[ $R_OUT == ${~2} ]] || t_fail "unexpected output: $R_OUT"
  (( $#R_OUT < 1000 )) || t_fail "output is not bounded: $#R_OUT characters"
  local -a left=($T/expipe-probe.*(N))
  t_eq "$left" "" "probe directories left behind"
}
R_FAKE=$T_ROOT/fixtures/fake-cli

test_runner_probe_success() {
  _t_runner EXPIPE_TEST_REAL_BIN=$R_FAKE FAKE_CLI=ok -- --probe
  _t_probe_expect 0 "# real CLI: $R_FAKE"
  _t_runner EXPIPE_TEST_REAL_BIN=$R_FAKE FAKE_CLI=ok EXPIPE_TEST_REQUIRE_REAL=1 -- --probe
  _t_probe_expect 0 "# real CLI: $R_FAKE"
}

test_runner_probe_no_built_cli_skips() {
  t_tmp
  # A checkout without _build: the launcher exists, the compiled code does not.
  mkdir -p $T/repo/test/zsh $T/repo/bin
  cp $T_ROOT/run.zsh $T_ROOT/lib.zsh $T/repo/test/zsh/
  cp $T_ROOT/fixtures/fake-cli $T/repo/bin/expipe
  local R_RUN=$T/repo/test/zsh/run.zsh
  _t_runner -- --probe
  _t_probe_expect 0 '*SKIP no built CLI at */repo/bin/expipe*'
  _t_runner EXPIPE_TEST_REQUIRE_REAL=1 -- --probe
  _t_probe_expect 1 '*FAIL *REQUIRE_REAL*no built CLI*'
  # Once built, a broken default CLI is a failure, not a skip.
  mkdir -p $T/repo/_build/prod/lib/expipe/ebin
  : > $T/repo/_build/prod/lib/expipe/ebin/Elixir.Expipe.CLI.beam
  _t_runner FAKE_CLI=status -- --probe
  _t_probe_expect 1 '*FAIL *got exit status 3*'
}

test_runner_probe_no_elixir_skips() {
  t_tmp
  # /usr/bin may contain elixir, so link just the tools the runner needs.
  local c; for c in env grep head locale mktemp rm sh; do ln -s ${commands[$c]} $T/bin/$c; done
  local R_PATH=$T/bin
  _t_runner EXPIPE_TEST_REAL_BIN=$R_FAKE FAKE_CLI=ok -- --probe
  _t_probe_expect 0 '*SKIP elixir not on PATH'
  _t_runner EXPIPE_TEST_REAL_BIN=$R_FAKE FAKE_CLI=ok EXPIPE_TEST_REQUIRE_REAL=1 -- --probe
  _t_probe_expect 1 '*FAIL *REQUIRE_REAL*elixir not on PATH'
}

test_runner_probe_configured_missing_binary_fails() {
  t_tmp
  : > $T/not-executable
  local bin
  for bin in $T/missing $T/not-executable $T/work; do
    _t_runner EXPIPE_TEST_REAL_BIN=$bin -- --probe
    _t_probe_expect 1 "*FAIL EXPIPE_TEST_REAL_BIN is not an executable file: $bin"
  done
}

test_runner_probe_wrong_output_fails() {
  _t_runner EXPIPE_TEST_REAL_BIN=$R_FAKE FAKE_CLI=wrong -- --probe
  _t_probe_expect 1 '*FAIL *expected ABC*output: WRONG'
  _t_runner EXPIPE_TEST_REAL_BIN=$R_FAKE FAKE_CLI=flood -- --probe
  _t_probe_expect 1 '*FAIL *expected ABC*output: FLOOD*...'
}

test_runner_probe_nonzero_exit_fails() {
  _t_runner EXPIPE_TEST_REAL_BIN=$R_FAKE FAKE_CLI=status -- --probe
  _t_probe_expect 1 '*FAIL *got exit status 3, output: ABC'
}

test_runner_probe_timeout_fails_and_reaps() {
  t_tmp
  local -F t0=$EPOCHREALTIME
  _t_runner EXPIPE_TEST_REAL_BIN=$R_FAKE FAKE_CLI=hang FAKE_PIDS=$T/pids \
    EXPIPE_TEST_PROBE_TIMEOUT=2 -- --probe
  _t_probe_expect 1 '*FAIL *timed out after 2s*'
  (( EPOCHREALTIME - t0 < 20 )) || t_fail "the timeout was not applied"
  [[ -s $T/pids ]] || t_fail "the fake CLI did not start"
  local pid stat
  for pid in ${=$(<$T/pids)}; do
    stat=$(ps -o stat= -p $pid)
    [[ -z $stat || $stat == Z* ]] || { kill -KILL $pid; t_fail "process $pid survived: $stat" }
  done
}

# The harness itself, with the small tests of fixtures/harness.test.zsh: tests
# with a mistake must fail, and nothing of them may stay. Sets R_OUT and R_RC.
# This cannot hang: the inner run is killed after 60 seconds.
_t_harness() {  # [VAR=value ...] -- test-name...
  [[ -n $T ]] || t_tmp
  mkdir -p $T/suite
  cp $T_ROOT/run.zsh $T_ROOT/lib.zsh $T_ROOT/fixtures/harness.test.zsh $T/suite/
  cp -R $T_ROOT/fixtures $T/suite/
  : > $T/pids
  local -a vars
  while [[ $1 != -- ]]; do vars+=("$1"); shift; done
  shift
  env -i HOME=$T/home TMPDIR=$T PATH=/usr/bin:/bin F_PIDS=$T/pids \
    EXPIPE_TEST_LOCALE=$T_LOCALE EXPIPE_TEST_ZSH=$T_ZSH EXPIPE_TEST_PLUGIN=$T_PLUGIN \
    EXPIPE_TEST_TIMEOUT=4 $vars \
    ${commands[zsh]:-$T_ZSH} $T/suite/run.zsh "$@" > $T/out 2>&1 &
  local -i runner=$!
  local -F deadline=$(( t_clock() + 60 ))
  while kill -0 $runner 2>/dev/null; do
    if (( t_clock() > deadline )); then
      _t_procs $runner; kill -KILL ${(k)T_PROCS} 2>/dev/null
      t_fail "the runner hangs: $(<$T/out)"
    fi
    zselect -t 5
  done
  wait $runner; R_RC=$?
  R_OUT=$(<$T/out)
  local -a left=($T/expipe-test.*(N) $T/expipe-result.*(N))
  t_eq "$left" '' "directories left behind"
  if _t_procs ${=$(<$T/pids)}; then
    kill -KILL ${(k)T_PROCS}
    t_fail "processes survived: ${(kv)T_PROCS}, output: $R_OUT"
  fi
  return 0
}
_t_harness_fails() {  # test-name pattern [VAR=value...]
  setopt localoptions noextendedglob
  _t_harness "${@:3}" -- $1
  t_eq $R_RC 1 "exit status for $1, output: $R_OUT"
  [[ $R_OUT == *'not ok 1 - '*${~2}*'# pass 0, fail 1, skip 0' ]] || t_fail "output for $1: $R_OUT"
}

test_runner_passes_tests_whose_shells_end() {
  _t_harness -- ok_
  t_eq $R_RC 0 "exit status, output: $R_OUT"
  [[ $R_OUT == *'# pass 2, fail 0, skip 0' ]] || t_fail "unexpected output: $R_OUT"
}

# Regression: Zsh can miss a Ctrl+C that arrives right after a prompt until the next key
# comes. The harness must not run into a timeout then.
test_runner_interrupt_that_zsh_has_not_noticed() {
  _t_harness -- unseen_interrupt
  t_eq $R_RC 0 "exit status, output: $R_OUT"
  [[ $R_OUT == *'# pass 2, fail 0, skip 0' ]] || t_fail "unexpected output: $R_OUT"
}

# Regression: this used to pass after the timeout, without a message.
test_runner_shell_that_does_not_exit_fails() {
  _t_harness_fails bad_multiline \
    '*the shell did not exit within 4s after Ctrl+D*editor buffer: *echo first*alive: *zsh*--- transcript*'
  _t_harness_fails bad_shell_ignores \
    '*the shell did not exit within 4s after Ctrl+D*alive: *sleep 611*alive: *sleep 612*'
  t_eq ${#${=$(<$T/pids)}} 3 "the processes that must be gone"
}

# A shell that never becomes ready is a failure, whatever limit its start has, and the
# message says how far it came and what it was doing.
test_runner_start_that_hangs_fails() {
  local -F t0=$(( t_clock() ))
  _t_harness_fails bad_start_hangs_in_zshrc \
    '*timeout waiting for editor ready ?#1?: the shell did not start within 4s*.zshrc began after *s*alive: *sleep 615*'
  local -a pids=(${=$(<$T/pids)})
  t_eq $#pids 1 "the process that must be gone"
  [[ $R_OUT != *'.zshrc ended'* ]] || t_fail "a phase that was not reached: $R_OUT"
  _t_harness_fails bad_start_hangs_in_a_hook \
    '*timeout waiting for editor ready ?#1?: the shell did not start within 6s*.zshrc ended after *s*first prompt hook after *s*alive: *sleep 616*'
  (( t_clock() - t0 < 40 )) || t_fail "the limits were not applied"
  _t_harness_fails bad_start_ends '*the shell ended before its editor was ready*'
}
test_runner_limit_of_the_start_is_separate() {
  _t_harness -- slow_start_with_a
  t_eq $R_RC 0 "exit status, output: $R_OUT"
  [[ $R_OUT == *'# slowest start of a shell: '[5-9].*' s in slow start with a limit of its own'*'# pass 1, fail 0, skip 0' ]] ||
    t_fail "unexpected output: $R_OUT"
  _t_harness_fails bad_slow_start '*the shell did not start within 4s*'
  _t_harness_fails bad_slow_step '*timeout waiting for editor ready ?#2?*'
}

# The limits count the time that the harness has watched. Somebody sets the clock eight hours
# forward: that is no time that a test has taken. Backward: a limit is still a limit.
test_runner_clock_step_forward_ends_no_test() {
  _t_harness F_CLOCK=28800 -- test_clock_step
  t_eq $R_RC 0 "exit status, output: $R_OUT"
  [[ $R_OUT == *'# pass 2, fail 0, skip 0' ]] || t_fail "unexpected output: $R_OUT"
}
test_runner_clock_step_backward_extends_no_limit() {
  _t_harness_fails bad_clock_step_and_no_prompt '*timeout waiting for editor ready ?#2?*' \
    F_CLOCK=-28800 EXPIPE_TEST_LIMIT=20
  _t_harness_fails bad_clock_step_and_no_end '*the test did not end within 6s*' \
    F_CLOCK=-28800 EXPIPE_TEST_LIMIT=6
}
test_runner_sleep_of_the_computer_ends_no_test() {
  _t_harness F_PAUSE=11 EXPIPE_TEST_LIMIT=10 -- computer_sleeps
  t_eq $R_RC 0 "exit status, output: $R_OUT"
  [[ $R_OUT == *'# pass 1, fail 0, skip 0' ]] || t_fail "unexpected output: $R_OUT"
}

test_runner_failed_test_leaves_no_process() {
  _t_harness_fails bad_assertion '*wrong on purpose*'
  t_eq ${#${=$(<$T/pids)}} 3 "the processes that must be gone"
  _t_harness_fails bad_never_ends '*the test did not end within 8s*' EXPIPE_TEST_LIMIT=8
  t_eq ${#${=$(<$T/pids)}} 3 "the processes that must be gone"
}

test_runner_session_left_open_must_be_able_to_end() {
  _t_harness_fails bad_left_open '*did not exit within 4s after exit ?at the end of the test?*'
}

test_runner_foreground_program_left_running_fails() {
  _t_harness_fails bad_foreground '*timeout waiting for a prompt after Ctrl+C at the end of the test*alive: *sleep 613*'
  local -a pids=(${=$(<$T/pids)})
  t_eq $#pids 1 "the processes that must be gone"
}

test_runner_accidental_success_fails() {
  _t_harness_fails bad_no_assertion '*the test made no assertion*'
  _t_harness_fails bad_failure_in '*wrong on purpose*an assertion failed in a subshell*'
  _t_harness_fails bad_leaves_early '*the test left before its end*'
  _t_harness -- no-such-test
  t_eq $R_RC 1 "a pattern that selects nothing, output: $R_OUT"
}

# A crash of Zsh, for example because of the plugin, must not look like an exit.
test_runner_shell_that_crashes_fails() {
  local t
  for t in bad_killed_in bad_crash_before_t bad_crash_in_an bad_crash_of; do
    _t_harness_fails $t '*the shell did not end by itself: it crashed or was killed*'
  done
}
test_runner_shell_that_crashes_before_c_exit_fails() {
  _t_harness_fails bad_crash_before_c '*the shell did not end by itself: it crashed or was killed*' \
    F_COMPAT=$T_REPO/test/compat/lib.zsh
}
test_runner_closed_terminal_hides_no_crash() {
  local t
  for t in bad_closed_after bad_closed_then; do
    _t_harness_fails $t '*the test closed the terminal of a shell without a look at how it ended*'
  done
}
test_runner_shell_that_is_killed_on_purpose_passes() {
  _t_harness F_COMPAT=$T_REPO/test/compat/lib.zsh -- dead_
  t_eq $R_RC 0 "exit status, output: $R_OUT"
  [[ $R_OUT == *'# pass 8, fail 0, skip 0' ]] || t_fail "unexpected output: $R_OUT"
}

test_runner_failure_is_no_skip() {
  _t_harness_fails bad_failure_then '*wrong on purpose*an assertion failed in a subshell*'
  _t_harness_fails bad_status_of '*the test ended with status 77 without t_skip*'
  _t_harness -- test_skips
  t_eq $R_RC 0 "a skip, output: $R_OUT"
  [[ $R_OUT == *'ok 1 - skips # SKIP for a reason'* ]] || t_fail "unexpected output: $R_OUT"
}

test_runner_unknown_command_fails() {
  _t_harness_fails bad_unknown '*command not found: t_visibel x*'
}

test_runner_every_pattern_must_select() {
  setopt localoptions noextendedglob
  _t_harness -- ok_ends no-such-test ok_left 'no-*-other'
  t_eq $R_RC 1 "exit status, output: $R_OUT"
  t_eq "$R_OUT" 'run.zsh: no test matches: no-such-test no-*-other' "nothing runs"
  _t_harness EXPIPE_TEST_REQUIRE_REAL=1 -- ok_ends no-such-test
  t_eq $R_RC 1 "with EXPIPE_TEST_REQUIRE_REAL, output: $R_OUT"
  [[ $R_OUT == *'no test matches: no-such-test'* ]] || t_fail "unexpected output: $R_OUT"
}

# Interrupt the runner while a test waits. Nothing of it may stay.
_t_interrupted() {  # key|INT|TERM|HUP status
  T=; t_tmp
  mkdir -p $T/suite; cp -R $T_ROOT/{run.zsh,lib.zsh,fixtures} $T/suite/
  cp $T_ROOT/fixtures/harness.test.zsh $T/suite/
  : > $T/pids
  # A bystander: only what the run has made may go.
  mkdir $T/expipe-test.other
  local -a cmd=(env -i HOME=$T/home TMPDIR=$T PATH=/usr/bin:/bin F_PIDS=$T/pids
    EXPIPE_TEST_LOCALE=$T_LOCALE EXPIPE_TEST_ZSH=$T_ZSH EXPIPE_TEST_PLUGIN=$T_PLUGIN
    ${commands[zsh]:-$T_ZSH} $T/suite/run.zsh waits)
  # In a terminal, where Ctrl+C reaches the whole foreground group.
  zpty -b expipe_inner "print \$sysparams[pid] > ${(qq)T}/runner; ${(j: :)${(@qq)cmd}} > ${(qq)T}/out 2>&1; print \$? > ${(qq)T}/rc" ||
    t_fail "cannot start zpty"
  local -F deadline=$(( t_clock() + 20 ))
  until [[ -s $T/pids ]]; do
    (( t_clock() > deadline )) && t_fail "the test did not start: $(<$T/out)"
    zselect -t 5
  done
  local pids=($(<$T/pids)) runner
  runner=$(ps -A -o pid=,ppid=,command= | awk -v p=$(<$T/runner) '$2 == p && /run.zsh waits/ { print $1; exit }')
  [[ -n $runner ]] || t_fail "no runner"
  if [[ $1 == key ]]; then zpty -w -n expipe_inner $'\C-C'; else kill -$1 $runner; fi
  deadline=$(( t_clock() + 20 ))
  while kill -0 $runner 2>/dev/null; do
    (( t_clock() > deadline )) && { kill -KILL $runner; t_fail "the runner goes on after $1: $(<$T/out)" }
    zselect -t 5
  done
  zselect -t 20
  local -a left=($T/expipe-*(N:t))
  if _t_procs $pids; then kill -KILL ${(k)T_PROCS}; t_fail "processes survived $1: ${(kv)T_PROCS}"; fi
  t_eq "$left" 'expipe-test.other' "directories after $1, output: $(<$T/out)"
  [[ $1 == key ]] || t_eq "$(<$T/rc)" $2 "exit status after $1"
  [[ "$(<$T/out)" == *'interrupted'* && "$(<$T/out)" != *'# pass '* ]] || t_fail "output after $1: $(<$T/out)"
  zpty -d expipe_inner
}
test_runner_interrupted_run_leaves_nothing() {
  _t_interrupted INT 130; _t_interrupted TERM 143; _t_interrupted HUP 129; _t_interrupted key 130
}

test_runner_switch_off_skips() {
  # The switch wins over a CLI that exists, and over a broken one.
  _t_runner EXPIPE_TEST_REAL=0 EXPIPE_TEST_REAL_BIN=$R_FAKE FAKE_CLI=ok -- --probe
  _t_probe_expect 0 '*SKIP switched off by EXPIPE_TEST_REAL=0'
  _t_runner EXPIPE_TEST_REAL=0 EXPIPE_TEST_REAL_BIN=$T/missing -- A01
  _t_probe_expect 0 '*ok 1 - A01 *# SKIP switched off*# pass 0, fail 0, skip 1 ?INCOMPLETE: 1 of 1 not run?'
  _t_runner EXPIPE_TEST_REAL=0 EXPIPE_TEST_REQUIRE_REAL=1 -- --probe
  _t_probe_expect 1 '*FAIL *REQUIRE_REAL*switched off*'
}

# Regression: a broken CLI must fail the run, not turn the group into skips.
test_runner_failed_probe_fails_the_run() {
  _t_runner EXPIPE_TEST_REAL_BIN=$R_FAKE FAKE_CLI=status -- A01
  _t_probe_expect 1 '*not ok 1 - real CLI probe*end-to-end tests not run: 1*# pass 0, fail 1, skip 0'
  [[ $R_OUT == *"A01 "* ]] && t_fail "the end-to-end test was reported: $R_OUT"
  return 0
}

# test_B01_real_bundled_cli_resolution skips itself for any other CLI.
test_runner_require_makes_a_skip_fail() {
  _t_runner EXPIPE_TEST_REAL_BIN=$R_FAKE FAKE_CLI=ok -- bundled_cli
  _t_probe_expect 0 '*# pass 0, fail 0, skip 1 ?INCOMPLETE*'
  _t_runner EXPIPE_TEST_REAL_BIN=$R_FAKE FAKE_CLI=ok EXPIPE_TEST_REQUIRE_REAL=1 -- bundled_cli
  _t_probe_expect 1 '*# pass 0, fail 0, skip 1 ?FAILED: *'
  _t_runner EXPIPE_TEST_REQUIRE_REAL=1 -- no-such-test
  _t_probe_expect 1 '*no end-to-end test is selected*# pass 0, fail 1, skip 0'
}

# A second session in the same directory finds the side channels of the first.
# The harness must wait for the new shell, however slowly that starts.
test_runner_second_session_waits_for_its_own_shell() {
  t_session
  t_type old; t_expect_buffer old; t_type $'\C-U'
  t_run 'print one > out'
  t_exit
  t_session -r 'sleep 1'
  t_type new; t_expect_buffer new; t_type $'\C-U'
  t_run 'print two > out'
  t_file out; t_eq "$REPLY" $'two\n' "the command of the second session has finished"
  t_exit
}
