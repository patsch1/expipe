# What the screen shows after Enter (D): the line as it was typed, while Zsh runs and
# records the generated command. The terminal in vt.zsh follows the cursor, so a line
# that is drawn twice, or left over, is seen. The cases are in docs/ACCEPTANCE.md.

source ${${(%):-%x}:A:h}/vt.zsh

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
  t_session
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
  t_session -b $T/bin/bad
  t_run 'printf abc |> nope()'
  t_last_status; t_eq "$REPLY" '1|0 1' "statuses"
  t_rows 200 'PROMPT% printf abc |> nope()' 'no such thing' 'PROMPT%'
  _d_never
}

# Enter on an entry, however it was found. In an incremental search Enter runs the match
# at once, while the stored command is still in the editor.
test_D01_recalled_line() {
  local l='printf abc |> f()' keys; local -i n=1
  t_session -r 'bindkey "^Xb" history-beginning-search-backward; bindkey "^Xo" history-incremental-pattern-search-backward'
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
  t_session
  t_type $'sleep 1\r'; t_settle 0.3
  t_type $'printf a |> f()\rprintf b |> g()\r'
  t_wait_ready 4
  _d_ran 'printf b |> g()' 2
  t_vt; t_eq "${(F)${(@M)VT:#PROMPT%*}}" $'PROMPT% sleep 1\nPROMPT% printf a |> f()\nPROMPT% printf b |> g()\nPROMPT%' "the prompts"
  _d_never
}

test_D02_long_and_wide_lines() {
  t_session -r 'setopt combining_chars'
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
  t_session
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
_d_transient() {  # t_session options
  T=
  t_session -r 'autoload -Uz add-zle-hook-widget; _t_restore() { PS1="PROMPT%# " }; precmd_functions+=(_t_restore)' "$@"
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
  t_session -a 'bindkey "^Xm" _t_msg; _t_msg() { zle -M "a message" }; zle -N _t_msg'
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
  t_session -r 'bindkey -v'
  t_type 'printf abc |> f()'; t_type $'\e'; t_settle 0.6; t_type 0; t_run ''
  _d_ran 'printf abc |> f()' 1
  t_rows 200 'PROMPT% printf abc |> f()' SPY-OUT-1
  _d_never
}

# The terminal gets another size between typing and Enter.
test_D05_resize() {
  t_session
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
_d_fail_safe() {  # t_session options
  T=; t_tmp; print keep > $T/work/f
  t_session "$@"
  local l='printf abc |> f' n
  for n in 1 2; do
    t_ready_count; local -i r=$REPLY
    t_type "$l"; t_type $'\r'; t_settle 0.3
    t_ready_count; (( REPLY > r )) || t_fail "no prompt"
    t_eq "$(<$T/work/f)" keep "no redirection"
    t_spy_calls; (( REPLY == n * D_CALLS )) || t_fail "calls: $REPLY"
  done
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
  local w='_t_a() { zle _t_o; [[ $BUFFER != *abc* ]] || { %s } }; zle -A accept-line _t_o; zle -N accept-line _t_a'
  # A wrapper of accept-line replaces, deletes or wraps the hook after expipe has set it.
  _d_fail_safe -a "_t_f() { : }; ${w/\%s/zle -N zle-line-finish _t_f}"
  _d_fail_safe -a "${w/\%s/zle -D zle-line-finish}"
  _d_fail_safe -a '_t_f() { zle _t_g }
_t_a() { zle _t_o; [[ $BUFFER != *abc* || -n ${widgets[_t_g]} ]] || { zle -A zle-line-finish _t_g; zle -N zle-line-finish _t_f } }
zle -A accept-line _t_o; zle -N accept-line _t_a'
}
# Unloading leaves the wrapper working, and nothing that Zsh would miss.
test_D06_unload_while_wrapped() {
  t_session -r '_t_a() { [[ -n $T_GO ]] || return 0; zle .accept-line }; zle -N accept-line _t_a' \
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
  t_session -a '_t_f() { BUFFER=${BUFFER/one/two}; BUFFER=${BUFFER/bad/; bad} }; zle -N zle-line-finish _t_f'
  t_run 'printf one |> f()'
  _d_ran 'printf two |> f()' 1
  t_run 'printf bad |> f()'
  t_expect_buffer 'printf ; bad |> f()'
  t_spy_calls; t_eq $REPLY 1 "refused"
}

# A widget below accept-line that does not accept: nothing is lost, nothing lingers.
test_D07_not_accepted() {
  t_session -r '_t_a() { [[ -n $T_GO ]] || { T_GO=1; return 0 }; T_GO=; zle .accept-line }; zle -N accept-line _t_a'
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
  t_session -a '_t_direct() { zle .accept-line }; zle -N _t_direct; bindkey "^Xd" _t_direct'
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
    if [[ $m == none ]]; then t_session -n; else t_session -e EXPIPE_DISPLAY=$m; fi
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
  t_session -e EXPIPE_DISPLAY=command
  local l='printf abc |> f()'
  _d_low "$l"; local low=$REPLY
  t_type "$l"; t_run ''; t_rows 200 "PROMPT% $low" SPY-OUT-1
  t_type $'\e[A'; t_expect_buffer "$l"; t_type $'\C-U'
  t_run 'expipe-zsh status > st; expipe-zsh display 2> e1; expipe-zsh display x 2>> e1; expipe-zsh display typed'
  t_file st; [[ $REPLY == *$'\ndisplay: command\n'* ]] || t_fail "status: $REPLY"
  t_file e1; t_eq "$REPLY" $'usage: expipe-zsh display typed|command\nusage: expipe-zsh display typed|command\n' "usage"
  T_OUT=; t_run ''; _d_line "$l" 2
  t_run 'expipe-zsh display command'
  t_type "$l"; t_run ''; t_rows 200 "PROMPT% $low" SPY-OUT-3
  t_run 'expipe-zsh unload; print -r -- ${(k)parameters[(I)_expipe*]} ${(k)functions[(I)_expipe*]} ${(k)widgets[(I)*expipe*]} > left'
  t_run 'print -r -- ${(k)widgets[(I)*expipe*]} >> left'
  t_file left; t_eq "$REPLY" $'\n\n' "left after unload"
  t_exit; T=; t_session -e EXPIPE_DISPLAY=pretty
  t_visible "expipe: EXPIPE_DISPLAY is typed or command, not 'pretty'; it is ignored"
  T_OUT=; t_run ''; _d_line "$l" 1
}
