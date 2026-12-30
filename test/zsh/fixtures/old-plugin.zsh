# expipe.plugin.zsh -- one keystroke from a shell command into Elixir.
#
#   printf abc |> String.upcase()
#
# On Enter the first top-level ` |> ` is found in the unexpanded buffer and
# the line is lowered to
#
#   printf abc | expipe '|>' 'String.upcase()'
#
# which Zsh then accepts as usual, so the producer keeps running in this
# shell. The CLI appears as the bare word `expipe` when EXPIPE_BIN is unset
# and the word runs `expipe` from PATH; otherwise as its quoted absolute
# path. Zsh itself records this command in its history, under the user's
# history options and hooks, so replaying an entry is safe in any shell. When
# the line editor recalls an entry that the plugin would write in the same way
# now, it shows the line as typed. Lines without a top-level `|>` are
# passed to the previous accept-line widget untouched, unless a history event
# in them expands to such a line (an entry of an older version; then the
# expansion is shown first) or they hold a `|>` that is not shown to be data
# (then the line is refused).
#
# Configuration:
#   EXPIPE_KEY   key that inserts ` |> ` (bindkey notation; default §;
#                empty: no key binding). Read only when the plugin is loaded.
#   EXPIPE_BIN   CLI to run (path or command name). Default: `expipe` on
#                PATH, else bin/expipe next to this file, else ../../bin/expipe
#                if this file is in share/expipe. Resolved when the plugin is loaded
#                and again when a |> line is accepted or the key is pressed.
#   EXPIPE_ONESHOT  not empty and not 0: no resident runtime. Checked when the
#                plugin is loaded and before it starts a runtime early; the
#                native client checks it on every call, so export it.
#
# With the native client as CLI, calls of this shell share one resident Elixir
# VM. The plugin exports EXPIPE_SOCKET and EXPIPE_SESSION_PID, by which the
# client finds or starts it, starts it early when the key is pressed, and
# stops it when the shell exits.
#
# Run `expipe-zsh` for the subcommands key, status and unload.

# Interactive shells only; leave nothing behind otherwise.
[[ -o interactive ]] || 'builtin' 'return' 0
# Loading twice is a no-op.
(( ${+functions[expipe-zsh]} )) && 'builtin' 'return' 0

# User aliases and options must not change how the rest of this file is
# parsed. Sourcing parses one command at a time, so switching to plain zsh
# options here protects everything below; every option is restored at the
# end (emulate -L has no effect at the top level of a sourced file).
'builtin' 'typeset' -gA _expipe_saved_opts
_expipe_saved_opts=("${(@kv)options[@]}")   # [@]: KSH_ARRAYS-safe
'builtin' 'emulate' zsh
'builtin' 'setopt' no_aliases

typeset -g _expipe_dir=${${(%):-%x}:A:h}
typeset -g _expipe_enabled=1
typeset -g _expipe_key=
typeset -gA _expipe_saved_keys
typeset -g _expipe_moved=      # a history entry was put into the buffer
typeset -g _expipe_ins= _expipe_ins_at=     # last ` |> ` inserted by the key
typeset -g _expipe_checked=    # line that Enter has just checked
typeset -g _expipe_socket=     # the session of this shell, once exported
typeset -g _expipe_client=     # native client that can stop its runtime
typeset -g _expipe_cold=       # why calls do not use a resident runtime
typeset -g _expipe_woken=0     # when the key last started one (Unix seconds)
typeset -ga _expipe_widgets=(accept-line accept-line-and-down-history
                             accept-and-hold accept-and-infer-next-history)
typeset -gA _expipe_hooks=(history-line-set _expipe_mark isearch-update _expipe_isearch
                           line-pre-redraw _expipe_recall line-finish _expipe_finish)

# Lexer-relevant user options, copied into the lexing scope. The caller
# provides _expipe_on, the list of options that were on before `emulate`.
_expipe_lex() {
  setopt localoptions
  local o
  for o in shglob kshglob ignorebraces ignoreclosebraces cshjunkiequotes cshjunkieloops; do
    if (( ${_expipe_on[(I)$o]} )); then setopt $o; else unsetopt $o; fi
  done
  if (( ${_expipe_on[(I)interactivecomments]} )); then
    reply=(${(Z:c:)1})       # a comment is one token, so `# |>` stays inside
  else
    reply=(${(z)1})
  fi
}

# Is the `|>` at the end of $1 data? $1 is shell code from the start of a
# command context (the line, or the body of a substitution) up to the marker.
# Status 0: shown to be data; 1: a pipe into a redirection; 2: unknown.
_expipe_data() {
  _expipe_lex "$1"
  local w=${reply[-1]} v=${reply[-2]}
  if [[ $w == '>' ]]; then
    [[ $v == [0-9]#[\<\>\&\|\!\;]#\| ]] && return 1
    # `\|>` is an escaped bar; `*( |>` an open pattern and a redirection.
    [[ $v == (*[^\\]|)(\\\\)#\\\| ]] && return 0
    return 2
  fi
  # The lexer reads a heredoc body as commands, so quotes in it mean nothing.
  [[ $1 == *"$w" ]] && (( ! ${reply[(I)<<(-|)]} )) || return 2
  if [[ $w == ${histchars[3]}* ]] && (( ${_expipe_on[(I)interactivecomments]} )); then
    return 0
  elif [[ $w == '(('* ]]; then
    _expipe_math "${w[3,-1]}"; return
  fi
  # When `$((` is not arithmetic, Zsh's lexer reads the text again without the
  # backslashes, so it cannot tell where the quotes in it end.
  [[ ${w//\$\(\([^\(\)\\\"\'\`]#\)\)} == *'$(('*\\* ]] && return 2
  _expipe_word "$w"
}

# The same for the text after `((` or `$((`. Zsh falls back to a subshell in
# a subshell if this is not arithmetic, so it must be data in both readings.
# (`$((1 |> 2))` is refused that way, but it is no valid expression anyway.)
_expipe_math() { _expipe_data "$1" && _expipe_word "$1" q 1 }

# The same for a marker glued into the word $1. $2: '' (unquoted), b (inside
# `${...}`) or q (double quotes, arithmetic). Constructs that are complete
# before the marker are skipped; the first open one contains it. The lexer
# tells which: only after a complete one is a sentinel a token of its own.
# $3: Zsh expands `$(...)` even in single quotes here (subscripts, offsets).
_expipe_word() {
  local s=$1 ctx=$2 loose=$3 o c in dq= MATCH MBEGIN MEND
  local -i i=1 k
  [[ $ctx == q ]] && dq='"'
  while :; do
    i=${s[(ib:i:)[\\\'\"\`\$\<\>=\[]]}
    (( i > $#s )) && break
    o=${s[i,i+1]} in=$dq
    case $o in
      (\\*) i+=2; continue ;;
      ('$(') c=')' ;;
      ('${') c='}' ;;
      ('$[') c=']' ;;
      (\`*) o=\` c=\` ;;
      (\"*) o=\" c=\" in= ;;
      (*) c=
        if [[ -n $dq ]]; then
          [[ $o == \[* && ${s[1,i-1]} == *\$[^[:space:]]# ]] && loose=1   # "$a[..."
        else
          case $o in
            ([\<\>=]'(') c=')' ;;
            (\'*) o=\' c=\' ;;
            (\$\') c=\' ;;
            (\[*) loose=1 ;;
          esac
        fi
        [[ -n $c ]] || { i+=1; continue } ;;
    esac
    k=$(( i + $#o - 1 ))
    while k=${s[(ieb:k+1:)$c]}; (( k <= $#s )); do
      _expipe_lex "$in${s[i,k]}$in _expipe_sentinel_"
      if [[ ${reply[-1]} == _expipe_sentinel_ ]]; then
        # The lexer can report the end too early after a nested `$((`, or
        # after a `$[` that is not closed before the next quote.
        [[ ${${s[i+1,k]}//\$\[[^\]\"]#\]} == *'$'('(('|\[)* ]] && return 2
        # A substitution that starts in loose single quotes may go on after them.
        [[ -n $loose && $o == *\' && ${s[i,k]} == *(\`|\$\()* ]] && return 2
        [[ ${s[i,k]} == *\[* ]] && loose=1     # a subscript may go on
        i=k+1; continue 2
      fi
    done
    in=${s[i+$#o,-1]}
    # In `$$(`, `$$` is the process id, so this may be no substitution.
    [[ $o == \$* && ${s[i-1]} == \$ ]] && return 2
    case $o in
      ('$(') if [[ $in == '('* ]]; then _expipe_math "${in[2,-1]}"; else _expipe_data "$in"; fi ;;
      (?'(') _expipe_data "$in" || return
        # Not always a substitution (`a=(`, `${x:<(`): then `#` and quotes
        # mean something else, and the marker must be data that way as well.
        if [[ -n $ctx || $o == '=(' && $i != 1 ]]; then i+=2; continue; fi ;;
      (\`) # one level of backslashes is removed before the body is read
        # (in quotes `\"` too, but not in arithmetic: check both readings)
        c=${in//(#m)\\[\\\$\`\"]/${MATCH[2]}} in=${in//(#m)\\[\\\$\`]/${MATCH[2]}}
        if [[ -n $dq ]]; then
          _expipe_data "$c" || return
          [[ -n $loose && $c != "$in" ]] || return 0
        fi
        _expipe_data "$in" ;;
      ('${') # The flags (e) and (%%) evaluate the text. Newer versions of Zsh
        # run `${ a}`, `${|a}` and `${{v} a}`.
        [[ $in == (\(([^\)]|[:.,\|\/]\))#(e|%%)|[[:space:]\|\{])* ]] && return 2
        # Quotes are removed before a `=(...)` in here is run.
        [[ -z $dq && $in == *'=('* ]] && return 2
        # In an expansion in a pattern, $'\x24(a)' is decoded and run.
        [[ $in == *[\#%/]*\$*\$\'*\\* ]] && return 2
        _expipe_word "$in" ${ctx:-b} 1 ;;
      ('$[') _expipe_word "$in" q 1 ;;
      (\") _expipe_word "$in" q $loose ;;
      (*) [[ -z $loose ]] || _expipe_word "$in" q 1 ;;
    esac
    return
  done
  [[ -n $ctx ]] || return 2
}

# Find the first top-level `|>` in $1 and classify the line.
#   REPLY        none | ok | error | refuse
#   _expipe_off  index of the `|` of the boundary
#   _expipe_msg  message for error/refuse
# Only prefixes are lexed (never the Elixir suffix): a candidate is the
# boundary iff Zsh's lexer, given the text up to and including the marker,
# ends with the two tokens `|` and `>`. A marker glued into a longer token is
# skipped only if _expipe_data shows that it is data; else the line is refused.
_expipe_scan() {
  setopt localoptions extendedglob
  local s=$1 hw=$' \t' w
  local -i i=0 seg=1 k
  REPLY=none _expipe_off=0 _expipe_msg=
  while :; do
    i=${s[(ib:i+1:)\|\>]}
    (( i > $#s )) && return 0
    _expipe_lex "${s[1,i+1]}"
    [[ ${reply[-2]} == '|' && ${reply[-1]} == '>' ]] && break
    # An operator glued to the marker (`||>`, `>|>`, `&|>` ...): stock Zsh
    # would redirect into the suffix. A quoted or escaped `|` is a word.
    if [[ ${reply[-1]} == '>' && ${reply[-2]} == [0-9]#[\<\>\&\|\!\;]#\| ]]; then
      REPLY=error _expipe_off=$i
      _expipe_msg="expipe: ambiguous operator before >; write ' |> ' with spaces or separate the tokens"
      return 0
    fi
    _expipe_data "${s[1,i+1]}" && continue
    k=$?
    REPLY=refuse _expipe_off=$i
    if (( k == 1 )); then
      _expipe_msg="expipe: |> inside a command substitution is not supported; use the CLI there: \$(... | expipe '...')"
    else
      _expipe_msg="expipe: ambiguous |> inside a longer word; quote it, or use: ... | expipe '...'"
    fi
    return 0
  done
  _expipe_off=$i
  local pre=${s[1,i-1]} suf=${s[i+2,-1]}
  REPLY=error
  if [[ -z ${pre//[$hw$'\n']/} ]]; then
    _expipe_msg="expipe: missing shell command before |>"; return 0
  elif [[ -z ${suf//[$hw$'\n']/} ]]; then
    _expipe_msg="expipe: missing Elixir expression after |>"; return 0
  elif [[ $pre != *[$hw] || $suf != [$hw]* ]]; then
    _expipe_msg="expipe: put a space on both sides of |>"; return 0
  fi
  REPLY=refuse
  if [[ $s == *$'\n'* ]]; then
    _expipe_msg="expipe: |> works on a single line only; use: ... | expipe '...'"
    return 0
  fi
  _expipe_msg="expipe: lists, jobs, heredocs and compound commands are not supported before |>; use: ... | expipe '...'"
  for w in "${(@)reply[1,-3]}"; do
    case $w in
      ('|'|'|&')
        (( seg )) && { REPLY=error _expipe_msg="expipe: missing command in the pipeline before |>"; return 0 }
        seg=1; continue ;;
      (';'|'&'|'&&'|'||'|'&!'|'&|'|';;'|';&'|';|'|'<<'|'<<-'|'('|')'|'{'|'}'|'()'|'[['|']]'|'(('*|*'=(')
        return 0 ;;
    esac
    if (( seg )); then
      case $w in
        (if|for|foreach|while|until|repeat|case|select|function|coproc) return 0 ;;
        # Precommand modifiers and assignments keep the command position.
        (time|'!'|noglob|nocorrect|command|builtin|exec|-|[[:IDENT:]]##=*) continue ;;
      esac
      seg=0
    fi
  done
  if (( seg )); then
    REPLY=error _expipe_msg="expipe: missing command before |>"
  elif [[ ${reply[-3]} == [0-9]#[\<\>\&\|\!]## && ${reply[-3]} == *[\<\>]* ]]; then
    REPLY=error _expipe_msg="expipe: missing redirection target before |>"
  else
    REPLY=ok
  fi
}

# Executable named $1 on PATH. The command hash table can miss commands
# installed after it was filled, so fall back to a search (without a fork).
# With $2, only search: the table would be filled with everything on PATH.
_expipe_which() {
  REPLY=
  [[ -n $2 ]] || REPLY=${commands[$1]-}
  [[ -n $REPLY && -f $REPLY && -x $REPLY ]] && return 0
  local -a hit=(${^path}/${(b)1}(N-*))
  REPLY=${hit[1]-}
  [[ -n $REPLY ]]
}

# CLI for this Enter, or failure. REPLY is its path; reply[1] names it in
# the generated line: the bare word `expipe` when Zsh would run that same
# file anyway (found on PATH, nothing shadows the word), else the quoted path.
# $1 is passed on to _expipe_which.
_expipe_cli() {
  local b=${EXPIPE_BIN-}
  reply=()
  if [[ $b == */* ]]; then
    REPLY=${b:a}
  elif [[ -n $b ]]; then
    _expipe_which $b $1
  elif _expipe_which expipe $1; then
    (( ${+aliases[expipe]} || ${+galiases[expipe]} || ${+functions[expipe]} ||
       ${+builtins[expipe]} || ${reswords[(Ie)expipe]} )) || reply=(expipe)
  else
    # A git checkout (bin/ next to this file), else an installed layout
    # ($prefix/share/expipe/ with the CLI in $prefix/bin).
    REPLY=$_expipe_dir/bin/expipe
    if [[ ! -f $REPLY || ! -x $REPLY ]] && [[ $_expipe_dir == */share/expipe ]]; then
      REPLY=${_expipe_dir:h:h}/bin/expipe
    fi
  fi
  (( $#reply )) || reply=(${(qq)REPLY})
  [[ -n $REPLY && -f $REPLY && -x $REPLY ]]
}

# Lower the |> line $1, which _expipe_scan found ok, to REPLY; $2 is the CLI word.
# The producer is kept byte for byte, including its trailing blank, and so is
# the text after `|>`, except for a single space in front (see _expipe_recall).
# (qq) under `emulate zsh` writes ' as '\'' -- valid with and without
# RC_QUOTES. Single quotes also keep history expansion out of the suffix.
_expipe_lower() {
  local arg=${1[_expipe_off+2,-1]}
  [[ $arg == ' '[^$' \t']* ]] && arg=${arg[2,-1]}
  REPLY="${1[1,_expipe_off-1]}| $2 '|>' ${(qq)arg}"
}

# Can calls of this shell with the CLI $1 use a resident runtime? If so,
# export the session, unless that has been done; if not, _expipe_cold says
# why. No fork and no file is written. Only the native client knows the
# runtime; the one-shot launcher and other wrappers are scripts.
_expipe_warm() {
  setopt localoptions no_multibyte     # lengths in bytes
  local c= d s
  _expipe_cold=
  if [[ ${EXPIPE_ONESHOT:-0} != 0 ]]; then
    _expipe_cold="EXPIPE_ONESHOT is set"
  elif [[ -z $1 ]]; then
    _expipe_cold="no CLI"
  elif [[ -r $1 ]] && read -rk 2 -u 0 c < $1; [[ $c == '#!' ]]; then
    _expipe_cold="the CLI is a script, not the native client"
  elif [[ -n $_expipe_socket ]]; then
    [[ $EXPIPE_SOCKET == $_expipe_socket && $EXPIPE_SESSION_PID == $$ ]] ||
      _expipe_cold="EXPIPE_SOCKET or EXPIPE_SESSION_PID was changed in this shell"
    _expipe_client=${1:a}
  else
    for d in "$XDG_RUNTIME_DIR" "$TMPDIR" /tmp; do
      [[ $d == /* && -d $d && -w $d ]] && break
    done
    while [[ $d == */ ]]; do d=${d%/}; done
    d+=/expipe-$EUID
    # After `exec zsh` this is still the same session.
    if [[ $EXPIPE_SESSION_PID == $$ && $EXPIPE_SOCKET == $d/$$-*.sock ]]; then
      s=$EXPIPE_SOCKET
    else
      printf -v s '%s/%d-%08x.sock' "$d" $$ $(( (RANDOM << 17 ^ RANDOM << 8 ^ RANDOM) & 0xffffffff ))
    fi
    if (( $#s > 100 )); then     # the address of a socket is limited
      _expipe_cold="the socket path would have $#s bytes, more than 100: $s"
    else
      typeset -g _expipe_socket=$s _expipe_client=${1:a}
      typeset -gx EXPIPE_SOCKET=$s EXPIPE_SESSION_PID=$$
    fi
  fi
  [[ -n $_expipe_cold ]] || return 0
  # An inherited session belongs to another shell.
  [[ -z $EXPIPE_SESSION_PID || $EXPIPE_SESSION_PID == $$ ]] || unset EXPIPE_SOCKET EXPIPE_SESSION_PID
  return 1
}

# Run `CLI --runtime` with every further argument, one after the other, in the
# background, for the session of this shell. The subshell keeps the job out of
# the job table and `$!` as it was. The hangup of a closing terminal must not
# stop the commands; with POSIX_TRAPS the job keeps ignoring SIGHUP. One that
# comes before the trap ends the subshell: try again. There can be three.
_expipe_manage() {  # CLI start|stop...
  setopt localoptions no_monitor posix_traps
  local what
  repeat 4; do
    (
      trap '' HUP
      exec < /dev/null > /dev/null 2>&1
      export EXPIPE_SOCKET=$_expipe_socket
      for what in "${@[2,-1]}"; do $1 --runtime $what; done &
    ) && break
  done
}

# The key announces a call: start the runtime while the user is typing.
_expipe_prewarm() {
  local REPLY now=${(%):-%D{%s}}
  local -a reply
  [[ -z $_expipe_socket || ! -S $_expipe_socket ]] || return 0
  (( now - _expipe_woken >= 10 || now < _expipe_woken )) || return 0
  _expipe_cli && _expipe_warm "$REPLY" && _expipe_which elixir || return 0
  _expipe_woken=$now
  _expipe_manage $_expipe_client start
}

# Stop the runtime, if there can be one. One that is just booting has no
# socket yet; `start` waits for it.
_expipe_stop() {
  [[ -n $_expipe_socket ]] || return 0
  local -a files=(${_expipe_socket}(|.lock|.nostart)(N)) todo=(stop)
  local now=${(%):-%D{%s}}
  (( $#files || now - _expipe_woken < 10 )) || return 0
  [[ -S $_expipe_socket ]] || todo=(start stop)
  _expipe_manage $_expipe_client $todo
}
# In a shell that a hangup is ending, one more SIGHUP makes the running function
# return. The trap, local to this function, keeps that from happening here. A
# signal that comes before it, in the instant after the first one, still does:
# then the runtime ends by itself after its idle timeout.
_expipe_exit() {
  emulate -L zsh
  trap : HUP
  _expipe_stop
}

# Nothing for expipe on this line: no marker and no history event. The
# condition is that of _expipe_bang, whatever the option says. This is all that
# Enter does for an ordinary line, so keep it short.
_expipe_plain() {
  emulate -L zsh
  [[ $PREBUFFER$BUFFER != *'|>'* &&
     ( -z ${histchars[1]} || $BUFFER != *${histchars[1]}* ) &&
     ( -z ${histchars[2]} || $BUFFER != ${histchars[2]}* ) ]] || return
  [[ $1 != accept || $_expipe_enabled != 1 ]] || _expipe_moved= _expipe_checked=$BUFFER
}

# Replacement for accept-line.
_expipe_accept() {
  if _expipe_plain accept; then
    zle _expipe_orig_accept-line -- "$@"; return
  fi
  local -a _expipe_on=(${(k)options[(R)on]})
  local REPLY _expipe_off _expipe_msg
  local -a reply
  emulate -L zsh
  setopt extendedglob
  if [[ $_expipe_enabled != 1 || $CONTEXT != (start|cont) ]]; then
    zle _expipe_orig_accept-line -- "$@"; return
  fi
  _expipe_moved= REPLY=none
  [[ $PREBUFFER$BUFFER == *'|>'* ]] && _expipe_scan "$PREBUFFER$BUFFER"
  if [[ $REPLY == none ]]; then
    if ! _expipe_bang; then
      zle _expipe_orig_accept-line -- "$@"; return
    elif [[ -z $PREBUFFER ]]; then
      zle -M -- "expipe: history expanded; press Enter to run"; return 0
    fi
  fi
  if [[ -n $PREBUFFER || $CONTEXT != start ]]; then
    zle -M -- "expipe: |> works on a single line only; press Ctrl+C to cancel the continuation lines"
    return 0
  fi
  [[ $REPLY == ok ]] || { zle -M -- "$_expipe_msg"; return 0 }
  local i=$_expipe_off
  local pre=${BUFFER[1,i-1]}
  # History expansion would rewrite the producer when Zsh reads the line.
  # Do it now, show the result and let the user confirm (like HIST_VERIFY),
  # so `!` stays literal in the Elixir suffix.
  if (( ${_expipe_on[(I)banghist]} )) &&
     [[ $pre == *${histchars[1]}* || $pre == ${histchars[2]}* ]]; then
    local save=$BUFFER cur=$CURSOR
    BUFFER=$pre
    # Status 1 means "nothing expanded" as well as "no such event"; an
    # unknown event is then reported by Zsh itself when it reads the line.
    _expipe_expand
    if [[ $BUFFER != $pre ]]; then
      BUFFER=$BUFFER${save[i,-1]} CURSOR=$#BUFFER
      zle -M -- "expipe: history expanded; press Enter to run"; return 0
    fi
    BUFFER=$save CURSOR=$cur
  fi
  if ! _expipe_cli; then
    zle -M -- "expipe: CLI not found or not executable${REPLY:+: $REPLY} (set EXPIPE_BIN)"
    return 0
  fi
  local cli=${reply[1]}
  if ! _expipe_which elixir; then
    zle -M -- "expipe: elixir not found on PATH"; return 0
  fi
  # The CLI may have been installed after the plugin was loaded.
  [[ -n $_expipe_socket ]] || { _expipe_cli; _expipe_warm "$REPLY" }
  _expipe_lower "$BUFFER" $cli
  BUFFER=$REPLY
  _expipe_checked=$BUFFER
  zle _expipe_orig_accept-line -- "$@"
}

# Other accept widgets run the buffer through stock Zsh; refuse a |> line.
_expipe_guard() {
  local -a _expipe_on=(${(k)options[(R)on]})
  local REPLY _expipe_off _expipe_msg
  local -a reply
  local w=$1; shift
  emulate -L zsh
  if [[ $_expipe_enabled == 1 ]]; then
    _expipe_moved= REPLY=none
    [[ $PREBUFFER$BUFFER == *'|>'* ]] && _expipe_scan "$PREBUFFER$BUFFER"
    if [[ $REPLY != none ]] || _expipe_bang; then
      zle -M -- "expipe: press Enter to run a |> line"; return 0
    fi
  fi
  zle _expipe_orig_$w -- "$@"
}

# Expand the history events in BUFFER, read under the user's options.
_expipe_expand() {
  setopt localoptions ${(M)_expipe_on:#(interactivecomments|rcquotes|cshjunkie*)}
  zle .expand-history
}

# Entries of older versions, or of a shell without the plugin, hold raw |>
# lines, so an event without a literal |> (`!!`, `^old^new`) can expand into
# one, which stock Zsh would read as a pipe into a redirection. Status 0 if
# the expanded line contains a boundary or an attempt at one: the expansion
# then stays in the buffer, except on a continuation line, which cannot be
# run anyway. Otherwise (status 1) Zsh expands as usual. The buffer and cursor
# are restored exactly. The lines already entered (their events are expanded)
# are part of the trial, as they tell which quotes are open.
_expipe_bang() {
  (( ${_expipe_on[(I)banghist]} )) && [[ $CONTEXT == (start|cont) ]] &&
    [[ ( -n ${histchars[1]} && $BUFFER == *${histchars[1]}* ) ||
       ( -n ${histchars[2]} && $BUFFER == ${histchars[2]}* ) ]] || return 1
  local save=$BUFFER cur=$CURSOR rc=1 REPLY=none _expipe_off _expipe_msg
  [[ -z $PREBUFFER ]] || BUFFER=$PREBUFFER$BUFFER
  _expipe_expand
  [[ $BUFFER != $PREBUFFER$save ]] && _expipe_scan "$BUFFER"
  if [[ $REPLY != none ]]; then
    [[ -n $PREBUFFER ]] || { CURSOR=$#BUFFER; return 0 }
    rc=0
  fi
  BUFFER=$save CURSOR=$cur
  return $rc
}
_expipe_guard_accept-line-and-down-history() { _expipe_guard accept-line-and-down-history "$@" }
_expipe_guard_accept-and-hold() { _expipe_guard accept-and-hold "$@" }
_expipe_guard_accept-and-infer-next-history() { _expipe_guard accept-and-infer-next-history "$@" }

# Recall: show an entry as the typed line if Enter would lower that line to the
# same entry again, byte for byte. The shape alone is not enough: any program
# can be called with '|>' and one more argument. An entry with another CLI
# (EXPIPE_BIN changed, other session, other prefix) stays as stored; the plugin
# cannot tell it from an unrelated command.
# zle-history-line-set fires for every way to reach an entry, but some widgets
# (history-beginning-search-*, incremental search) set the cursor afterwards,
# from the length of the stored text; Zsh crashes if the line has become
# shorter. So that hook only marks the move and the next redraw converts.
_expipe_mark() { _expipe_moved=1 }

# With this hook LASTWIDGET is zle-isearch-update during incremental search.
_expipe_isearch() { : }

_expipe_recall() {
  [[ -n $_expipe_moved && $LASTWIDGET != zle-isearch-update && $ISEARCHMATCH_ACTIVE != 1 ]] || return 0
  _expipe_moved=
  [[ $CONTEXT == start && $BUFFER == *" '|>' '"*"'" && $BUFFER == "${history[$HISTNO]-}" ]] || return 0
  local -a _expipe_on=(${(k)options[(R)on]})
  local REPLY _expipe_off _expipe_msg pre arg
  local -a reply
  local -i cur=$CURSOR len=$#BUFFER
  emulate -L zsh
  _expipe_lex "$BUFFER"
  reply=("${(@)reply[-4,-1]}")
  [[ ${reply[1]} == '|' && ${reply[3]} == "'|>'" ]] || return 0
  pre=${BUFFER%"${(j: :)reply}"} arg=${(Q)reply[4]}
  [[ $pre != $BUFFER ]] || return 0
  [[ $arg == [$' \t']* ]] || arg=" $arg"
  _expipe_scan "$pre|>$arg"
  [[ $REPLY == ok && $_expipe_off == $(( $#pre + 1 )) ]] && _expipe_cli || return 0
  _expipe_lower "$pre|>$arg" "${reply[1]}"
  [[ $REPLY == "$BUFFER" ]] || return 0
  BUFFER="$pre|>$arg"
  # A search leaves the cursor inside the line: keep it on the same character
  # (counted from the end, without the closing quote, in the expression).
  if (( cur > $#pre )); then
    cur=$(( $#BUFFER - (len - 1 - cur) ))
    (( cur < $#pre )) && cur=$#pre
    (( cur > $#BUFFER )) && cur=$#BUFFER
    [[ $KEYMAP == vicmd ]] && (( cur == $#BUFFER )) && cur+=-1
  fi
  CURSOR=$cur
}

# Last stop before Zsh reads the line, for widgets that accept it without
# calling accept-line (`zle .accept-line`): lower a valid |> line, and give Zsh
# an empty line instead of one that Enter would not run. That text goes to the
# editor buffer stack, so it is in the editor at the next prompt. The next line
# may start as a history entry (accept-line-and-down-history); mark that, too.
_expipe_finish() {
  _expipe_moved=1
  [[ $CONTEXT == start && -z $PREBUFFER ]] || return 0
  if [[ $BUFFER == "$_expipe_checked" ]]; then _expipe_checked=; return 0; fi
  _expipe_checked=
  _expipe_plain && return 0
  local -a _expipe_on=(${(k)options[(R)on]})
  local REPLY=none _expipe_off _expipe_msg
  local -a reply
  emulate -L zsh
  [[ $BUFFER == *'|>'* ]] && _expipe_scan "$BUFFER"
  if [[ $REPLY == (none|ok) ]]; then
    local line=$BUFFER rest=
    # Events in the suffix are quoted by _expipe_lower; look at the producer.
    [[ $REPLY == ok ]] && rest=${BUFFER[_expipe_off,-1]} BUFFER=${BUFFER[1,_expipe_off-1]}
    if _expipe_bang; then
      BUFFER+=$rest _expipe_msg="expipe: history expanded; press Enter to run"
    else
      [[ -n $rest ]] || return 0
      _expipe_cli
      _expipe_lower "$line" "${reply[1]}"
      BUFFER=$REPLY
      return 0
    fi
  fi
  zle -I      # leave the line on the screen and print below it
  print -ru2 -- "$_expipe_msg"
  print -zr -- "$BUFFER"
  BUFFER=
}

# Widget for the key: insert ` |> ` at shell top level, else the key itself.
_expipe_insert() {
  local -a _expipe_on=(${(k)options[(R)on]})
  local REPLY _expipe_off _expipe_msg
  local -a reply
  emulate -L zsh
  local hw=$' \t'
  # Pressed again right after inserting: replace the operator by the key.
  if [[ -n $_expipe_ins && $LASTWIDGET == expipe-insert-boundary &&
        $CURSOR == $_expipe_ins_at && $LBUFFER == *"$_expipe_ins" ]]; then
    LBUFFER=${LBUFFER%"$_expipe_ins"}
    _expipe_ins=
    _expipe_literal
    return
  fi
  _expipe_ins=
  if [[ -z $PREBUFFER && -n ${LBUFFER//[$hw]/} ]]; then
    _expipe_scan "$LBUFFER"
    if [[ $REPLY == none ]]; then
      # At top level a separate sentinel word stays its own token; after a
      # backslash, inside quotes, substitutions or comments it is glued.
      _expipe_lex "$LBUFFER _expipe_sentinel_"
      if [[ ${reply[-1]} == _expipe_sentinel_ ]]; then
        local lead=' ' trail=' '
        [[ $LBUFFER == *[$hw] ]] && lead=
        [[ $RBUFFER == [$hw]* ]] && trail=
        _expipe_ins="$lead|>$trail"
        LBUFFER+=$_expipe_ins
        _expipe_ins_at=$CURSOR
        _expipe_prewarm
        return 0
      fi
    fi
  fi
  _expipe_literal
}

# The key as text. self-insert would insert only the last byte of a
# multibyte key such as §; a non-printable key inserts nothing.
_expipe_literal() {
  if [[ -n $KEYS && $KEYS != *[^[:print:]]* ]]; then
    LBUFFER+=$KEYS
  else
    zle .beep
  fi
}

# Bind the key in emacs and viins, remembering what it was bound to.
# (Command substitutions are parsed when they run, so with aliases off.)
_expipe_bind() {
  setopt localoptions no_aliases
  local key=$1 km
  local -a w
  _expipe_unbind
  [[ -n $key ]] || return 0
  for km in emacs viins; do
    w=(${(z)"$(bindkey -L -M $km -- $key)"})
    _expipe_saved_keys[$km]=${w[-1]}
    [[ $w[2] == -s ]] && _expipe_saved_keys[$km]="-s ${w[-1]}"
    bindkey -M $km -- $key expipe-insert-boundary
  done
  _expipe_key=$key
}

_expipe_unbind() {
  setopt localoptions no_aliases
  local km prev
  local -a w
  [[ -n $_expipe_key ]] || return 0
  for km in ${(k)_expipe_saved_keys}; do
    w=(${(z)"$(bindkey -L -M $km -- $_expipe_key)"})
    [[ ${w[-1]} == expipe-insert-boundary ]] || continue   # rebound since
    prev=${_expipe_saved_keys[$km]}
    case $prev in
      (undefined-key) bindkey -M $km -r -- $_expipe_key ;;
      ('-s '*) bindkey -M $km -s -- $_expipe_key "${(Q)prev#-s }" ;;
      (*) bindkey -M $km -- $_expipe_key $prev ;;
    esac
  done
  _expipe_saved_keys=()
  _expipe_key=
}

_expipe_unload() {
  local w neutral=
  _expipe_unbind
  add-zsh-hook -d zshexit _expipe_exit
  _expipe_stop
  if [[ -n $_expipe_socket ]]; then
    [[ $EXPIPE_SOCKET != $_expipe_socket ]] || unset EXPIPE_SOCKET
    [[ $EXPIPE_SESSION_PID != $$ ]] || unset EXPIPE_SESSION_PID
  fi
  for w in ${(k)_expipe_hooks}; do
    add-zle-hook-widget -d $w ${_expipe_hooks[$w]}
    zle -D ${_expipe_hooks[$w]}
  done
  for w in $_expipe_widgets; do
    (( ${+widgets[_expipe_orig_$w]} )) || continue
    if [[ ${widgets[$w]} == user:_expipe_(accept|guard_$w) ]]; then
      zle -A _expipe_orig_$w $w
      zle -D _expipe_orig_$w
    else
      neutral=1
    fi
  done
  zle -D expipe-insert-boundary 2>/dev/null
  unfunction expipe-zsh _expipe_insert _expipe_literal _expipe_bind _expipe_unbind \
    _expipe_unload _expipe_cli _expipe_which _expipe_lower \
    _expipe_mark _expipe_isearch _expipe_recall _expipe_finish \
    _expipe_status _expipe_warm _expipe_manage _expipe_prewarm \
    _expipe_stop _expipe_exit 2>/dev/null
  unset _expipe_enabled _expipe_key _expipe_saved_keys _expipe_hooks \
    _expipe_moved _expipe_ins _expipe_ins_at _expipe_checked \
    _expipe_socket _expipe_client _expipe_cold _expipe_woken
  if [[ -n $neutral ]]; then
    # Another plugin wrapped our widget after us; removing it would break
    # Enter. It stays in the chain as a pure pass-through.
    print -r -- "expipe: another widget wraps accept-line; expipe stays loaded as a pass-through"
  else
    unfunction _expipe_accept _expipe_plain _expipe_guard _expipe_bang _expipe_expand \
      _expipe_lex _expipe_scan _expipe_data _expipe_math _expipe_word ${(k)functions[(I)_expipe_guard_*]}
    unset _expipe_dir _expipe_widgets
  fi
}

# The session lines of `expipe-zsh status`; the only place that asks the VM.
_expipe_status() {
  local info
  _expipe_cli || REPLY=
  if ! _expipe_warm "$REPLY"; then
    print -r -- "session: off ($_expipe_cold)"; return
  fi
  print -r -- "session: $_expipe_socket"
  if info=$($_expipe_client --runtime status 2>/dev/null); then
    local -A i=(${(@s:=:)${(f)info}})
    print -r -- "runtime: running, process ${i[os_pid]}, ${i[requests]} calls"
  else
    local -a failed=(${_expipe_socket}.nostart(Nms-60))
    print -r -- "runtime: not running${failed:+ (a start failed less than a minute ago)}"
  fi
}

expipe-zsh() {
  emulate -L zsh
  local REPLY
  local -a reply
  case $1 in
    (key)
      if [[ $# != 2 ]]; then print -u2 "usage: expipe-zsh key <KEY>|off"; return 2; fi
      if [[ $2 == off ]]; then _expipe_unbind; else _expipe_bind $2; fi ;;
    (status)
      print -r -- "key: ${_expipe_key:-(none)}"
      if _expipe_cli; then print -r -- "cli: $REPLY"
      else print -r -- "cli: not found${REPLY:+ ($REPLY)}"; fi
      if _expipe_which elixir; then print -r -- "elixir: $REPLY"
      else print -r -- "elixir: not found"; fi
      print -r -- "accept-line: ${widgets[accept-line]}"
      _expipe_status ;;
    (unload) _expipe_unload ;;
    (*) print -u2 "usage: expipe-zsh key <KEY>|off | status | unload"; return 2 ;;
  esac
}

() {
  emulate -L zsh
  local w
  autoload -Uz add-zle-hook-widget
  zle -N expipe-insert-boundary _expipe_insert
  for w in $_expipe_widgets; do
    # Keep a previous wrapper of ours (left behind as a pass-through).
    (( ${+widgets[_expipe_orig_$w]} )) && continue
    zle -A $w _expipe_orig_$w
    if [[ $w == accept-line ]]; then zle -N $w _expipe_accept
    else zle -N $w _expipe_guard_$w; fi
  done
  # The dispatcher of add-zle-hook-widget fails on every key under SH_GLOB.
  # Without these hooks recall shows the stored command, which is safe.
  [[ ${_expipe_saved_opts[shglob]} == on ]] && _expipe_hooks=()
  for w in ${(k)_expipe_hooks}; do
    add-zle-hook-widget $w ${_expipe_hooks[$w]}
  done
  _expipe_bind ${EXPIPE_KEY-§}
  local REPLY
  local -a reply
  _expipe_cli search || REPLY=
  _expipe_warm "$REPLY"
  autoload -Uz add-zsh-hook
  add-zsh-hook zshexit _expipe_exit
}

# Not in a function: restoring LOCAL_OPTIONS there would undo the rest.
# Braces: the loop restores KSH_ARRAYS midway, and the line after it is
# parsed with the user's aliases again.
for _expipe_o in ${(k)_expipe_saved_opts[@]}; do
  [[ ${options[$_expipe_o]} == ${_expipe_saved_opts[$_expipe_o]} ]] ||
    options[$_expipe_o]=${_expipe_saved_opts[$_expipe_o]}
done
'builtin' 'unset' _expipe_o _expipe_saved_opts
