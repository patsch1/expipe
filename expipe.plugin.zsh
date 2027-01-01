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
# now, it shows the line as typed; the screen after Enter does if asked to. Lines
# without a top-level `|>` are passed to the previous accept-line widget
# untouched, unless a history event in them expands to such a line (an entry of
# an older version; then the expansion is shown first) or they hold a `|>` that
# is not shown to be data (then the line is refused).
#
# Configuration:
#   EXPIPE_KEY   key that inserts ` |> ` (bindkey notation; default §;
#                empty or off: no key binding). Read only when the plugin is loaded.
#   EXPIPE_BIN   CLI to run (path or command name). Default: `expipe` on
#                PATH, else bin/expipe next to this file, else ../../bin/expipe
#                if this file is in share/expipe. Resolved when the plugin is loaded
#                and again when a |> line is accepted or the key is pressed.
#   EXPIPE_ONESHOT  not empty and not 0: no resident runtime. Checked when the
#                plugin is loaded and before it starts a runtime early; the
#                native client checks it on every call, so export it.
#   EXPIPE_DISPLAY  what the screen shows after Enter: command (default), the
#                command that Zsh runs, or typed, the line as typed. Read only when
#                the plugin is loaded.
#
# With the native client as CLI, calls of this shell share one resident Elixir
# VM. The plugin exports EXPIPE_SOCKET and EXPIPE_SESSION_PID, by which the
# client finds or starts it, starts it early when the key is pressed, and
# stops it when the shell exits.
#
# Run `expipe-zsh` for the subcommands key, display, status and unload.
#
# A command below that may fail without being tested ends in `|| :`: a status
# that nobody looks at would run the user's ERR trap (`emulate -L` keeps traps).

# Interactive shells only; leave nothing behind otherwise.
[[ -o interactive ]] || 'builtin' 'return' 0
# Loading twice is a no-op, except that the startup file may be read again and
# frameworks in it replace line editor hooks: look at them before the prompt.
# (An older version that is loaded has no such function; it stays as it is.)
if (( ${+functions[expipe-zsh]} )); then
  (( ! ${+functions[_expipe_unload]} )) || 'add-zsh-hook' -d precmd _expipe_unload     # unloaded and loaded again
  (( ! ${+functions[_expipe_hook]} )) || 'add-zsh-hook' precmd _expipe_hook
  'builtin' 'return' 0
fi

# User aliases and options must not change how the rest of this file is
# parsed. Sourcing parses one command at a time, so switching to plain zsh
# options here protects everything below; every option is restored at the
# end (emulate -L has no effect at the top level of a sourced file).
'builtin' 'typeset' -gA _expipe_saved_opts
_expipe_saved_opts=("${(@kv)options[@]}")   # [@]: KSH_ARRAYS-safe
'builtin' 'emulate' zsh
'builtin' 'setopt' no_aliases

typeset -g _expipe_dir=${${(%):-%x}:A:h}
typeset -g _expipe_src=${${(%):-%x}:a:h}     # as sourced, links not resolved
typeset -g _expipe_enabled=1
typeset -g _expipe_key=
typeset -g _expipe_key_env=    # EXPIPE_KEY at load time: 1VALUE, or 0 if unset
typeset -g _expipe_tty=        # settings of the terminal while `expipe-zsh key` waits
typeset -gA _expipe_saved_keys # "KEYMAP KEY" -> binding before
typeset -ga _expipe_pasting    # "KEYMAP KEY" of the keys that are off during a paste
typeset -g _expipe_moved=      # a history entry was put into the buffer
typeset -g _expipe_ins= _expipe_ins_at=     # last ` |> ` inserted by the key
typeset -g _expipe_last=                    # widget of the last key since then
typeset -g _expipe_checked=    # line that Enter has just checked
typeset -g _expipe_display=command   # the default of EXPIPE_DISPLAY
typeset -g _expipe_display_env=     # EXPIPE_DISPLAY at load time: 1VALUE, or 0 if unset
typeset -g _expipe_typed= _expipe_line=     # pending line: as shown, as run (_expipe_hold)
typeset -g _expipe_phase=0     # how far it has come
typeset -g _expipe_undo=0 _expipe_cursor=0  # undo state and cursor at Enter
typeset -ga _expipe_colors     # region_highlight at Enter
typeset -g _expipe_key_seq=    # a key that no keyboard has
typeset -ga _expipe_key_maps   # keymaps in which it is bound
typeset -g _expipe_key_below=0 # bytes in the input below it
typeset -g _expipe_found= _expipe_needle=   # history search: line and text, as long as it goes on
typeset -g _expipe_from=       # and where it goes on, if it has stopped on the way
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
  elif [[ $pre == *$'\n'* ]]; then
    REPLY=refuse
    _expipe_msg="expipe: the shell command before |> must be on a single line; use: ... | expipe '...'"
    return 0
  elif [[ $pre != *[$hw] || $suf != [$hw$'\n']* ]]; then
    _expipe_msg="expipe: put a space on both sides of |>"; return 0
  fi
  suf=${suf%%$'\n'#}                             # newlines at the end are no lines
  # The next line can also be the next command of a paste.
  if [[ $suf == *$'\n'* ]] && ! _expipe_term "$suf" whole; then
    REPLY=refuse
    _expipe_msg="expipe: these lines are not clearly one Elixir expression; connect them with |>, join them, or use: ... | expipe '...'"
    return 0
  fi
  _expipe_producer
}

# Classify the command before the boundary, whose tokens are in `reply` (with the two of
# the boundary at the end); REPLY and _expipe_msg as for _expipe_scan. It may be
# a pipeline whose stages are simple commands or groups, `(...)` or `{...}`. A list may
# stand in a group only: after `a && b` a pipe belongs to `b` alone. `nest` holds the
# closing brackets of the open groups, the innermost first. `seg` says what may follow:
# 0 anything (in a command), 1 only a command, 2 a command or the end of the group
# (after `;`), 3 only redirections (after a group), 4 a simple command or, in a
# group, its end (after an assignment or a precommand modifier).
_expipe_producer() {
  local w nest=
  local -i seg=1 redir=0
  REPLY=refuse
  _expipe_msg="expipe: lists, jobs, heredocs and compound commands are not supported before |>; use: ... | expipe '...'"
  for w in "${(@)reply[1,-3]}"; do
    case $w in
      ('&'|'&!'|'&|'|';;'|';&'|';|'|'<<'|'<<-'|'()'|'[['|']]'|'(('*|*'=(') return 0 ;;
      (';'|'&&'|'||') [[ -n $nest ]] || return 0 ;;
      ('|'|'|&'|'('|'{'|')'|'}') ;;
      (*) # A word, or a redirection and its target.
        if (( redir )); then redir=0; continue; fi
        if [[ $w == [0-9]#[\<\>\&\|\!]## && $w == *[\<\>]* ]]; then
          redir=1
          (( seg == 3 )) || seg=0
          continue
        fi
        case $seg:$w in
          (0:*) ;;
          (3:*|?:(if|for|foreach|while|until|repeat|case|select|function|coproc)) return 0 ;;
          # Precommand modifiers and assignments keep the command position.
          (4:(time|'!')) ;;
          (?:(time|'!')) seg=1 ;;
          (?:(noglob|nocorrect|command|builtin|exec|-|[[:IDENT:]]##=*)) seg=4 ;;
          (*) seg=0 ;;
        esac
        continue ;;
    esac
    if (( redir )); then
      REPLY=error _expipe_msg="expipe: missing redirection target before |>"; return 0
    fi
    case $w in
      ('('|'{') (( seg == 1 || seg == 2 )) || return 0
        if [[ $w == '(' ]]; then nest=")$nest"; else nest="}$nest"; fi
        seg=1 ;;
      (')'|'}') [[ $nest == "$w"* ]] || return 0
        # With these options `}` is an ordinary word there.
        [[ $w == ')' ]] || (( seg )) || (( ! ${_expipe_on[(I)ignore(|close)braces]} )) || return 0
        if (( seg == 1 )); then
          REPLY=error _expipe_msg="expipe: missing command in the group before |>"; return 0
        fi
        nest=${nest[2,-1]} seg=3 ;;
      (*) # an operator
        if [[ $seg == [12] || $seg$w == 4\|(|\&) ]]; then
          REPLY=error _expipe_msg="expipe: missing command in the ${${nest:+group}:-pipeline} before |>"
          return 0
        fi
        seg=1
        [[ $w != ';' ]] || seg=2 ;;
    esac
  done
  if [[ -n $nest ]]; then
    _expipe_msg="expipe: |> must stand after the closing ${nest[-1]} of the group; inside it, use: ... | expipe '...'"
  elif (( redir )); then
    REPLY=error _expipe_msg="expipe: missing redirection target before |>"
  elif (( seg == 1 || seg == 4 )); then
    REPLY=error _expipe_msg="expipe: missing command before |>"
  else
    REPLY=ok
  fi
}

# May the key insert another stage after $1, the Elixir text between the boundary
# and the cursor? Status 0: the text ends at code level, at any depth of brackets,
# after a complete term. Status 1: it does not, or that is not certain.
# The text is cut into words, blanks and single other characters, and read once.
# `nest` holds what is open, two characters each, the innermost first: b and i with
# the closing bracket for a bracket and an interpolation; q, s and S with the
# delimiter for quotes and for sigils with and without interpolation. `op` is the operator directly before the token.
# A newline outside of brackets after a complete term ends the expression, unless the
# next line begins with `|>`: status 1. With $2, Enter asks: is $1 one whole expression?
# Then no bracket may be open either.
_expipe_term() {
  (( $#1 <= ${${2:+10000}:-2000} )) || return 1  # keep a key press short
  setopt localoptions extendedglob multibyte
  local c op= top nest=
  local -A close=('(' ')' '[' ']' '{' '}' '<' '>')
  local -a t
  () {   # Zsh frees the memory of the cut when a function ends; kept, it can
         # make the loop 10 times slower
    local MATCH MBEGIN MEND
    t=(${(0)1//(#m)([[:alnum:]_]##|[$' \t']##|?)/$MATCH$'\0'})
  } "$1"
  local -i i j n=$#t ok=0
  for (( i = 1; i <= n; i++ )); do
    c=$t[i] top=${nest[1,2]}
    if [[ $top == [qsS]* ]]; then
      if [[ $c == \\ ]]; then i+=1
      elif [[ $c == "${top[2]}" ]]; then
        nest=${nest[3,-1]} ok=1 op=
        [[ $top != q* && $t[i+1] == [[:alnum:]]* ]] && i+=1       # modifiers
      elif [[ $c$t[i+1] == '#{' && $top != S* ]]; then
        nest="i}$nest" ok=0 op= i+=1
      fi
      continue
    fi
    case $c in
      ([$' \t']*) op= ;;
      ($'\n') op=
        [[ -z $nest ]] || continue
        for (( j = i + 1; j <= n; j++ )); do [[ $t[j] == [$' \t\n']* ]] || break; done
        if (( ok )); then
          [[ $t[j]$t[j+1] == '|>' ]] || return 1
        else                                      # `;` and `&` end a shell command
          [[ $t[i-1] != [$' \t']* ]] || i+=-1
          [[ $t[i-1] != \; && $t[i-2]$t[i-1] != [^\&]\& ]] || return 1
        fi
        i=j-1 ;;                                  # all blank lines at once
      ([[:alnum:]_]*) ok=1
        if [[ $c != [0-9]* && ( $t[i+1] == \? || $t[i+1] == \! && $t[i+2] != '=' ) ]]; then
          [[ $c != [[:upper:]]* ]] || return 1
          i+=1                                    # `empty?` and `fetch!`
        elif [[ $c == (|[0-9]*)(when|and|or|not|in|fn|do|else|catch|rescue|after) && $op != (.|(*[^:]|):) ]]; then
          ok=0                                    # but `:do` and `x.in` are terms
        fi
        op= ;;
      ([-+*/\|\<\>=\!\&^.,:\;@%]) op+=$c ok=0 ;;
      ([\(\[\{]) nest="b$close[$c]$nest" op= ok=0 ;;
      ([\)\]\}]) [[ $top == [bi]"$c" ]] || return 1
        nest=${nest[3,-1]} op= ok=1 ;;
      ([\"\'])
        [[ $c$c != $t[i+1]$t[i+2] ]] || return 1  # a heredoc needs more lines
        nest="q$c$nest" ;;
      (\?) i+=1 ok=1 op=                          # a character: `?a`, `?\n`
        [[ $t[i] == \\ ]] && { i+=1; [[ $t[i] != [xu] ]] || return 1 }
        [[ $t[i] == [^$' \t\n'] ]] || return 1 ;;
      (\~) if [[ $op == '=' ]]; then op='=~'; continue; fi
        [[ $op != *[\<=] || $op == ([=\!]=(|=)|[\<\>]=) ]] || return 1    # `<<~`, `|>=~`
        [[ $t[i+1] == ([a-z]|[A-Z][A-Z0-9]#) && $t[i+2] == [\"\'/\|\(\[\{\<] ]] || return 1
        i+=2 top=S c=$t[i]
        [[ $t[i-1] == [a-z] ]] && top=s
        nest="$top${close[$c]:-$c}$nest" ;;
      (*) return 1 ;;                             # a comment, or not Elixir
    esac
  done
  (( ok )) && [[ $nest != *[iqsS]* && ( -z $2 || -z $nest ) ]]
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
    # First as sourced: the real path can hold a version (Homebrew, Nix, stow).
    if [[ ! -f $REPLY || ! -x $REPLY ]]; then
      b=${_expipe_src:h:h}/bin/expipe
      if [[ $_expipe_src == */share/expipe && -f $b && -x $b ]]; then REPLY=$b
      elif [[ $_expipe_dir == */share/expipe ]]; then REPLY=${_expipe_dir:h:h}/bin/expipe; fi
    fi
  fi
  (( $#reply )) || reply=(${(qq)REPLY})
  [[ -n $REPLY && -f $REPLY && -x $REPLY ]]
}

# Lower the |> line $1, which _expipe_scan found ok, to REPLY; $2 is the CLI word.
# The producer is kept byte for byte, including its trailing blank, and so is
# the text after `|>`, except for a single space in front (see _expipe_recall)
# and newlines at the end, which come from pasting a copied line.
# (qq) under `emulate zsh` writes ' as '\'' -- valid with and without
# RC_QUOTES. Single quotes also keep history expansion out of the suffix.
_expipe_lower() {
  setopt localoptions extendedglob
  local arg=${${1[_expipe_off+2,-1]}%%$'\n'#}
  [[ $arg == ' '[^$' \t\n']* ]] && arg=${arg[2,-1]}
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
# background, for the session of this shell. `wait` gives a start that the key
# has just launched up to 5 seconds to take the lock. The subshell keeps the job out of
# the job table and `$!` as it was. The hangup of a closing terminal must not
# stop the commands; with POSIX_TRAPS the job keeps ignoring SIGHUP. One that
# comes before the trap ends the subshell: try again. There can be three.
_expipe_manage() {  # CLI start|wait|stop...
  setopt localoptions no_monitor posix_traps
  local what
  repeat 4; do
    (
      trap '' HUP
      exec < /dev/null > /dev/null 2>&1
      export EXPIPE_SOCKET=$_expipe_socket
      for what in "${@[2,-1]}"; do
        if [[ $what != wait ]]; then $1 --runtime $what; continue; fi
        repeat 100; do
          [[ ! -e $EXPIPE_SOCKET.lock && ! -S $EXPIPE_SOCKET ]] || break
          command sleep 0.05
        done
      done &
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

# Stop the runtime, if there can be one. For one that is just booting `stop`
# removes the lock file, and the VM ends by itself when it finds none.
_expipe_stop() {
  [[ -n $_expipe_socket ]] || return 0
  local -a files=(${_expipe_socket}(|.lock|.nostart)(N)) todo=(stop)
  local now=${(%):-%D{%s}}
  (( $#files || now - _expipe_woken < 10 )) || return 0
  [[ -S $_expipe_socket || -e $_expipe_socket.lock ]] || todo=(wait stop)
  _expipe_manage $_expipe_client $todo
}
# In a shell that a hangup is ending, one more SIGHUP makes the running function
# return. The trap, local to this function, keeps that from happening here. A
# signal that comes before it, in the instant after the first one, still does:
# then the runtime notices by itself, within seconds, that its shell is gone.
# Zsh runs the hook also in a subshell that calls `exit`; the shell lives on then.
_expipe_exit() {
  (( ZSH_SUBSHELL == 0 )) || return 0
  emulate -L zsh
  trap : HUP
  _expipe_tty_back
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
  # Enter again, before the last one has had an effect: the line is still pending.
  if [[ -n $_expipe_typed ]]; then
    if [[ $PREDISPLAY == *"$_expipe_typed"* ]] || _expipe_ours; then
      zle ._expipe_orig_accept-line -- "$@"; return
    fi
    _expipe_late changed     # no: another line, and no prompt hook has run in between
  fi
  if _expipe_plain accept; then
    zle ._expipe_orig_accept-line -- "$@"; return
  fi
  local -a _expipe_on=(${(k)options[(R)on]})
  local REPLY _expipe_off _expipe_msg
  local -a reply
  emulate -L zsh
  setopt extendedglob
  if [[ $_expipe_enabled != 1 || $CONTEXT != (start|cont) ]]; then
    zle ._expipe_orig_accept-line -- "$@"; return
  fi
  _expipe_moved= REPLY=none
  [[ $PREBUFFER$BUFFER == *'|>'* ]] && _expipe_scan "$PREBUFFER$BUFFER"
  if [[ $REPLY == none ]]; then
    if ! _expipe_bang; then
      zle ._expipe_orig_accept-line -- "$@"; return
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
    _expipe_expand || :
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
  [[ -n $_expipe_socket ]] || { _expipe_cli; _expipe_warm "$REPLY" || : }
  local typed=$BUFFER
  _expipe_lower "$BUFFER" $cli
  if [[ $_expipe_display != typed ]] || (( ! ${+_expipe_hooks[line-finish]} || ZLE_RECURSIVE )); then
    BUFFER=$REPLY
    _expipe_checked=$BUFFER
    zle ._expipe_orig_accept-line -- "$@"; return
  fi
  local -a colors=("${(@)region_highlight}")
  local -i cur=$CURSOR rc undo=$UNDO_CHANGE_NO
  BUFFER=$REPLY
  _expipe_checked=$BUFFER
  _expipe_below "$typed" $cur "$@"
  rc=$?
  _expipe_hold "$typed" $cur $undo "${(@)colors}"
  return rc
}

# Accept the line, with the typed line $1 (cursor $2) in the buffer for the widgets that
# were on accept-line before: zsh-autosuggestions draws in its own. The command, which is
# there now, comes back when the inner function ends, however it ends.
_expipe_below() {
  local _expipe_text= _expipe_was=$1
  local -i rc
  () {
    local BUFFER=$_expipe_was
    CURSOR=$2 region_highlight=("${(@)colors}")
    shift 2
    zle ._expipe_orig_accept-line -- "$@"
    rc=$?
    _expipe_text=1$BUFFER
  } "$@"
  [[ -z $_expipe_text || $_expipe_text == "1$_expipe_was" ]] || _expipe_merge "${_expipe_text#1}" "$_expipe_was" "$BUFFER"
  return rc
}

# Other code has changed the typed line $2 to $1; its command is $3. Shell code before or
# after it stays shell code; for the rest, look at the line like at any other.
_expipe_merge() {
  local _expipe_text=$1
  BUFFER=
  [[ $1 != *"$2"* ]] || _expipe_text=${1%%"$2"*}$3${1#*"$2"}
  () { local BUFFER=$_expipe_text; _expipe_text=; _expipe_finish; _expipe_text=$BUFFER }
  BUFFER=$_expipe_text
}

# --- The typed line on the screen after Enter (EXPIPE_DISPLAY=typed) ---
# Zsh draws the line for the last time after the hook zle-line-finish, and reads it after
# that. `zle -I` at the end of the hook makes it draw at once and not again; the command
# can then take the place of the line unseen.
#
# Between Enter and that hook, wrappers of accept-line, other hooks and signal traps can
# run and change anything, also this plugin and its hooks. The rule for this time: Zsh gets
# exactly the command that was checked, once, or nothing, and then the typed line comes
# back with a message. What is pending is kept in variables of our own, never read back
# from the buffer or the decoration around it, which others may change:
#   _expipe_typed   the typed line; not empty as long as the line is pending
#   _expipe_line    its command
#   _expipe_phase   1 since Enter, 2 since the redraw after it, 3 if it was changed by then,
#                   4 if it was refused: Zsh gets an empty line
# The buffer holds one blank meanwhile, and the typed line is on the screen as PREDISPLAY.
# So Zsh has nothing to run if all else fails, code that looks for an empty line does not
# find one, and a line that somebody has emptied is not mistaken for ours. The buffer is
# looked at when the first redraw after Enter comes (_expipe_recall), and by _expipe_show,
# or _expipe_finish if that was bypassed. If it is the blank, the typed line or the command,
# the command takes its place; anything else is a change, and nothing runs.
#
# What Zsh really does is known only later: code that runs after ours has the last word. So
# the typed line comes back at the next prompt (_expipe_late), and only if Zsh has run
# nothing (_expipe_ran). Otherwise Enter would run the producer a second time.
#
# An accept-line below ours need not accept the line, and nothing in Zsh tells whether it
# did. So a key that nobody can press is put into the input: if the editor goes on, it
# reads that first, and _expipe_unread gives the line back. If not, _expipe_show has taken
# the key out before. That happens in the redraw, when all wrappers have ended: what they
# put into the input is below the key, and what they read is not the key.
_expipe_hold() {  # typed-line cursor undo-state [region_highlight...]
  [[ $_expipe_display == typed && $BUFFER == "$_expipe_checked" ]] || return 0
  # In a recursive edit another widget waits for the buffer, not Zsh.
  (( ${+_expipe_hooks[line-finish]} && ! ZLE_RECURSIVE )) || return 0
  local w=${widgets[zle-line-finish]-}
  if [[ $w != user:_expipe_show ]]; then
    # If another plugin has wrapped _expipe_show, saving that would make a loop.
    _expipe_release
    [[ -n $w && ${+widgets[._expipe_finish_next]} == 0 ]] || return 0
    zle -A zle-line-finish ._expipe_finish_next && zle -N zle-line-finish _expipe_show || return 0
  fi
  [[ ${ZLE_LINE_ABORTED-} != ' ' ]] || ZLE_LINE_ABORTED=     # see _expipe_late
  # First, since Zsh skips the rest if one of these hooks fails with an error.
  [[ ${preexec_functions[1]-} == _expipe_ran ]] || typeset -ga preexec_functions=(_expipe_ran ${preexec_functions:#_expipe_ran})
  _expipe_phase=1 _expipe_undo=$3 _expipe_cursor=$2 _expipe_line=$BUFFER _expipe_typed=$1
  shift 3
  _expipe_colors=("$@")
  local e
  local -a w colors
  local -i n=$#PREDISPLAY
  BUFFER=' ' PREDISPLAY+=$_expipe_typed
  # The same colors: a leading P counts from the start of PREDISPLAY.
  for e in "$@"; do
    w=(${=e})
    [[ $e == P* ]] || w[1,2]=(P$(( w[1] + n )) $(( w[2] + n )))
    colors+=("${(j: :)w}")
  done
  region_highlight=("${(@)colors}")
}
# Is the line in the buffer still the pending one?
_expipe_ours() { [[ $_expipe_phase == [12] && ( $BUFFER == ' ' || $BUFFER == "$_expipe_typed" || $BUFFER == "$_expipe_line" ) ]] }

# The line is not pending any more. Take the typed line, and only that, out of PREDISPLAY.
_expipe_drop_line() {
  _expipe_drop_text
  _expipe_typed= _expipe_line=
}
_expipe_drop_text() {
  [[ $PREDISPLAY != *"$_expipe_typed"* ]] || PREDISPLAY=${PREDISPLAY%"$_expipe_typed"*}${PREDISPLAY##*"$_expipe_typed"}
}

# Zsh is about to read the line: put the command into the buffer, or refuse (status 1).
_expipe_settle() {
  emulate -L zsh
  _expipe_unsignal
  if _expipe_ours; then
    BUFFER=$_expipe_line _expipe_checked=$_expipe_line
    _expipe_held "$_expipe_line"
    _expipe_drop_line
    return 0
  fi
  _expipe_phase=4 BUFFER=
  _expipe_drop_text
  _expipe_held
  return 1
}

# A wrapper can have saved the blank for the next prompt, with push-line or accept-and-hold.
# Look at what is on top there: $1 takes the place of a blank, and any other text stays.
_expipe_held() {  # [text]
  local BUFFER=            # Zsh would run it if a trap ended this function
  zle .get-line || return 0
  [[ $BUFFER == ' ' ]] || set -- "$BUFFER"
  [[ -z ${1-} ]] || print -zr -- "$1"
}

# This preexec hook tells that Zsh runs something, so the line is not pending any more. It is
# called neither for an empty line nor for one that Zsh cannot parse.
_expipe_ran() {
  emulate -L zsh
  _expipe_typed= _expipe_line=
}

# A new prompt, or another key, and the line is still pending: it was cancelled (Ctrl+C) or
# refused, or Zsh has read the blank, because _expipe_show was not called. Nobody knows if
# _expipe_ran was taken away, or if there is a function `preexec`: Zsh calls that before
# the list of hooks, and skips the list if it fails with an error.
_expipe_late() {  # [changed]
  emulate -L zsh
  local typed=$_expipe_typed
  _expipe_typed= _expipe_line=
  if [[ ${ZLE_LINE_ABORTED-} == ' ' ]]; then ZLE_LINE_ABORTED=$typed; return 0; fi
  ! zle || zle -I || :
  if (( ${+functions[preexec]} || ! ${preexec_functions[(Ie)_expipe_ran]} )); then
    print -ru2 -- "expipe: cannot tell whether this line ran: ${(V)typed}"
    return 0
  fi
  local why=": another widget changed it after Enter"
  if [[ -z ${1-} && $_expipe_phase != 4 ]]; then
    why=": Enter was interrupted"      # by a trap that has ended our hook
    if [[ ${+widgets[._expipe_finish_next]} == 1 && ${widgets[zle-line-finish]-} != user:_expipe_show ]]; then
      # It would happen with every line.
      _expipe_display=command
      why=", because something replaced zle-line-finish. Enter runs it; from now on the screen shows the generated command (expipe-zsh display)"
    fi
  fi
  print -ru2 -- "expipe: this line was not run$why"
  print -zr -- "$typed"
}

# Put the key into the input, and bind it to a sequence that is free in the keymaps.
_expipe_signal() {
  local i
  local -aU maps=(main $KEYMAP)
  for i in '' {1..9}; do
    _expipe_key_seq=$'\e[expipe'$i'~'
    [[ -n ${${(f)"$(for i in $maps; do bindkey -M $i -- $_expipe_key_seq; done)"}:#*' undefined-key'} ]] || break
  done
  for i in $maps; do
    bindkey -M $i -- $_expipe_key_seq ._expipe_unread && _expipe_key_maps+=($i) || :
  done
  _expipe_key_below=$KEYS_QUEUED_COUNT
  zle -U -- $_expipe_key_seq
}
# Take the key, or what is left of it, out of the input, wherever it is, and its binding away.
# Everything else stays, in its order.
_expipe_unsignal() {
  emulate -L zsh
  [[ -n $_expipe_key_maps ]] || return 0
  setopt no_multibyte
  local k
  local -i n=$(( KEYS_QUEUED_COUNT - _expipe_key_below ))      # bytes from the key upwards
  if (( n > 0 )); then
    read -k $KEYS_QUEUED_COUNT k
    local above=${k[1,n]}
    if [[ $above == *"$_expipe_key_seq" ]]; then above=${above%"$_expipe_key_seq"}
    elif [[ $_expipe_key_seq == *"$above" ]]; then above=
    fi
    k=$above${k[n+1,-1]}
    [[ -z $k ]] || zle -U -- $k
  fi
  for k in $_expipe_key_maps; do bindkey -M $k -r -- $_expipe_key_seq 2>/dev/null || :; done
  _expipe_key_maps=()
}

# Give zle-line-finish back, and delete the copy unless a wrapper of _expipe_show by another
# plugin needs it. It must go each time: Zsh loses count of the uses of a widget name that
# `zle -A` binds to the same widget again, and keeps it after `zle -D`.
_expipe_release() {
  (( ${+widgets[._expipe_finish_next]} )) || return 0
  if [[ ${widgets[zle-line-finish]-} == user:_expipe_show ]]; then
    zle -A ._expipe_finish_next zle-line-finish
  else
    local -a reply
    _expipe_running _expipe_show
    [[ -z $reply ]] || return 0
  fi
  zle -D ._expipe_finish_next
}

# Stands in for zle-line-finish. The buffer gets the command first. What needs the typed
# line there, the hooks and the last drawing, runs in a function with a local BUFFER:
# Zsh itself puts the command back when that function ends, also if an error, Ctrl+C or a
# trap that fails ends it. Code of ours to that end could be interrupted, too.
_expipe_show() {
  local _expipe_showing= _expipe_run= _expipe_text= _expipe_next=._expipe_finish_next
  _expipe_show_line
  if [[ -z $_expipe_showing ]]; then
    zle $_expipe_next -- "$@" || :
  else
    _expipe_show_hooks "$@"
    # A trap that runs after `zle -I` makes Zsh draw again. For DEBUG that is the next
    # command, here or in a caller, so there is none until this widget has ended.
    setopt localoptions localtraps
    trap - DEBUG
    _expipe_show_end
  fi
}
_expipe_show_line() {
  emulate -L zsh
  if [[ ${widgets[zle-line-finish]-} == user:_expipe_show ]]; then
    _expipe_release
    _expipe_next=zle-line-finish
  fi
  [[ -n $_expipe_typed && $_expipe_phase != 4 ]] || return 0
  local typed=$_expipe_typed
  ! _expipe_settle || _expipe_run=$BUFFER _expipe_showing=$typed _expipe_checked=
}
_expipe_show_hooks() {      # under the user's options
  local BUFFER="$_expipe_showing"
  CURSOR=$_expipe_cursor
  region_highlight=("${_expipe_colors[@]}")
  zle $_expipe_next -- "$@" || :
  _expipe_text=1$BUFFER       # stays empty if this function was ended before
}
_expipe_show_end() {
  emulate -L zsh
  local typed=$_expipe_showing text=${_expipe_text#1}
  _expipe_showing=
  # `zle undo` in a hook leads back to the blank of _expipe_hold: not a change either.
  if [[ -z $_expipe_text || $text == ("$typed"|' ') ]]; then
    () {
      local BUFFER=$typed
      # After a `zle reset-prompt` in a hook the next drawing starts anew, and Zsh then
      # forgets that `zle -I` was called and draws once more. So get that over with first.
      zle -R || :
      zle -I || :
    }
    return 0
  fi
  _expipe_merge "$text" "$typed" "$_expipe_run"
}

# The key of _expipe_signal has reached the editor: the line was not accepted, or, if no line
# is pending, it was cancelled. A line comes back to be edited, and with it the undo
# list: undo what Enter has done and one change more, and do that one again. So the list
# is as it was, and nothing in it leads to the blank.
_expipe_unread() {
  emulate -L zsh
  _expipe_unsignal
  _expipe_release
  [[ -n $_expipe_typed ]] || return 0
  local typed=$_expipe_typed
  local -i n=$HISTNO
  _expipe_ours || zle -M -- "expipe: this line was not run: another widget changed it after Enter"
  _expipe_drop_line
  zle .undo $_expipe_undo || :
  if zle .undo; then
    # Where `redo` would leave the cursor; to read UNDO_CHANGE_NO makes the change.
    local -i cur=$_expipe_cursor
    (( HISTNO != n )) || { zle .redo && cur=$CURSOR; zle .undo } || :
    (( HISTNO == n )) || HISTNO=$n
    BUFFER=$typed CURSOR=$cur
    _expipe_undo=$UNDO_CHANGE_NO
  fi
  BUFFER=$typed CURSOR=$_expipe_cursor
  region_highlight=("${(@)_expipe_colors}")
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
  zle ._expipe_orig_$w -- "$@"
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

# The typed line of the history entry $1 -> REPLY, with the index of its boundary in
# _expipe_off; status 1 if the entry is to be shown as it is.
_expipe_view() {
  [[ $1 == *" '|>' '"*"'" ]] || return 1
  local pre arg
  _expipe_lex "$1"
  reply=("${(@)reply[-4,-1]}")
  [[ ${reply[1]} == '|' && ${reply[3]} == "'|>'" ]] || return 1
  pre=${1%"${(j: :)reply}"} arg=${(Q)reply[4]}
  [[ $pre != $1 ]] || return 1
  [[ $arg == [$' \t\n']* ]] || arg=" $arg"
  _expipe_scan "$pre|>$arg"
  [[ $REPLY == ok && $_expipe_off == $(( $#pre + 1 )) ]] && _expipe_cli || return 1
  _expipe_lower "$pre|>$arg" "${reply[1]}"
  [[ $REPLY == "$1" ]] || return 1
  REPLY="$pre|>$arg"
}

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

# This hook runs after each key, but not after a widget that a file descriptor
# handler calls (asynchronous suggestions). Zsh 5.9 leaves the name of such a
# widget in LASTWIDGET for the next key, so keep the name of the key's widget.
_expipe_recall() {
  _expipe_last=$LASTWIDGET
  # Another key ends a search. Keep no copy of the line: it may not even be in the history.
  [[ -z $_expipe_found$_expipe_needle || $LASTWIDGET == expipe-history-search-* ]] || _expipe_found= _expipe_needle= _expipe_from=
  if [[ $_expipe_phase == 1 && -n $_expipe_typed ]]; then _expipe_after_enter; return 0; fi
  # Refused in the redraw after Enter, and the editor goes on: accept-line did not accept.
  if [[ $_expipe_phase == 4 && -n $_expipe_typed ]]; then _expipe_late; return 0; fi
  # The key of a cancelled line that did not come.
  [[ -z $_expipe_key_maps ]] || (( KEYS_QUEUED_COUNT )) || _expipe_unsignal
  [[ -n $_expipe_moved && $LASTWIDGET != zle-isearch-update && $ISEARCHMATCH_ACTIVE != 1 ]] || return 0
  _expipe_moved=
  [[ $CONTEXT == start && $BUFFER == *" '|>' '"*"'" && $BUFFER == "${history[$HISTNO]-}" ]] || return 0
  local -a _expipe_on=(${(k)options[(R)on]})
  local REPLY _expipe_off _expipe_msg
  local -a reply
  local -i cur=$CURSOR len=$#BUFFER pre
  emulate -L zsh
  _expipe_view "$BUFFER" || return 0
  local entry=$BUFFER typed=$REPLY
  if [[ $LASTWIDGET == *incremental*search* ]] && _expipe_accepting; then
    # Enter in the search has accepted the entry without calling accept-line.
    _expipe_checked=$entry
    if [[ $REPLY == accept-line ]]; then _expipe_hold "$typed" $#typed 0; _expipe_phase=2; fi
    return 0
  fi
  BUFFER=$typed pre=$(( _expipe_off - 1 ))
  # zsh-history-substring-search goes on from the line it showed; else Up gets stuck here.
  [[ ${_history_substring_search_result-} != "$entry" ]] || _history_substring_search_result=$typed
  # A search leaves the cursor inside the line: keep it on the same character
  # (counted from the end, without the closing quote, in the expression).
  if (( cur > pre )); then
    cur=$(( $#BUFFER - (len - 1 - cur) ))
    (( cur < pre )) && cur=pre
    (( cur > $#BUFFER )) && cur=$#BUFFER
    [[ $KEYMAP == vicmd ]] && (( cur == $#BUFFER )) && cur+=-1
  fi
  CURSOR=$cur
}
# The first redraw after Enter: all wrappers of accept-line have ended.
_expipe_after_enter() {
  emulate -L zsh
  if [[ ${widgets[zle-line-finish]-} != user:_expipe_show ]]; then
    # _expipe_show will not run, or somewhere in the middle: decide now.
    _expipe_settle || :
    _expipe_release
    return 0
  fi
  if _expipe_ours; then _expipe_phase=2; else _expipe_phase=3; fi
  BUFFER=' '
  _expipe_signal
}
# Has the key that ended an incremental search accepted the line? In the search Zsh runs
# these widgets itself, whatever their names stand for. Name -> REPLY.
_expipe_accepting() {
  setopt localoptions no_aliases
  local m
  for m in isearch main; do
    REPLY=${${(z)"$(bindkey -M $m -- "$KEYS" 2>/dev/null)"}[-1]}
    [[ $REPLY == undefined-key ]] || break
  done
  (( ${_expipe_widgets[(Ie)$REPLY]} ))
}

# Last stop before Zsh reads the line, for widgets that accept it without
# calling accept-line (`zle .accept-line`): lower a valid |> line, and give Zsh
# an empty line instead of one that Enter would not run. That text goes to the
# editor buffer stack, so it is in the editor at the next prompt. The next line
# may start as a history entry (accept-line-and-down-history); mark that, too.
_expipe_finish() {
  _expipe_moved=1
  [[ -z ${_expipe_showing-} ]] || return 0      # _expipe_show_end does it afterwards
  [[ -z $_expipe_typed || $_expipe_phase == 4 ]] || _expipe_settle || :     # _expipe_show was not called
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

# A pattern for the stored form of the history entries that the editor shows with the text
# $1 in them, or at their beginning if $2 is `prefix` -> REPLY, and one for what is shown
# -> literal. Entries that match $3 are left out; Zsh does not do that right for a group
# that has such an exception in it already, so each part gets its own.
_expipe_pattern() {
  local ws=$'\t\n' any='*' own sure suf pre not=${3:+"~($3)"}
  local quoted=${1//\'/\'\\\'\'}                 # as in the quotes of the command
  local -a alt
  [[ $2 != prefix ]] || any=
  literal="$any${(b)1}*"
  _expipe_cli || { REPLY="($literal$not)"; return 0 }
  own="\\| ${(b)reply[1]} '\\|>' '"
  # The stored text matches, and the entry is shown as stored, unless it is surely converted:
  # a producer of plain words and an expression without quotes. The rest is left to
  # _expipe_shows. So a part of the CLI's name does not lead to every entry of expipe.
  sure="[[:alnum:]_./-][[:alnum:]_./:,%+@~ -]# ${own}[^' $ws][^'$ws[2]]#'"
  sure="($sure~(repeat|coproc|exec|command|builtin|noglob|nocorrect|time|-) *)"
  alt=("$literal~$sure" "$literal$own*")        # or the text is in the producer
  if [[ -n $any ]]; then
    alt+=("*$own*${(b)quoted}*")                 # in the expression
    # From the middle of the `|> `, which the command does not have.
    [[ $1 != (\>|)' '* && $1 != '>' ]] || alt+=("*$own${(b)${quoted#>}# }*")
    # It does have the blank if a newline follows (see _expipe_lower).
    [[ $1 != '>'(|' ')$'\n'* ]] || alt+=("*$own${(b)${quoted#>}}*")
  fi
  # Across the boundary, which any |> in the text can be, or up to its middle.
  [[ $1 != *'|' ]] || alt+=("$any${(b)1%|}$own*")
  pre=${1%%'|>'*}
  while [[ $pre != "$1" ]]; do
    suf=${1[$#pre+3,-1]}
    [[ $suf != ' '(|[^$' \t\n']*) ]] || suf=${suf[2,-1]}
    quoted=${suf//\'/\'\\\'\'}
    alt+=("$any${(b)pre}$own${(b)quoted}*")
    suf=${1[$#pre+3,-1]}
    pre+="|>${suf%%'|>'*}"
  done
  alt=("(${(@)^alt}$not)")
  REPLY="(${(j:|:)alt})"
}

# Does the entry $1 match when it is shown? The line -> REPLY.
_expipe_shows() {
  _expipe_view "$1" || REPLY=$1
  [[ $REPLY == ${~literal} ]]
}

# Find a line in the history as the editor would show it, with $pattern and $literal from
# _expipe_pattern: the nearest entry before (direction -1) or after (1) an entry number that
# matches and is not equal to a line, down to the number `limit`.
# REPLY: the line as shown; _expipe_hit: its number; status 1: none, 2: stopped at entry
# _expipe_hit, because 100 different entries that match have turned out to be something
# else, and to convert them takes time. Zsh reads the whole
# list once, in one step; to look entries up one by one takes time that grows with the
# square of their number.
_expipe_find() {  # direction from-number not-this-line [limit]
  local n e
  local -a hits failed
  hits=("${(@kv)history[(R)$pattern]}")       # number, entry, ..., the newest first
  if (( $1 > 0 )); then hits=("${(@Oa)hits}"); fi
  for n e in "${(@)hits}"; do
    if (( $1 > 0 )); then REPLY=$n n=$e e=$REPLY; fi
    (( (n - $2) * $1 > 0 && n > ${4:-0} )) && [[ -z ${failed[(re)$e]} ]] || continue
    _expipe_hit=$n
    if _expipe_shows "$e" && [[ $REPLY != "$3" ]]; then return 0; fi
    failed+=("$e")
    (( $#failed < 100 )) || return 2
  done
  return 1
}

# Widgets for the user to bind: go to the previous or next history entry that contains
# the text of the line, as it is shown, so a search for `|> lines()` finds one. Pressed
# again, they go on with the same text. Zsh's own searches see the stored command only.
_expipe_search() {
  local -a _expipe_on=(${(k)options[(R)on]}) reply
  local REPLY _expipe_off _expipe_msg pattern literal
  local -i _expipe_hit dir=-1 from=$HISTNO
  emulate -L zsh
  setopt extendedglob
  [[ $WIDGET != *-forward ]] || dir=1
  if [[ $CONTEXT != start ]]; then zle .beep; return 0; fi
  if [[ ${_expipe_last:-$LASTWIDGET} != expipe-history-search-* || $BUFFER != "$_expipe_found" ]]; then
    _expipe_needle=$BUFFER _expipe_from=
  fi
  # The last press has stopped on the way: go on from there.
  [[ $_expipe_from != $dir:* ]] || from=${_expipe_from#*:}
  _expipe_from=
  _expipe_pattern "$_expipe_needle"
  pattern=$REPLY
  _expipe_find $dir $from "$BUFFER"
  case $? in
    (0) HISTNO=$_expipe_hit
      # An entry that was edited before stays as it was left.
      if [[ $BUFFER == "${history[$_expipe_hit]}" ]]; then BUFFER=$REPLY _expipe_moved=; fi
      CURSOR=$#BUFFER ;;
    (1) zle -M -- "expipe: no ${${dir:#1}:+earlier}${${dir:#-1}:+later} line contains: ${(V)_expipe_needle}" ;;
    (2) _expipe_from=$dir:$_expipe_hit
      zle -M -- "expipe: not found yet, after 100 similar lines; press the key again to go on: ${(V)_expipe_needle}" ;;
  esac
  _expipe_found=$BUFFER
}

# A strategy for zsh-autosuggestions, used only if the user puts `expipe` into
# ZSH_AUTOSUGGEST_STRATEGY: like its `history`, but with lines as they were typed. It runs
# at every key, so it looks at the newest 20,000 entries only. Zsh cannot be told to read
# a part of the list, but it stops at the first match: so the pattern matches an entry just
# beyond that distance, too, and the number of the match tells whether it is near enough.
# If the same text is there again later, try another entry, and in the end read them all.
_zsh_autosuggest_strategy_expipe() {
  local -a _expipe_on=(${(k)options[(R)on]}) reply hit far
  local REPLY _expipe_off _expipe_msg literal e pattern
  local -i i limit=$(( HISTCMD - 20000 )) _expipe_hit
  emulate -L zsh
  setopt extendedglob
  typeset -g suggestion=
  _expipe_pattern "$1" prefix "$ZSH_AUTOSUGGEST_HISTORY_IGNORE"
  pattern=$REPLY
  if (( limit > 0 )); then
    # Three of ten, the longest: they are hardly repeated.
    for i in {1..10}; do e=${history[$(( limit - i ))]-}; [[ -z $e ]] || far+=("${(l:8::0:)#e} $e"); done
    far=("${(@)${(@uO)far}[1,3]#* }")
  fi
  for e in "${(@)far}" ''; do
    hit=("${(@kv)history[(r)${e:+(${(b)e}|}$pattern${e:+)}]}")
    (( $#hit == 2 && hit[1] > limit )) || return 0
    [[ $hit[2] != ${~pattern} ]] || break
  done
  if _expipe_shows "$hit[2]"; then suggestion=$REPLY
  # An entry that looks like one of expipe, but is not: go on behind it.
  elif _expipe_find -1 $hit[1] '' $limit; then suggestion=$REPLY
  fi
}

# Widget for the key: insert ` |> ` at shell top level, or in the Elixir part
# after a complete term, else the key itself.
_expipe_insert() {
  local -a _expipe_on=(${(k)options[(R)on]})
  local REPLY _expipe_off _expipe_msg
  local -a reply
  emulate -L zsh
  local hw=$' \t'
  # Pressed again right after inserting: replace the operator by the key.
  # LASTWIDGET is for a session without the redraw hook.
  if [[ -n $_expipe_ins && ${_expipe_last:-$LASTWIDGET} == expipe-insert-boundary &&
        $CURSOR == $_expipe_ins_at && $LBUFFER == *"$_expipe_ins" ]]; then
    LBUFFER=${LBUFFER%"$_expipe_ins"}
    _expipe_ins=
    _expipe_literal
    return
  fi
  _expipe_ins=
  if [[ -z $PREBUFFER && -n ${LBUFFER//[$hw]/} ]]; then
    local stage=
    _expipe_scan "$LBUFFER"
    if [[ $REPLY == none ]]; then
      # At top level a separate sentinel word stays its own token; after a
      # backslash, inside quotes, substitutions or comments it is glued.
      _expipe_lex "$LBUFFER _expipe_sentinel_"
      [[ ${reply[-1]} == _expipe_sentinel_ ]] && stage=first
    elif [[ $REPLY == ok ]]; then
      _expipe_term "${LBUFFER[_expipe_off+2,-1]}" && stage=later
    fi
    if [[ -n $stage ]]; then
      local lead=' ' trail=' '
      [[ $LBUFFER == *[$hw] ]] && lead=
      [[ $RBUFFER == [$hw]* ]] && trail=
      _expipe_ins="$lead|>$trail"
      LBUFFER+=$_expipe_ins
      _expipe_ins_at=$CURSOR _expipe_last=
      [[ $stage == later ]] || _expipe_prewarm
      return 0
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
# Several plain characters, such as F5, are the name of a key and not what it
# sends; bindkey would bind the letters. $2 is added to the message.
_expipe_bind() {
  setopt localoptions no_aliases
  local key=$1 km
  if [[ $key == ??* && $key != *[^[:ascii:]]* && $key != *[^[:print:]]* && $key != *[\\^]* ]]; then
    print -ru2 -- "expipe: '$key' is not a key in bindkey notation, such as '^Xp' or '\e[15~'; to see what a function key sends, press Ctrl+V and then the key$2"
    return 2
  fi
  _expipe_unbind
  [[ -n $key ]] || return 0
  for km in emacs viins; do _expipe_bind_in $km $key; done
  _expipe_key=$key
  _expipe_replaced
}
_expipe_bind_in() {  # keymap key
  local id="$1 $2"
  local -a w=(${(z)"$(bindkey -L -M $1 -- $2)"})
  _expipe_saved_keys[$id]=${w[-1]}
  [[ $w[2] == -s ]] && _expipe_saved_keys[$id]="-s ${w[-1]}"
  bindkey -M $1 -- $2 expipe-insert-boundary
}

_expipe_unbind() {
  local -a reply
  [[ -n $_expipe_key ]] || return 0
  _expipe_restore
  _expipe_saved_keys=() _expipe_pasting=()
  _expipe_key=
}

# Give the keys their previous bindings back; reply: "KEYMAP KEY" of those that were ours.
_expipe_restore() {
  setopt localoptions no_aliases
  local id km key prev                 # prev: as `bindkey -L` prints it, in quotes if needed
  reply=()
  for id in ${(k)_expipe_saved_keys}; do
    km=${id%% *} key=${id#* }
    _expipe_bound $km $key || continue   # rebound since
    reply+=($id)
    prev=${_expipe_saved_keys[$id]}
    case $prev in
      (undefined-key) bindkey -M $km -r -- $key ;;
      ('-s '*) bindkey -M $km -s -- $key "${(Q)prev#-s }" ;;
      (*) bindkey -M $km -- $key "${(Q)prev}" ;;
    esac
  done
}
_expipe_bound() {  # keymap key: is the key ours there?
  setopt localoptions no_aliases
  local -a w=(${(z)"$(bindkey -L -M $1 -- $2)"})
  [[ ${w[-1]} == expipe-insert-boundary ]]
}

# Say in one line what the chosen key did before, unless it was free or typed itself.
# Loading the plugin and other startup files must stay silent (then a sourced file is
# in the context); a widget has no place for a message.
_expipe_replaced() {
  local km prev emacs= viins= was
  [[ -z $WIDGET ]] && (( ! ${zsh_eval_context[(I)file]} )) || return 0
  for km in emacs viins; do
    prev=${${_expipe_saved_keys[$km $_expipe_key]}#-s }
    [[ $prev == (undefined-key|self-insert|expipe-insert-boundary) ]] || typeset $km=$prev
  done
  if [[ $emacs == $viins ]]; then was=${emacs:+$emacs (emacs, viins)}
  else was=${emacs:+$emacs (emacs)}${emacs:+${viins:+, }}${viins:+$viins (viins)}; fi
  [[ -z $was ]] || print -r -- "expipe: this key was bound to $was before; 'expipe-zsh key off' restores that"
}

# --- Choosing a key by pressing it ---
# The functions share these variables of _expipe_ask: raw (what the key sent), last (its
# last part), buf (read, not used yet), c (a byte), why (the reason for a refusal), and
# for _expipe_drop: in, paste, loose, asked, again, seen. rc stays below 0 until the input
# is over. SIGINT and the signals with a trap of the user are only noted, see
# _expipe_trapped: if one ended a function, the next could end what cleans up after it.
# Should a trap make one of them return all the same: a byte that was read is always in one
# of the variables, and _expipe_drop can go on with it.

# Have something in buf. With $1, wait only so many seconds (status 4: they are over).
# Else wait until something comes; after SIGINT only if something has begun (status 1).
_expipe_more() {
  local -i rc=0
  [[ -z $buf ]] || return 0
  while :; do
    sysread -i 0 -t ${1:-0.2} buf; rc=$?
    (( rc == 4 )) && [[ -z $1 ]] || return rc
    (( ! sig || paste || asked )) || return 1
  done
}
_expipe_byte() {  # the next byte -> c, and appended to last
  _expipe_more $1 || return
  c=${buf[1]} last+=${buf[1]} buf=${buf[2,-1]}
}

# Append everything that one key press sends to last. Half a second without the rest of
# a sequence or character ends it, too. Status: that of reading the first byte.
_expipe_press() {
  local -i n
  _expipe_byte || return
  if [[ $c == $'\e' ]]; then
    while [[ $c == $'\e' ]]; do _expipe_byte 0.5 || return 0; done
    if [[ $c == '[' ]]; then           # parameters, then one of @ to ~
      while :; do
        _expipe_byte 0.5 || return 0
        n=$(( #c & 255 ))
        (( n < 32 || n >= 64 )) || continue
        [[ $last == *$'\e[[' ]] || return 0      # F1 of the Linux console: ESC [ [ A
      done
    elif [[ $c == O ]]; then
      while _expipe_byte 0.5; do [[ $c == [0-9\;] ]] || break; done
      return 0
    fi
  fi
  n=$(( #c & 255 ))                    # first byte of a UTF-8 character
  n=$(( n >= 0xf0 ? 3 : n >= 0xe0 ? 2 : n >= 0xc2 ? 1 : 0 ))
  while (( n-- )); do _expipe_byte 0.5 || break; done
  return 0
}

# Read a key, or a sequence that begins with a prefix key such as Ctrl+X -> raw.
# rc: 0: read; 1: refused, see why; 130: Ctrl+C; 2: the terminal is gone.
_expipe_read_key() {
  setopt localoptions no_multibyte extendedglob
  local REPLY
  while :; do
    last=
    _expipe_press || return 0
    _expipe_plain_form "$last"
    [[ $REPLY != $'\C-C' ]] || last=$REPLY
    [[ $last != *$'\C-C'* && $last != $'\e[200~' ]] || break
    # No final byte. The marker of a paste can begin like this, too.
    if [[ $last == $'\e'##(|'['*|O*) &&
          $last != $'\e'##('['[\ -?]#[@-Z\\-~]|'[['[@-~]|'['[0-9\;]##\$|O[0-9\;]#[@-~]) ]]; then
      why="the sequence of this key is not complete"
      [[ $last != *'['(|'[') && $last != *O ]] || why="this key begins the sequences of other keys"
      [[ $last != *$'\e' ]] || why="Esc alone begins the sequences of other keys"
      break
    fi
    raw+=$last
    if [[ $#last == 1 ]] && (( (#last & 255) < 32 )); then
      _expipe_notation
      if [[ $raw == $'\C-X' || -n $(bindkey -L -p -M main -- $REPLY) ]]; then
        print -rnu2 -- "$REPLY begins a sequence; press the next key: "
        continue
      fi
    fi
    ! _expipe_more 0.05 && (( ! sig )) || break
    rc=0
    return 0
  done
  _expipe_drop
}

# Read and drop what does not become the key: last, buf and all that follows. The line
# editor would take it for typing and run its lines. A paste is over at its closing
# marker, whatever comes in it and however long that takes. Without the markers nothing
# tells the rest of a paste, after a pause, from typing: then only Ctrl+C with nothing
# after it ends this. If it comes in what can be the opening marker, two of them do.
# rc: 130 if Ctrl+C came before that was said, else 1; 2 if nothing can be read.
_expipe_drop() {
  setopt localoptions no_multibyte extendedglob
  local ctrl_c=$'(\C-C|\e\\[99;5u|\e\\[27;5;99~)' open=$'\e[200~' close=$'\e[201~' wait
  local -i quiet=0 fails=0
  while :; do
    in+=$last$buf last= buf=
    if (( paste )); then
      [[ $asked == 1 || ${in%%$close*} != *${~ctrl_c}* ]] || seen=130
      if [[ $in == *$close* ]]; then paste=0 in=${in#*$close}; continue; fi
      (( $#in < 16 )) || in=${in[-15,-1]}
      wait=
    else
      [[ $asked == 1 || ${in%%$open*} != *${~ctrl_c}* ]] || seen=130
      if [[ $in == *$open* ]]; then
        [[ $in == $open* ]] || loose=1
        paste=1 in=${in#*$open}
        continue
      fi
      (( $#in < 16 )) || loose=1 in=${in[-15,-1]}
      wait=0.05
      if (( quiet )); then
        if [[ $loose$in == 0 ]]; then rc=seen; return 0; fi
        if [[ $in == *${~ctrl_c} ]]; then
          if (( again )) || [[ $in != *$'\e['2(|0|00)${~ctrl_c} ]]; then rc=seen; return 0; fi
          again=1 in=${in%${~ctrl_c}}
          (( ! asked )) || print -nu2 -- "once more: "
        fi
        if (( ! asked )); then
          asked=1
          print -nu2 -- "\r\nexpipe: $why. What still comes is dropped; press Ctrl+C to go back to the prompt: "
        fi
        wait=
      fi
    fi
    _expipe_more $wait
    case $? in
      (0) quiet=0 fails=0 ;;
      (4) quiet=1 ;;                   # the time is over
      (*) if (( ++fails > 20 )); then rc=2; return 0; fi ;;
    esac
  done
}

# Terminals can send keys that are one ASCII character or control character as a
# sequence, too: ESC [ code ; modifiers u, or ESC [ 27 ; modifiers ; code ~.
# The character -> REPLY, or $1 itself.
_expipe_plain_form() {
  setopt localoptions extendedglob
  local -a match mbegin mend
  local -i code mod
  REPLY=$1
  if [[ $1 == (#b)$'\e['([0-9](#c1,3))(:[0-9:]#|)(|\;([0-9](#c1,3))(|:[0-9]))u ]]; then
    code=$match[1] mod=${match[4]:-1}
  elif [[ $1 == (#b)$'\e[27;'([0-9](#c1,3))\;([0-9](#c1,3))\~ ]]; then
    code=$match[2] mod=$match[1]
  fi
  (( code > 0 && code < 128 )) || return 0
  mod=$(( (mod - 1) & 63 ))            # without Caps Lock and Num Lock
  if (( mod == 4 && code >= 64 )); then code=$(( code & 31 ))                # Ctrl
  elif (( mod != 0 && (mod != 1 || code < 33 || code == 127) )); then return 0   # Shift
  fi
  REPLY=${(#)code}
}

# raw in bindkey notation, printable and free of control characters -> REPLY
_expipe_notation() {
  setopt localoptions multibyte
  local c
  REPLY=
  for c in ${(s::)raw}; do
    case $c in
      ([\\^]) REPLY+="\\$c" ;;
      ($'\x7f') REPLY+='^?' ;;
      ([$'\x01'-$'\x1f']) REPLY+="^${(#)$(( #c + 64 ))}" ;;
      ($'\0') REPLY+='^@' ;;
      (*) REPLY+=$c ;;
    esac
  done
}

# Why the editor cannot do without the key in raw -> REPLY; status 1: it can.
_expipe_unsuitable() {
  setopt localoptions multibyte extendedglob
  _expipe_plain_form "$raw"
  local raw=$REPLY
  case $raw in
    ([[:ascii:]]) case $raw in
        ($'\r'|$'\n') REPLY="Enter runs a line" ;;
        ($'\t') REPLY="Tab completes words" ;;
        ($'\x7f'|$'\b') REPLY="Backspace deletes a character" ;;
        ($'\e') REPLY="Esc alone begins the sequences of other keys" ;;   # as ESC [ 27 u
        ([$'\C-D\C-Z\C-\\\C-S\C-Q']) REPLY="the shell or the terminal needs this Ctrl key" ;;
        ([[:print:]]) REPLY="'$raw' is an ordinary character of commands" ;;
        (*) return 1 ;;
      esac ;;
    ($'\eOM') REPLY="Enter runs a line" ;;         # of the keypad
    ($'\e'('['(|1)(|\;1)|O)[A-DHF]|$'\e['[1478](|\;1)\~) REPLY="this key moves the cursor" ;;
    (*[^[:ascii:][:print:]]*|*$'\xc2\xa0'*) REPLY="this key sends something that cannot be shown" ;;
    (*) return 1 ;;
  esac
}

# Bracketed paste on (h) or off (l), for `expipe-zsh key`. Sent to where the question
# goes, or to stdin if that is no terminal.
_expipe_brackets() {
  if [[ $TERM == dumb ]]; then return 0
  elif [[ -t 2 ]]; then print -nu2 -- "\e[?2004$1"
  else print -nu0 -- "\e[?2004$1" 2>/dev/null || :
  fi
}
# Give the terminal its settings back. Also called when the shell ends meanwhile.
_expipe_tty_back() {
  [[ -n $_expipe_tty ]] || return 0
  repeat 3; do ! command stty $_expipe_tty 2>/dev/null || break; done
  _expipe_brackets l
  _expipe_tty=
}

# While the question waits, no trap of the user may run: a function such as TRAPUSR1 that
# returns a failure ends all functions that run, also what cleans up. So _expipe_ask sets
# its own trap for SIGINT and for every signal that has one, which only notes the signal in
# noted. Those of the user come back when it returns (localtraps), and _expipe_resend sends
# the signals again. Signals without a trap keep their effect.
_expipe_trapped() {  # sets reply to the signals with a trap
  local s file=${TMPPREFIX:-/tmp/zsh}expipe$$.$RANDOM.$RANDOM out in text=
  local -a w names=(${${(k)functions[(I)TRAP?*]}#TRAP})
  local -i i
  # `trap` lists the other form only in this shell, not in $(trap); so through a file.
  if sysopen -w -m 600 -o creat,excl,cloexec -u out -- $file 2>/dev/null; then
    {
      trap >&$out
      sysopen -r -o cloexec -u in -- $file && while sysread -i $in s; do text+=$s; done
    } always {
      command rm -f -- $file
      exec {out}>&-
      [[ -z $in ]] || exec {in}<&-
    }
  fi
  w=(${(z)text})                       # trap -- COMMANDS SIGNAL
  for (( i = 1; i < $#w - 2; i++ )); do
    [[ $w[i] != trap || $w[i+1] != -- || $w[i+2] == "''" ]] || names+=($w[i+3])
  done
  reply=(INT ${names:#(EXIT|ZERR|ERR|DEBUG|INT)})
}
_expipe_resend() {  # signal...
  (( $# )) || return 0
  setopt localoptions no_monitor       # no message about the job
  {
    # Zsh runs a trap for CHLD only if a job has ended.
    if [[ $1 == CHLD ]]; then : & wait $!; else kill -$1 $$; fi
  } always {                           # the trap can end this function
    shift
    _expipe_resend "$@"
  }
}

# `expipe-zsh key` without an argument. The terminal must hand over every key, also
# those that it treats itself, such as Ctrl+C, Ctrl+V and, on macOS, Ctrl+O. Under
# `ttyctl -f` Zsh would undo the change at once.
_expipe_ask() {
  setopt localoptions no_aliases
  local raw= last= buf= c= in= why="that was more than one key" tty frozen=
  local -i rc=-1 paste=0 loose=0 asked=0 again=0 seen=1 sig=0
  if (( ZSH_SUBSHELL )) || [[ ! -t 0 || -n $WIDGET ]] || ! zmodload zsh/system 2>/dev/null ||
     ! tty=$(command stty -g 2>/dev/null); then
    print -ru2 -- "expipe: reading a key press needs a terminal and no subshell; or name the key, for example: expipe-zsh key '^Xp'"
    return 2
  fi
  [[ $(ttyctl) == *' not '* ]] || frozen=1
  # SIGINT counts as Ctrl+C, but it does not come with the input: what was read can still
  # be the first half of a marker, or of a paste without markers.
  _expipe_trapped
  trap - ZERR DEBUG
  for c in $reply; do
    case $c in
      ((SIG|)(INT|HUP|TERM|QUIT)) trap "noted+=($c); (( asked )) || seen=130; sig=1" $c ;;
      (*[^A-Z0-9+-]*) ;;               # a function that only has such a name
      (*) trap "noted+=($c)" $c 2>/dev/null || : ;;
    esac
  done
  c=
  {
    [[ -z $frozen ]] || ttyctl -u
    _expipe_tty=$tty
    if command stty raw -echo -iexten; then
      _expipe_brackets h
      print -nu2 -- "Press the key that shall insert |> (Ctrl+C: change nothing): "
      _expipe_read_key
    else rc=2; fi
  } always {
    while (( rc < 0 )); do _expipe_drop; done
    while [[ -n $_expipe_tty ]]; do _expipe_tty_back; done
    [[ -z $frozen ]] || ttyctl -f
    print -u2
  }
  if (( sig )); then
    print -ru2 -- "expipe: nothing was changed"
    return 130
  fi
  case $rc in
    (0) if _expipe_unsuitable; then rc=1; fi ;;
    (1) REPLY=$why ;;
    (130) print -ru2 -- "expipe: nothing was changed"; return 130 ;;
    (*) REPLY="the terminal could not be read" ;;
  esac
  if (( rc )); then
    print -ru2 -- "expipe: $REPLY; nothing was changed. To try another key, such as Alt+p or F5: expipe-zsh key"
    return 1
  fi
  _expipe_notation
  local key=$REPLY
  _expipe_bind $key || return
  if _expipe_bound main $key; then
    print -r -- "expipe: ${(qq)key} now inserts |> in this shell"
  else
    # The user's own keymap is in use. A binding there can be theirs: leave it to them.
    local -a w=(${(z)"$(bindkey -lL main)"})     # bindkey -A NAME main
    [[ $w[2] == -A ]] || w[3]=main
    print -r -- "expipe: ${(qq)key} now inserts |> in the keymaps emacs and viins, but not in the one in use, $w[3]"
    print -r -- "To use it there, too: bindkey -M $w[3] -- ${(qq)key} expipe-insert-boundary"
  fi
  print -r -- "To keep it, put this line into ~/.zshrc, above the line with source ... expipe.plugin.zsh:"
  print -r -- "EXPIPE_KEY=${(qq)key}"
}

# Zsh's bracketed-paste-magic replays pasted text as keys. With a multibyte key
# bound, it drops the key and waits forever at a character that begins with the
# same byte (`°` for `§`). So the key is not ours while it runs, also if Ctrl+C
# ends it. It copies the options of its caller: change none here. A paste hook can
# unload the plugin, then _expipe_paste_key is gone afterwards; or it can start
# another paste: the key is off already, and stays off until the outer one ends.
_expipe_paste() {
  if [[ -n $_expipe_pasting ]]; then bracketed-paste-magic "$@"; return; fi
  _expipe_paste_key off
  { bracketed-paste-magic "$@" } always {
    (( ! ${+functions[_expipe_paste_key]} )) || _expipe_paste_key on
  }
}
_expipe_paste_key() {  # on|off
  emulate -L zsh
  local id
  local -a reply
  if [[ $1 == off ]]; then
    _expipe_restore
    _expipe_pasting=($reply)
  else
    for id in $_expipe_pasting; do bindkey -M ${id%% *} -- ${id#* } expipe-insert-boundary; done
    _expipe_pasting=()
  fi
}

# Put that function in place of bracketed-paste-magic in every widget that runs
# it, or (off) take it out again. A plugin that wraps widgets keeps the wrapped
# one under another name; it is found there, too. Before each prompt, because
# a framework can define the widget at any time.
_expipe_paste_widgets() {  # [off]
  emulate -L zsh
  local from=bracketed-paste-magic to=_expipe_paste w
  [[ $1 != off ]] || { to=$from from=_expipe_paste }
  local -a reply
  # Any widget can have got this function since the last prompt, whatever its name is. To look
  # at 800 of them takes about a millisecond, so do it only if the function exists.
  (( ${+functions[bracketed-paste-magic]} )) || return 0
  _expipe_running $from
  for w in $reply; do zle -N -- $w $to; done
}

# The widgets that run the function $1 -> reply. One by one: if a widget was deleted that still has a key, as in
# _expipe_delete, Zsh can crash when it searches $widgets by value, and at ${#widgets}.
_expipe_running() {
  local from=user:$1 w
  reply=()
  for w in ${(k)widgets}; do [[ ${widgets[$w]-} != $from ]] || reply+=($w); done
}

# Install the hooks of the line editor: when the plugin is loaded, and once more before
# the next prompt, because a framework loaded later can replace a special widget
# with a plain `zle -N`. A highlighter can also have wrapped Zsh's dispatcher.
# If add-zle-hook-widget took that wrapper for a hook, with $WIDGET unchanged,
# the dispatcher would call itself without end. So put the dispatcher back
# and make what is there now a hook with a name of its own, unless the same
# function is a hook already (the startup file was read again).
_expipe_hook() {
  emulate -L zsh
  local w h
  local -i i
  local -a old
  add-zsh-hook -d precmd _expipe_hook
  for w in ${(k)_expipe_hooks}; do
    h=${widgets[zle-$w]-}
    if [[ $h != (|user:azhw:zle-$w) ]] && zstyle -a zle-$w widgets old; then
      for i in {1..$#old}; do
        [[ ${widgets[${old[i]#<->:}]-} != $h ]] || { h=; break }
      done
      if [[ -n $h ]]; then
        for (( i = 1; ${+widgets[_expipe_was_${w}_$i]}; i++ )); do :; done
        zle -A zle-$w _expipe_was_${w}_$i
      fi
      zle -N zle-$w azhw:zle-$w
      [[ -z $h ]] || add-zle-hook-widget $w _expipe_was_${w}_$i
    fi
    add-zle-hook-widget $w ${_expipe_hooks[$w]} || :
  done
  _expipe_precmd
  add-zsh-hook precmd _expipe_precmd
}
# Before each prompt.
_expipe_precmd() {
  emulate -L zsh                              # options that warn at an assignment
  [[ -z $_expipe_typed ]] || _expipe_late
  _expipe_checked= _expipe_found= _expipe_needle= _expipe_from=     # after Ctrl+C
  (( ! ${+widgets[._expipe_finish_next]} )) || _expipe_release
  _expipe_paste_widgets
}

# Delete these widgets, and before that every binding to them that is left: in a
# keymap that was copied while the plugin was loaded, or made by the user. Zsh
# keeps a deleted widget that is bound, and can crash when $widgets is read.
_expipe_delete() {  # widget...
  setopt localoptions no_aliases
  local km line
  local -a w
  for line in ${(M)${(f)"$(for km in $keymaps; do bindkey -L -M $km; done)"}:#*' '(${(~j:|:)@})}; do
    w=(${(Q)${(z)line}})             # bindkey [-R] [-a | -M KEYMAP] [--] KEY WIDGET
    bindkey -r ${w[2,-3]:#--} -- "${w[-2]}"
  done
  zle -D "$@" 2>/dev/null || :
}

_expipe_unload() {
  # Not while a line is being accepted: what Zsh will read is not decided yet. A hook, a
  # wrapper of accept-line or a trap can ask for it then. Do it before the next prompt.
  if zle && [[ -n $_expipe_typed || -n ${(M)${funcstack:#_expipe_unload}:#_expipe_*} ]]; then
    add-zsh-hook precmd _expipe_unload
    return 0
  fi
  add-zsh-hook -d precmd _expipe_unload
  [[ -z $_expipe_typed ]] || _expipe_late
  local w neutral=
  local -a old gone=(expipe-insert-boundary
    expipe-history-search-{backward,forward} ._expipe_unread ${(v)_expipe_hooks})     # widgets to delete
  _expipe_unbind
  add-zsh-hook -d zshexit _expipe_exit
  add-zsh-hook -d precmd _expipe_hook
  add-zsh-hook -d precmd _expipe_precmd
  add-zsh-hook -d preexec _expipe_ran
  _expipe_stop
  if [[ -n $_expipe_socket ]]; then
    [[ $EXPIPE_SOCKET != $_expipe_socket ]] || unset EXPIPE_SOCKET
    [[ $EXPIPE_SESSION_PID != $$ ]] || unset EXPIPE_SESSION_PID
  fi
  for w in ${(k)_expipe_hooks}; do
    add-zle-hook-widget -d $w ${_expipe_hooks[$w]}
    # Zsh's dispatcher stays. Without a list, a command in it fails on every key;
    # leave an empty one. (Zsh can crash if a widget like this one is deleted.)
    zstyle -g old zle-$w widgets || zstyle zle-$w widgets
  done
  _expipe_paste_widgets off
  for w in $_expipe_widgets; do
    (( ${+widgets[._expipe_orig_$w]} )) || continue
    if [[ ${widgets[$w]} == user:_expipe_(accept|guard_$w) ]]; then
      zle -A ._expipe_orig_$w $w
      gone+=(._expipe_orig_$w)
    else
      neutral=1
    fi
  done
  _expipe_delete $gone
  _expipe_release
  local -a reply
  _expipe_running _expipe_show
  if [[ -n $reply ]]; then
    # Another plugin has wrapped it (see _expipe_hold): a pass-through stays.
    _expipe_show() { zle ._expipe_finish_next -- "$@" }
  else
    unfunction _expipe_show
  fi
  # The other plugin would report a missing strategy at every key.
  if (( ${+functions[_zsh_autosuggest_strategy_history]} )); then
    _zsh_autosuggest_strategy_expipe() { _zsh_autosuggest_strategy_history "$@" }
  else
    unfunction _zsh_autosuggest_strategy_expipe
  fi
  unfunction expipe-zsh _expipe_insert _expipe_term _expipe_literal _expipe_bind _expipe_unbind \
    _expipe_unload _expipe_cli _expipe_which _expipe_lower \
    _expipe_mark _expipe_isearch _expipe_recall _expipe_finish \
    _expipe_view _expipe_pattern _expipe_shows _expipe_find _expipe_search _expipe_hold _expipe_below _expipe_merge _expipe_ours _expipe_release _expipe_drop_line _expipe_drop_text _expipe_settle _expipe_held _expipe_late _expipe_ran _expipe_signal _expipe_after_enter _expipe_precmd \
    _expipe_unsignal _expipe_unread _expipe_show_line _expipe_show_hooks _expipe_show_end _expipe_accepting \
    _expipe_status _expipe_warm _expipe_manage _expipe_prewarm \
    _expipe_stop _expipe_exit _expipe_hook \
    _expipe_restore _expipe_paste _expipe_paste_key _expipe_paste_widgets _expipe_delete \
    _expipe_bind_in _expipe_bound _expipe_replaced _expipe_more _expipe_byte _expipe_press \
    _expipe_read_key _expipe_drop _expipe_trapped _expipe_resend _expipe_plain_form _expipe_brackets _expipe_tty_back _expipe_notation _expipe_unsuitable _expipe_ask _expipe_key_status \
    _expipe_display_status _expipe_running 2>/dev/null
  # The only function that stays. A user's widget can have taken its name from
  # $widgets[bracketed-paste]; if the call failed, Zsh would read the paste as
  # typed keys and run its lines. Loading the plugin replaces it.
  (( ! ${+functions[bracketed-paste-magic]} )) || _expipe_paste() { bracketed-paste-magic "$@" }
  unset _expipe_enabled _expipe_key _expipe_saved_keys _expipe_hooks \
    _expipe_moved _expipe_ins _expipe_ins_at _expipe_last _expipe_checked \
    _expipe_socket _expipe_client _expipe_cold _expipe_woken _expipe_pasting \
    _expipe_display _expipe_typed _expipe_line _expipe_phase _expipe_undo _expipe_cursor _expipe_colors \
    _expipe_key_seq _expipe_key_maps _expipe_key_below \
    _expipe_found _expipe_needle _expipe_from \
    _expipe_key_env _expipe_display_env _expipe_tty
  if [[ -n $neutral ]]; then
    # Another plugin wrapped our widget after us; removing it would break
    # Enter. It stays in the chain as a pure pass-through.
    print -r -- "expipe: another widget wraps accept-line; expipe stays loaded as a pass-through"
  else
    unfunction _expipe_accept _expipe_plain _expipe_guard _expipe_bang _expipe_expand \
      _expipe_lex _expipe_scan _expipe_producer _expipe_data _expipe_math _expipe_word ${(k)functions[(I)_expipe_guard_*]}
    unset _expipe_dir _expipe_src _expipe_widgets
  fi
}

# The key lines of `expipe-zsh status`.
_expipe_key_status() {
  local now
  print -r -- "key: ${${(V)_expipe_key}:-(none)}"
  # Set after the plugin was loaded, and not to the key in use, in any notation?
  [[ ${+EXPIPE_KEY} == 1 && 1$EXPIPE_KEY != "$_expipe_key_env" ]] || return 0
  now=${EXPIPE_KEY:#off}
  [[ ${(g:ceo:)now} != "${(g:ceo:)_expipe_key}" ]] || return 0
  print -r -- "EXPIPE_KEY: ${(q+)EXPIPE_KEY} has no effect: it was set after the plugin was loaded. For this shell: expipe-zsh key ${(q+)${now:-off}}. For new ones: put it above the source line in ~/.zshrc"
}

# The display lines of `expipe-zsh status`.
_expipe_display_status() {
  print -r -- "display: $_expipe_display"
  # Set after the plugin was loaded, and to something else than what is in use?
  [[ ${+EXPIPE_DISPLAY} == 1 && 1$EXPIPE_DISPLAY != "$_expipe_display_env" &&
     -n $EXPIPE_DISPLAY && $EXPIPE_DISPLAY != "$_expipe_display" ]] || return 0
  print -r -- "EXPIPE_DISPLAY: ${(q+)EXPIPE_DISPLAY} has no effect: it was set after the plugin was loaded. For this shell: expipe-zsh display typed|command. For new ones: put it above the source line in ~/.zshrc"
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
  elif [[ $info != 'not running' ]]; then
    print -r -- "runtime: not answering"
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
      if (( $# > 2 )); then print -u2 "usage: expipe-zsh key [<KEY>|off]"; return 2; fi
      if (( $# < 2 )); then
        local -aU noted
        _expipe_ask && set -- 0 || set -- $?
        # Now for the traps of the user, or to end the command line.
        _expipe_resend ${noted:#INT} ${(M)noted:#INT}
        return $1
      elif [[ $2 == off ]]; then _expipe_unbind
      else _expipe_bind $2; fi ;;
    (display)
      if (( $# < 2 )); then print -r -- "display: $_expipe_display"
      elif [[ $# == 2 && $2 == (typed|command) ]]; then _expipe_display=$2
      else print -u2 "usage: expipe-zsh display [typed|command]"; return 2; fi ;;
    (status)
      _expipe_key_status
      if _expipe_cli; then print -r -- "cli: $REPLY"
      else print -r -- "cli: not found${REPLY:+ ($REPLY)}"; fi
      if _expipe_which elixir; then print -r -- "elixir: $REPLY"
      else print -r -- "elixir: not found"; fi
      print -r -- "accept-line: ${widgets[accept-line]}"
      _expipe_display_status
      _expipe_status ;;
    (unload) _expipe_unload ;;
    (*) print -u2 "usage: expipe-zsh key [<KEY>|off] | display [typed|command] | status | unload"; return 2 ;;
  esac
}

() {
  emulate -L zsh
  local w
  autoload -Uz add-zle-hook-widget
  zle -N expipe-insert-boundary _expipe_insert
  zle -N ._expipe_unread _expipe_unread
  zle -N expipe-history-search-backward _expipe_search
  zle -N expipe-history-search-forward _expipe_search
  for w in $_expipe_widgets; do
    # The name in versions before the hook check.
    if (( ${+widgets[_expipe_orig_$w]} )); then
      zle -A _expipe_orig_$w ._expipe_orig_$w
      zle -D _expipe_orig_$w
    fi
    # Keep a previous wrapper of ours (left behind as a pass-through). The dot
    # keeps highlighters from wrapping the saved widget: they call an alias of
    # a builtin as `.NAME`, which exists for the builtin only.
    (( ${+widgets[._expipe_orig_$w]} )) && continue
    zle -A $w ._expipe_orig_$w
    if [[ $w == accept-line ]]; then zle -N $w _expipe_accept
    else zle -N $w _expipe_guard_$w; fi
  done
  # The dispatcher of add-zle-hook-widget fails on every key under SH_GLOB.
  # Without these hooks recall shows the stored command, which is safe.
  [[ ${_expipe_saved_opts[shglob]} == on ]] && _expipe_hooks=()
  autoload -Uz add-zsh-hook
  _expipe_hook
  add-zsh-hook precmd _expipe_hook
  _expipe_key_env=${+EXPIPE_KEY}$EXPIPE_KEY
  [[ $EXPIPE_KEY == off ]] ||
    _expipe_bind "${EXPIPE_KEY-§}" "; EXPIPE_KEY is ignored and no key is bound"
  _expipe_display_env=${+EXPIPE_DISPLAY}$EXPIPE_DISPLAY
  case ${EXPIPE_DISPLAY-} in
    ('') ;;
    (typed|command) _expipe_display=$EXPIPE_DISPLAY ;;
    (*) print -ru2 -- "expipe: EXPIPE_DISPLAY is typed or command, not '$EXPIPE_DISPLAY'; it is ignored" ;;
  esac
  local REPLY
  local -a reply
  _expipe_cli search || REPLY=
  _expipe_warm "$REPLY" || :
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
