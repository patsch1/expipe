#!/usr/bin/env zsh
# Does expipe delay ordinary commands when popular plugins are loaded? Time
# from Enter to the next prompt, in plain Zsh, Oh My Zsh and the full stack of
# test/compat, with and without expipe. Nothing fails because of a time.
#
#   zsh scripts/bench-compat.zsh [SAMPLES [SETUP...]]
#   zsh scripts/bench-compat.zsh --selftest      check only the statistics
#
# SAMPLES: default 50. SETUP: plain, omz, p10k_full (default: all three).
# Needs `make build` and `make fetch-compat`. The statistics are checked on
# known values before every run.
#
# Method: two shells of the same configuration run side by side, one with
# expipe (loaded last) and one without, and the samples alternate between
# them, so a busy machine affects both alike. A line is typed without Enter;
# when the terminal has been quiet for 60 ms, the clock is read and Enter is
# sent. The end is the arrival of a marker (an escape sequence that shows
# nothing) which zle-line-init prints once the prompt is drawn and the editor
# takes input. The script blocks on the terminal meanwhile; it does not poll.
# What a prompt adds asynchronously afterwards is not counted. The first 5
# samples of each command are discarded.
#
# bench-interactive.sh is not used here: it needs its own prompt and exact
# output, and the frameworks print titles and draw prompts of their own.

emulate -R zsh
setopt extendedglob no_monitor
cd ${0:A:h:h} || exit 1

# Median, 95th percentile (nearest rank) and minimum -> reply, milliseconds.
# The samples are whole microseconds: (n) sorts by runs of digits, so it would
# take the digits after a decimal point for a number of their own.
stats() {
  local -a s=(${(n)@})
  reply=($(( ($s[($#s+1)/2] + $s[$#s/2+1]) / 2000.0 )) \
         $(( $s[($#s * 95 + 99) / 100] / 1000.0 )) $(( $s[1] / 1000.0 )))
}
selftest() {
  local -a reply v
  local got
  # Shuffled, with values whose decimals would sort wrongly (2.5 and 2.45).
  for v got in \
      '2500 2450 2050 10000 2449' '2.450 10.000 2.050' \
      '3000 1000 2000 4000' '2.500 4.000 1.000' \
      "$(print {20..1}000)" '10.500 19.000 1.000' \
      '7' '0.007 0.007 0.007'; do
    stats ${=v}
    [[ "$(printf '%.3f %.3f %.3f' $reply)" == $got ]] ||
      { print -ru2 -- "bench-compat: wrong statistics of $v: $reply, expected $got"; return 1 }
  done
}
selftest || exit 1
[[ $1 != --selftest ]] || { print 'bench-compat: the statistics are right'; exit 0 }
typeset -gi runs=${1:-50}
typeset -ga setups=(${@[2,-1]})
(( $#setups )) || setups=(plain omz p10k_full)
typeset -g T_RESULT_DIR=$(mktemp -d "${TMPDIR:-/tmp}/expipe-result.XXXXXX")
source test/zsh/lib.zsh || exit 1
source test/compat/lib.zsh || exit 1
t_real_probe
[[ -z $T_REAL_FAIL$T_REAL_SKIP ]] ||
  { print -u2 -r -- "$T_REAL_FAIL$T_REAL_SKIP"; rm -rf $T_RESULT_DIR; exit 1 }

# Only in this process, not in a subshell or a child of zpty.
typeset -gi MAIN=$sysparams[pid]
TRAPEXIT() {
  (( sysparams[pid] == MAIN )) || return 0
  _t_hangup $T_ALL
  zpty -d 2>/dev/null
  _t_reap 5 $T_ALL
  rm -rf $T_ALL $T_RESULT_DIR
}

typeset -g MARK=$'\e]777;expipe-bench\a'
quiet() { while zselect -t 6 -r $T_FD; do _t_drain 0; done }
sample() {  # line -> REPLY, whole microseconds
  zpty -w -n $T_NAME "$1"
  quiet
  T_OUT=
  local -F t0=$EPOCHREALTIME
  zpty -w -n $T_NAME $'\r'
  while [[ $T_OUT != *"$MARK"* ]]; do
    _t_drain 1000
    (( EPOCHREALTIME - t0 < 20 )) || t_fail "no prompt after: $1"
  done
  local -i us=$(( (EPOCHREALTIME - t0) * 1000000 ))
  REPLY=$us
  quiet
}
report() {  # configuration expipe command times...
  local -a reply
  stats ${@[4,-1]}
  printf '%-10s %-8s %-9s %4d %8.2f %8.2f %8.2f\n' $1 $2 $3 $(( $# - 3 )) $reply
}

typeset -A lines=(builtin ':' pipeline "printf 'abc\\n' | tr a-z A-Z" warm "printf 'abc\\n' |> String.upcase()")
print -r -- "# expipe with frameworks, $(date '+%Y-%m-%d %H:%M %z'), $(uname -sm), $($T_ZSH --version)"
print -r -- "# load average before: ${$(uptime)##*averag[^:]#: }"
print -r -- "# milliseconds from Enter to the next prompt; p95: nearest rank"
for k in builtin pipeline warm; do print -r -- "#   ${(r:9:)k} $lines[$k]"; done
printf '%-10s %-8s %-9s %4s %8s %8s %8s\n' setup expipe command n median p95 min
for conf in $setups; do
  # A new pair of shells for each configuration.
  for o in none after; do
    _w_use $conf-$o
    T= T_FD=
    c_real $conf $o -a 'autoload -Uz add-zle-hook-widget; _c_mark() { print -n "\e]777;expipe-bench\a" }; add-zle-hook-widget line-init _c_mark'
    quiet
  done
  typeset -a a b
  for k in builtin pipeline warm; do
    a=() b=()
    for (( i = -4; i <= runs; i++ )); do
      if [[ $k != warm ]]; then
        _w_use $conf-none; sample $lines[$k]; (( i > 0 )) && a+=($REPLY)
      fi
      _w_use $conf-after; sample $lines[$k]; (( i > 0 )) && b+=($REPLY)
    done
    (( $#a )) && report $conf without $k $a
    report $conf with $k $b
  done
  _w_running "after the warm calls"
  (( W_INFO[requests] == runs + 5 )) || t_fail "not every call was warm: $W_INFO[requests]"
  for o in none after; do _w_use $conf-$o; c_exit; done
done
print -r -- "# load average after: ${$(uptime)##*averag[^:]#: }"
