# Groups before `|>` and Elixir expressions over several lines (G). The cases are in
# docs/ACCEPTANCE.md; the table of accepted and refused lines is in scan.test.zsh.

# Run lines in a shell with the plugin and, with `|> f()` written as the pipeline that it
# stands for, in a stock shell. All that the user can observe must be the same.
_g_like_stock() {  # display producer...
  local p with without display=$1; local -i n
  shift
  t_tmp; t_session -e EXPIPE_DISPLAY=$display -p "$T/stub:$T/bin:/usr/bin:/bin" -r 'mkdir sub; v=0'
  for p; do t_run "$p |> f()"; t_run 'print -r -- "$v ${PWD:t}" >> state'; done
  t_spy_calls; t_eq $REPLY $# "one call for each line"
  t_exit; with=$T
  t_tmp; t_session -n -p "$T/stub:$T/bin:/usr/bin:/bin" -r 'mkdir sub; v=0'
  for p; do t_run "$p | '$with/bin/spy' '|>' 'f()'"; t_run 'print -r -- "$v ${PWD:t}" >> state'; done
  t_exit; without=$T
  local f
  for f in ctl/status ctl/exec work/state work/producer-count home/.zsh_history; do
    [[ -s $with/$f ]] || t_fail "no $f"
    t_eq "$(<$with/$f)" "$(<$without/$f)" "$f as in a stock shell"
  done
  for (( n = 1; n <= $#; n++ )); do
    t_eq "$(<$with/spy/$n.stdin; print -n x)" "$(<$without/spy/$n.stdin; print -n x)" "stdin of: $argv[n]"
  done
  t_eq "$(ls $with/work)" "$(ls $without/work)" "files"
}

test_G01_groups_like_stock()       { _g01 command }
test_G01_groups_like_stock_typed() { _g01 typed }
_g01() {  # display
  _g_like_stock $1 '(printf a; printf b)' '{ printf a; printf b; }' '{ printf a; printf b }' \
    '{ counting-producer; }' '(counting-producer)' '(counting-producer && printf b || printf c)' \
    '{ v=1; cd sub; print $v ${PWD:t}; }' '(v=1; cd sub; print $v ${PWD:t})' '{ false && printf a; printf b; }' \
    '{ printf a; status7-producer; }' '(exit 3)' '{ exit 4; }' '{ return 5; }' '! (exit 3)' \
    '((printf a); { printf b; })' 'printf x | (cat; printf y) | { cat; printf z; }' \
    '(printf a; printf b >&2) 2>&1' "(printf ')|> }'; printf \"it's\")" \
    '{ printf "$v" "${PWD:t}" $(printf "a |> b"); }'
}

test_G01_group_pipefail_and_traps() {
  t_tmp; t_session -p "$T/stub:$T/bin:/usr/bin:/bin" -r 'TRAPZERR() { print -n E >> $T/err }' -r 'setopt pipefail'
  t_run '(printf a; exit 3) |> f()'
  t_last_status; t_eq "$REPLY" '3|3 0' "statuses with PIPE_FAIL"
  t_eq "$(<$T/err)" E "the ERR trap runs once, for the pipeline of the user"
  t_run '{ printf a; } |> f()'
  t_last_status; t_eq "$REPLY" '0|0 0' "statuses"
  t_eq "$(<$T/err)" E "and not for the plugin"
}

test_G02_group_key_and_recall()       { _g02 command }
test_G02_group_key_and_recall_typed() { _g02 typed }
_g02() {  # display
  t_session -e EXPIPE_DISPLAY=$1
  local l='(printf a; printf b) |> String.upcase()' shown
  _h_low '(printf a; printf b) ' 'String.upcase()'; shown=$REPLY
  [[ $1 == command ]] || shown=$l
  t_type '(printf a; printf b)§String.upcase()'; t_expect_buffer "$l"
  t_run ''
  _h_call 1 'String.upcase()' ab
  t_rows 200 "PROMPT% $shown" SPY-OUT-1
  t_type $'\e[A'; t_expect_buffer "$l" $#l
  t_run ''; _h_call 2 'String.upcase()' ab
  t_rows 200 "PROMPT% $shown" SPY-OUT-2
  _h_again -n
  t_type $'\e[A'; _h_low '(printf a; printf b) ' 'String.upcase()'; t_expect_buffer "$REPLY"
  t_run ''; _h_call 3 'String.upcase()' ab
}

# Nothing of a refused line runs, and it stays in the editor.
test_G03_refused_groups_are_harmless()       { _g03 command }
test_G03_refused_groups_are_harmless_typed() { _g03 typed }
_g03() {  # display
  t_tmp; t_session -e EXPIPE_DISPLAY=$1 -p "$T/stub:$T/bin:/usr/bin:/bin" -r 'print precious > victim'
  local p=counting-producer
  t_refused "($p |> victim)" 'must stand after the closing )'
  t_refused "{ $p |> victim; }" 'must stand after the closing }'
  t_refused "($p |> victim) |> victim" 'must stand after the closing )'
  t_refused "($p; $p |> victim" 'must stand after the closing )'
  t_refused "($p) && $p |> victim" 'not supported'
  t_refused "($p &) |> victim" 'not supported'
  t_refused "(if true; then $p; fi) |> victim" 'not supported'
  t_refused "{ $p; } always { $p; } |> victim" 'not supported'
  t_refused "($p &&) |> victim" 'missing command in the group'
  t_refused "($p) $p |> victim" 'not supported'
  t_spy_calls; t_eq $REPLY 0 "no invocation"
  _t_victim_check
}

# Random token sequences: Zsh must read each line that the scanner accepts as one
# pipeline with the CLI as its last stage, which runs once, in the shell itself.
test_G04_accepted_producers_are_pipelines() {
  t_tmp
  HOME=$T/home $T_ZSH -f -i -c '
    source $1; cd $2; emulate zsh; setopt extendedglob
    a() { return $(( RANDOM % 2 )) }
    expipe() { [[ $1 == "|>" && $2 == "f()" ]] && (( ++calls )); cat > /dev/null }
    integer calls tried=0 ok=0 bad=0 groups=0 k; RANDOM=4711
    local -a _expipe_on=(${(k)options[(R)on]}) reply
    local -a words=(a "a x" a "(" ")" "(" ")" "{" "}" "{" "}" ";" ";" "&&" "||" "|" "> o" "x=1" "&")
    local line REPLY _expipe_off _expipe_msg
    while (( ++tried <= 12000 )); do
      line=${${(M)$(( RANDOM % 8 )):#0}:+! }
      repeat $(( RANDOM % 9 + 1 )); do line+="${words[RANDOM % $#words + 1]} "; done
      # Most lines are no commands at all; close and end the groups of the others.
      for k in 1 2; do
        _expipe_scan "$line|> f()"
        [[ $_expipe_msg == *"the closing "(#b)(?)* ]] || break
        line+="; $match[1] "
      done
      [[ $REPLY == ok ]] || continue
      (( ++ok )); [[ $line == *[\(\{]* ]] && (( ++groups ))
      _expipe_lower "$line|> f()" expipe
      unfunction t 2>/dev/null; calls=0
      functions[t]=$REPLY
      (( ${+functions[t]} )) && t
      (( calls == 1 )) || { (( ++bad )); print -r -- "calls $calls: $REPLY" }
    done
    print -r -- "# $ok lines accepted, $groups with groups, $bad wrong"
    (( groups > 100 && ! bad ))' scan $T_PLUGIN $T/work </dev/null >&2
  t_eq $? 0 "accepted lines run the CLI once"
}

# An expression over several lines, pasted. Tried in the editor, in the history of this
# shell, from the history file, and in a shell without the plugin.
_g_lines=(
  $'cat app.log |>\n  lines() |>\n  Enum.map(& &1["name"])'
  $'cat app.log |> lines()\n  |> Enum.map(fn l ->\n    x = "it\'s"\n    l <> x\n  end)\n  |> length()'
  $'(cat app.log; cat app.log) |> \n\n  f("a\n  b",\n    \'c\')'
  $'cat app.log |>\n\tjson()'
)
test_G05_expression_over_several_lines()       { _g05 command }
test_G05_expression_over_several_lines_typed() { _g05 typed }
_g05() {  # display
  t_tmp; print -n abc > $T/work/app.log; t_session -e EXPIPE_DISPLAY=$1
  local l arg low; local -i n=0
  local -a lows
  for l in "$_g_lines[@]"; do
    _t_paste "$l"
    t_spy_calls; t_eq $REPLY $(( 2 * n )) "the paste does not run"
    t_run ''
    arg=${l#*\|\>}; [[ $arg != ' '[^$' \n\t']* ]] || arg=${arg# }
    (( ++n ))
    _h_call $(( 2 * n - 1 )) "$arg" "${${${l%%\|*}//[^\(]/}:+abc}abc"
    _h_low "${l%%\|\>*}" "$arg"; low=$REPLY lows+=("$low")
    # (preexec gets the command as Zsh prints it, a group over several lines.)
    t_exec_lines; [[ $l == \(* || "${(F)reply}" == *"$low" ]] || t_fail "executed: $reply"
    t_type $'\e[A'; t_expect_buffer "$l" $#l
    t_run ''; t_spy_calls; t_eq $REPLY $(( 2 * n )) "run again"
    t_spy_arg $(( 2 * n )) 2; t_eq "$REPLY" "$arg" "the same expression"
  done
  _h_again -e EXPIPE_DISPLAY=$1
  for (( n = $#_g_lines; n; n-- )); do
    [[ $n == $#_g_lines ]] || t_type $'\e<'
    t_type $'\C-P'; t_expect_buffer "$_g_lines[n]"
    # Two equal entries for each line: go over the other one.
    t_type $'\e<\C-P'; t_expect_buffer "$_g_lines[n]"
  done
  t_type $'\C-C'; t_settle 0.2
  _h_again -n
  t_type $'\e[A'; t_expect_buffer "$lows[-1]"
  t_run ''; t_spy_arg 9 2; t_eq "$REPLY" "${_g_lines[-1]#*\|\>}" "replayed without the plugin"
}

test_G05_history_options() {
  t_tmp; print -n abc > $T/work/app.log; t_session -r 'setopt hist_reduce_blanks hist_ignore_all_dups share_history'
  local l=$_g_lines[2]
  _t_paste "$l"; t_run ''
  t_type $'\e[A'; t_expect_buffer "$l"
  t_run ''; t_spy_calls; t_eq $REPLY 2 "runs again"
  t_run 'r'; t_spy_calls; t_eq $REPLY 3 "replayed with r"
  t_spy_arg 3 2; t_eq "$REPLY" "${l#*\|\> }" "the same expression"
}

# With the typed display the screen keeps all lines as they were typed, and the command is
# never drawn. By default the command takes their place, once.
test_G06_display_of_several_lines() {
  t_tmp; print -n abc > $T/work/app.log; t_session -e EXPIPE_DISPLAY=typed
  local l=$_g_lines[1]
  _t_paste "$l"; t_run ''
  t_rows 200 'PROMPT% cat app.log |>' '  lines() |>' '  Enum.map(& &1["name"])' SPY-OUT-1
  _d_never
  t_type $'\e[A'; t_run ''
  t_rows 200 'PROMPT% cat app.log |>' '  lines() |>' '  Enum.map(& &1["name"])' SPY-OUT-2
}

test_G06_command_of_several_lines() {
  t_tmp; print -n abc > $T/work/app.log; t_session
  local l=$_g_lines[1]; local -a rows
  rows=("PROMPT% cat app.log | '$T/bin/spy' '|>' '" '  lines() |>' "  Enum.map(& &1[\"name\"])'")
  _t_paste "$l"; t_run ''
  t_rows 200 "$rows[@]" SPY-OUT-1
  t_type $'\e[A'; t_expect_buffer "$l" $#l; t_run ''
  t_rows 200 "$rows[@]" SPY-OUT-2
}

# The next line of a paste can be the next command, and a paste can be cut off.
test_G07_unclear_lines_are_refused()       { _g07 command }
test_G07_unclear_lines_are_refused_typed() { _g07 typed }
_g07() {  # display
  t_tmp; t_session -e EXPIPE_DISPLAY=$1 -p "$T/stub:$T/bin:/usr/bin:/bin" -r 'print precious > victim'
  local p=counting-producer l
  for l in "$p |> f()"$'\n'"$p |> victim" "$p |> f()"$'\n'"$p > victim" "$p |> f()"$'\n'"&& $p" \
           "$p |> f() |>"$'\n'"  g() |>" "$p |> f("$'\n'"  1," "$p |> f(\"a"$'\n'"$p" \
           "$p |> f() # one"$'\n'"|> victim" "$p |> f()"$'\n'"|> victim"$'\n'"$p"; do
    _t_paste "$l"
    T_OUT=; t_enter_refused; t_expect_buffer "$l"; t_visible 'not clearly one Elixir expression'
    t_cancel
  done
  for l in "$p"$'\n'"|> victim" "$p;"$'\n'"$p |> victim" "($p"$'\n'"$p) |> victim"; do
    _t_paste "$l"
    T_OUT=; t_enter_refused; t_expect_buffer "$l"; t_visible 'must be on a single line'
    t_cancel
  done
  t_spy_calls; t_eq $REPLY 0 "no invocation"
  _t_victim_check
}

test_G08_real_groups_and_lines() {
  t_tmp
  print -r -- '[{"name":"web"},{"name":"db"}]' > $T/work/file.json
  t_real_session
  t_run '(printf a; printf b) |> String.upcase()'
  t_run '{ printf a; printf b; } |> String.upcase()'
  _t_paste $'cat file.json |>\n  json() |>\n  Enum.map(& &1["name"])'; t_run ''
  _t_paste $'cat file.json |> json()\n  |> Enum.map(fn item ->\n    name = item["name"]\n    name <> "!"\n  end)\n  |> Enum.join(",")'; t_run ''
  t_real_result 1 $'AB\n'
  t_real_result 2 $'AB\n'
  t_real_result 3 $'["web", "db"]\n'
  t_real_result 4 $'web!,db!\n'
}

# Typed with Alt+Enter for a new line, with the key, and accepted by a widget of others.
test_G09_typed_lines_and_key()       { _g09 command }
test_G09_typed_lines_and_key_typed() { _g09 typed }
_g09() {  # display
  t_tmp; print -n abc > $T/work/app.log; t_session -e EXPIPE_DISPLAY=$1 -r $_t_direct_rc
  t_type $'cat app.log§\e\rlines()§\e\rlength()'
  t_expect_buffer $'cat app.log |> \nlines() |> \nlength()'
  t_type $'§g(1)\e\r|> h(x§'
  # Not in an expression over several lines that is still open there (a limitation).
  t_expect_buffer $'cat app.log |> \nlines() |> \nlength() |> g(1)\n|> h(x§'
  t_type $'\C-H)'; t_run ''
  _h_call 1 $' \nlines() |> \nlength() |> g(1)\n|> h(x)'
  _t_paste $'cat app.log |>\n  f()'
  t_ready_count; local -i n=$REPLY
  t_type $'\C-Xd'; t_wait_ready $(( n + 1 ))
  _h_call 2 $'\n  f()'
  t_type '(cat app.log) |> f()'
  t_type $'\C-Xd'; t_wait_ready $(( n + 2 ))
  _h_call 3 'f()'
}

test_G09_new_line_in_vi_mode() {
  t_tmp; print -n abc > $T/work/app.log; t_session -a 'bindkey -v'
  t_type $'cat app.log |>\C-V\C-Jf()'; t_expect_buffer $'cat app.log |>\nf()'
  t_run ''
  _h_call 1 $'\nf()'
}
