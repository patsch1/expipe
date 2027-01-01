# What the screen shows after Enter (D): the line as it was typed, while Zsh runs and
# records the generated command. The terminal in vt.zsh follows the cursor, so a line
# that is drawn twice, or left over, is seen. The cases are in docs/ACCEPTANCE.md.

source ${${(%):-%x}:A:h}/vt.zsh

# The default is the generated command (D09). All other cases here ask for the typed line.
_d_session() { t_session -e EXPIPE_DISPLAY=typed "$@" }
_d_key_session() { _t_key_session -e EXPIPE_DISPLAY=typed "$@" }

# The command for a typed line; its expression begins with a call.
_d_low() {
  local arg=${(M)1%%\|> [a-z]##\(*}
  REPLY="${1%"$arg"}| '$T/bin/spy' '|>' ${(qq)arg#\|> }"
}

_d_count() { t_vt; REPLY=${#${(@M)VT:#${~1}}} }     # rows that match a pattern

# The generated command has never been on the screen, not even for a moment.
_d_never() { t_screen; (( ++T_CHECKS )); [[ $REPLY != *"'|>'"* ]] || t_fail "the generated command was drawn" }

# The last command that ran is that of this typed line, and it is call number $2.
_d_ran() {  # typed-line call
  t_spy_calls; t_eq $REPLY $2 "number of CLI invocations"
  t_exec_lines; _d_low "$1"; t_eq "$reply[-1]" "$REPLY" "executed command"
}

_d_line() {  # typed-line call [rows before it...] -- types, runs and checks one line
  local l=$1 n=$2; shift 2
  t_type "$l"; t_run ''
  _d_ran "$l" $n
  t_rows 200 "$@" "PROMPT% $l" SPY-OUT-$n
  _d_never
}

test_D01_typed_line_stays() {
  _d_session
  _d_line 'printf abc |> f()' 1
  _d_line "printf '%s' 'a |> b' |> f(\"it's\", 'x')  |> g(~r/\\d+/) # !x \$HOME \`id\`" 2
  t_run 'print -r -- plain'
  _d_line 'false |> f()' 3 plain
  t_last_status; t_eq "$REPLY" '0|1 0' "statuses"
  t_type $'\e[A'; t_expect_buffer 'false |> f()'; t_type $'\r'; t_wait_ready 6
  _d_ran 'false |> f()' 4
  _d_count 'PROMPT% false \|\> f\(\)'; t_eq $REPLY 2 "recalled line and Enter: drawn once more"
  _d_never
}

test_D01_failing_expression() {
  t_tmp; t_install_spy
  print -rl -- '#!/bin/sh' 'cat > /dev/null; echo "no such thing" >&2; exit 1' > $T/bin/bad; chmod +x $T/bin/bad
  _d_session -b $T/bin/bad
  t_run 'printf abc |> nope()'
  t_last_status; t_eq "$REPLY" '1|0 1' "statuses"
  t_rows 200 'PROMPT% printf abc |> nope()' 'no such thing' 'PROMPT%'
  _d_never
}

# Enter on an entry, however it was found. In an incremental search Enter runs the match
# at once, while the stored command is still in the editor.
test_D01_recalled_line() {
  local l='printf abc |> f()' keys; local -i n=1
  _d_session -r 'bindkey "^Xb" history-beginning-search-backward; bindkey "^Xo" history-incremental-pattern-search-backward'
  t_run "$l"
  for keys in $'\e[A' $'\C-Rabc\C-E' $'\C-Rabc' $'\C-Xoa*c' $'printf\C-Xb' $'\e<'; do
    t_run "print z$n"; t_cancel; T_OUT=; t_run ''
    [[ $keys == $'\e[A' ]] && t_type $keys
    t_type $keys; t_settle 0.2; t_run ''
    (( ++n )); _d_ran "$l" $n
    t_rows 200 "PROMPT% $l" SPY-OUT-$n
  done
  # The generated form typed by hand is a typed line, too.
  _d_low "$l"; l=$REPLY
  t_type "$l"; t_run ''
  t_rows 200 "PROMPT% $l" SPY-OUT-$(( n + 1 ))
}

# Lines typed ahead, while a command still runs.
test_D01_typeahead() {
  _d_session
  t_type $'sleep 1\r'; t_settle 0.3
  t_type $'printf a |> f()\rprintf b |> g()\r'
  t_wait_ready 4
  _d_ran 'printf b |> g()' 2
  t_vt; t_eq "${(F)${(@M)VT:#PROMPT%*}}" $'PROMPT% sleep 1\nPROMPT% printf a |> f()\nPROMPT% printf b |> g()\nPROMPT%' "the prompts"
  _d_never
}

test_D02_long_and_wide_lines() {
  _d_session -r 'setopt combining_chars'
  local l="printf '%s' '${(l:180::x:)}' |> f(\"${(l:230::y:)}\")" p
  t_type "$l"; t_run ''
  _d_ran "$l" 1
  p="PROMPT% $l"
  t_rows 200 "${p[1,200]}" "${p[201,400]}" "${p[401,-1]}" SPY-OUT-1
  # Wide and combining characters, with a wide one at the edge of the screen.
  l="printf '%s' 'äe"$'\u0301'"€日本語' |> f(\"${(l:158::z:)}日本 🙂\")"
  t_type "$l"; t_run ''
  _d_ran "$l" 2
  p="PROMPT% $l"
  t_vt
  t_eq "${(j::)${(@)VT[(r)PROMPT% printf*z*,(r)SPY-OUT-2]}}" "${p}SPY-OUT-2" "wide characters"
  # Exactly as wide as the screen: Zsh then leaves an empty row, as after any line.
  l="printf abc |> f(${(l:175::1:)})"
  t_type "$l"; t_run ''
  _d_ran "$l" 3
  t_eq $(( $#l + 8 )) 200 "columns"
  t_rows 200 "PROMPT% $l" '' SPY-OUT-3
  t_type "print ${(l:186::1:)}"; t_run ''
  t_rows 200 "PROMPT% print ${(l:186::1:)}" '' "${(l:186::1:)}"
  _d_never
}

test_D03_prompts() {
  _d_session
  t_run "PS1=\$'%F{green}~/dir%f\\nPROMPT%# '"
  _d_line 'printf abc |> f()' 1 '~/dir'
  t_run "PS1='PROMPT%# ' RPS1=RIGHT"
  l='printf abc |> g()'
  t_type "$l"; t_run ''
  _d_ran "$l" 2
  t_rows 200 "${(r:194:):-PROMPT% $l}RIGHT" SPY-OUT-2
  t_run 'setopt transient_rprompt'
  t_type "$l"; t_run ''
  _d_ran "$l" 3
  t_rows 200 "PROMPT% $l" SPY-OUT-3
  _d_never
}

# A theme that redraws the prompt when a line is finished: loaded before the plugin or
# after it, as a hook or in place of the special widget, with and without `zle -R`.
_d_transient() {  # _d_session options
  T=
  _d_session -r 'autoload -Uz add-zle-hook-widget; _t_restore() { PS1="PROMPT%# " }; precmd_functions+=(_t_restore)' "$@"
  local l='printf abc |> f()'
  t_type "$l"; t_run ''
  _d_ran "$l" 1
  t_rows 200 "T> $l" SPY-OUT-1 'PROMPT%'
  t_type "$l"; t_type $'\C-B\C-B'; t_run ''      # not at the end of the line
  _d_ran "$l" 2
  _d_count 'T> printf*'; t_eq $REPLY 2 "short prompts"
  _d_count 'PROMPT% p*'; t_eq $REPLY 0 "long prompts"
  t_run 'print -r -- plain'
  t_rows 200 'T> print -r -- plain' plain
  _d_never
  t_exit
}
test_D04_transient_prompt() {
  local f
  for f in '_t_fin() { PS1="T> "; zle reset-prompt }' \
           '_t_fin() { PS1="T> "; zle .reset-prompt; zle -R }' \
           '_t_fin() { local PS1="T> "; zle .reset-prompt && zle -R }'; do
    _d_transient -r "$f; zle -N zle-line-finish _t_fin"
    _d_transient -a "$f; zle -N zle-line-finish _t_fin"
    _d_transient -r "$f; add-zle-hook-widget line-finish _t_fin"
    _d_transient -a "$f; add-zle-hook-widget line-finish _t_fin"
    # Wrapped later, as at a first prompt.
    _d_transient -a "$f; _t_w() { zle _t_old; _t_fin }" \
      -a '_t_late() { zle -A zle-line-finish _t_old; zle -N zle-line-finish _t_w; precmd_functions=(${precmd_functions:#_t_late}) }; precmd_functions+=(_t_late)'
  done
}

test_D05_editor_states() {
  _d_session -a 'bindkey "^Xm" _t_msg; _t_msg() { zle -M "a message" }; zle -N _t_msg'
  local l='printf abc |> f()'
  # A message below the line, and a list.
  t_type "$l"; t_type $'\C-Xm'; t_run ''
  _d_ran "$l" 1
  t_rows 200 "PROMPT% $l" SPY-OUT-1
  # After a refused line.
  t_type "true && $l"; t_enter_refused; t_type $'\C-A\C-D\C-D\C-D\C-D\C-D\C-D\C-D\C-D'; t_expect_buffer "$l"
  t_run ''
  _d_ran "$l" 2
  t_rows 200 "PROMPT% $l" SPY-OUT-2
  # After Ctrl+L.
  t_type "$l"; t_type $'\C-L'; t_run ''
  _d_ran "$l" 3
  t_rows 200 "PROMPT% $l" SPY-OUT-3
  # After Ctrl+C.
  t_type 'printf no |> n()'; t_cancel
  _d_line "$l" 4
}

test_D05_vi_mode() {
  _d_session -r 'bindkey -v'
  t_type 'printf abc |> f()'; t_type $'\e'; t_settle 0.6; t_type 0; t_run ''
  _d_ran 'printf abc |> f()' 1
  t_rows 200 'PROMPT% printf abc |> f()' SPY-OUT-1
  _d_never
}

# The terminal gets another size between typing and Enter.
test_D05_resize() {
  _d_session
  t_run 'tty > $T/ctl/tty'
  local l="printf abc |> f(${(l:80::1:)})" p
  t_type "$l"; t_settle
  stty cols 50 < $(<$T/ctl/tty); t_settle
  T_OUT=
  t_run ''
  _d_ran "$l" 1
  t_screen; t_eq "${${REPLY%%SPY-OUT-1*}//[[:space:]]/}" '' "Enter draws nothing new"
  t_run ''; T_OUT=; t_run ''
  l="printf abc |> g(${(l:80::2:)})"; p="PROMPT% $l"
  t_type "$l"; t_run ''
  _d_ran "$l" 2
  t_rows 50 "${p[1,50]}" "${p[51,100]}" "${p[101,-1]}" SPY-OUT-2
  _d_never
}

# The typed line must never reach Zsh, whatever happens to the hook. `|> f` would
# write a file f.
_d_fail_safe() {  # _d_session options
  T=; t_tmp; print keep > $T/work/f
  _d_session "$@"
  local l='printf abc |> f' n
  for n in 1 2; do
    t_run "$l"         # the next prompt comes after everything that Zsh has run
    t_eq "$(<$T/work/f)" keep "no redirection"
    t_spy_calls; (( REPLY == n * D_CALLS )) || t_fail "calls: $REPLY"
  done
  [[ -z ${D_MARKS-} ]] || t_eq "$(cat $T/work/did 2>/dev/null)" "$D_MARKS" "the action has run"
  t_run 'print -r -- ${widgets[zle-line-finish]} > w'
  t_file w; [[ $REPLY != *_expipe_show* ]] || t_fail "the hook was not given back"
  t_run 'print -r -- plain'; t_visible $'\nplain\n'
  [[ $REPLY != *'widget `._expipe'* ]] || t_fail "a missing widget"
  [[ $REPLY != *'nested function'* ]] || t_fail "a hook calls itself"
  t_exit
  t_history_file; t_eq "${#${(M)reply:#*abc |>*}}" 0 "no raw operator in the history"
}
test_D06_never_raw() {
  local D_CALLS=1 h
  # A hook that fails, returns, or is interrupted; also under ERR_EXIT and the like.
  for h in 'return 1' ': ${(P)::-1x}; : $(( 1 / 0 ))' ': ${nope:?gone}' 'zle nonsense' 'unset _expipe_nothing; false'; do
    _d_fail_safe -a "_t_f() { $h }; zle -N zle-line-finish _t_f"
    _d_fail_safe -a "autoload -Uz add-zle-hook-widget; _t_f() { $h }; add-zle-hook-widget line-finish _t_f"
  done
  _d_fail_safe -r 'setopt errreturn nounset ksharrays shwordsplit' -a "_t_f() { false; true }; zle -N zle-line-finish _t_f"
  _d_fail_safe -r 'TRAPZERR() { print -n E >> $T/err }' -a "_t_f() { return 1 }; zle -N zle-line-finish _t_f"
  t_eq "$(cat $T/err 2>/dev/null)" '' "the ERR trap has not run"
  # Interrupted: the line is dropped.
  D_CALLS=0 _d_fail_safe -a '_t_f() { [[ $BUFFER != *abc* ]] || kill -INT $$; : }; zle -N zle-line-finish _t_f'
}
test_D06_hook_taken_away() {
  local D_CALLS=1
  # Each action leaves a mark, so that the test cannot pass without it.
  local w='_t_a() { local save=$BUFFER; zle _t_o; [[ $save != *abc* ]] || { %s; print x >> $T/work/did } }; zle -A accept-line _t_o; zle -N accept-line _t_a'
  local D_MARKS=$'x\nx'
  # A wrapper of accept-line replaces, deletes or wraps the hook after expipe has set it.
  _d_fail_safe -a "_t_f() { : }; ${w/\%s/zle -N zle-line-finish _t_f}"
  _d_fail_safe -a "${w/\%s/zle -D zle-line-finish}"
  D_MARKS=x _d_fail_safe -a '_t_f() { zle _t_g }
_t_a() { local save=$BUFFER; zle _t_o; [[ $save != *abc* || -n ${widgets[_t_g]} ]] || { zle -A zle-line-finish _t_g; zle -N zle-line-finish _t_f; print x >> $T/work/did } }
zle -A accept-line _t_o; zle -N accept-line _t_a'
}
# Unloading leaves the wrapper working, and nothing that Zsh would miss.
test_D06_unload_while_wrapped() {
  _d_session -r '_t_a() { [[ -n $T_GO ]] || return 0; zle .accept-line }; zle -N accept-line _t_a' \
    -a '_t_f() { zle _t_g }; _t_w() { zle -A zle-line-finish _t_g; zle -N zle-line-finish _t_f; T_GO=1 }; zle -N _t_w; bindkey "^Xw" _t_w'
  t_type 'printf abc |> f()'; t_enter_refused      # not accepted: the hook waits
  t_type $'\C-Xw'; t_run ''
  _d_ran 'printf abc |> f()' 1
  t_run 'expipe-zsh unload'
  t_run 'print -r -- plain'
  t_run "source ${(qq)T_PLUGIN}"
  t_run 'printf abc |> f()'
  _d_ran 'printf abc |> f()' 2
  t_screen; [[ $REPLY != *(widget|nested|'not found')* ]] || t_fail "an error message"
}

# A hook that changes the line: the new one is judged like any other.
test_D06_hook_edits_the_line() {
  _d_session -a '_t_f() { BUFFER=${BUFFER/one/two}; BUFFER=${BUFFER/bad/; bad} }; zle -N zle-line-finish _t_f'
  t_run 'printf one |> f()'
  _d_ran 'printf two |> f()' 1
  t_run 'printf bad |> f()'
  t_expect_buffer 'printf ; bad |> f()'
  t_spy_calls; t_eq $REPLY 1 "refused"
}

# Ctrl+C alone, and the prompt after it. t_cancel sends Ctrl+U, too, and if that arrives at the new
# prompt, it deletes a line that expipe has given back there.
_d_interrupt() {
  t_ready_count; local -i n=$REPLY
  t_type $'\C-C'; t_wait_ready $(( n + 1 ))
}

# A widget below accept-line that does not accept: nothing is lost, nothing lingers.
test_D07_not_accepted() {
  _d_session -r '_t_a() { [[ -n $T_GO ]] || { T_GO=1; return 0 }; T_GO=; zle .accept-line }; zle -N accept-line _t_a'
  local l='printf abc |> f()'
  t_type "$l"; t_enter_refused; t_expect_buffer "$l"
  t_type ' |> g()'; t_run ''
  _d_ran "$l |> g()" 1
  t_rows 200 "PROMPT% $l |> g()" SPY-OUT-1
  t_type "$l"; t_enter_refused; t_cancel
  t_run 'T_GO=1'
  t_run 'T_GO=1; print -r -- $widgets[zle-line-finish] > w'
  t_file w; t_eq "$REPLY" $'user:azhw:zle-line-finish\n' "the hook is back"
  t_rows 200 "PROMPT% T_GO=1"
  t_spy_calls; t_eq $REPLY 1 "one call"
  _d_never
}

# An incremental search that ends without Enter: the display is prepared, but the line
# is edited, given up, or replaced by an ordinary one.
test_D07_search_left_without_enter() {
  _d_session -a '_t_direct() { zle .accept-line }; zle -N _t_direct; bindkey "^Xd" _t_direct'
  local l='printf abc |> f()'
  t_run "$l"
  t_type $'\C-Rabc\C-E'; t_type ' |> g()'; t_run ''
  _d_ran "$l |> g()" 2
  t_rows 200 "PROMPT% $l |> g()" SPY-OUT-2
  t_type $'\C-Rabc\C-E'; t_expect_buffer "$l |> g()"; t_type $'\C-U'; t_run 'print -r -- plain'
  t_rows 200 'PROMPT% print -r -- plain' plain
  t_type $'\C-Rabc\C-E'; t_cancel; t_run 'print -r -- after'
  t_rows 200 'PROMPT% print -r -- after' after
  t_type $'\C-Rabc\C-E'; t_type ' |> h()'; t_ready_count; local -i n=$REPLY
  t_type $'\C-Xd'; t_wait_ready $(( n + 1 ))
  _d_ran "$l |> g() |> h()" 3
  t_run 'print -r -- $widgets[zle-line-finish] > w'
  t_file w; t_eq "$REPLY" $'user:azhw:zle-line-finish\n' "the hook is back"
  t_type $'\C-Rabc\C-E'; t_type $'\C-U'; t_run 'expipe-zsh unload; print -r -- done'
  t_rows 200 done; t_run 'print -r -- ${(k)widgets[(I)*expipe*]} > w'; t_file w; t_eq "$REPLY" $'\n' "after unload"
}

# Everything but the screen is the same with the display on and off, and what is on
# the screen for ordinary lines is the same byte for byte, also without the plugin.
typeset -ga _d_ordinary=("print -r -- 'x |> y'" 'true && print a; print b' 'print one | cat' 'cd . ; false' "print 'two
lines'" ' print space')
test_D08_history_and_ordinary_lines() {
  local m l k; local -A files lists bytes execs
  for m in typed command none; do
    T=
    if [[ $m == none ]]; then _d_session -n; else _d_session -e EXPIPE_DISPLAY=$m; fi
    T_OUT=
    for l in $_d_ordinary; do t_type "${l//$'\n'/$'\C-V\n'}"; t_settle 0.1; t_run ''; t_settle 0.1; done
    bytes[$m]=${T_OUT//$T/T}
    if [[ $m != none ]]; then
      t_run "printf abc |> f('x', \"!y\")"
      t_run ' printf abc | cat |>  g()'
      t_run 'r printf'; t_spy_calls; t_eq $REPLY 3 "calls"
      t_run 'fc -l 1 > list'; t_file list; lists[$m]=${REPLY//$T/T}
    fi
    execs[$m]=${"$(<$T/ctl/exec)"//$T/T}
    t_exit; files[$m]=${"$(<$T/home/.zsh_history)"//$T/T}
  done
  t_eq "$bytes[typed]" "$bytes[none]" "ordinary lines: the bytes that the terminal gets, without the plugin"
  t_eq "$bytes[command]" "$bytes[none]" "the same, display=command"
  t_eq "$files[typed]" "$files[command]" "history file"
  t_eq "$lists[typed]" "$lists[command]" "history list"
  t_eq "$execs[typed]" "$execs[command]" "executed commands"
  [[ $files[typed] == *"'|>'"* ]] || t_fail "no expipe line in the history"
}

test_D09_setting() {
  t_session
  local l='printf abc |> f()'
  _d_low "$l"; local low=$REPLY
  t_type "$l"; t_run ''; t_rows 200 "PROMPT% $low" SPY-OUT-1
  t_type $'\e[A'; t_expect_buffer "$l"; t_type $'\C-U'
  t_run 'expipe-zsh status > st; expipe-zsh display > d1; expipe-zsh display x 2> e1; expipe-zsh display typed x 2>> e1; expipe-zsh display typed; expipe-zsh display > d2'
  t_file st; [[ $REPLY == *$'\ndisplay: command\ncli version: unknown\nsession:'* ]] || t_fail "status: $REPLY"
  t_file d1; t_eq "$REPLY" $'display: command\n' "the default"
  t_file d2; t_eq "$REPLY" $'display: typed\n' "after the change"
  t_file e1; t_eq "$REPLY" $'usage: expipe-zsh display [typed|command]\nusage: expipe-zsh display [typed|command]\n' "usage"
  T_OUT=; t_run ''; _d_line "$l" 2
  t_run 'expipe-zsh display command'
  t_type "$l"; t_run ''; t_rows 200 "PROMPT% $low" SPY-OUT-3
  t_run 'expipe-zsh unload; print -r -- ${(k)parameters[(I)_expipe*]} ${(k)functions[(I)_expipe*]} ${(k)widgets[(I)*expipe*]} > left'
  t_run 'print -r -- ${(k)widgets[(I)*expipe*]} >> left'
  t_file left; t_eq "$REPLY" $'\n\n' "left after unload"
  t_exit; T=; t_session -e EXPIPE_DISPLAY=pretty
  t_visible "expipe: EXPIPE_DISPLAY is typed or command, not 'pretty'; it is ignored"
  T_OUT=; t_run ''; _d_low "$l"; low=$REPLY
  t_type "$l"; t_run ''; t_rows 200 "PROMPT% $low" SPY-OUT-1
  t_exit; T=; t_session -e EXPIPE_DISPLAY=typed; T_OUT=; t_run ''; _d_line "$l" 1
  t_exit; T=; t_session -e EXPIPE_DISPLAY=; t_run 'expipe-zsh display > d1; expipe-zsh status > st'
  t_file d1; t_eq "$REPLY" $'display: command\n' "empty: the default"
  t_file st; [[ $REPLY != *EXPIPE_DISPLAY* ]] || t_fail "status: $REPLY"
}

# With `command` nothing of the typed display takes part in Enter: what hooks and wrappers
# find is what they found in 0.1.0-rc.1. With `typed` the same probe does see it.
test_D09_command_leaves_enter_alone() {
  local d
  for d in command typed; do
    T=; t_session -e EXPIPE_DISPLAY=$d -r 'autoload -Uz add-zle-hook-widget
_t_see() { [[ $KEYS == $'\''\r'\'' ]] || return 0; local p; local -i n; for p in ${(k)parameters[(I)_expipe*]}; do [[ ${(P)p} != *abc* ]] || n+=1; done
  print -r -- "$1 $KEYS_QUEUED_COUNT ${widgets[zle-line-finish]} ${#${(M)${(f)"$(bindkey -M main)"}:#*expipe_*}} [${(k)widgets[(I)*finish_next*]}$PREDISPLAY] $n" >> seen }
_t_redraw() { _t_see redraw }; add-zle-hook-widget line-pre-redraw _t_redraw; _t_fin() { _t_see finish }; add-zle-hook-widget line-finish _t_fin' \
      -a 'zle -A accept-line _t_o; _t_a() { zle _t_o; _t_see wrapper }; zle -N accept-line _t_a'
    t_run 'printf abc |> f()'
    t_file seen
    if [[ $d == command ]]; then
      t_eq "$REPLY" $'wrapper 0 user:azhw:zle-line-finish 0 [] 1\nredraw 0 user:azhw:zle-line-finish 0 [] 1\nfinish 0 user:azhw:zle-line-finish 0 [] 1\n' "only the command that was checked is kept"
    else
      [[ $REPLY == *'user:_expipe_show'* ]] || t_fail "the probe sees nothing: $REPLY"
    fi
    t_spy_calls; t_eq $REPLY 1 "one call"
    t_exit
  done
}

# --- The display and the choice of a key (key.test.zsh has the helpers) ---

# Every way in which the question ends, and then a line at once: the first Enter after it.
test_D10_after_choosing_a_key() {
  _d_key_session
  local l='printf abc |> f()' end; local -i n=0
  _d_line "$l" $(( ++n ))
  for end in 'F5' refused cancelled paste held SIGINT; do
    case $end in
      (F5) _t_ask $'\e[15~'; _t_rc 0 ;;
      (refused) _t_ask p; _t_rc 1 ;;
      (cancelled) _t_ask $'\C-C'; _t_rc 130 ;;
      (paste) _t_ask $'\e[200~printf no |> n()\r\e[201~'; _t_rc 1 ;;
      (held) _t_ask_held ab; _t_rc 1 ;;
      (SIGINT) t_ready_count; local -i r=$REPLY; T_OUT=
        t_type $'expipe-zsh key\r'; _t_until_visible 'Press the key'
        kill -INT ${T_PIDS[$T_NAME]}; t_wait_ready $(( r + 1 )) ;;
    esac
    T_OUT=; t_run ''
    # The chosen key writes the operator; the screen has the line once.
    t_type 'printf abc'; t_type $'\e[15~'; t_type 'f()'; t_expect_buffer "$l"; t_run ''
    _d_ran "$l" $(( ++n ))
    t_rows 200 "PROMPT% $l" SPY-OUT-$n
    _d_never
  done
  t_run 'print -r -- $widgets[zle-line-finish] > w'
  t_file w; t_eq "$REPLY" $'user:azhw:zle-line-finish\n' "the hook is back"
}

# The question and its answer are on the screen once, below the line that asked.
test_D10_screen_of_the_question() {
  _d_session
  t_ready_count; local -i n=$REPLY
  t_type $'expipe-zsh key\r'; _t_until_visible 'Press the key'; t_type $'\e[15~'
  t_wait_ready $(( n + 1 ))
  t_type 'printf abc'; t_type $'\e[15~'; t_type 'f()'; t_run ''
  _d_ran 'printf abc |> f()' 1
  t_rows 200 'PROMPT% expipe-zsh key' 'Press the key that shall insert |> (Ctrl+C: change nothing):' \
    "expipe: '^[[15~' now inserts |> in this shell" \
    'To keep it, put this line into ~/.zshrc, above the line with source ... expipe.plugin.zsh:' \
    "EXPIPE_KEY='^[[15~'" 'PROMPT% printf abc |> f()' SPY-OUT-1 'PROMPT%'
  _d_never
}

# In an incremental search the display is prepared before Enter. The chosen key ends the
# search, adds a stage, and Enter runs the longer line.
test_D10_chosen_key_leaves_a_search() {
  _d_key_session
  local l='printf abc |> f()'
  t_run "$l"
  _t_ask $'\e[15~'; _t_rc 0
  t_run "print z"; T_OUT=; t_run ''
  # The search leaves the cursor at the match. The key again takes the operator out.
  t_type $'\C-Rabc'; t_settle 0.2; t_type $'\e[15~'; t_expect_buffer 'printf |> abc |> f()'
  t_cancel; t_type $'\C-Rabc'; t_settle 0.2; t_type $'\e[15~\e[15~'; t_expect_buffer "$l"
  t_type $'\C-E\e[15~'; t_expect_buffer "$l |> "; t_type 'g()'; t_run ''
  _d_ran "$l |> g()" 2
  t_rows 200 "PROMPT% $l |> g()" SPY-OUT-2      # the search itself shows the stored command
}

# Load, use the display, the search and the choice of a key, unload; twice. Everything that
# a session consists of is as before: widgets, hooks, the bindings of all keymaps, options,
# styles, traps, functions, parameters and the settings of the terminal.
typeset -g _t_dump_all='_t_all() {
  local m p
  zle -lL | LC_ALL=C sort; zle -Al | LC_ALL=C sort
  for m in ${(o)keymaps}; do print -r -- "keymap $m"; bindkey -L -M $m; done
  bindkey -lL main
  setopt ksh_option_print; setopt; unsetopt ksh_option_print
  zstyle -L; trap; stty -a; ttyctl
  add-zle-hook-widget -L; add-zsh-hook -L
  for p in ${(ok)parameters}; do
    [[ $p != ([0-9\#\!\?\$\*\@_-]|m|p|RANDOM|SECONDS|EPOCH*|TTYIDLE|HISTCMD|LINENO|history*|dirstack|jobs|job*|func(trace|filetrace|stack|sourcetrace)|functions*|dis_*|parameters|commands|options|widgets|status|pipestatus|argv|ARGC|*zsh_eval_context*|ZSH_EVAL_CONTEXT|_t_*|T) ]] || continue
    print -r -- "$p ${parameters[$p]} ${(Pqq)p}"
  done
  for p in ${(ok)functions}; do print -r -- "function $p"; print -r -- "${functions[$p]}"; done
}'
test_B08_nothing_left_after_both_features() {
  local i
  # Zsh's own dispatcher of the hooks stays after an unload by design (see _expipe_unload).
  # So the user has a hook of each kind here, and all of it must be as before.
  _d_session -n -r "$_t_dump_all" -r 'exec 3>&2
autoload -Uz add-zsh-hook add-zle-hook-widget; zmodload zsh/system
_t_user_hook() { : }; for w in history-line-set isearch-update line-pre-redraw line-finish; do add-zle-hook-widget $w _t_user_hook; done
my_w() { LBUFFER+=HI }; zle -N "custom widget" my_w
bindkey "^T" "custom widget"; bindkey -M viins -s "^T" MACRO'
  t_run '_t_all > before 2>&1'; t_run '_t_all > before 2>&1'     # the first one loads modules
  for i in 1 2; do
    t_run "source ${(qq)T_PLUGIN}"
    t_run "$_s_keys"
    t_run 'expipe-zsh display command'; t_run 'printf abc |> f()'
    t_run 'expipe-zsh display typed'; t_run 'printf abc |> f()'
    _t_ask $'\C-T'; _t_rc 0
    t_type 'printf abc'; t_type $'\C-T'; t_type 'g()'; t_run ''
    _t_ask $'\C-C'; _t_rc 130
    t_type '|> f'; _s_back 2; t_run ''
    t_spy_calls; t_eq $REPLY $(( 4 * i )) "calls"
    t_run 'expipe-zsh unload'
    t_run '_t_all > after 2>&1'
    diff -a $T/work/before $T/work/after > $T/work/diff || t_fail "left after unload $i:"$'\n'"$(head -c 3000 $T/work/diff)"
    (( ++T_CHECKS ))
  done
}

# --- What Zsh runs is the command, or nothing: also when other code takes parts of expipe
# away between Enter and the moment when Zsh reads the line. The file f would be written. ---

# `printf abc |> f`, once, after this startup code. The command ran $D_CALLS times (a pattern).
_d_guarded() {  # _d_session options
  T=; t_tmp; print keep > $T/work/f
  _d_session "$@"
  t_ready_count; local -i r=$REPLY
  t_type 'printf abc |> f'; t_type $'\r'; t_wait_ready $(( r + 1 )); t_settle 0.2
  t_eq "$(<$T/work/f)" keep "no redirection"
  t_spy_calls; [[ $REPLY == ${~D_CALLS} ]] || t_fail "calls: $REPLY"
  t_exec_lines; [[ -z ${(M)reply:#*abc(#s)*} && "$reply" != *'abc |>'* && "$reply" != *'abc | >'* && "$reply" != *'abc |  >'* ]] ||
    t_fail "Zsh ran: $reply"
  t_cancel
  t_run 'print -r -- plain'; t_visible $'\nplain\n'
  t_exit
  t_history_file; t_eq "${#${(M)reply:#*abc |>*}}" 0 "no raw operator in the history"
}
typeset -g _d_wrap='_t_a() { zle _t_o; [[ $_t_done == 1 ]] || { _t_done=1; %s } }; zle -A accept-line _t_o; zle -N accept-line _t_a'

test_D11_unloaded_in_a_hook() {
  local D_CALLS=1 u
  for u in 'expipe-zsh unload' "expipe-zsh unload; source ${(qq)T_PLUGIN}"; do
    _d_guarded -a "_t_f() { [[ \$BUFFER != *abc* ]] || { $u } }; zle -N zle-line-finish _t_f"
    _d_guarded -a "autoload -Uz add-zle-hook-widget; _t_f() { [[ \$BUFFER != *abc* ]] || { $u } }; add-zle-hook-widget line-finish _t_f"
    _d_guarded -a "_t_f() { [[ \$BUFFER != *abc* ]] || { BUFFER+=' '; $u } }; zle -N zle-line-finish _t_f"
    _d_guarded -a "autoload -Uz add-zle-hook-widget; _t_calls=0; _t_f() { (( ++_t_calls != 17 )) || { $u } }; add-zle-hook-widget line-pre-redraw _t_f"
  done
  T=; _d_session -a "_t_f() { [[ \$BUFFER != *abc* ]] || expipe-zsh unload }; zle -N zle-line-finish _t_f"
  t_run 'printf abc |> f()'; _d_ran 'printf abc |> f()' 1
  t_run 'print -r -- ${(k)functions[(I)*expipe*]} ${(k)parameters[(I)_expipe*]} > left'; t_file left; t_eq "$REPLY" $'\n' "left after unload"
}
test_D11_unloaded_by_a_signal() {
  local D_CALLS=1 w
  for w in 'add-zle-hook-widget line-finish _t_f' 'add-zle-hook-widget line-pre-redraw _t_f'; do
    _d_guarded -a "autoload -Uz add-zle-hook-widget; TRAPUSR1() { expipe-zsh unload }; _t_f() { [[ \$KEYS != \$'\\r' ]] || kill -USR1 \$\$ }; $w"
  done
}
test_D11_unloaded_by_a_wrapper() {
  local D_CALLS=1
  _d_guarded -a "${_d_wrap/\%s/expipe-zsh unload}"
  _d_guarded -a "${_d_wrap/\%s/expipe-zsh unload; source ${(qq)T_PLUGIN}}"
}
# The hook that would put the command in place is gone, and so is every one that could
# notice. Then the line is not run; it comes back, and Enter runs it.
test_D11_hooks_replaced() {
  local D_CALLS='[01]' r
  for r in 'autoload -Uz add-zle-hook-widget; _t_r() { return 1 }; zstyle -a zle-line-pre-redraw widgets _t_l; zstyle zle-line-pre-redraw widgets 0:_t_r $_t_l; zle -N _t_r' \
           '_t_r() { : }; _t_g() { zle -N zle-line-pre-redraw _t_r }'; do
    _d_guarded -a "_t_g() { : }; $r" -a "_t_f() { : }; ${_d_wrap/\%s/_t_g; zle -N zle-line-finish _t_f}"
    _d_guarded -a "_t_g() { : }; $r" -a "${_d_wrap/\%s/_t_g; zle -D zle-line-finish}"
  done
  T=; _d_session -a '_t_r() { : }' -a "_t_f() { : }; ${_d_wrap/\%s/zle -N zle-line-pre-redraw _t_r; zle -N zle-line-finish _t_f}"
  t_run 'printf abc |> f()'
  t_expect_buffer 'printf abc |> f()'; t_visible 'expipe: this line was not run'
  t_spy_calls; t_eq $REPLY 0 "not run"
  t_run ''; t_spy_calls; t_eq $REPLY 1 "run by the next Enter"
}

# A trap that runs after the last drawing makes Zsh draw once more.
test_D12_debug_trap() {
  local t l='printf abc |> f()'
  for t in 'TRAPDEBUG() { : }' 'trap "true" DEBUG' 'trap "true" DEBUG; unsetopt debug_before_cmd' \
           '_t_pre() { [[ -n $1 ]] || return 0; [[ $_t_last != $1 ]] || return 0; _t_last=$1 }; trap '\''_t_pre "$ZSH_DEBUG_CMD" "$_"'\'' DEBUG'; do
    for w in -r -a; do
      T=; _d_session $w "$t"
      t_type "$l"; t_run ''; _d_ran "$l" 1; t_rows 200 "PROMPT% $l" SPY-OUT-1
      t_type $'\e[A'; T_OUT=; t_run ''; _d_ran "$l" 2; _d_count 'PROMPT% *f\(\)'; (( REPLY <= 1 )) || t_fail "drawn twice after Up"
      t_run 'print z'; T_OUT=; t_run ''; t_type $'\C-Rabc'; t_settle 0.2; t_run ''; _d_ran "$l" 3; t_rows 200 "PROMPT% $l" SPY-OUT-3
      t_run 'trap > traps'; t_file traps; t_run 'functions TRAPDEBUG > traps2'; t_file traps2
      [[ $(<$T/work/traps)$(<$T/work/traps2) == *DEBUG* ]] || t_fail "the trap is gone"
      t_exit
    done
    T=; _d_transient -a "$t; _t_fin() { PS1='T> '; zle reset-prompt }; zle -N zle-line-finish _t_fin"
  done
}

# An accept-line below that does not accept and says why: message, line and cursor stay.
test_D07_refusal_with_a_message() {
  _d_session -r '_t_a() { [[ -n $T_GO ]] || { T_GO=1; zle -M "press Enter again"; return 0 }; zle .accept-line }; zle -N accept-line _t_a' -r 'bindkey -v'
  local l='printf abc |> f()'
  t_type "$l"; t_type $'\C-['; t_settle 0.6; t_type b; t_buffer; local cur=$T_CUR
  t_enter_refused; t_expect_buffer "$l" $cur
  t_visible 'press Enter again'
  t_run ''; _d_ran "$l" 1
}
# The undo list is as if Enter had not been pressed: compared with a shell without expipe.
typeset -g _d_no='_t_a() { [[ -n $T_GO || $BUFFER != *abc* ]] || return 0; zle .accept-line }; zle -N accept-line _t_a'
typeset -g _d_undo='bindkey "^Xu" undo; bindkey "^Xr" redo; zle -N _t_state; bindkey "^Xk" _t_state
_t_state() { print -r -- "[$BUFFER] $CURSOR [$PREDISPLAY] [$CUTBUFFER] [$killring] $HISTNO" >> state }'
test_D07_undo_after_a_refusal() {
  local m; local -A seen
  for m in none typed; do
    T=; if [[ $m == none ]]; then t_session -n -r "$_d_no" -r "$_d_undo"; else _d_session -r "$_d_no" -a "$_d_undo"; fi
    t_type $'start\C-Uprintf abc |> f\C-B\C-Xk\r'; t_settle 0.2
    t_type $'\C-Xk\C-Xu\C-Xk\C-Xu\C-Xk\C-Xr\C-Xk\C-Xr\C-Xk\C-Xr\C-Xk'; t_buffer
    # Twice, with an edit in between.
    t_type $'\C-E()\r'; t_settle 0.2; t_type $'\r'; t_settle 0.2; t_type $'\C-Xk\C-Xu\C-Xk\C-Xu\C-Xk\C-Xu\C-Xk'; t_buffer
    t_file state; seen[$m]=$REPLY
    t_exit
  done
  [[ $seen[none] == *'[printf abc |> ] '* ]] || t_fail "undo does nothing: $seen[none]"
  t_eq "$seen[typed]" "$seen[none]" "the undo list"
}
test_D07_undo_of_a_recalled_line() {
  local l='printf abc |> f()' k
  _d_session -r "$_d_no" -a "$_d_undo" -r 'T_GO=1'
  t_run "$l"; t_run 'T_GO='
  for k in $'\e[A\e[A' $'\C-Rabc\C-E'; do
    t_type $k; t_expect_buffer "$l"; t_enter_refused; t_expect_buffer "$l"
    t_type $'\C-Xr'; t_expect_buffer "$l"
    t_type $'x\C-Xu'; t_expect_buffer "$l"
    t_type $'\C-Xk\C-Xu\C-Xk'; t_buffer; t_file state; [[ $REPLY != *'[ ]'* ]] || t_fail "a blank line: $REPLY"
    _d_interrupt
  done
  # Text that is there from the start, as in a shell without expipe.
  t_run 'print -rz -- "printf ab""c |> f()"'
  t_enter_refused; t_expect_buffer "$l"
  t_type $'\C-Xu'; t_expect_buffer ''; t_type $'\C-Xr'; t_expect_buffer "$l"
  t_type $'\C-U'; t_run 'bindkey -v; bindkey "^Xu" undo; bindkey "^Xr" redo'
  t_type "$l"; t_type $'\e'; t_settle 0.6; t_type A; t_enter_refused; t_expect_buffer "$l"
  t_type $'\C-Xr'; t_expect_buffer "$l"
  t_type $'\C-Xu'; t_expect_buffer ''; t_type $'\C-Xr'; t_expect_buffer "$l"
}
# Not accepted, and changed by the wrapper: the typed line comes back, with a message.
test_D07_refused_and_changed() {
  local x
  for x in 'BUFFER="print OK"' 'BUFFER=' 'BUFFER+=x' 'zle -U Q; BUFFER=$save' 'zle -N zle-line-finish _t_n; BUFFER="print OK"'; do
    T=; _d_session -r "$_d_no" -a '_t_n() { : }; zle -A accept-line _t_o; _t_w() { local save=$BUFFER; zle _t_o; [[ $save != *abc* ]] || { '"$x"' } }; zle -N accept-line _t_w
autoload -Uz add-zle-hook-widget; _t_h() { [[ $KEYS != $'\''\r'\'' ]] || print x >> entered }; add-zle-hook-widget line-pre-redraw _t_h'
    t_type 'printf abc |> f'; t_type $'\r'; _t_wait_lines $T/work/entered 1 "the redraw after Enter"
    if [[ $x == *_t_n* ]]; then _d_interrupt      # it may have been accepted: the next line has it
    elif [[ $x == *' Q'* ]]; then t_expect_buffer 'printf abc |> fQ'; t_type $'\C-?'; fi
    t_expect_buffer 'printf abc |> f'
    [[ $x == *' Q'* ]] || t_visible 'expipe: this line was not run: another widget changed it after Enter'
    t_type $'\C-U'; t_run 'print x'; t_spy_calls; t_eq $REPLY 0 "nothing ran: $x"
    t_exit
  done
}
# The same with zle-line-finish replaced, so that there is no key that gives the line back: at the
# next key the message comes, and the line at the next prompt.
test_D07_refused_and_the_editor_goes_on() {
  _d_session -r "$_d_no" -a '_t_n() { : }; zle -A accept-line _t_o; _t_w() { local save=$BUFFER; zle _t_o; [[ $save != *abc* ]] || { zle -N zle-line-finish _t_n; BUFFER="print OK" } }; zle -N accept-line _t_w'
  t_type 'printf abc |> f'; t_type $'\r'; t_settle 0.2; t_type 'xy'; t_expect_buffer 'xy'
  t_visible 'expipe: this line was not run: another widget changed it after Enter'
  _d_interrupt; t_expect_buffer 'printf abc |> f'
  t_type $'\C-U'; t_run 'print x'; t_spy_calls; t_eq $REPLY 0 "nothing ran"
}
# The hook for the redraw is gone, and the line was not accepted: there is no key that could
# give it back. Enter again runs it; Ctrl+C drops it, or the next prompt has it.
test_D07_refused_without_the_redraw_hook() {
  t_tmp; print keep > $T/work/f
  _d_session -r "$_d_no" -a 'zle -N zle-line-pre-redraw _t_n; _t_n() { : }'
  t_type 'printf abc |> f'; t_type $'\r'; t_settle 0.2; t_type $'\r'; t_buffer
  t_spy_calls; t_eq $REPLY 0 "nothing ran"
  t_eq "$(<$T/work/f)" keep "no redirection"
}

# A sequence that the user has bound stays bound, in every keymap; so does one that begins
# or ends like it. The key of expipe takes a free one, also when it gives a line back.
test_D11_own_binding_of_the_key() {
  local keys='for m in emacs viins vicmd; do bindkey -M $m "^[[expipe~"; bindkey -M $m "^[[expipe1~"; bindkey -M $m "^[[expipe2~"; bindkey -M $m "^[[expipe"; done'
  _d_session -r 'bindkey -s "^[[expipe~" ORIGINAL; bindkey -M viins -s "^[[expipe~" OTHER; bindkey -M emacs "^[[expipe1~" beginning-of-line; bindkey -M emacs -s "^[[expipe" PART
_t_a() { [[ $BUFFER != *no* ]] || return 0; zle .accept-line }; zle -N accept-line _t_a'
  t_run "{ $keys } > b0"
  t_run 'printf abc |> f()'; _d_ran 'printf abc |> f()' 1
  t_type 'printf no |> f()'; t_enter_refused; t_expect_buffer 'printf no |> f()'; t_type $'\C-U'
  t_type $'\e[expipe~'; t_expect_buffer 'ORIGINAL'; t_type $'\C-U'
  t_run "{ $keys } > b1; expipe-zsh unload; { $keys } > b2"
  t_file b0; local b=$REPLY; [[ $b == *ORIGINAL*OTHER* ]] || t_fail "no bindings: $b"
  t_file b1; t_eq "$REPLY" "$b" "after use"; t_file b2; t_eq "$REPLY" "$b" "after unload"
}

# A wrapper that reads keys itself gets what is typed, not the key of expipe.
test_D11_wrapper_that_reads_a_key() {
  local d
  for d in command typed; do
    T=; t_session -e EXPIPE_DISPLAY=$d -a 'zle -A accept-line _t_o; _t_a() { zle _t_o; [[ $_t_done == 1 ]] || { _t_done=1; read -k 1 k; print -r -- "${(q+)k}" > k } }; zle -N accept-line _t_a'
    t_type 'printf abc |> f()'; t_ready_count; local -i r=$REPLY
    t_type $'\r'; t_settle 0.2; t_type 'x'; t_wait_ready $(( r + 1 ))
    t_file k; t_eq "$REPLY" $'x\n' "the key"; t_expect_buffer ''
    t_spy_calls; t_eq $REPLY 1 "one call"; t_exit
  done
}

# Another widget adds something after Enter, to a buffer that is empty meanwhile.
test_D11_wrapper_that_edits() {
  _d_session -a '_t_a() { zle _t_o; [[ $_t_done == 1 ]] || { _t_done=1; BUFFER+=" ; print done" } }; zle -A accept-line _t_o; zle -N accept-line _t_a'
  t_run 'printf abc |> f()'
  t_expect_buffer 'printf abc |> f()'
  t_visible 'expipe: this line was not run: another widget changed it after Enter'
  t_spy_calls; t_eq $REPLY 0 "nothing ran"
  t_run ''; _d_ran 'printf abc |> f()' 1
}

# --- The handover: a table of what other code does after `zle old` in a wrapper of
# accept-line. Zsh runs the command, exactly as checked and once, or nothing; then the typed
# line is there again and a message says why. Each row: the action, how often the command
# runs with `typed` and `command`, the next buffer with each (= is the typed line), and the
# message with `typed`. The numbers for `command` are those of 0.1.0-rc.1.
typeset -ga _d_table=(
  ':'                                                 1 ''   1 ''      ''
  'PREDISPLAY='                                       1 ''   1 ''      ''
  'PREDISPLAY=theme'                                  1 ''   1 ''      ''
  'PREDISPLAY="x $PREDISPLAY y"'                      1 ''   1 ''      ''
  'POSTDISPLAY=tail; region_highlight=("0 2 bold")'   1 ''   1 ''      ''
  'zle reset-prompt; zle -R'                          1 ''   1 ''      ''
  'zle .accept-line'                                  1 ''   1 ''      ''
  'zle accept-line'                                   1 ''   1 ''      ''
  'zle -K vicmd'                                      1 ''   1 ''      ''
  'zle undo'                                          1 ''   1 ''      ''
  'BUFFER=$save'                                      1 ''   1 ''      ''
  'BUFFER=$save; PREDISPLAY='                         1 ''   1 ''      ''
  '[[ -n $BUFFER ]] || BUFFER=$save'                  1 ''   1 ''      ''
  # The finish widget is replaced, too. (R: with `command` Zsh runs the typed line, as in 0.1.0-rc.1.)
  'zle -N zle-line-finish noop'                       1 ''   1 ''      ''
  'zle -D zle-line-finish'                            1 ''   1 ''      ''
  'BUFFER=$save; zle -N zle-line-finish noop'         1 ''   R ''      ''
  'zle -N zle-line-finish noop; BUFFER=$save; PREDISPLAY='  1 ''  R '' ''
  'zle undo; zle -N zle-line-finish noop'             1 ''   R ''      ''
  '[[ -n $BUFFER ]] || BUFFER=$save; zle -N zle-line-finish noop'  1 ''  1 ''  ''
  'BUFFER="print OK"; zle -N zle-line-finish noop'    0 =    0 ''      'another widget changed it after Enter'
  '[[ -n $BUFFER ]] || BUFFER=$save; zle -N zle-line-finish noop; zle -N zle-line-pre-redraw noop'  0 =  1 ''  'something replaced zle-line-finish'
  'zle -N zle-line-finish noop; zle -N zle-line-pre-redraw noop'  0 =  1 ''  'something replaced zle-line-finish'
  # The limit: Zsh runs the typed line with either display. Then nothing says that it was not run.
  'BUFFER=$save; zle -N zle-line-finish noop; zle -N zle-line-pre-redraw noop'  R ''  R ''  ''
  # Another text in the buffer.
  'BUFFER="print OK"'                                 0 =    0 ''      'another widget changed it after Enter'
  'BUFFER="print OK"; PREDISPLAY='                    0 =    0 ''      'another widget changed it after Enter'
  'BUFFER+=" ; print done"; PREDISPLAY='              0 =    1 ''      'another widget changed it after Enter'
  'BUFFER='                                           0 =    0 ''      'another widget changed it after Enter'
  'zle kill-buffer'                                   0 =    0 ''      'another widget changed it after Enter'
  'zle push-line'                                     0 =    0 =       'another widget changed it after Enter'
  # Keys for the editor, before and after those of expipe; they arrive in order.
  'zle -U -- Q'                                       1 Q    1 Q       ''
  'zle -U -- "print Q"'                               1 'print Q'  1 'print Q'  ''
  'zle -U -- bc; zle -U -- "print a"'                 1 'print abc' 1 'print abc' ''
  'zle -U -- "print a"; zle -N zle-line-finish noop'  1 'print a'  1 'print a'  ''
  'zle -U -- $'\''\e[expip'\'                           1 xpip 1 xpip    ''
)
_d_rows() {  # typed|command from to: rows of the table, each with a session of its own
  local what n1 b1 n2 b2 msg n b; local -i i=0
  local l='printf abc |> f'
  for what n1 b1 n2 b2 msg in "${(@)_d_table}"; do
    (( ++i >= $2 && i <= $3 )) || continue
    if [[ $1 == typed ]]; then n=$n1 b=$b1; else n=$n2 b=$b2; fi
    T=; t_tmp; print keep > $T/work/f
    t_session -e EXPIPE_DISPLAY=$1 -a 'noop() { : }; bindkey -M vicmd "^Xz" _t_dump; zle -A accept-line old
wrap() { local save=$BUFFER; zle old; [[ $save != *abc* || -n $_t_done ]] || { _t_done=1; '"$what"'; _t_did=1 } }; zle -N accept-line wrap'
    t_ready_count; local -i r=$REPLY
    t_type "$l"; t_type $'\r'; t_wait_ready $(( r + 1 )); t_settle 0.1
    t_spy_calls; t_exec_lines
    if [[ $n == R ]]; then
      t_eq "$REPLY $(<$T/work/f)" '0 abc' "$1: $what: the known limitation"
      t_eq $#reply 1 "$1: $what: commands"
    else
      t_eq $REPLY $n "$1: $what: calls"
      t_eq "$(<$T/work/f)" keep "$1: $what: the file"
      [[ $n == 0 ]] || { _d_low "$l()"; t_eq "$reply[1]" "${REPLY/'f()'/f}" "$1: $what: executed"; }
      [[ $1 != typed || $n != 0 || -z $reply ]] || t_fail "$what: Zsh ran: $reply"
    fi
    [[ $b != '=' ]] || b=$l
    [[ $1/$what != command/'zle push-line' ]] || { _d_low "$l()"; b=${REPLY/'f()'/f} }
    t_expect_buffer "$b"
    t_screen
    if [[ $1 == typed && -n $msg ]]; then [[ $REPLY == *"$msg"* ]] || t_fail "$what: no message: $msg"
    else [[ $REPLY != *'was not run'* ]] || t_fail "$1: $what: a message"; fi
    # Nothing is left over: neither of the line nor of the key and the widget.
    t_type $'\e>\C-U'; [[ $what != *vicmd* ]] || t_cancel
    t_run '{ print -r -- $_t_did ${(k)widgets[(I)*finish_next*]} $_expipe_typed; for m in $keymaps; do bindkey -M $m; done | grep _unread; } > left'
    t_file left; t_eq "$REPLY" $'1\n' "$1: $what: left over"
    t_expect_buffer ''
    # The next line works.
    t_spy_calls; local -i c=$REPLY
    t_run 'zle -A old accept-line; zle -D old' ; t_run 'printf x |> f()'
    [[ $what == *zle-line-finish* ]] || { t_spy_calls; t_eq $REPLY $(( c + 1 )) "$1: $what: the next line" }
    t_run 'expipe-zsh unload'; t_run 'zle -Al | grep expipe > left'
    t_file left; t_eq "$REPLY" '' "$1: $what: widgets after unload"
    t_exit
  done
}
test_D14_handover_typed_1() { _d_rows typed 1 13 }
test_D14_handover_typed_2() { _d_rows typed 14 23 }
test_D14_handover_typed_3() { _d_rows typed 24 40 }
test_D14_handover_command_1() { _d_rows command 1 20 }
test_D14_handover_command_2() { _d_rows command 21 40 }

# What the user has pushed before comes back after the refused line, byte for byte; the blank
# that a widget has pushed does not.
test_D11_refusal_keeps_pushed_lines() {
  local x
  for x in 'BUFFER=' 'zle push-line'; do
    T=; _d_session -a 'zle -A accept-line _t_o; _t_a() { local save=$BUFFER; zle _t_o; [[ $save != *abc* || -n $_t_done ]] || { _t_done=1; '"$x"' } }; zle -N accept-line _t_a'
    t_run "print -rz -- '  print \\two'\$'\\n''  lines  '; _t_two=1"
    t_type $'\eq'; t_expect_buffer ''
    t_run 'printf abc |> f'; t_expect_buffer 'printf abc |> f'
    t_run ''; t_spy_calls; t_eq $REPLY 1 "$x: run by the next Enter"
    t_expect_buffer $'  print \\two\n  lines  '
    t_cancel; t_exit
  done
}

# What a line-finish hook adds around the line is shell code, as it always was.
test_D11_hook_that_appends() {
  _d_session -a '_t_f() { [[ $BUFFER != *abc* ]] || BUFFER="print before; $BUFFER ; print after" }; zle -N zle-line-finish _t_f'
  t_run 'printf abc |> f()'
  t_spy_arg 1 2; t_eq "$REPLY" 'f()' "expression"
  t_screen; [[ $REPLY == *$'\nbefore\n'*SPY-OUT-1*$'\nafter\n'* ]] || t_fail "the shell code: $REPLY"
  t_spy_calls; t_eq $REPLY 1 "calls"
}

# Set below the line that loads the plugin, the variable changes nothing, and status says so.
test_D09_setting_too_late() {
  t_session -a 'EXPIPE_DISPLAY=typed'
  t_run 'expipe-zsh status > st; expipe-zsh display typed; expipe-zsh status > st2; EXPIPE_DISPLAY=x; expipe-zsh status > st3; unset EXPIPE_DISPLAY; expipe-zsh status > st4'
  local tail=' has no effect: it was set after the plugin was loaded. For this shell: expipe-zsh display typed|command. For new ones: put it above the source line in ~/.zshrc'
  t_file st; [[ $REPLY == *$'\ndisplay: command\nEXPIPE_DISPLAY: typed'"$tail"$'\ncli version: unknown\nsession:'* ]] || t_fail "status: $REPLY"
  t_file st2; [[ $REPLY == *$'\ndisplay: typed\ncli version: unknown\nsession:'* ]] || t_fail "in use: $REPLY"
  t_file st3; [[ $REPLY == *$'\nEXPIPE_DISPLAY: x has'* ]] || t_fail "another value: $REPLY"
  t_file st4; [[ $REPLY == *$'\ndisplay: typed\ncli version: unknown\nsession:'* ]] || t_fail "unset: $REPLY"
  (( T_CHECKS += 4 ))
}
# Ctrl+C after Enter, before the hook has its turn: the line is dropped, and the next prompt
# knows nothing of it.
test_D11_interrupted_before_the_hook() {
  _d_session -a 'autoload -Uz add-zle-hook-widget; _t_r() { [[ $_t_int != 1 || $BUFFER$PREDISPLAY != *abc* || $KEYS != $'\''\r'\'' ]] || { _t_int=; kill -INT $$; : } }; add-zle-hook-widget line-pre-redraw _t_r'
  local l='printf abc |> f()'
  t_run "$l"; _d_ran "$l" 1
  t_run '_t_int=1'
  t_ready_count; local -i r=$REPLY
  t_type "$l"; t_type $'\r'; t_wait_ready $(( r + 1 ))
  t_spy_calls; t_eq $REPLY 1 "dropped"
  t_type $'\e[A\e[A'; t_expect_buffer "$l"      # recalled as typed
  T_OUT=; t_run ''; _d_ran "$l" 2
  t_run 'print -r -- $widgets[zle-line-finish] > w; bindkey -M main | grep -c expipe_ >> w'
  t_file w; t_eq "$REPLY" $'user:azhw:zle-line-finish\n0\n' "nothing left over"
}
# Another widget reads a text with the editor: it gets what it always got, and nothing runs.
test_D11_recursive_edit() {
  _d_session -a '_t_mini() { local b=$BUFFER; BUFFER=; zle recursive-edit; print -rn -- "$BUFFER" > mini; BUFFER=$b CURSOR=$#b; }; zle -N _t_mini; bindkey "^Xm" _t_mini' \
    -a '_t_f() { [[ $_t_rec != 1 ]] || { _t_rec=; zle recursive-edit } }; zle -N zle-line-finish _t_f'
  t_type 'print x'; t_type $'\C-Xm'; t_type 'a |> f()'; t_type $'\r'; t_expect_buffer 'print x'
  t_file mini; (( ++T_CHECKS )); [[ $REPLY == *"'|>' 'f()'" ]] || t_fail "mini-buffer: $REPLY"
  t_type $'\C-U'; t_run '_t_rec=1'
  t_run 'printf abc |> f()'         # in the hook: it ends at once, since the line is accepted
  _d_ran 'printf abc |> f()' 1
}
# A signal at the beginning of each function of expipe that runs from the acceptance of the
# line to the end of the hook. (Sent by the shell itself: with a flood of signals from
# outside Zsh 5.9 can crash, with and without expipe.) The trap takes parts of expipe
# away, or fails and so ends the function that is running, at once.
test_D11_signal_in_every_function() {
  local act f
  T=; t_tmp; print keep > $T/work/f
  _d_session -a '_t_x() { : }
TRAPUSR1() { _t_hit=1; case $_t_act in
  (unload) expipe-zsh unload ;; (hook) zle -N zle-line-finish _t_x ;; (nohook) zle -D zle-line-finish ;;
  (both) zle -N zle-line-pre-redraw _t_x; zle -N zle-line-finish _t_x ;; (fail) return 1 ;; esac }
_t_in() { functions[_t_orig]=$functions[$1]; functions[$1]="[[ \$_t_hit == 1 || -z \$_t_act ]] || kill -USR1 \$\$
_t_orig \"\$@\"" }'
  for act in unload hook nohook both fail; do
    for f in _expipe_below _expipe_hold _expipe_recall _expipe_show _expipe_show_line _expipe_release _expipe_unsignal \
             _expipe_ours _expipe_settle _expipe_held _expipe_drop_line _expipe_signal _expipe_after_enter _expipe_show_hooks _expipe_finish _expipe_show_end; do
      t_run "(( \$+functions[_expipe_hold] )) || source ${(qq)T_PLUGIN}; _t_in $f; _t_hit="
      t_run "_t_act=$act"
      t_ready_count; local -i r=$REPLY
      t_spy_calls; local -i c0=$REPLY n; T_OUT=
      t_type 'printf abc |> f'; t_type $'\r'; t_wait_ready $(( r + 1 )); t_settle 0.1
      t_eq "$(<$T/work/f)" keep "no redirection: $act in $f"
      # It ran, or it is offered again; never both. What the message says is true.
      t_spy_calls; n=$(( REPLY - c0 )); t_buffer; t_screen
      if (( n )); then
        t_eq "$n [$T_BUF]" '1 []' "ran once, and is not offered again: $act in $f"
        [[ $REPLY != *'was not run'* ]] || t_fail "said not to have run, but it ran: $act in $f"
      fi
      t_run ''; t_spy_calls; (( REPLY - c0 <= 1 )) || t_fail "Enter ran it twice: $act in $f"
      t_type $'\e>\C-U'
      t_run 'print -r -- $_t_hit > hit; _t_act='; t_file hit; t_eq "$REPLY" $'1\n' "the trap ran: $act in $f"
      # The session is whole: load it again, and the next line works and looks right.
      t_run 'expipe-zsh unload 2> /dev/null; zle -N zle-line-finish _t_x; zle -N zle-line-pre-redraw _t_x'
      t_run "source ${(qq)T_PLUGIN}"; t_spy_calls; local -i c=$REPLY
      T_OUT=; t_run ''; t_run 'printf x |> f()'; _d_ran 'printf x |> f()' $(( c + 1 ))
      t_rows 200 'PROMPT% printf x |> f()' SPY-OUT-$(( c + 1 ))
    done
  done
  t_exec_lines; [[ "$reply" != *'abc |'[[:space:]]#'>'* ]] || t_fail "Zsh ran a redirection"
}
# A user's trap function that returns a failure can end expipe's Enter as well, and then the
# hook. What Zsh does with the line then is a known limitation, not a wish; but it does not
# depend on the display, and the session is whole afterwards.
test_D11_failing_trap_twice() {
  local d; local -A seen
  for d in typed command; do
    T=; t_tmp; print keep > $T/work/f
    _d_session -e EXPIPE_DISPLAY=$d -a 'TRAPUSR1() { return 1 }
for f in _expipe_lower _expipe_finish; do functions[_t$f]=$functions[$f]; functions[$f]="[[ \$_t_go != 1 || \$_t_n2 == 2 ]] || { (( ++_t_n2 )); kill -USR1 \$\$ }; _t$f \"\$@\""; done; typeset -gi _t_n2'
    t_run '_t_go=1'; t_ready_count; local -i r=$REPLY
    t_type 'printf abc |> f'; t_type $'\r'; t_wait_ready $(( r + 1 ))
    t_spy_calls; seen[$d]="$REPLY $(<$T/work/f)"
    t_run '_t_go='; T_OUT=; t_run ''; t_spy_calls; local -i c=$REPLY
    t_run 'printf x |> f()'; _d_ran 'printf x |> f()' $(( c + 1 ))
    t_run 'print -r -- $widgets[zle-line-finish] > w'; t_file w; t_eq "$REPLY" $'user:azhw:zle-line-finish\n' "the hook"
    t_exit
  done
  t_eq "$seen[typed]" "$seen[command]" "the same with both displays"
}

# The boundary, as docs/SPEC.md describes it: code that has the last word in the line editor. Each row:
# startup code after expipe, and what happens with `command` (as in 0.1.0-rc.1) and with `typed`:
# 1, the command runs once; R, Zsh runs the typed line, which overwrites the file. $_t_l is that line.
typeset -ga _d_last_word=(
  # A line-finish hook that runs after that of expipe; the same hook before it.
  'hook() { [[ $BUFFER != *abc* ]] || BUFFER=$_t_l }; add-zle-hook-widget line-finish hook'      R 1
  'hook() { [[ $BUFFER != *abc* ]] || zle undo }; add-zle-hook-widget line-finish hook'           R 1
  'hook() { [[ $BUFFER != *abc* ]] || BUFFER=$_t_l }; add-zle-hook-widget -d line-finish _expipe_finish; add-zle-hook-widget line-finish hook; add-zle-hook-widget line-finish _expipe_finish'  1 1
  # A wrapper of accept-line that writes the line and takes zle-line-finish away; and the redraw hook, too.
  'zle -A accept-line old; wrap() { zle old; BUFFER=$_t_l; zle -N zle-line-finish noop }; zle -N accept-line wrap'  R 1
  'zle -A accept-line old; wrap() { zle old; BUFFER=$_t_l; zle -N zle-line-finish noop; zle -N zle-line-pre-redraw noop }; zle -N accept-line wrap'  R R
  # The last moment: around the finish widget, and in a redraw hook that runs after that of expipe.
  'zle -A accept-line old; wrap() { zle old; zle -A zle-line-finish fin; zle -N zle-line-finish last }; last() { zle fin; BUFFER=$_t_l }; zle -N accept-line wrap'  R R
  'hook() { [[ $KEYS != $'\''\r'\'' ]] || { zle -N zle-line-finish noop; BUFFER=$_t_l } }; add-zle-hook-widget line-pre-redraw hook'  R R
  # expipe is unloaded before it has seen Enter.
  'zle -A accept-line old; wrap() { expipe-zsh unload; zle old; }; zle -N accept-line wrap'  R R
  # One trap function that takes the hooks away and fails, in expipe'\''s accept-line.
  'TRAPUSR1() { zle -N zle-line-finish noop; zle -N zle-line-pre-redraw noop; return 1 }; functions[_t_low]=$functions[_expipe_lower]; _expipe_lower() { kill -USR1 $$; _t_low "$@" }'  R R
)
test_D16_last_word() {
  local what n1 n2 n d
  for d in command typed; do
    for what n1 n2 in "${(@)_d_last_word}"; do
      n=$n1; [[ $d == command ]] || n=$n2
      T=; t_tmp; print keep > $T/work/f
      t_session -e EXPIPE_DISPLAY=$d -a "autoload -Uz add-zle-hook-widget; noop() { : }; _t_l='printf abc |> f'; $what"
      t_ready_count; local -i r=$REPLY
      t_type 'printf abc |> f'; t_type $'\r'; t_wait_ready $(( r + 1 )); t_settle 0.1
      t_spy_calls
      if [[ $n == R ]]; then t_eq "$REPLY $(<$T/work/f)" '0 abc' "$d: Zsh runs the typed line: $what"
      else t_eq "$REPLY $(<$T/work/f)" '1 keep' "$d: the command runs: $what"; fi
      t_screen; [[ $REPLY != *'was not run'* ]] || t_fail "$d: said not to have run: $what"
      t_exit
    done
  done
}

# The message that a line was not run is only for a line that was not run: else Enter, which it
# asks for, runs the producer twice. The producer counts its runs.
typeset -g _d_both='zle -N zle-line-finish noop; zle -N zle-line-pre-redraw noop'
_d_told() {  # what-the-wrapper-does [startup code] -> D_RUNS, D_NEXT, D_SAID after Enter, and the same after one more
  T=; t_tmp; print keep > $T/work/f
  _d_session -r "${2-}" -a 'noop() { : }; prod() { print x >> $T/work/runs; print abc }; zle -A accept-line old
wrap() { local save=$BUFFER; zle old; [[ $save != *prod* || -n $_t_done ]] || { _t_done=1; '"$1"' } }; zle -N accept-line wrap'
  t_run 'true'; t_run 'true'     # one that is not stored still counts until the next one
  t_type 'prod |> f'; t_ready_count; local -i r=$REPLY
  t_type $'\r'; t_wait_ready $(( r + 1 )); t_settle 0.1
  D_RUNS=$(cat $T/work/runs 2>/dev/null | grep -c x); t_buffer; D_NEXT=$T_BUF
  t_screen; D_SAID=no; [[ $REPLY != *'expipe: this line was not run'* ]] || D_SAID=not-run
  [[ $REPLY != *'expipe: cannot tell whether this line ran: prod |> f'* ]] || D_SAID=unknown
  t_run ''
  D_RUNS+=" $(cat $T/work/runs 2>/dev/null | grep -c x)"
  t_exit
}
test_D15_says_not_run_only_if_so() {
  local D_RUNS D_NEXT D_SAID x
  # Zsh ran the typed line: the known limit. A user's hook before preexec may fail; the line may not be stored.
  for x in '' 'preexec() { return 1 }' 'preexec() { : $(( 1 / 0 )) }'  \
           'zshaddhistory() { return 1 }' 'zshaddhistory() { return 1 }; preexec() { : $(( 1 / 0 )) }' 'zshaddhistory() { return 1 }; _t_p() { : $(( 1 / 0 )) }; preexec_functions=(_t_p)'; do
    _d_told "BUFFER=\$save; $_d_both" "$x"
    t_eq "$D_RUNS [$D_NEXT]" '1 1 []' "ran once: $x"
    [[ $D_SAID != not-run ]] || t_fail "said not to have run: $x"
  done
  # Changed after the line was refused, by the finish widget that took the place of expipe's.
  _d_told 'BUFFER="print OK"; _t_f() { BUFFER=$_t_s; _t_s= }; _t_s=$save; zle -N zle-line-finish _t_f'
  t_eq "$D_RUNS [$D_NEXT] $D_SAID" '1 1 [] no' "refused, then written back"
  # Nothing ran: it says so, and Enter runs the line, once.
  _d_told "$_d_both"
  t_eq "$D_RUNS [$D_NEXT] $D_SAID" '0 1 [prod |> f] not-run' "nothing ran"
  _d_told 'BUFFER="print OK"'
  t_eq "$D_RUNS [$D_NEXT] $D_SAID" '0 1 [prod |> f] not-run' "refused"
  # With a user's function preexec that could have failed, nobody knows that.
  _d_told "$_d_both" 'preexec() { : }'
  t_eq "$D_RUNS [$D_NEXT] $D_SAID" '0 0 [] unknown' "nothing ran, but it cannot be told"
  # What would tell is gone: it says that, shows the line, and offers nothing.
  _d_told "BUFFER=\$save; preexec_functions=(); $_d_both" 'setopt histignorespace; zshaddhistory() { return 1 }'
  t_eq "$D_RUNS [$D_NEXT] $D_SAID" '1 1 [] unknown' "nobody can tell"
}

# A hook that undoes: the blank below the line is not a change, so the command runs. An empty
# buffer is one; a line-finish hook may drop the line, with either display and without a message.
test_D11_hook_that_undoes() {
  local w u
  for w in -r -a; do
    for u in 'zle undo' 'zle undo; zle undo' 'BUFFER=" "'; do
      T=; t_tmp; print keep > $T/work/f
      _d_session $w "autoload -Uz add-zle-hook-widget; _t_f() { [[ \$BUFFER != *abc* ]] || { $u; print x >> \$T/work/did } }; add-zle-hook-widget line-finish _t_f"
      t_run 'printf abc |> f'
      t_spy_calls; t_eq "$REPLY $(<$T/work/f) $(<$T/work/did)" '1 keep x' "$w $u"
      t_expect_buffer ''; t_screen; [[ $REPLY != *'not run'* ]] || t_fail "a message: $u"
      t_exit
    done
  done
}

# The message names the right reason, and the display changes only if a hook was replaced: then
# every line would come back.
test_D15_reason() {
  local D_RUNS D_NEXT x why
  # Another line is accepted before the first one: expipe is asked again while a line is pending.
  T=; _d_session -a 'zle -A accept-line old; wrap() { local save=$BUFFER; zle old; [[ $save != *abc* || -n $_t_done ]] || { _t_done=1; PREDISPLAY=; BUFFER="printf b |> g()"; zle old } }; zle -N accept-line wrap'
  t_run 'printf abc |> f()'
  _d_ran 'printf b |> g()' 1; t_expect_buffer 'printf abc |> f()'
  t_visible 'expipe: this line was not run: another widget changed it after Enter'
  t_run ''; _d_ran 'printf abc |> f()' 2
  t_run 'expipe-zsh display > d'; t_file d; t_eq "$REPLY" $'display: typed\n' "after another line"
  t_exit
  # A trap that fails ends the hook of expipe, before and after it has given the widget back.
  for x in _expipe_show_line _expipe_settle _expipe_unsignal; do
    T=; _d_session -a 'TRAPUSR1() { return 1 }; functions[_t_orig]=$functions['$x']; '$x'() { [[ $_t_go != 1 || -z $_expipe_typed ]] || { _t_go=; kill -USR1 $$ }; _t_orig "$@" }'
    t_run '_t_go=1'; t_run 'printf abc |> f()'
    t_spy_calls; t_eq $REPLY 0 "$x: nothing ran"
    t_expect_buffer 'printf abc |> f()'
    t_visible 'expipe: this line was not run: Enter was interrupted'
    t_run ''; _d_ran 'printf abc |> f()' 1
    t_run 'expipe-zsh display > d'; t_file d; t_eq "$REPLY" $'display: typed\n' "after a trap in $x"
    t_exit
  done
}

# A widget that accepts and holds the line gets what it would get without the typed display: the
# command. A text that the user has pushed stays as it is, below it.
test_D11_wrapper_that_holds() {
  local d
  for d in command typed; do
    T=; t_session -e EXPIPE_DISPLAY=$d -a 'zle -A accept-line _t_o; _t_a() { local save=$BUFFER; zle _t_o; [[ $save != *abc* || -n $_t_done ]] || { _t_done=1; zle .accept-and-hold } }; zle -N accept-line _t_a'
    t_run "print -rz -- '  print \\two'\$'\\n''  lines  '; _t_two=1"
    t_type $'\eq'; t_expect_buffer ''
    t_run 'printf abc |> f()'
    t_spy_calls; t_eq $REPLY 1 "$d: runs"
    _d_low 'printf abc |> f()'; t_expect_buffer "$REPLY"
    t_type $'\C-U'; t_run 'print x'; t_expect_buffer $'  print \\two\n  lines  '
    t_cancel; t_exit
  done
}

# A hook that takes the line away, or parks it, has the last word.
test_D11_hook_that_cancels() {
  local h
  for h in 'BUFFER=' 'zle push-line' 'zle kill-buffer'; do
    T=; _d_session -a "_t_f() { [[ \$_t_no != 1 || \$BUFFER != *abc* ]] || { _t_no=; $h } }; zle -N zle-line-finish _t_f"
    t_run '_t_no=1'; t_run 'printf abc |> f()'
    t_spy_calls; t_eq $REPLY 0 "not run: $h"
    [[ $h != *push* ]] || t_expect_buffer 'printf abc |> f()'
    t_type $'\C-U'; t_run 'printf abc |> f()'; _d_ran 'printf abc |> f()' 1
    t_exit
  done
}

# A wrapper of accept-line that was there before expipe draws the line itself, as
# zsh-autosuggestions does, adds to it, or stores it.
test_D13_wrapper_below_draws() {
  _d_session -r '_t_a() { zle -R; zle .accept-line; print -r -- "$BUFFER" >> $T/work/seen; zle -R }; zle -N accept-line _t_a'
  _d_line 'printf abc |> f()' 1
  t_type $'\e[A'; t_run ''; _d_ran 'printf abc |> f()' 2; _d_never
  t_run 'print -r -- plain'; t_visible $'\nplain\n'
  t_file seen; t_eq "$REPLY" $'printf abc |> f()\nprintf abc |> f()\nprint -r -- plain\n' "what it sees"
}
test_D13_wrapper_below_appends() {
  _d_session -r '_t_a() { [[ $BUFFER != *abc* ]] || BUFFER+=" ; print done"; zle .accept-line }; zle -N accept-line _t_a'
  t_run 'printf abc |> f()'
  t_spy_calls; t_eq "$REPLY" 1 "calls"; t_spy_arg 1 2; t_eq "$REPLY" 'f()' "the expression"
  t_visible $'\ndone\n'
}
test_D13_wrapper_below_fails() {
  local D_CALLS='[01]' w
  for w in 'expipe-zsh unload; zle .accept-line' 'zle .accept-line; expipe-zsh unload' 'zle .accept-line; return 1' \
           'zle .accept-line; ${:?no}' 'zle .accept-line; zle -D zle-line-finish' 'zle .accept-line; BUFFER=' \
           'zle .accept-line; kill -USR1 $$' 'zle .accept-line; kill -INT $$' 'zle -N zle-line-finish _t_x; zle -N zle-line-pre-redraw _t_x; zle .accept-line'; do
    _d_guarded -r "_t_x() { : }; _t_a() { if [[ \$BUFFER == *abc* ]]; then $w; else zle .accept-line; fi }; zle -N accept-line _t_a" -a 'TRAPUSR1() { return 1 }'
  done
}
