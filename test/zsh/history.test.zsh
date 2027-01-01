# History tests: replaying entries outside the line editor (H6), the user's
# history policy (H4) and history events on continuation lines (H2). H marks
# the history contract; the cases are described in docs/ACCEPTANCE.md.

# A file a raw `|> String.upcase` would truncate.
_h_sentinel() { [[ -n $T ]] || t_tmp; print precious > $T/work/String.upcase }
_h_sentinel_check() {
  t_eq "$(<$T/work/String.upcase; print -n x)" $'precious\nx' "sentinel byte-identical"
  t_eq "$(ls $T/work)" String.upcase "no other file"
}

# CLI call $1 is the last one and got exactly the marker and $2 (stdin: $3).
_h_call() {
  t_spy_calls; t_eq $REPLY $1 "number of CLI invocations"
  t_spy_argc $1; t_eq $REPLY 2 "argc"
  t_spy_arg $1 1; t_eq "$REPLY" '|>' "marker argument"
  t_spy_arg $1 2; t_eq "$REPLY" "$2" "expression byte exact"
  t_eq "$(<$T/spy/$1.stdin)" "${3-abc}" "stdin"
}

# Another session on the same home, history file and spy records.
_h_again() { t_exit; rm -f $T/ctl/*; t_session "$@" }

# Back to the new line (Ctrl+U alone would edit the recalled entry), empty.
_h_clear() { t_type $'\e>\C-U' }

_h_low() { REPLY="$1| '$T/bin/spy' '|>' ${(qq)2}" }     # producer expression

_h_replay() {  # command... : each runs the previous expipe entry again
  _h_sentinel
  t_session
  t_run 'printf abc |> String.upcase'
  _h_call 1 String.upcase
  t_run "$1"
  _h_call 2 String.upcase
  _h_sentinel_check
  t_exit
  t_history_file
  _h_low 'printf abc ' String.upcase
  t_eq "$reply[1]" "$REPLY" "history file holds the CLI pipeline"
  t_eq "${(F)${(M)reply:#*\|\>*}:#*| * \'\|\>\' \'*\'}" '' "no raw operator in history"
}
test_H6_replay_r()          { _h_replay 'r' }
test_H6_replay_fc_s()       { _h_replay 'fc -s' }
test_H6_replay_fc_e_dash()  { _h_replay 'fc -e -' }
test_H6_replay_fc_editor()  { _h_replay 'fc -e true' }
test_H6_replay_bang_bang()  { _h_replay '!!' }

test_H6_replay_after_unload() {
  _h_sentinel
  t_session
  t_run 'printf abc |> String.upcase'
  t_run 'expipe-zsh unload'
  t_type $'\e[A\e[A'
  _h_low 'printf abc ' String.upcase; t_expect_buffer "$REPLY"
  t_run ''
  _h_call 2 String.upcase
  _h_sentinel_check
}

test_H6_replay_in_plain_shell() {
  _h_sentinel
  t_session
  t_run 'printf abc |> String.upcase'
  _h_again -n
  t_type $'\e[A'
  _h_low 'printf abc ' String.upcase; t_expect_buffer "$REPLY"
  t_run ''
  _h_call 2 String.upcase
  _h_sentinel_check
}

test_H6_replay_without_cli() {
  _h_sentinel; t_install_spy; ln -s spy $T/bin/expipe
  t_session -b - -p "$T/stub:$T/bin:/usr/bin:/bin"
  t_run 'printf abc |> String.upcase'
  _h_call 1 String.upcase
  t_run 'rm $T/bin/expipe; rehash'
  t_run 'r printf'
  t_visible 'command not found: expipe'
  t_last_status; [[ $REPLY == 127\|* ]] || t_fail "status: $REPLY"
  t_spy_calls; t_eq $REPLY 1 "nothing ran"
  _h_sentinel_check
  t_exit; t_history_file
  t_eq "$reply[1]" "printf abc | expipe '|>' 'String.upcase'" "history holds the bare word"
}

# Every accepted line comes back byte for byte, once, in the same session and
# from the history file in a later one; recall never runs anything.
typeset -ga _h_lines=(
  "printf abc |> String.upcase()"
  "printf abc |> f('it', \"x\")"
  "printf abc |> f(\"it's ''quoted'' '\\''\")"
  "printf abc |>   f()"
  "printf abc |>"$'\t'"f()"
  "printf abc"$'\t'"|>"$'\t '"f()  "
  "printf abc |>  f() "$'\t'
  "printf abc   |> f()   "
  "printf abc |> a | b |> c \"x |> y\" '|>' 'z'"
  "printf abc | cat |> f('|>') | expipe '|>' 'g'"
  "printf abc |> \"a\\\\b\\n\" \\"
  "printf abc |> x != !y && !! !-1 ^a^b"
  "printf abc |> \"\$USER \${HOME} \$(id) \`id\`\""
  "printf 'äöü €' |> String.replace(\"ä\", \"äöü €\")"
  "printf '%s' 'a |> b' \"\$(printf 'x |> y')\" |> f() # c"
  "FOO=1 noglob printf abc 2>&1 |> '"
)
_h_type() { local tab=$'\t' q=$'\C-V\t'; t_type "${1//$tab/$q}" }
_h_recall_all() {  # Up from the newest to the oldest line
  local l calls; t_spy_calls; calls=$REPLY
  for l in "${(@Oa)_h_lines}"; do
    t_type $'\e[A'; t_expect_buffer "$l" $#l
  done
  t_type $'\e[B'; t_expect_buffer "$_h_lines[2]"
  t_type $'\e[A'; t_expect_buffer "$_h_lines[1]"
  _h_clear
  t_spy_calls; t_eq $REPLY $calls "recall runs nothing"
}
_h_fidelity() {  # t_session options
  t_session -r 'setopt banghist' "$@"
  local l; local -i n=0
  for l in $_h_lines; do
    _h_type "$l"; t_run ''
    (( ++n )); t_spy_calls; t_eq $REPLY $n "one invocation: ${(qqqq)l}"
    t_type $'\e[A'; t_expect_buffer "$l" $#l; _h_clear
  done
  _h_recall_all
  _h_again -r 'setopt banghist' "$@"
  _h_recall_all
}
test_H6_recall_fidelity()          { _h_fidelity }
test_H6_recall_fidelity_options()  { _h_fidelity -r 'setopt rcquotes interactivecomments ksharrays cshjunkiequotes' }
test_H6_recall_fidelity_bare_word() {
  t_tmp; t_install_spy; ln -s spy $T/bin/expipe
  _h_fidelity -b - -p "$T/stub:$T/bin:/usr/bin:/bin"
  t_exit; t_history_file
  t_eq "$reply[1]" "printf abc | expipe '|>' 'String.upcase()'" "bare word"
}

test_H6_recall_edit_run() {
  t_session
  t_run 'printf abc |> f()'
  t_type $'\e[A |> g()'
  t_run ''
  _h_call 2 'f() |> g()'
  t_type $'\e[A'; t_expect_buffer 'printf abc |> f() |> g()'
  t_type $'\e[A'; t_expect_buffer 'printf abc |> f()'
  # An edited entry keeps the edit while moving around.
  t_type 'X\e'; t_type $'\C-H\C-H'
  t_type $'\e[B\e[A'; t_expect_buffer 'printf abc |> f()X'
  t_type $'\C-U'
  t_exit; t_history_file
  local a b; _h_low 'printf abc ' 'f()'; a=$REPLY; _h_low 'printf abc ' 'f() |> g()'; b=$REPLY
  t_eq "${(F)reply}" "$a"$'\n'"$b" "history file"
}

# Undo returns to the line before the recall and never runs into a loop.
test_H6_recall_undo() {
  t_session
  t_run 'printf abc |> f()'
  t_type $'typed\e[A'; t_expect_buffer 'printf abc |> f()'
  t_type 'X'; t_type $'\C-_'; t_expect_buffer 'printf abc |> f()'
  local -i n
  for n in {1..4}; do
    t_type $'\C-_'; t_buffer; [[ $T_BUF == typed ]] && break
  done
  t_eq "$T_BUF" typed "undo reaches the new line"
  t_type $'\C-U\e[A'; t_expect_buffer 'printf abc |> f()'
}

# Commands that were not written by the plugin, and text on the new line.
test_H6_recall_leaves_other_lines_alone() {
  t_session -r 'setopt interactivecomments'
  local spy="'$T/bin/spy'" l
  local -a lines=(
    "printf abc | $spy 'x'"
    "printf abc | $spy -- 'x'"
    "printf abc | $spy '|>' \"x\""
    "printf abc | $spy '|>' x"
    "printf abc | $spy \"|>\" 'x'"
    "printf abc |  $spy '|>' 'x'"
    "printf abc | $T/bin/spy '|>' 'x'"
    "printf abc | $spy '|>' ''"
    "true && printf abc | $spy '|>' 'x'"
    "printf abc | $spy '|>' 'x' | cat -u"
    "echo \"| $spy '|>' 'x'\""
    "echo # | $spy '|>' 'x'"
  )
  for l in $lines; do
    t_run "$l"
    t_type $'\e[A'; t_expect_buffer "$l"; _h_clear
  done
  # Typed, pasted, and revisited on the new line.
  l="printf abc | $spy '|>' 'x'"
  t_type "$l"; t_expect_buffer "$l"
  t_type $'\e[A\e[B'; t_expect_buffer "$l"
  t_type $'\C-U'
  t_type $'\e[200~'"$l"$'\e[201~'; t_settle; t_expect_buffer "$l"
  t_spy_calls; local n=$REPLY
  t_run ''
  _h_call $(( n + 1 )) x
}

# Recall shows the typed line only for an entry that this shell's plugin would
# write now. Any other `... | WORD '|>' '...'` stays as stored, in the buffer
# and in what Enter runs. The recording program notes the name it was called
# by, its arguments and its input, so that it can stand for a CLI or for an
# unrelated command.
_h_tool() {  # path...
  local f
  [[ -n $T ]] || t_tmp
  t_install_spy
  for f in "$@"; do
    mkdir -p ${f:h}
    print -r -- '#!/bin/sh
{ printf "<%s>" "$0" "$@"; cat; echo; } >> "$SPY_DIR/tool"' > $f
    chmod +x $f
  done
}
# The recording program ran $1 times, last as $2 with '|>' and $3 (input abc).
_h_tool_ran() {
  local -a l; [[ -f $T/spy/tool ]] && l=("${(@f)$(<$T/spy/tool)}")
  t_eq $#l $1 "runs of the recording program"
  t_eq "$l[-1]" "<$2><|>><$3>abc" "program, arguments and input"
}
# Up shows $1; Enter runs the command $2, which is stored again as it is.
_h_up_run() {
  t_type $'\e[A'; t_expect_buffer "$1" $#1
  t_run ''
  t_exec_lines; t_eq "$reply[-1]" "$2" "executed command"
}
_h_quoted() { REPLY="printf abc | ${(qq)1} '|>' ${(qq)2}" }     # program expression

test_H6_recall_only_own_cli_quoted_builtin() {
  t_session
  local l="printf abc | 'printf' '|>' 'String.upcase()'"
  t_run "$l"
  T_OUT=
  _h_up_run "$l" "$l"
  t_visible $'\n|>'                      # the output of the second printf
  t_spy_calls; t_eq $REPLY 0 "the CLI did not run"
  t_exit; t_history_file; t_eq "${(F)reply}" "$l"$'\n'"$l" "history"
}

test_H6_recall_only_own_cli_unrelated_programs() {
  t_tmp
  local abs="$T/work/tool" odd="$T/work/it's a tool" p l
  _h_tool $abs $odd
  t_session
  local -i n=0
  for p in $abs ./tool $odd "./it's a tool"; do
    _h_quoted "$p" 'f("it'\''s")'; l=$REPLY
    t_run "$l"; _h_tool_ran $(( ++n )) "$p" 'f("it'\''s")'
    _h_up_run "$l" "$l"; _h_tool_ran $(( ++n )) "$p" 'f("it'\''s")'
    # Edited inside the last argument.
    t_type $'\e[A\C-H X\''; t_expect_buffer "${l%?} X'"
    t_run ''; _h_tool_ran $(( ++n )) "$p" 'f("it'\''s") X'
  done
  t_spy_calls; t_eq $REPLY 0 "the CLI did not run"
}

test_H6_recall_only_own_cli_unrelated_every_path() {
  t_tmp; _h_tool $T/work/tool
  t_session -r 'bindkey "^Xs" history-search-backward "^Xb" history-beginning-search-backward' \
    -a 'bindkey -M viins "^O" accept-line-and-down-history'
  local l; _h_quoted ./tool 'f()'; l=$REPLY
  t_run 'echo x'; t_run "$l"; t_run 'echo y'
  t_type $'printf\C-Xs'; t_expect_buffer "$l"; _h_clear
  t_type $'printf\C-Xb'; t_expect_buffer "$l" 6; _h_clear
  t_type $'\C-Rtool'; t_settle 0.2
  t_type $'\C-E'; t_expect_buffer "$l" $#l; _h_clear
  t_run $'\C-Rtool'; _h_tool_ran 2 ./tool 'f()'
  t_run 'bindkey -v'
  t_type $'\e'; t_settle 0.6
  t_type kk; t_expect_buffer "$l" $(( $#l - 1 ))
  t_type kkk; t_expect_buffer 'echo x'
  # Ctrl+O runs `echo x`; the next line starts with the entry after it.
  t_ready_count; local -i n=$REPLY
  t_type $'i\C-O'; t_wait_ready $(( n + 1 ))
  t_expect_buffer "$l"
  t_run ''; _h_tool_ran 3 ./tool 'f()'
  t_spy_calls; t_eq $REPLY 0 "the CLI did not run"
}

# The bare word is shown as typed only while the plugin would write it.
test_H6_recall_only_own_cli_bare_word() {
  t_tmp; _h_tool $T/bin/expipe $T/bin/other
  t_session -b - -p "$T/stub:$T/bin:/usr/bin:/bin"
  local typed='printf abc |> f()' l="printf abc | expipe '|>' 'f()'" def undef up=$'\e[A\e[A'
  t_run "$typed"
  _h_up_run "$typed" "$l"; _h_tool_ran 2 $T/bin/expipe 'f()'
  # Typed by hand: the same command.
  t_run "$l"; _h_up_run "$typed" "$l"; _h_tool_ran 4 $T/bin/expipe 'f()'
  for def undef in 'expipe() { other "$@" }' "unfunction 'expipe'" \
                   'alias expipe=other' "unalias 'expipe'" \
                   "EXPIPE_BIN=$T/bin/other" 'unset EXPIPE_BIN'; do
    t_run "$def"
    t_type "$up"; t_expect_buffer "$l" $#l; _h_clear; up+=$'\e[A'
    t_run "$undef"
    t_type "$up"; t_expect_buffer "$typed" $#typed; _h_clear; up+=$'\e[A'
  done
  # The shadowing function runs, as in the stored command.
  t_run 'expipe() { other "$@" }'
  t_type "$up"; t_run ''; _h_tool_ran 5 $T/bin/other 'f()'
  t_type $'\e[A'; t_expect_buffer "$l"
}

test_H6_recall_only_own_cli_configured() {
  t_tmp
  local d="$T/my 'own' tools" typed='printf abc |> f()' b p l
  _h_tool $T/bin/my-elixir "$d/it's mine" $T/work/rel
  t_session -b - -p "$T/stub:$T/bin:/usr/bin:/bin"
  local -i n=0
  # A path, a command name, a path with spaces and quotes, a relative path.
  for b p in $T/bin/my-elixir $T/bin/my-elixir  my-elixir $T/bin/my-elixir \
             "$d/it's mine" "$d/it's mine"  ./rel $T/work/rel; do
    t_run "EXPIPE_BIN=${(qq)b}"
    _h_quoted "$p" 'f()'; l=$REPLY
    t_run "$typed"; _h_tool_ran $(( ++n )) "$p" 'f()'
    _h_up_run "$typed" "$l"; _h_tool_ran $(( ++n )) "$p" 'f()'
    # Edited after recall.
    t_type $'\e[A |> g()'; t_run ''; _h_tool_ran $(( ++n )) "$p" 'f() |> g()'
    t_type $'\e[A'; t_expect_buffer "$typed |> g()"; _h_clear
  done
  # The file is gone: Enter could not write this entry.
  t_run 'mv rel gone'
  t_type $'\e[A\e[A'; t_expect_buffer "${l%?} |> g()'"; _h_clear
  t_run 'mv gone rel'
  t_type $'\e[A\e[A\e[A'; t_expect_buffer "$typed |> g()"
}

# The plugin never writes a word with a single space before a non-blank.
test_H6_recall_only_own_cli_exact_text() {
  t_session
  _h_low 'printf abc ' ' f()'; local l=$REPLY
  t_run "$l"; _h_up_run "$l" "$l"
  _h_call 2 ' f()'
}

# Sessions one after the other on the same history file.
test_H6_recall_only_own_cli_across_sessions() {
  t_tmp; _h_tool $T/bin/expipe "$T/opt/other cli"
  local other="$T/opt/other cli" path_="$T/stub:$T/bin:/usr/bin:/bin"
  local bare="printf abc | expipe '|>' 'a()'" quoted
  _h_quoted $other 'b()'; quoted=$REPLY
  t_session -b - -p $path_
  t_run 'printf abc |> a()'
  # Written with the default CLI, recalled with another EXPIPE_BIN.
  _h_again -b $other -p $path_
  _h_up_run "$bare" "$bare"; _h_tool_ran 2 $T/bin/expipe 'a()'
  t_run 'printf abc |> b()'
  # The same configured CLI in the next session.
  _h_again -b $other -p $path_
  _h_up_run 'printf abc |> b()' "$quoted"; _h_tool_ran 4 $other 'b()'
  # And with the default CLI.
  _h_again -b - -p $path_
  _h_up_run "$quoted" "$quoted"; _h_tool_ran 5 $other 'b()'
  t_run 'printf abc |> a()'
  _h_again -b - -p $path_
  _h_up_run 'printf abc |> a()' "$bare"; _h_tool_ran 7 $T/bin/expipe 'a()'
}

# The CLI next to the plugin, then the plugin loaded from another place.
test_H6_recall_only_own_cli_after_reinstall() {
  t_tmp; _h_tool $T/one/bin/expipe $T/two/bin/expipe
  cp $T_PLUGIN $T/one; cp $T_PLUGIN $T/two
  local T_PLUGIN=$T/one/expipe.plugin.zsh typed='printf abc |> f()' l
  _h_quoted $T/one/bin/expipe 'f()'; l=$REPLY
  t_session -b -
  t_run "$typed"; _h_up_run "$typed" "$l"
  T_PLUGIN=$T/two/expipe.plugin.zsh
  _h_again -b -
  _h_up_run "$l" "$l"; _h_tool_ran 3 $T/one/bin/expipe 'f()'
  t_run "$typed"; _h_tool_ran 4 $T/two/bin/expipe 'f()'
  t_type $'\e[A'; t_expect_buffer "$typed"
}

# Two sessions at the same time, on the history file of the first one.
typeset -gA _h_other
_h_switch() {  # exchange the current session and the other one
  local v x
  for v in T T_FD T_OUT T_NAME T_DUMPS; do
    x=${(P)v}; typeset -g $v="$_h_other[$v]"; _h_other[$v]=$x
  done
}
_h_shared() {  # history option, then: import command
  local opt=$1 import=$2
  t_tmp; _h_tool $T/bin/expipe $T/opt/other
  local first=$T path_="$T/stub:$T/bin:/usr/bin:/bin"
  local bare="printf abc | expipe '|>' 'a()'" quoted
  _h_quoted $T/opt/other 'b()'; quoted=$REPLY
  t_session -b - -p $path_ -r "setopt $opt"
  _h_other=(T '' T_FD '' T_OUT '' T_NAME expipe_t2 T_DUMPS 0)
  _h_switch
  t_session -b $first/opt/other -p $path_ -r "setopt $opt; HISTFILE=${(qq)first}/home/.zsh_history"
  _h_switch; t_run 'printf abc |> a()'
  _h_switch; t_run "$import"
  t_type $'\e[A'; t_expect_buffer "$bare" $#bare; _h_clear
  t_run 'printf abc |> b()'; t_type $'\e[A'; t_expect_buffer 'printf abc |> b()'; _h_clear
  _h_switch; t_run "$import"
  t_type $'\e[A'; t_expect_buffer "$quoted" $#quoted
  t_run ''; _h_tool_ran 2 $T/opt/other 'b()'
  # The other session gets the CLI of this one: now the entry is its own.
  _h_switch; t_run 'unset EXPIPE_BIN'
  _h_switch; t_run 'printf abc |> c()'
  _h_switch; t_run "$import"
  t_type $'\e[A'; t_expect_buffer 'printf abc |> c()'
  t_exit; _h_switch; t_exit
}
test_H6_recall_only_own_cli_share_history()      { _h_shared sharehistory '' }
test_H6_recall_only_own_cli_inc_append_history() { _h_shared incappendhistory ' fc -RI' }

test_H6_recall_every_path() {
  t_session -r 'bindkey "^Xs" history-search-backward "^Xb" history-beginning-search-backward "^Xf" history-beginning-search-forward' \
    -r 'autoload -Uz up-line-or-beginning-search; zle -N up-line-or-beginning-search; bindkey "^Xu" up-line-or-beginning-search'
  local a='printf one |> String.upcase()' b='printf two |> String.trim()'
  t_run "$a"; t_run "$b"; t_run 'echo x'
  local up down
  for up down in $'\e[A' $'\e[B' $'\C-P' $'\C-N'; do
    t_type "$up$up"; t_expect_buffer "$b" $#b
    t_type "$up"; t_expect_buffer "$a" $#a
    t_type "$down"; t_expect_buffer "$b" $#b
    _h_clear
  done
  t_type $'printf\C-Xs'; t_expect_buffer "$b"
  t_type $'\C-Xs'; t_expect_buffer "$a"; _h_clear
  # The prefix search keeps its cursor, so that it can be repeated.
  t_type $'printf\C-Xb'; t_expect_buffer "$b" 6
  t_type $'\C-Xb'; t_expect_buffer "$a" 6
  t_type $'\C-Xf'; t_expect_buffer "$b" 6; _h_clear
  t_type $'printf\C-Xu'; t_expect_buffer "$b" $#b
  _h_clear
  t_type $'printf\C-Xu\C-Xu'; t_expect_buffer "$a" $#a; _h_clear
  t_type $'\e<'; t_expect_buffer "$a" $#a; _h_clear
  # Incremental search; the cursor stays on the match.
  t_type $'\C-Rone'; t_settle 0.2
  t_type $'\C-E'; t_expect_buffer "$a" $#a; _h_clear
  t_type $'\C-Rupcase'; t_settle 0.2
  t_type $'\C-F\C-B'; t_expect_buffer "$a" ${#a%upcase*}; _h_clear
  # Moving on, back and past the last match during the search.
  t_type $'\C-Rprintf\C-R\C-H\C-Rzzz\C-H\C-H\C-H'; t_settle 0.2
  t_type $'\C-E'; t_expect_buffer "$a"; _h_clear
  t_spy_calls; t_eq $REPLY 2 "recall runs nothing"
  # Enter accepts the match at once; so does Up and Enter sent together.
  t_run $'\C-Rtwo'; _h_call 3 'String.trim()' two
  t_run $'\e[A'; _h_call 4 'String.trim()' two
  # Ctrl+C during the search, then Up.
  t_type $'\C-Rone'; t_settle 0.2; t_type $'\C-C'; t_settle 0.2
  t_type $'\e[A'; t_expect_buffer "$b"; t_type $'\C-U'
}

test_H6_recall_vi_and_next_line() {
  t_session -a 'bindkey -v; bindkey -M viins "^O" accept-line-and-down-history'
  local a='printf one |> String.upcase()' b='printf two |> String.trim()'
  t_run 'echo x'; t_run "$a"; t_run "$b"
  t_type $'\e'; t_settle 0.6
  t_type k; t_expect_buffer "$b" $(( $#b - 1 ))
  t_type k; t_expect_buffer "$a" $(( $#a - 1 ))
  t_type j; t_expect_buffer "$b" $(( $#b - 1 ))
  t_type $'/one\r'; t_settle 0.2; t_expect_buffer "$a"
  # Ctrl+O runs `echo x`; the next line starts with the entry after it.
  t_type $'i\e[A'; t_expect_buffer 'echo x'
  t_ready_count; local -i n=$REPLY
  t_type $'\C-O'; t_wait_ready $(( n + 1 ))
  t_expect_buffer "$a"
  t_spy_calls; t_eq $REPLY 2 "recall runs nothing"
}

# Zsh keeps an entry vetoed with status 1 in memory until the next command.
test_H6_recall_lingering_entry() {
  t_session -r 'zshaddhistory() { [[ $1 != *SENSITIVE_MARKER* ]] }'
  t_run 'printf SENSITIVE_MARKER |> f()'
  t_type $'\e[A'; t_expect_buffer 'printf SENSITIVE_MARKER |> f()'
  t_run ''
  t_run 'echo x'
  t_type $'\e[A\e[A'; t_expect_buffer 'echo x'
}

# A search widget sets the cursor from the length of the stored text, which
# is longer than the line shown.
test_H6_recall_cursor_beyond_shown_line() {
  t_session -r 'bindkey "^Xb" history-beginning-search-backward'
  t_run 'printf abc |> f()'
  _h_low 'printf abc ' 'f()'
  t_type "${REPLY%?}"$'\C-Xb'; t_expect_buffer 'printf abc |> f()' 17
  t_run ''; _h_call 2 'f()'
}

# On a continuation line the stored command is valid and stays as it is.
test_H6_recall_on_continuation_line() {
  t_session
  t_run 'printf abc |> f()'
  t_run 'true &&'
  t_type $'\e[A'; _h_low 'printf abc ' 'f()'; t_expect_buffer "$REPLY"
  t_run ''
  _h_call 2 'f()'
}

# Widgets that recall and accept in one go, also past the plugin's accept-line.
test_H6_replay_widgets() {
  _h_sentinel
  t_session -r '_t_a() { zle up-history; zle accept-line }; _t_b() { zle .up-history; zle .accept-line }; zle -N _t_a; zle -N _t_b; bindkey "^Xa" _t_a "^Xb" _t_b'
  t_run 'printf abc |> String.upcase'
  t_ready_count; local -i n=$REPLY
  t_type $'\C-Xa'; t_wait_ready $(( n + 1 )); _h_call 2 String.upcase
  t_type $'\C-Xb'; t_wait_ready $(( n + 2 )); _h_call 3 String.upcase
  t_type $'\e[A'; t_expect_buffer 'printf abc |> String.upcase'
  t_type $'\C-Xb'; t_wait_ready $(( n + 3 ))
  _h_sentinel_check
}

# The same for an event that expands to a raw entry: shown expanded, as on
# Enter, and not run. An event in the producer of a valid line counts, too.
test_H6_direct_accept_of_legacy_entry() {
  _h_sentinel
  print -r -- 'true && counting-producer |> String.upcase' > $T/home/.zsh_history
  t_session -p "$T/stub:$T/bin:/usr/bin:/bin" \
    -r '_t_up() { zle .up-history; zle .accept-line }; zle -N _t_up; bindkey "^Xb" _t_up' -r $_t_direct_rc
  local raw='true && counting-producer |> String.upcase'
  local list="expipe: lists, jobs, heredocs and compound commands are not supported before |>; use: ... | expipe '...'"
  local shown='expipe: history expanded; press Enter to run'
  t_ready_count; local -i n=$REPLY
  t_type $'\C-Xb'; t_wait_ready $(( n + 1 ))
  t_expect_buffer "$raw"; t_visible "$list"
  _t_direct_cancel
  _t_direct '!!' "$shown" "$raw"; _t_direct_cancel
  _t_direct '!true |> String.length()' "$shown" "$raw |> String.length()"; _t_direct_cancel
  t_spy_calls; t_eq $REPLY 0 "no invocation"
  _h_sentinel_check
  # Events without a raw entry run as in stock Zsh.
  t_ready_count; n=$REPLY
  t_type $'print one\C-Xd'; t_wait_ready $(( n + 1 ))
  t_type $'!! two\C-Xd'; t_wait_ready $(( n + 2 ))
  t_exec_lines; t_eq "${(F)reply}" $'print one\nprint one two' "executed commands"
  t_exit
  t_history_file; t_eq "${(F)reply}" "$raw"$'\nprint one\nprint one two' "history"
}

test_H6_hooks_of_others_kept() {
  t_session -r '_t_ls() { print -r -- "$BUFFER" >> $T/ctl/ls }; zle -N zle-history-line-set _t_ls'
  t_run 'printf abc |> f()'
  t_type $'\e[A'; t_expect_buffer 'printf abc |> f()'; t_type $'\C-U'
  t_run 'expipe-zsh unload'
  t_type $'\e[A\e[A'; _h_low 'printf abc ' 'f()'; t_expect_buffer "$REPLY"
  t_eq "$(<$T/ctl/ls)" "$REPLY"$'\nexpipe-zsh unload\n'"$REPLY" "the user's hook saw every entry"
}

# History policy: the same steps with the plugin and in a stock shell where
# the equivalent command is typed. In-memory list, history file (while the
# shell runs and at the end) and hook calls must be identical.
_h_policy_run() {  # line-prefix t_session options...
  local p=$1 l; shift
  T=; t_tmp
  local -a lines entries
  if [[ $p == plugin ]]; then
    lines=('printf SENSITIVE_MARKER |> String.trim()' ' printf SPACE |> String.trim()' 'printf ok |> String.trim()')
  else
    lines=("printf SENSITIVE_MARKER | '$T/bin/spy' '|>' 'String.trim()'"
           " printf SPACE | '$T/bin/spy' '|>' 'String.trim()'"
           "printf ok | '$T/bin/spy' '|>' 'String.trim()'")
    set -- -n "$@"
  fi
  t_session -r 'snap() { fc -ln 1 > $T/ctl/mem.$1; cat ${HISTFILE:-/dev/null} > $T/ctl/file.$1 2>/dev/null; true }' "$@"
  t_run 'echo first'
  t_run "$lines[1]"; t_run 'snap 1'
  t_run "$lines[1]"; t_run "$lines[1]"; t_run 'snap 2'
  t_run "$lines[2]"; t_run 'snap 3'
  t_run "$lines[3]"; t_run 'echo first'; t_run "$lines[3]"; t_run 'snap 4'
  t_spy_calls; t_eq $REPLY 6 "every line ran"
  t_exit
  cat $T/home/.zsh_history > $T/ctl/file.end 2>/dev/null
  local f; reply=()
  for f in mem.{1..4} file.{1..4} file.end hook; do
    l=; [[ -f $T/ctl/$f ]] && l=$(<$T/ctl/$f)
    l=${l//$T/TMP}
    entries=("${(@f)l}")                 # without the timestamps
    entries=("${(@)entries#: [0-9]##:[0-9]##;}")
    reply+=("$f:"$'\n'"${(F)entries}")
  done
}
_h_policy() {  # t_session options...
  setopt localoptions extendedglob
  local -a stock
  local -i i
  _h_policy_run stock "$@"; stock=("${(@)reply}")
  _h_policy_run plugin "$@"
  for i in {1..$#stock}; do t_eq "$reply[i]" "$stock[i]" "same as a stock shell ($*)"; done
  _h_all=${(F)reply} _h_file=$reply[9] _h_hook=$reply[10]
}
typeset -g _h_all _h_file _h_hook

test_H4_policy_defaults() {
  _h_policy
  [[ $_h_file == *"printf SENSITIVE_MARKER | 'TMP/bin/spy' '|>' 'String.trim()'"* ]] || t_fail "not recorded: $_h_file"
}

# Hooks of others veto expipe lines like any other line, wherever they were
# registered; each is called once per line, with the text that is stored.
_h_veto() {  # -r|-a status
  _h_policy $1 "autoload -Uz add-zsh-hook; _t_veto() { print -rn -- \"\$1\" >> \$T/ctl/hook; [[ \$1 != *SENSITIVE_MARKER* ]] || return $2 }; add-zsh-hook zshaddhistory _t_veto"
  [[ $_h_file == *SENSITIVE_MARKER* ]] && t_fail "vetoed line persisted: $_h_file"
  [[ $_h_file == *"printf ok | "* ]] || t_fail "other lines are missing: $_h_file"
  local -a calls=(${(M)${(f)_h_hook}:#*SENSITIVE_MARKER*})
  t_eq $#calls 3 "one hook call per submitted line"
  t_eq "$calls[1]" "printf SENSITIVE_MARKER | 'TMP/bin/spy' '|>' 'String.trim()'" "the hook gets the stored text"
  if [[ $2 == 2 ]]; then
    [[ $_h_all == *mem.2:*SENSITIVE_MARKER*file.1:* ]] || t_fail "status 2 keeps the line in memory"
  else
    [[ ${_h_all%%hook:*} != *SENSITIVE_MARKER* ]] || t_fail "status 1 drops the line"
  fi
}
test_H4_foreign_hook_before_returns_1() { _h_veto -r 1 }
test_H4_foreign_hook_after_returns_1()  { _h_veto -a 1 }
test_H4_foreign_hook_before_returns_2() { _h_veto -r 2 }
test_H4_foreign_hook_after_returns_2()  { _h_veto -a 2 }

test_H4_hist_ignore_space() {
  _h_policy -r 'setopt histignorespace'
  [[ $_h_all == *SPACE* ]] && t_fail "excluded line recorded: $_h_all"
  return 0
}
test_H4_hist_ignore_dups()     { _h_policy -r 'setopt histignoredups' }
test_H4_hist_ignore_all_dups() { _h_policy -r 'setopt histignorealldups' }
test_H4_hist_save_no_dups()    { _h_policy -r 'setopt histsavenodups histexpiredupsfirst' }
test_H4_hist_reduce_blanks()   { _h_policy -r 'setopt histreduceblanks' }
test_H4_hist_no_store()        { _h_policy -r 'setopt histnostore' }
test_H4_no_persistence() {
  _h_policy -r 'SAVEHIST=0'
  t_eq "$_h_file" $'file.end:\n' "nothing saved with SAVEHIST=0"
  _h_policy -r 'unset HISTFILE'
  t_eq "$_h_file" $'file.end:\n' "nothing saved without HISTFILE"
}
test_H4_inc_append_history() {
  _h_policy -r 'setopt incappendhistory'
  [[ $_h_all == *file.1:*SENSITIVE_MARKER*file.2:* ]] || t_fail "not written at once"
}
test_H4_share_history() {
  _h_policy -r 'setopt sharehistory'
  [[ $_h_all == *file.1:*SENSITIVE_MARKER*file.2:* ]] || t_fail "not written at once"
}

# The dispatcher of add-zle-hook-widget does not work under SH_GLOB. Without
# the hooks recall shows the stored command, which is safe to run.
test_H6_recall_off_with_sh_glob() {
  t_session -r 'setopt shglob'
  t_run 'printf abc |> f()'
  t_type $'\e[A'; _h_low 'printf abc ' 'f()'; t_expect_buffer "$REPLY"
  t_run ''; _h_call 2 'f()'
  t_screen; [[ $REPLY != *'No such widget'* ]] || t_fail "hook errors"
  t_run 'expipe-zsh unload'
  t_run 'echo x'
  t_screen; [[ $REPLY != *'No such widget'* ]] || t_fail "hook errors"
}

# Nothing but the history itself keeps a line: no variable, no other file.
_h_no_copy() {
  t_run 'typeset > $T/ctl/vars; functions >> $T/ctl/vars'
  ! grep -v 'zshaddhistory\|ZLE_LINE_ABORTED' $T/ctl/vars | grep 'SENSITIVE_MARKER' | grep 'printf\|expipe' || t_fail "a copy is kept in the shell: $1"
}
test_H4_no_copy_of_the_line() {
  local d end
  for d in command typed; do
    T=; t_session -e EXPIPE_DISPLAY=$d -r 'zshaddhistory() { [[ $1 != *SENSITIVE_MARKER* ]] }' -a 'bindkey "^Xp" expipe-history-search-backward; bindkey "^Xn" expipe-history-search-forward'
    # A search that finds nothing, or is left in different ways; and a line cancelled.
    for end in $'\r' $'\C-C' $'\C-U\r' $'\C-Xn\e>\C-U\r'; do
      t_ready_count; local -i n=$REPLY
      t_type 'printf SENSITIVE_MARKER |> f()'; t_type $'\C-Xp'; t_settle 0.1; t_type $end; t_wait_ready $(( n + 1 ))
      _h_no_copy "$d, a search ended with ${(V)end}"
    done
    t_run 'printf SENSITIVE_MARKER |> f()'
    t_run 'echo x'
    _h_no_copy "$d, Enter"
    [[ $d == command ]] || break
    t_exit
  done
  t_exit
  local -a hits=(${(f)"$(grep -rl SENSITIVE_MARKER $T --exclude-dir=spy --exclude-dir=ctl)"})
  t_eq "$hits" "$T/home/.zshrc" "files that hold the marker"
}

# Each of the two places that clear the text of a search does it alone: the next key, looked at
# before the line ends; and the prompt, looked at in a shell without the hook for the keys.
test_H4_search_text_is_cleared() {
  t_session -a 'bindkey "^Xp" expipe-history-search-backward
_m_vars() { print -r -- "$1 [$_expipe_found] [$_expipe_needle] [$_expipe_from]" >> vars }
_m_key() { _m_vars key }; zle -N _m_key; bindkey "^Xv" _m_key
_m_init() { [[ $_m_on != 1 ]] || _m_vars prompt }; autoload -Uz add-zle-hook-widget; add-zle-hook-widget line-init _m_init
functions[_m_search]=$functions[_expipe_search]; _expipe_search() { _m_search "$@"; _m_vars search }'
  t_run 'printf MARKER |> f()'; t_run 'print z'; t_run '_m_on=1'
  t_type 'MARKER'; t_type $'\C-Xp'; t_expect_buffer 'printf MARKER |> f()'
  t_type 'x'; t_type $'\C-Xv'; t_expect_buffer 'printf MARKER |> f()x'; t_cancel
  t_type $'MARKER\C-Xp'; t_expect_buffer 'printf MARKER |> f()'; t_cancel
  t_run '_m_on='
  t_file vars; local -a l=(${${(f)REPLY}[2,-1]})       # without the first prompt
  [[ $l[1] == 'search ['*MARKER*'] [MARKER] ['*']' && $l[4] == $l[1] ]] || t_fail "the search keeps nothing: $REPLY"
  t_eq "$l[2]" 'key [] [] []' "after another key"
  t_eq "$l[3]" 'prompt [] [] []' "at the next prompt"
  t_eq "$l[5]" 'prompt [] [] []' "at the prompt after Ctrl+C"
  # Something has replaced the hook that looks at the keys: then only the prompt is left.
  t_run '_m_none() { : }; zle -N zle-line-pre-redraw _m_none; rm vars; _m_on=1'
  t_type $'MARKER\C-Xp'; t_expect_buffer 'printf MARKER |> f()'; t_cancel; t_run '_m_on='
  t_file vars; l=(${(f)REPLY}); t_eq "$l[3]" 'prompt [] [] []' "at the prompt, without the redraw hook"
}

# Continuation lines.
test_H2_event_after_expipe_line() {
  _h_sentinel
  t_session
  t_run 'printf abc |> String.upcase'
  t_run 'true &&'
  t_run '!!'
  _h_call 2 String.upcase
  _h_sentinel_check
  t_exec_lines
  _h_low 'printf abc ' String.upcase; t_eq "$reply[-1]" "true && $REPLY" "executed command"
}

# Entries with a raw operator, as older versions stored them. Refused at the
# continuation prompt: nothing runs, the line stays, Ctrl+C gives a prompt.
_h_legacy() {  # history-line...
  _h_sentinel
  print -rl -- "$@" > $T/home/.zsh_history
  t_session -p "$T/stub:$T/bin:/usr/bin:/bin"
}
_h_cont_refused() {  # first-line second-line
  t_run "$1"
  T_OUT=
  t_type "$2"; t_enter_refused
  t_expect_buffer "$2" $#2
  t_visible 'expipe: |> works on a single line only; press Ctrl+C'
  t_type $'\C-O'; t_settle; t_expect_buffer "$2"
  t_visible 'expipe: press Enter to run a |> line'
  _h_sentinel_check                      # the producer would leave a file
  t_cancel
  t_spy_calls; t_eq $REPLY 0 "no CLI invocation"
}
_h_legacy_continuation() {  # history-file line
  _h_legacy "$1" "${1%%c*}: mid"
  _h_cont_refused 'true &&' '!-2'
  _h_cont_refused 'true &&' '!counting'
  _h_cont_refused '{' '!counting; }'
  _h_cont_refused "echo 'it" "' && !counting"      # the quote closes first
  _h_cont_refused 'echo "a' '" && !counting'
  _h_cont_refused 'x=$(' '!counting )'
  t_run 'echo next'; t_visible $'\nnext\n'
  _h_sentinel_check
  # Directly after the entry.
  t_exit; rm -f $T/ctl/*
  _h_legacy "$1"
  _h_cont_refused 'true &&' '!!'
  # At the primary prompt it is shown first, and Up shows it as it is.
  t_type '!-2'; t_enter_refused
  t_expect_buffer 'counting-producer |> String.upcase'
  t_visible 'history expanded'
  t_type $'\C-U\e[A\e[A'; t_expect_buffer 'counting-producer |> String.upcase'
  _h_sentinel_check
  t_run ''
  _h_call 1 String.upcase
  t_eq "$(<$T/work/String.upcase)" precious "sentinel"
  t_exit; t_history_file
  _h_low 'counting-producer ' String.upcase
  t_eq "${(F)reply}" "${1##*;}"$'\ntrue &&\n'"$REPLY" "the old entry is kept, the new one is safe"
}
test_H2_legacy_entry_plain_format()    { _h_legacy_continuation 'counting-producer |> String.upcase' }
test_H2_legacy_entry_extended_format() { _h_legacy_continuation ': 1700000000:0;counting-producer |> String.upcase' }

# A comment with an apostrophe does not open a quote.
test_H2_legacy_event_after_comment() {
  _h_legacy 'counting-producer |> String.upcase' ': mid'
  t_run 'setopt interactivecomments'
  _h_cont_refused "{ # it's" '!-3; }'
}

test_H2_legacy_event_no_bang_hist() {
  _h_legacy 'counting-producer |> String.upcase'
  t_run 'setopt nobanghist'
  t_run 'true &&'; t_run '!!'
  t_exec_lines; t_eq "$reply[-1]" 'true && !!' "!! is literal"
  t_visible 'command not found: !!'
  _h_sentinel_check
}

test_H2_continuations_like_stock() {
  local -a lines=(
    'echo one'  'true &&' '!!'
    'for i in a b; do' 'echo $i !#:0 >> o1' 'done'
    "echo 'a" "!!'"
    'echo "b' '!echo:0"'
    '{ echo c' '^a^b' '}'
    'cat <<EOF > o2' '!!:0 text' 'EOF'
    'true &&' 'echo !nosuchevent'
    'echo d \' 'e!'
    'echo done'
  )
  local l screen with
  t_session
  for l in $lines; t_run "$l"
  t_spy_calls; t_eq $REPLY 0 "no CLI invocation"
  t_screen; screen=$REPLY; t_exit; with=$T
  T=; t_tmp; t_session -n
  for l in $lines; t_run "$l"
  t_visible 'event not found'
  t_screen; t_eq "$screen" "$REPLY" "terminal output matches a plain shell"
  t_exit
  diff -r $with/work $T/work >&2 || t_fail "files differ from a plain shell"
  t_eq "$(<$with/ctl/exec)" "$(<$T/ctl/exec)" "executed commands match a plain shell"
  t_eq "$(<$with/ctl/status)" "$(<$T/ctl/status)" "statuses match a plain shell"
  t_eq "$(<$with/home/.zsh_history)" "$(<$T/home/.zsh_history)" "history matches a plain shell"
}
