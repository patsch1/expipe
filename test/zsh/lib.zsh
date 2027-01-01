# Test harness: drives a real interactive Zsh through zsh/zpty.
#
# Every session gets a fresh temporary directory with its own HOME, ZDOTDIR,
# HISTFILE and working directory. The child reads only the generated
# $ZDOTDIR/.zshrc (zsh -d skips the global startup files except
# /etc/zshenv, which no option can skip), which installs
# test-only side channels before it sources the plugin:
#   ctl/init     one line per zle-line-init  (the editor is ready for input)
#   ctl/status   one line per precmd: "<$?>|<$pipestatus>"
#   ctl/exec     one line per preexec: the command text Zsh executes
#   ctl/ended    the process id of a shell that has ended by itself
#   ctl/start    the phases of the start that were reached: "<time> <phase>"
#   ctl/buf.N    BUFFER of dump N, ctl/cur.N its CURSOR (key ^Xz)
# The transcript is used only for "visible / not visible" checks.

zmodload zsh/zpty zsh/zselect zsh/datetime zsh/system || exit 1
zmodload -F zsh/stat b:zstat || exit 1

typeset -g T_ROOT=${${(%):-%x}:A:h}
typeset -g T_REPO=${T_ROOT:h:h}
typeset -g T_PLUGIN=${EXPIPE_TEST_PLUGIN:-$T_REPO/expipe.plugin.zsh}
typeset -g T_ZSH=${EXPIPE_TEST_ZSH:-${commands[zsh]}}
typeset -g T_TIMEOUT=${EXPIPE_TEST_TIMEOUT:-10}     # seconds per wait
# Seconds from the start of a shell to its first prompt, if a test sets it, with
# `local`; otherwise T_TIMEOUT applies. For a start that has more to do than others,
# see test/compat/lib.zsh. It never applies to a step after the start.
typeset -g T_START_LIMIT=
# What the start is of, if a test sets it with `local`. When such a start reaches its limit,
# the runner notes the test in T_HUNG, which the later tests of the run can read.
typeset -g T_START_OF=
typeset -gA T_HUNG           # what the start was of -> name of the test
typeset -gF T_START_AT       # when the last shell was started, by the wall clock
# The clock for limits: t_clock() in arithmetic, in seconds. Zsh 5.9 has only the wall clock
# (SECONDS follows it, too), and that can jump: somebody sets it, or the computer or a
# virtual machine has slept. So this adds up the time between one look and the next, and a
# step back counts as nothing, a longer pause as one second. Not zero, so that a loop ends
# even if each round takes longer. It is right only for loops that look often, as the waits
# in this file do, and not for the duration of one long command. What can hold a round for
# longer than a second says so right after it: t_clock(3) counts up to 3 seconds of the
# time since the last look.
typeset -gF T_CLOCK=0 T_CLOCK_SEEN=$EPOCHREALTIME
_t_clock() {
  local -F now=$EPOCHREALTIME
  local -F passed=$(( now - T_CLOCK_SEEN ))
  T_CLOCK_SEEN=$now
  local -F most=${1:-1}
  (( T_CLOCK += passed > most ? most : passed > 0 ? passed : 0 ))
}
functions -M t_clock 0 1 _t_clock
typeset -g T T_FD T_OUT T_NAME=expipe_t
typeset -ga T_ALL
typeset -gi T_DUMPS=0
typeset -g T_LOCALE
typeset -gA T_SESSIONS       # pty name -> "fd directory" of every session started
typeset -gA T_PIDS T_DIES    # pty name -> process id; -> 1 after t_dies
typeset -gA T_OPEN           # pty name -> 1 until somebody looks at how its shell ended
typeset -gi T_CHECKS=0       # assertions made; a test without any fails

_t_pick_locale() {
  local l
  for l in $EXPIPE_TEST_LOCALE C.UTF-8 en_US.UTF-8 C.utf8 en_US.utf8; do
    if [[ -n $l ]] && LC_ALL=$l locale charmap 2>/dev/null | grep -qi 'utf-*8'; then
      T_LOCALE=$l; return 0
    fi
  done
  T_LOCALE=C.UTF-8
}
_t_pick_locale

t_log()  { print -r -- "# $*" >&2 }
# The mark is for a failure in a subshell, whose exit ends only the subshell.
t_fail() { : > $T_RESULT_DIR/failed; t_log "FAIL: $*"; t_dump_transcript; exit 1 }
t_skip() { print -r -- "$*" > $T_RESULT_DIR/skip; exit 77 }

t_eq() {  # actual expected message
  (( ++T_CHECKS ))
  [[ $1 == $2 ]] && return 0
  t_fail "$3"$'\n'"#   expected: ${(qqqq)2}"$'\n'"#   actual:   ${(qqqq)1}"
}

# Have the runner remove a directory, and end the VMs with a socket in it.
_t_own() { T_ALL+=($1); print -r -- $1 >> $T_RESULT_DIR/dirs }

# Resident VMs whose socket is below one of these directories -> reply.
_t_vms() {
  reply=()
  local d
  for d in "$@"; do
    # Only a session of the real client makes a runtime directory.
    local -a made=($d/expipe-*(N/))
    (( $#made && ${+commands[pgrep]} )) && reply+=(${(f)"$(pgrep -f "beam.* $d/expipe-")"})
  done
  (( $#reply ))
}

# Wait $1 seconds for these VMs to end by themselves, then end them by force.
# Status 1 if that was necessary.
_t_reap() {  # seconds directory...
  local -F deadline=$(( t_clock() + $1 ))
  shift
  while _t_vms "$@"; do
    if (( t_clock() > deadline )); then
      kill -KILL $reply 2>/dev/null
      return 1
    fi
    zselect -t 5
  done
  return 0
}

# Hang up the shells with the resident runtime in these test directories and
# wait for them. `zpty -d` sends two signals at once, and one that comes before
# the exit hook of the plugin has begun prevents it (see _expipe_exit).
_t_hangup() {  # directory...
  local d pid
  local -F deadline=$(( t_clock() + 3 ))
  for d in "$@"; do
    [[ -f $d/ctl/pid ]] && pid=$(<$d/ctl/pid) || continue
    # Only a child of this process: the number may be in use again.
    [[ ${$(ps -o ppid= -p $pid 2>/dev/null)// /} == $sysparams[pid] ]] || continue
    kill -HUP $pid 2>/dev/null
    while kill -0 $pid 2>/dev/null && (( t_clock() < deadline )); do zselect -t 2; done
  done
}

# Shells of the open sessions: pty name -> process id. zpty keeps the list, so
# it is complete whatever a test did with T_NAME and T_FD.
# Those that have ended, but whose pty is still there, are in T_FINISHED.
typeset -gA T_SHELLS
typeset -ga T_FINISHED
_t_shells() {
  T_SHELLS=() T_FINISHED=()
  local line
  for line in ${(f)"$(zpty)"}; do
    [[ $line == '(finished) '* ]] && T_FINISHED+=(${${line#*\) }%%:*})
    [[ $line == \(<->\)' '* ]] && T_SHELLS[${${line#*\) }%%:*}]=${${line#\(}%%\)*}
  done
  (( $#T_SHELLS ))
}

# These processes and all below them: process id -> "start time|state command".
typeset -gA T_PROCS
_t_procs() {  # pid...
  T_PROCS=()
  local -A parent info
  local -a f
  local row pid
  for row in ${(f)"$(LC_ALL=C ps -A -o pid=,ppid=,lstart=,stat=,command= 2>/dev/null)"}; do
    f=(${=row})
    parent[$f[1]]=$f[2] info[$f[1]]="$f[3,7]|${(j: :)f[8,-1]}"
  done
  local -a todo=("$@")
  while (( $#todo )); do
    pid=$todo[1]; shift todo
    [[ -n ${info[$pid]} && -z ${T_PROCS[$pid]} && $info[$pid] != *'|Z'* ]] || continue
    T_PROCS[$pid]=$info[$pid]
    todo+=(${(k)parent[(R)$pid]})
  done
  (( $#T_PROCS ))
}

# End every open session and all processes below its shell: hang up once, as
# _t_hangup does and for the same reason, and kill what is still there after
# three seconds. Only for a test that failed; see _t_finish.
_t_cleanup() {
  _t_shells || { zpty -d 2>/dev/null; return 0 }
  local -a shells=(${(v)T_SHELLS})
  _t_procs $shells
  local -A before=("${(@kv)T_PROCS}")
  kill -HUP $shells 2>/dev/null
  kill -CONT $shells 2>/dev/null
  local -F deadline=$(( t_clock() + 3 ))
  while _t_procs ${(k)before}; do
    # The pty goes when the shells have, or have had their time.
    kill -0 $shells 2>/dev/null || zpty -d 2>/dev/null
    (( t_clock() > deadline )) && break
    zselect -t 5
  done
  zpty -d 2>/dev/null
  local pid
  for pid in ${(k)T_PROCS}; do
    # Not a new process with an old number: the start time is the same, or it
    # is a child of one of them.
    [[ -n ${before[$pid]} && ${before[$pid]%%\|*} != ${T_PROCS[$pid]%%\|*} ]] && continue
    kill -KILL $pid 2>/dev/null
  done
  return 0
}

# A clean temp directory for non-pty tests and for sessions.
t_tmp() {
  T=$(mktemp -d "${TMPDIR:-/tmp}/expipe-test.XXXXXX") || exit 1
  T=${T:A}
  _t_own $T
  mkdir -p $T/home $T/work $T/ctl $T/spy $T/bin $T/stub
}

# Fixtures: a spy CLI and a stub elixir (spy sessions do not need Elixir).
t_install_spy() {
  cp $T_ROOT/fixtures/spy $T_ROOT/fixtures/counting-producer \
     $T_ROOT/fixtures/status7-producer $T/bin/
  cp $T_ROOT/fixtures/elixir-stub $T/stub/elixir
  chmod +x $T/bin/* $T/stub/elixir
}

# t_session [-p PATH] [-b BIN] [-e VAR=VALUE]... [-r rc-line]...
#           [-a rc-line-after-plugin]... [-n]
#   -p  PATH for the child (default: stub elixir + system dirs)
#   -b  EXPIPE_BIN value (default: the spy); "-" leaves it unset
#   -e  environment variable for the child
#   -r  extra line for .zshrc before the plugin is sourced
#   -a  extra line for .zshrc after the plugin is sourced
#   -n  do not source the plugin
t_session() {
  [[ -n $T ]] || t_tmp
  local path_=$T/stub:/usr/bin:/bin bin=$T/bin/spy noplugin=
  local -a pre post envx
  while (( $# )); do
    case $1 in
      -p) path_=$2; shift 2 ;;
      -b) bin=$2; shift 2 ;;
      -e) envx+=("$2"); shift 2 ;;
      -r) pre+=("$2"); shift 2 ;;
      -a) post+=("$2"); shift 2 ;;
      -n) noplugin=1; shift ;;
      *) t_fail "t_session: bad option $1" ;;
    esac
  done
  [[ -f $T/bin/spy ]] || t_install_spy
  {
    print -r -- "# generated by test/zsh/lib.zsh"
    print -r -- "T=${(qq)T}"
    # The time comes from the prompt expansion: a module that the harness loads
    # would hide that something under test forgot to load it.
    print -r -- '_t_mark() { builtin print -r -- "${(%):-%D{%s.%6.\}} $1" >> $T/ctl/start }'
    print -r -- "_t_mark '.zshrc began'"
    print -r -- "HISTFILE=\$T/home/.zsh_history HISTSIZE=1000 SAVEHIST=1000"
    print -r -- "PS1='PROMPT%# ' PS2='CONT> ' RPS1="
    print -r -- "cd \$T/work"
    [[ $bin != - ]] && print -r -- "export EXPIPE_BIN=${(qq)bin}"
    cat <<'RC'
_t_precmd() {
  print -r -- "$?|$pipestatus" >> $T/ctl/status
  (( _t_started )) || { _t_started=1; _t_mark 'first prompt hook' }
}
typeset -gi _t_started=0
precmd_functions=(_t_precmd)
_t_preexec() { print -r -- "$3" >> $T/ctl/exec }
preexec_functions=(_t_preexec)
_t_init() { print >> $T/ctl/init }
zle -N zle-line-init _t_init
# The last thing that a shell does when it ends by itself, also after a hangup:
# the trap runs before all exit hooks and adds one behind them. A shell that
# crashes, also in one of those, or is killed does not get there. Not a function
# zshexit: after `exit` in a function Zsh runs only the first hook, and that must
# be the one of the plugin. Such a shell leaves no mark. Zsh runs the hooks, but
# not the trap, also in a subshell that calls `exit`.
TRAPEXIT() { emulate -L zsh; typeset -ga zshexit_functions; zshexit_functions+=(_t_end) }
_t_end() { (( ZSH_SUBSHELL )) || builtin print -r -- $$ >> $T/ctl/ended }
typeset -gi _t_n=0
_t_dump() {
  (( ++_t_n ))
  print -rn -- "$BUFFER" > $T/ctl/buf.$_t_n
  print -rn -- "$CURSOR" > $T/ctl/cur.$_t_n
  print -rn -- "$_t_n" > $T/ctl/dumps
}
zle -N _t_dump
bindkey -M emacs '^Xz' _t_dump
bindkey -M viins '^Xz' _t_dump
bindkey -M vicmd '^Xz' _t_dump
RC
    print -rl -- $pre
    [[ -z $noplugin ]] && print -r -- "source ${(qq)T_PLUGIN}"
    print -rl -- $post
    print -r -- "_t_mark '.zshrc ended'"
  } > $T/home/.zshrc
  T_OUT=
  T_DUMPS=0
  # An earlier session in this directory left its side channels: do not take its
  # prompts or its last dump for those of the new shell.
  print -n > $T/ctl/dumps
  print -n > $T/ctl/start
  t_ready_count; local -i ready=$REPLY
  local -a envv=(
    HOME=$T/home ZDOTDIR=$T/home TERM=xterm LANG=$T_LOCALE LC_ALL=$T_LOCALE
    PATH=$path_ SPY_DIR=$T/spy TMPDIR=$T USER=tester $envx
  )
  T_START_AT=$EPOCHREALTIME
  local -F started=$(( t_clock() ))
  zpty -b $T_NAME "stty rows 40 cols 200 2>/dev/null; exec env -i ${(j: :)${(@qq)envv}} ${(qq)T_ZSH} -d -i" \
    || t_fail "cannot start zpty"
  _t_shells; T_PIDS[$T_NAME]=${T_SHELLS[$T_NAME]}
  _t_none_open; T_OPEN[$T_NAME]=1
  unset "T_DIES[$T_NAME]"
  T_SESSIONS[$T_NAME]="$REPLY $T"
  T_FD=$REPLY
  _t_wait_start $(( ready + 1 )) $started
}

# Wait for the first prompt of a new shell: its editor says that it takes keys.
_t_wait_start() {  # number of the prompt, t_clock() at the start
  local -F limit=${T_START_LIMIT:-$T_TIMEOUT} took
  while :; do
    # In this order: a shell that ends right after its first prompt was ready.
    took=$(( t_clock() - $2 ))
    zpty -t $T_NAME; local -i gone=$?
    t_ready_count; (( REPLY >= $1 )) && break
    if (( gone )); then
      _t_drain 0; _t_phases
      t_fail "the shell ended before its editor was ready"$'\n'"$REPLY"
    elif (( took > limit )); then
      [[ -z $T_START_OF ]] || print -r -- "$T_START_OF" > $T_RESULT_DIR/hung
      _t_phases; local phases=$REPLY; _t_stuck
      t_fail "timeout waiting for editor ready (#$1): the shell did not start within $(printf %g $limit)s"$'\n'"$phases"$'\n'"$REPLY"
    fi
    _t_drain 2
  done
  # The runner reports the slowest one, so that a start that comes near its limit is
  # seen before it fails.
  printf '%.2f\n' $took >> $T_RESULT_DIR/starts
  _t_drain 0
}

# How far the start of the last shell came, and when -> REPLY
_t_phases() {
  local line
  local -a phases
  for line in ${(f)"$(<$T/ctl/start)"}; do
    phases+=("#   ${line#* } after $(printf '%.2f' $(( ${line%% *} - T_START_AT )))s")
  done
  (( $#phases )) || phases=("#   the shell has not begun with its .zshrc")
  REPLY=${(F)phases}
}

# Drain pending pty output into T_OUT. Wait up to $1 hundredths for data.
_t_drain() {
  local chunk
  zselect -t ${1:-0} -r $T_FD || return 0
  while zpty -rt $T_NAME chunk; do T_OUT+=$chunk; done
  return 0
}

# Wait until a file has at least N lines.
_t_wait_lines() {  # file n what
  local -F deadline=$(( t_clock() + T_TIMEOUT ))
  while :; do
    _t_lines $1; (( REPLY >= $2 )) && { _t_drain 0; return 0 }
    (( t_clock() > deadline )) && t_fail "timeout waiting for $3 (#$2)"
    _t_drain 2
  done
}

# Number of newline characters in a file (0 if missing).
_t_lines() {
  REPLY=0
  [[ -f $1 ]] || return 0
  local c; c=$(<$1; print -n x); c=${c%x}
  REPLY=${#c//[^$'\n']/}
}

t_wait_ready()  { _t_wait_lines $T/ctl/init $1 "editor ready" }

# Number of prompts so far, used as "wait for the next one".
t_ready_count() { _t_lines $T/ctl/init }

t_type() { zpty -w -n $T_NAME "$1"; _t_drain 1 }

# Type a line and press Enter, then wait for the next editor prompt.
t_run() {
  t_ready_count; local -i n=$REPLY
  t_type "$1"$'\r'
  t_wait_ready $(( n + 1 ))
}

# Press Enter and expect nothing to run. The editor handles its keys in order,
# so when it answers the next one it has handled Enter; then check that no new
# prompt has appeared.
t_enter_refused() {
  t_ready_count; local -i n=$REPLY
  t_type $'\r'
  t_buffer
  t_ready_count; (( REPLY == n )) || t_fail "a new prompt appeared; the line was accepted"
}

# Press Ctrl+C in the editor and wait for the new prompt. Zsh looks for an
# interrupt and then waits for a key; one that arrives between the two, such as
# right after a prompt has appeared, is noticed only when the next key comes
# (and that key is lost). So send a key that does nothing on an empty line. It
# is no second Ctrl+C: a program that needs two must not pass for one that ended.
t_cancel() {  # [when]
  local what="a prompt after Ctrl+C${1:+ $1}"
  t_ready_count; local -i n=$REPLY
  local -F deadline=$(( t_clock() + T_TIMEOUT ))
  t_type $'\C-C'
  t_type $'\C-U'
  while t_ready_count; (( REPLY <= n )); do
    if (( t_clock() > deadline )); then
      _t_stuck
      t_fail "timeout waiting for $what (#$(( n + 1 )))"$'\n'"$REPLY"
    fi
    _t_drain 2
  done
  _t_drain 0
}

t_settle() { local -F end=$(( t_clock() + ${1:-0.3} )); while (( t_clock() < end )); do _t_drain 5; done }

# Ask the child for BUFFER/CURSOR. Sets T_BUF and T_CUR.
typeset -g T_BUF T_CUR
t_buffer() {
  (( ++T_DUMPS ))
  t_type $'\C-Xz'
  local -F deadline=$(( t_clock() + T_TIMEOUT ))
  while [[ ! -f $T/ctl/dumps || $(<$T/ctl/dumps) != $T_DUMPS ]]; do
    (( t_clock() > deadline )) && t_fail "timeout waiting for buffer dump"
    _t_drain 2
  done
  T_BUF=$(<$T/ctl/buf.$T_DUMPS; print -n x); T_BUF=${T_BUF%x}
  T_CUR=$(<$T/ctl/cur.$T_DUMPS)
}

t_expect_buffer() {  # expected [cursor]
  t_buffer
  t_eq "$T_BUF" "$1" "buffer"
  [[ -n $2 ]] && t_eq "$T_CUR" "$2" "cursor"
  return 0
}

# Executed command texts (one per line) -> reply
t_exec_lines() { reply=(); [[ -f $T/ctl/exec ]] && reply=("${(@f)$(<$T/ctl/exec)}") }

# Last status line: "<status>|<pipestatus>"
t_last_status() { local -a l; l=("${(@f)$(<$T/ctl/status)}"); REPLY=${l[-1]} }

# Transcript with escape sequences and carriage returns removed. The part of the second
# pattern from [^ on is the same as in internal/p10k.zsh of Powerlevel10k v1.21.0 (MIT
# license); where it came from is not established.
t_screen() {
  _t_drain 0
  local s=$T_OUT
  setopt localoptions extendedglob
  s=${s//$'\e'\[[0-9;?>=]#[a-zA-Z@]/}
  s=${s//$'\e'\][^$'\a\e']#($'\a'|$'\e\\')/}      # ended by BEL or by ESC \
  s=${s//$'\e'[()][A-Z0-9]/}
  s=${s//$'\e'[=>]/}
  s=${s//$'\r'/}
  REPLY=$s
}
t_visible()     { (( ++T_CHECKS )); t_screen; [[ $REPLY == *"$1"* ]] || t_fail "not visible: $1" }

t_dump_transcript() {
  [[ -n $T_FD ]] || return 0
  t_screen
  print -r -- "# --- transcript (sanitized) ---" >&2
  print -r -- "$REPLY" | sed 's/^/# /' >&2
  print -r -- "# --- end transcript ---" >&2
}

# Say that a signal will end the shell of this session on purpose, or that it will
# end by an `exit` in a function. Without this, a shell that does not run its exit
# hooks to the end is a failure. Two healthy ways to end look like a crash, too,
# and need it: `exec true`, or any other program that takes the place of the
# shell, and an EXIT trap of the session's own, which replaces the one that leaves
# the mark.
t_dies() { T_DIES[$T_NAME]=1; unset "T_OPEN[$T_NAME]" }

# The shell of this session is gone: did it end by itself? Its parent, zpty, does
# not tell the exit status, and a process between them would take the shell's
# place as leader of the session; so the shell leaves a mark, see t_session.
_t_ended() {
  unset "T_OPEN[$T_NAME]"
  [[ -n ${T_DIES[$T_NAME]} ]] && return 0
  local -a ended=()
  [[ -f $T/ctl/ended ]] && ended=(${(f)"$(<$T/ctl/ended)"})
  (( ${ended[(Ie)$T_PIDS[$T_NAME]]} )) ||
    t_fail "the shell did not end by itself: it crashed or was killed"
}

# A test that deletes a pty itself calls _t_ended before, or t_dies: otherwise a
# crash would go unnoticed. $1: this name only; default: the current one.
_t_none_open() {
  [[ -z ${T_OPEN[${1:-$T_NAME}]} ]] ||
    t_fail "the test closed the terminal of a shell without a look at how it ended (_t_ended, t_dies)"
}

# Leave the session; the shell writes its history file on exit. A shell that
# does not end is a failure: usually the test has left text in the editor.
t_exit() {
  [[ -n $T_FD ]] || return 0
  zpty -w -n $T_NAME $'\C-U\C-D'   # EOF: leaves no history entry
  _t_wait_exit "Ctrl+D"
}

_t_wait_exit() {  # what should have ended it
  local -F deadline=$(( t_clock() + T_TIMEOUT ))
  while zpty -t $T_NAME; do
    if (( t_clock() > deadline )); then
      _t_stuck
      t_fail "the shell did not exit within ${T_TIMEOUT}s after $1"$'\n'"$REPLY"
    fi
    _t_drain 2
  done
  _t_ended
  zpty -d $T_NAME
  T_FD=
}

# What a shell that does not end is doing -> REPLY
_t_stuck() {
  local text='(the editor does not answer)' pid
  local -i n=$(( T_DUMPS + 1 ))
  local -F deadline=$(( t_clock() + 1 ))
  # Ctrl+D in a line that is not empty may have asked about completions.
  t_screen; [[ ${REPLY##*$'\n'} == *'do you wish to see all '* ]] && t_type n
  t_type $'\C-Xz'
  while (( t_clock() < deadline )); do
    if [[ -f $T/ctl/dumps && $(<$T/ctl/dumps) == $n ]]; then
      text=${(qqqq)"$(<$T/ctl/buf.$n)"}; break
    fi
    _t_drain 2
  done
  REPLY="#   editor buffer: $text"
  _t_shells; _t_procs ${T_SHELLS[$T_NAME]}
  for pid in ${(kno)T_PROCS}; do REPLY+=$'\n'"#   alive: $pid ${${T_PROCS[$pid]#*\|}[1,200]}"; done
}

# The end of every test that has not failed (called by the runner): it must
# have checked something, and its shells must be able to end. A test need not
# call t_exit; what it left open is ended here, from whatever state the editor
# is in. A shell that is gone already must have ended by itself.
_t_finish() {
  (( T_CHECKS )) || t_fail "the test made no assertion"
  _t_shells
  local name
  for name in $T_FINISHED ${(k)T_SHELLS}; do
    [[ $name == $T_NAME ]] || T_OUT=
    T_NAME=$name T_FD=${T_SESSIONS[$name]%% *} T=${T_SESSIONS[$name]#* }
    if (( ${T_FINISHED[(Ie)$name]} )); then _t_wait_exit "its end"; continue; fi
    t_cancel "at the end of the test"
    t_type $'exit\r'
    _t_wait_exit "exit (at the end of the test)"
  done
  for name in ${(k)T_OPEN}; do _t_none_open $name; done
  : > $T_RESULT_DIR/finished
}

# Spy observations.
t_spy_calls() { _t_lines $T/spy/calls }
t_spy_arg() {  # call-number arg-number -> REPLY (byte exact)
  [[ -f $T/spy/$1.arg.$2 ]] || t_fail "spy call $1 has no argument $2"
  REPLY=$(<$T/spy/$1.arg.$2; print -n x); REPLY=${REPLY%x}
}
t_spy_argc() { REPLY=$(<$T/spy/$1.argc) }

# History observations (internal list and file).
t_history_file() {  # -> reply: entries of HISTFILE (plain format)
  reply=()
  [[ -f $T/home/.zsh_history ]] && reply=("${(@f)$(<$T/home/.zsh_history)}")
}

# Type a line, press Enter, expect a refusal: nothing runs, the buffer is
# intact, the message is shown. Clears the line afterwards.
t_refused() {  # line message-fragment
  local calls; t_spy_calls; calls=$REPLY
  t_type "$1"
  t_enter_refused
  t_expect_buffer "$1"
  [[ -n $2 ]] && t_visible "$2"
  t_spy_calls; t_eq $REPLY $calls "no CLI invocation for: $1"
  t_type $'\C-U'
}

# Contents of a file in the session's working directory (byte exact).
t_file() { [[ -f $T/work/$1 ]] || t_fail "missing file $1"; REPLY=$(<$T/work/$1; print -n x); REPLY=${REPLY%x} }

# Real CLI for the end-to-end group. t_real_probe sets T_REAL_BIN and leaves
# at most one of these non-empty:
#   T_REAL_SKIP  a prerequisite is missing, or the group is switched off
#   T_REAL_FAIL  a configured or present CLI does not work, or the group
#                cannot run although EXPIPE_TEST_REQUIRE_REAL demands it
# The runner calls this once, before any end-to-end test.
typeset -g T_REAL_BIN T_REAL_SKIP T_REAL_FAIL
typeset -gi T_REQUIRE_REAL=0     # any value but empty and 0 switches it on
[[ ${EXPIPE_TEST_REQUIRE_REAL:-0} != 0 ]] && T_REQUIRE_REAL=1
typeset -g T_PROBE_TIMEOUT=${EXPIPE_TEST_PROBE_TIMEOUT:-60}     # seconds
t_real_probe() {
  T_REAL_BIN=${${EXPIPE_TEST_REAL_BIN:-$T_REPO/bin/expipe}:a}
  T_REAL_SKIP= T_REAL_FAIL=
  if [[ $EXPIPE_TEST_REAL == 0 ]]; then
    T_REAL_SKIP="switched off by EXPIPE_TEST_REAL=0"
  elif [[ -n $EXPIPE_TEST_REAL_BIN && ! ( -f $T_REAL_BIN && -x $T_REAL_BIN ) ]]; then
    T_REAL_FAIL="EXPIPE_TEST_REAL_BIN is not an executable file: $T_REAL_BIN"
  elif [[ -z $EXPIPE_TEST_REAL_BIN && ! ( -x $T_REAL_BIN &&
          -f $T_REPO/_build/prod/lib/expipe/ebin/Elixir.Expipe.CLI.beam ) ]]; then
    T_REAL_SKIP="no built CLI at $T_REAL_BIN (run make build)"
  elif (( ! ${+commands[elixir]} )); then
    T_REAL_SKIP="elixir not on PATH"
  else
    _t_probe_run
  fi
  if (( T_REQUIRE_REAL )) && [[ -n $T_REAL_SKIP ]]; then
    T_REAL_FAIL="EXPIPE_TEST_REQUIRE_REAL is set, but: $T_REAL_SKIP"
    T_REAL_SKIP=
  fi
}

# Runs in the zpty child. head bounds the output of a runaway CLI. The
# sessions do not pass EXPIPE_EBIN on, so the probe must not use it either.
_t_probe_child() {  # directory
  print -r -- $sysparams[pid] > $1/pid
  cd $1 && unset EXPIPE_EBIN
  printf abc | HOME=$1 $T_REAL_BIN -- 'String.upcase()' 2>&1 | head -c 4096 > $1/out
  print -r -- $pipestatus[2] > $1/rc
}

# Sets T_REAL_FAIL unless the CLI answers correctly in time. The probe runs
# in a pty only because that makes it a process group leader (job control is
# not available to scripts without a terminal), so that the launcher and
# everything it started can be killed together.
typeset -g T_PROBE_DIR       # while it exists; for an interrupted run
_t_probe_run() {
  local d out rc pid
  d=$(mktemp -d "${TMPDIR:-/tmp}/expipe-probe.XXXXXX") || { T_REAL_FAIL="mktemp failed"; return }
  T_PROBE_DIR=$d
  zpty -b expipe_probe "_t_probe_child ${(qq)d}" ||
    { T_REAL_FAIL="cannot start zpty for the probe"; rm -rf $d; return }
  local -F deadline=$(( t_clock() + T_PROBE_TIMEOUT ))
  while [[ ! -s $d/rc ]] && (( t_clock() < deadline )); do zselect -t 5; done
  [[ -s $d/rc ]] && rc=$(<$d/rc)
  [[ -s $d/pid ]] && pid=$(<$d/pid)
  [[ -n $pid ]] && kill -KILL -- -$pid 2>/dev/null
  zpty -d expipe_probe
  if [[ -n $pid ]]; then
    deadline=$(( t_clock() + 2 ))
    while kill -0 -- -$pid 2>/dev/null && (( t_clock() < deadline )); do zselect -t 2; done
  fi
  [[ -f $d/out ]] && out=$(<$d/out)
  rm -rf $d
  if [[ -z $rc ]]; then
    T_REAL_FAIL="timed out after ${T_PROBE_TIMEOUT}s"
  elif [[ $rc != 0 || $out != ABC ]]; then
    T_REAL_FAIL="expected ABC and exit status 0, got exit status $rc"
  else
    return 0
  fi
  (( $#out > 200 )) && out="$out[1,200]..."
  T_REAL_FAIL="printf abc | $T_REAL_BIN -- 'String.upcase()': $T_REAL_FAIL, output: ${(V)out:-(none)}"
}

# Session with the real CLI behind a recording wrapper (see fixtures). The
# wrapper is a script, so these sessions never use the resident runtime.
t_real_session() {
  [[ -z $T_REAL_SKIP ]] || t_skip "$T_REAL_SKIP"
  [[ -n $T ]] || t_tmp
  t_install_spy
  cp $T_ROOT/fixtures/recording-cli $T/bin/rec; chmod +x $T/bin/rec
  mkdir -p $T/rec
  local path_=$T/bin:${commands[elixir]:h}
  [[ -n ${commands[erl]} && ${commands[erl]:h} != ${commands[elixir]:h} ]] && path_+=:${commands[erl]:h}
  t_session -p "$path_:/usr/bin:/bin" -b $T/bin/rec \
    -r "export REC_DIR=${(qq)T}/rec EXPIPE_REAL=${(qq)T_REAL_BIN}" "$@"
}

# Recorded result of real CLI call N: stdout (byte exact), stderr, status.
t_real_result() {  # n expected-stdout [expected-status]
  [[ -f $T/rec/$1.rc ]] || t_fail "real CLI call $1 did not happen"
  local out; out=$(<$T/rec/$1.out; print -n x); out=${out%x}
  t_eq "$out" "$2" "stdout of call $1"
  t_eq "$(<$T/rec/$1.rc)" "${3:-0}" "exit status of call $1"
  if [[ ${3:-0} == 0 && -s $T/rec/$1.err ]]; then t_fail "unexpected stderr: $(<$T/rec/$1.err)"; fi
  return 0
}
