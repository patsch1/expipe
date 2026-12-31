#!/usr/bin/env zsh
# Zsh integration tests for expipe.plugin.zsh.
#
#   zsh test/zsh/run.zsh [ID-or-pattern ...]
#   zsh test/zsh/run.zsh --probe     only check the real CLI, run no tests
#
# Runs every test_* function from test/zsh/*.test.zsh (or those whose name
# contains one of the given patterns, e.g. B01 or 'C0*'), each in its own
# subshell and temporary directory. Output is TAP-like; the exit status is
# non-zero if any test failed.
#
# The end-to-end group (test_*_real_*) needs a built CLI and elixir. Without
# them it is skipped; a CLI that is present but broken, or configured but
# missing, fails the run.
#
# The resident runtime: the editor, history, scan and runner suites use spy or
# fake CLIs and the *_real_* tests of e2e.test.zsh the one-shot path; the
# test_W*_real_* tests of runtime.test.zsh run with a live VM. They need the
# native client: if bin/expipe was built as the one-shot launcher on purpose
# (a symlink), they do not apply and are not counted as skipped. A test that
# leaves a VM behind fails, and so does one that asserts nothing, that calls an
# unknown command, or whose shell does not end or crashes. An interrupted run
# (Ctrl+C, SIGTERM, SIGHUP) removes what it has made. Environment:
#   EXPIPE_TEST_ZSH       zsh binary for the child shells (default: zsh on PATH)
#   EXPIPE_TEST_REAL_BIN  real CLI for the end-to-end group (default: bin/expipe)
#   EXPIPE_TEST_REAL=0    skip the end-to-end group on purpose
#   EXPIPE_TEST_REQUIRE_REAL=1  fail if the end-to-end group does not run or
#                         if any test is skipped
#   EXPIPE_TEST_LIMIT     seconds per test (default 180)
#   EXPIPE_TEST_PROBE_TIMEOUT  seconds for the real CLI check (default 60)
#   EXPIPE_TEST_TIMEOUT   seconds per wait (default 10)
#   EXPIPE_TEST_START_TIMEOUT  seconds for the first start of a framework in the
#                         compatibility suite (default 30)
#   EXPIPE_TEST_SUITE     directory with the *.test.zsh files to run (default:
#                         this one; test/compat is run by `make test-compat`)
#   EXPIPE_TEST_KEEP=1    keep temporary directories

emulate -R zsh
setopt extendedglob no_monitor
typeset -g T_RESULT_DIR
typeset -gi T_LIMIT=${EXPIPE_TEST_LIMIT:-180}
source ${0:A:h}/lib.zsh || exit 1

# The test that runs now: process id, result directory.
typeset -g RUN_PID RUN_RES
# End the running test, which ends its shells (TRAPEXIT below), and its VMs, and
# remove the directories of the run.
_run_interrupted() {  # status
  trap '' INT TERM HUP
  local -a dirs
  local -F deadline
  print -r -- "# interrupted"
  if [[ -n $RUN_PID ]]; then
    kill -TERM $RUN_PID 2>/dev/null
    deadline=$(( EPOCHREALTIME + 10 ))
    while kill -0 $RUN_PID 2>/dev/null && (( EPOCHREALTIME < deadline )); do zselect -t 5; done
    kill -KILL $RUN_PID 2>/dev/null
  fi
  if [[ -n $T_PROBE_DIR && -d $T_PROBE_DIR ]]; then
    [[ -s $T_PROBE_DIR/pid ]] && kill -KILL -- -$(<$T_PROBE_DIR/pid) 2>/dev/null
    rm -rf $T_PROBE_DIR
  fi
  if [[ -n $RUN_RES ]]; then
    [[ -f $RUN_RES/dirs ]] && dirs=(${(f)"$(<$RUN_RES/dirs)"})
    _t_reap 0 $dirs
    [[ -n $EXPIPE_TEST_KEEP || $#dirs == 0 ]] || rm -rf $dirs
    rm -rf $RUN_RES
  fi
  exit $1
}
trap '_run_interrupted 130' INT
trap '_run_interrupted 143' TERM
trap '_run_interrupted 129' HUP

if [[ $1 == --probe && $# == 1 ]]; then
  t_real_probe
  if [[ -n $T_REAL_FAIL ]]; then print -r -- "# real CLI: FAIL $T_REAL_FAIL"; exit 1; fi
  print -r -- "# real CLI: ${T_REAL_SKIP:+SKIP }${T_REAL_SKIP:-$T_REAL_BIN}"
  exit 0
elif [[ $1 == -* ]]; then
  print -ru2 -- "usage: run.zsh [--probe | ID-or-pattern ...]"; exit 2
fi

local f
for f in ${${EXPIPE_TEST_SUITE:-${0:A:h}}:A}/*.test.zsh; do source $f || exit 1; done

local -a all selected
all=(${(ok)functions[(I)test_*]})
local -a unknown
if (( $# )); then
  local t p
  for p in "$@"; do (( ${#${(M)all:#*${~p}*}} )) || unknown+=("$p"); done
  for t in $all; do
    for p in "$@"; do
      if [[ $t == *${~p}* ]]; then selected+=($t); break; fi
    done
  done
else
  selected=($all)
fi
# (Nothing selected at all is reported below if the end-to-end group must run.)
if (( $#unknown && ($#selected || ! T_REQUIRE_REAL) )) || (( ! $#selected && ! T_REQUIRE_REAL )); then
  print -ru2 -- "run.zsh: no test matches: $unknown"; exit 1
fi
# The case that the group is about a build without the native client.
local -a warm=(${${(M)selected:#test_W*_real_*}:#*_no_client*})

local -i n=0 pass=0 fail=0 skip=0 rc
local name res pid reason
local -a dirs reply starts
local -F deadline slowest=0
local slowest_name
print -r -- "# zsh under test: $T_ZSH ($($T_ZSH --version 2>/dev/null)), locale $T_LOCALE"

if (( ${selected[(I)*_real_*]} )); then
  t_real_probe
  print -r -- "# real CLI: ${${T_REAL_FAIL:+FAIL}:-${T_REAL_SKIP:+SKIP }${T_REAL_SKIP:-$T_REAL_BIN}}"
elif (( T_REQUIRE_REAL )); then
  T_REAL_FAIL="EXPIPE_TEST_REQUIRE_REAL is set, but no end-to-end test is selected"
fi
if (( $#warm )) && [[ -z $T_REAL_FAIL$T_REAL_SKIP ]]; then
  if [[ ${T_REAL_BIN:A:t} == expipe-oneshot ]]; then
    print -r -- "# resident runtime: off, $T_REAL_BIN is the one-shot launcher; not applicable: $#warm tests"
    selected=(${selected:|warm})
  else
    print -r -- "# resident runtime: on in the $#warm test_W*_real_* tests, off in all others"
  fi
fi
if [[ -n $T_REAL_FAIL ]]; then
  local -i total=$#selected
  selected=(${selected:#*_real_*})
  (( ++n, ++fail ))
  print -r -- "not ok $n - real CLI probe"
  print -r -- "  # $T_REAL_FAIL"
  print -r -- "  # end-to-end tests not run: $(( total - $#selected ))"
fi

for t in $selected; do
  (( ++n ))
  name=${${t#test_}//_/ }
  res=$(mktemp -d "${TMPDIR:-/tmp}/expipe-result.XXXXXX")
  RUN_RES=$res
  (
    T_RESULT_DIR=$res
    # A typing mistake in a test. This runs in a child process, and the test may
    # hide its stderr, so the runner reports it.
    command_not_found_handler() { print -r -- "command not found: $*" > $T_RESULT_DIR/failed; return 127 }
    TRAPEXIT() {
      TRAPTERM() { : }; TRAPINT() { : }; TRAPHUP() { : }     # clean up once
      _t_cleanup
      [[ -n $EXPIPE_TEST_KEEP ]] && (( $#T_ALL )) && print -r -- "# kept $T_ALL" >&2
    }
    # So that a test that takes too long, or is interrupted, cleans up. (Not
    # ignored: the shells under test would inherit that.)
    TRAPTERM() { exit 143 }; TRAPINT() { exit 130 }; TRAPHUP() { exit 129 }
    $t || { rc=$?; t_log "the test returned status $rc"; exit $rc }
    _t_finish
  ) > $res/log 2>&1 &
  pid=$! RUN_PID=$pid
  deadline=$(( EPOCHREALTIME + T_LIMIT ))
  while kill -0 $pid 2>/dev/null; do
    if (( EPOCHREALTIME > deadline )); then
      print -r -- "# FAIL: the test did not end within ${T_LIMIT}s" >> $res/log
      : > $res/failed
      kill -TERM $pid 2>/dev/null
      deadline=$(( EPOCHREALTIME + 10 ))
      while kill -0 $pid 2>/dev/null && (( EPOCHREALTIME < deadline )); do zselect -t 5; done
      kill -KILL $pid 2>/dev/null
      break
    fi
    zselect -t 5
  done
  wait $pid; rc=$?
  RUN_PID=
  if (( rc == 0 || rc == 77 )) && [[ -e $res/failed ]]; then
    reason=$(<$res/failed)
    print -r -- "# FAIL: ${reason:-an assertion failed in a subshell}" >> $res/log; rc=1
  elif (( rc == 77 )) && [[ ! -e $res/skip ]]; then
    print -r -- "# FAIL: the test ended with status 77 without t_skip" >> $res/log; rc=1
  elif (( rc == 0 )) && [[ ! -e $res/finished ]]; then
    print -r -- "# FAIL: the test left before its end" >> $res/log; rc=1
  fi
  starts=()
  [[ -f $res/starts ]] && starts=(${(f)"$(<$res/starts)"})
  for reason in $starts; do (( reason > slowest )) && slowest=$reason slowest_name=$name; done
  # Inherited by the tests that follow, which are child processes.
  [[ -f $res/hung ]] && T_HUNG[$(<$res/hung)]=$name
  # The shells are gone, so their VMs must be, too: also after a hangup.
  dirs=()
  [[ -f $res/dirs ]] && dirs=(${(f)"$(<$res/dirs)"})
  if ! _t_reap $(( rc ? 0 : 5 )) $dirs && (( rc == 0 )); then
    print -r -- "# FAIL: a resident VM was left running" >> $res/log
    rc=1
  fi
  [[ -n $EXPIPE_TEST_KEEP || $#dirs == 0 ]] || rm -rf $dirs
  case $rc in
    0)  (( ++pass )); print -r -- "ok $n - $name" ;;
    77) (( ++skip )); reason=$(<$res/skip 2>/dev/null)
        print -r -- "ok $n - $name # SKIP $reason" ;;
    *)  (( ++fail )); print -r -- "not ok $n - $name"
        sed 's/^/  /' $res/log ;;
  esac
  rm -rf $res
  RUN_RES=
done
print -r -- "1..$n"
[[ -z $slowest_name ]] || printf '# slowest start of a shell: %.2f s in %s\n' $slowest $slowest_name
local note
if (( skip )); then
  note=" (INCOMPLETE: $skip of $n not run)"
  (( T_REQUIRE_REAL )) && note=" (FAILED: EXPIPE_TEST_REQUIRE_REAL allows no skips)"
fi
print -r -- "# pass $pass, fail $fail, skip $skip$note"
(( fail == 0 && ! ( skip && T_REQUIRE_REAL ) ))
