#!/usr/bin/env zsh
# Ends interactive shells by hangup signals in quick succession, many times,
# and counts what became of their resident runtimes. Too long for the test
# suite; case W12 in docs/ACCEPTANCE.md. Run `make build` first.
#
#   zsh scripts/hangup-loop.zsh [--runs N] [--signal NAME] [--signals N] [--gap US]
#                               [--check S] [--jobs N] [--load N]
#                               [--seconds S]
#
#   --runs N      shells to end (default 200)
#   --signal NAME HUP (default), or KILL for shells that never run the hook
#   --signals N   signals per shell; default: 2 and 3 in turn
#   --gap US      the next signal follows after a random time up to this many
#                 microseconds (default 500). Without a gap signals can merge.
#   --check S     EXPIPE_SESSION_CHECK of the runtimes (default 1)
#   --jobs N      shells at the same time (default 4)
#   --load N      busy loops at the same time (default 0)
#   --seconds S   stop early after this time (default: no limit)
#
# EXPIPE_EBIN selects another build of the runtime, for a comparison.
#
# A run is good if the VM, the socket and the lock file are gone within the
# check interval plus 3 seconds. "by the hook" and "by the watch" say who was
# first, from the lifecycle log. Exit status 1 if anything was left behind.

emulate -R zsh
setopt extendedglob no_monitor
typeset -g T_RESULT_DIR
source ${0:A:h:h}/test/zsh/lib.zsh || exit 1
source ${0:A:h:h}/test/zsh/runtime.test.zsh || exit 1

typeset -gA o=(runs 200 signal HUP signals '2 or 3' gap 500 check 1 jobs 4 load 0 seconds 0)
while (( $# )); do
  case $1:$2 in
    (--(runs|signals|check|jobs):<1->) ;;
    (--(gap|load|seconds):<->) ;;
    (--signal:(HUP|KILL)) ;;
    (*)
      print -ru2 -- "usage: hangup-loop.zsh [--runs N] [--signal HUP|KILL] [--signals N] [--gap US] [--check S] [--jobs N] [--load N] [--seconds S]"
      exit 2 ;;
  esac
  o[${1#--}]=$2; shift 2
done
T_REQUIRE_REAL=1
t_real_probe
[[ -z $T_REAL_FAIL ]] || { print -ru2 -- "$T_REAL_FAIL"; exit 1 }
[[ ${T_REAL_BIN:A:t} != expipe-oneshot ]] || { print -ru2 -- "needs the native client"; exit 1 }

# One shell. Writes hook, watch or left to $T_RESULT_DIR/end.
_one() {  # signals
  _w_session -r "export EXPIPE_KEEP_LOG=1 EXPIPE_SESSION_CHECK=$o[check]" \
    -r "${EXPIPE_EBIN:+export EXPIPE_EBIN=${(qq)EXPIPE_EBIN}}"
  _w_run 'printf abc |> String.upcase()' $'ABC\n'
  [[ -S $W_SOCKET && -e $W_SOCKET.lock ]] || t_fail "no socket or lock file"
  local pid=$(<$T/ctl/pid) end=left
  local -F until_
  kill -$o[signal] $pid
  repeat $(( $1 - 1 )); do
    until_=$(( EPOCHREALTIME + RANDOM / 32768. * o[gap] / 1000000 ))
    while (( EPOCHREALTIME < until_ )); do :; done
    kill -$o[signal] $pid 2>/dev/null
  done
  until_=$(( EPOCHREALTIME + o[check] + 3 ))
  while (( EPOCHREALTIME < until_ )); do
    if [[ ! -e $W_SOCKET && ! -e $W_SOCKET.lock ]] && _w_gone; then
      end=other
      case ${"$(<$W_SOCKET.log)"##*reason=} in
        (terminated) end=hook ;;
        (session_ended) end=watch ;;
      esac
      break
    fi
    zselect -t 5
  done
  kill -0 $pid 2>/dev/null && t_fail "the shell is still there"
  print -r -- $end > $T_RESULT_DIR/end
}

typeset -ga burners dirs batch jobs_
typeset -gA count=(hook 0 watch 0 other 0 left 0 error 0)
# Ends what is left of one shell, by force if need be.
_tidy() {  # result directory
  dirs=(); [[ -f $1/dirs ]] && dirs=(${(f)"$(<$1/dirs)"})
  _t_reap 0 $dirs
  rm -rf $1 $dirs
}
# Whatever ends the script: no busy loop, shell, VM or directory stays.
_stop() {
  local res
  trap '' HUP INT TERM
  (( $#burners )) && kill $burners 2>/dev/null
  (( $#jobs_ )) && { kill $jobs_ 2>/dev/null; wait $jobs_ 2>/dev/null }
  for res in $batch; do _tidy $res; done
}
trap _stop EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM
repeat $o[load]; do ( while :; do :; done ) & burners+=($!); done

typeset -i n=0
typeset -F t0=$EPOCHREALTIME
typeset res end
while (( n < o[runs] && ( o[seconds] == 0 || EPOCHREALTIME - t0 < o[seconds] ) )); do
  while (( $#batch < o[jobs] && n < o[runs] )); do
    (( ++n ))
    res=$(mktemp -d "${TMPDIR:-/tmp}/expipe-result.XXXXXX") || exit 1
    batch+=($res)
    # A seed per run: a subshell inherits the state of the generator.
    ( T_RESULT_DIR=$res RANDOM=$n; _one ${${o[signals]:#2 or 3}:-$(( 2 + n % 2 ))} ) > $res/log 2>&1 &
    jobs_+=($!)
  done
  wait $jobs_
  for res in $batch; do
    end=error
    [[ -s $res/end ]] && end=$(<$res/end)
    (( ++count[$end] ))
    [[ $end == error ]] && sed 's/^/# /' $res/log
    _tidy $res
  done
  batch=() jobs_=()
done
printf '%d shells, %s %s, gap up to %d us, check %d s, %d at a time, load %d, %.0f s: ' \
  $n $o[signal] "$o[signals] times" $o[gap] $o[check] $o[jobs] $o[load] $(( EPOCHREALTIME - t0 ))
print -r -- "stopped by the hook $count[hook], by the watch $count[watch], otherwise $count[other]; left behind $count[left]; errors $count[error]"
(( count[left] + count[error] + count[other] == 0 ))
