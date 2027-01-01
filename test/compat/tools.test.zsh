# Plugin managers with deferred loading (K03), fzf (K04), Atuin (K05) and two plugins
# that search the history (K06). The programs are the real ones; only the terminal's
# answer to a question for the cursor position is imitated (c_tool in lib.zsh).

source ${${(%):-%x}:A:h}/lib.zsh

_c_stored() { REPLY="printf abc | '$T/bin/spy' '|>' 'String.upcase()'" }

# --- Plugin managers ---

# With `_all` the first prompt has no expipe yet; else it is there from the start.
_c_deferred_load() {  # configuration order
  c_session $1 $2 -a 'print -r -- ${+functions[expipe-zsh]} ${+functions[_zsh_autosuggest_start]} > $T/ctl/early'
  local early='1 0'; c_has '*_all' && early='0 0'
  t_eq "$(<$T/ctl/early)" "$early" "expipe and autosuggestions at the end of the startup file"
  t_run 'print -r -- ${+functions[expipe-zsh]} ${+functions[_zsh_autosuggest_start]} > late'
  t_file late; t_eq "$REPLY" $'1 1\n' "after the deferred loading"
  t_screen; [[ $REPLY != *expipe:* ]] || t_fail "expipe printed something"
}

# The startup file again, with everything that it defers.
_c_deferred_reload() {  # configuration order
  c_session $1 $2
  local -i n
  for n in 2 3; do
    t_run 'source $ZDOTDIR/.zshrc'
    _w_until $T_TIMEOUT "the deferred plugins are loaded again" _c_loads $n
    c_settle
    T_DUMPS=0; rm -f $T/ctl/dumps       # the startup file has set the counter back
    t_type 'printf abc§String.upcase()'; t_expect_buffer 'printf abc |> String.upcase()'
    t_run ''
    t_spy_calls; t_eq $REPLY $(( n - 1 )) "one call"
    c_settle; t_type $'\e[A'; t_expect_buffer 'printf abc |> String.upcase()'
    c_clear
  done
}
_c_loads() { _t_lines $T/ctl/deferred; (( REPLY >= $1 )) }

# --- fzf ---

_c_fzf_history() {  # configuration order [t_session option...]
  c_session "$@"
  local l='printf abc |> String.upcase()' s; _c_stored; s=$REPLY
  t_run "$l"; t_run 'print -r -- other'
  # fzf puts the stored command into the line. It runs once, and Up shows it as typed.
  t_type upcase; c_tool $'\C-R' "String.upcase()'"; c_tool_end $'\r'
  t_expect_buffer "$s"
  t_run ''; t_spy_calls; t_eq $REPLY 2 "an entry chosen in fzf runs once"
  t_spy_arg 2 2; t_eq "$REPLY" 'String.upcase()' "expression"
  c_settle; t_type $'\e[A'; t_expect_buffer "$l"
  c_clear
  # The line as typed finds the entry, because fzf looks for each word of it.
  t_type "$l"; c_tool $'\C-R' "'|>' 'String.upcase()'"; c_tool_end $'\r'
  t_expect_buffer "$s"
  c_clear
  # Esc leaves the line as it was, and Enter runs it. (Here, too, wait for the entry that
  # fzf finds: the count of 0 before that is not always drawn.)
  t_type 'printf abc |> f()'; c_tool $'\C-R' "'|>' 'String.upcase()'"; c_tool_end $'\e'
  t_expect_buffer 'printf abc |> f()'
  t_run ''; t_spy_calls; t_eq $REPLY 3 "the line that was kept"
  t_spy_arg 3 2; t_eq "$REPLY" 'f()' "its expression"
  t_run 'expipe-zsh unload'
  t_type upcase; c_tool $'\C-R' "String.upcase()'"; c_tool_end $'\r'
  t_expect_buffer "$s"
}

_c_fzf_files() {  # configuration order [t_session option...]
  c_session "$@"
  print -rn -- 'from the file' > $T/work/data.txt
  mkdir $T/work/sub
  # A file name in the producer: Ctrl+T, and ** with Tab.
  t_type 'cat '; c_tool $'\C-T' data.txt; t_type data; t_settle 0.3; c_tool_end $'\r'
  t_expect_buffer 'cat data.txt '
  t_type '§'; t_type 'f()'; t_expect_buffer 'cat data.txt |> f()'
  t_run ''; t_eq "$(<$T/spy/1.stdin)" 'from the file' "input, Ctrl+T"
  t_type 'cat dat**'; c_tool $'\t' data.txt; c_tool_end $'\r'
  t_expect_buffer 'cat data.txt '
  t_type '§'; t_type 'g()'; t_run ''
  t_eq "$(<$T/spy/2.stdin)" 'from the file' "input, ** and Tab"
  # Alt+C runs `cd` from a widget and brings the unfinished line back.
  t_type 'printf abc |> f()'; t_ready_count; local -i n=$REPLY
  c_tool $'\ec' sub; c_tool_end $'\r'; t_wait_ready $(( n + 1 )); c_settle
  t_expect_buffer 'printf abc |> f()'
  t_run ''; t_spy_calls; t_eq $REPLY 3 "one call after Alt+C"
  t_run 'print -r -- ${PWD:t} > $T/work/pwd'; t_file pwd; t_eq "$REPLY" $'sub\n' "directory"
}

# --- Atuin ---

# Atuin records the end of a command in the background.
_c_atuin_has() {  # text
  [[ -n "$(ATUIN_SESSION=test HOME=$T/home $C_ROOT/atuin/atuin search --cmd-only --search-mode full-text --exit 0 -- $1 2>/dev/null)" ]]
}

_c_atuin() {  # configuration order [t_session option...]
  c_session "$@"
  local l='printf abc |> String.upcase()' s; _c_stored; s=$REPLY
  local shown="'|>' 'String.upcase()'"
  local -i n
  t_run "$l"; t_run 'print -r -- other'
  _w_until $T_TIMEOUT "Atuin has the command" _c_atuin_has upcase
  # Tab: the stored command, to edit. Enter: it runs at once, one time.
  t_type upcase; c_tool $'\C-R' "$shown"; c_tool_end $'\t'
  t_expect_buffer "$s"
  t_run ''; t_spy_calls; t_eq $REPLY 2 "an entry chosen with Tab runs once"
  t_ready_count; n=$REPLY
  t_type upcase; c_tool $'\C-R' "$shown"; c_tool_end $'\r'; t_wait_ready $(( n + 1 )); c_settle
  t_spy_calls; t_eq $REPLY 3 "an entry chosen with Enter runs once"
  t_spy_arg 3 2; t_eq "$REPLY" 'String.upcase()' "expression"
  t_expect_buffer ''
  # A line as typed finds the entry; Esc leaves the line.
  t_type 'printf abc |> Str'; c_tool $'\C-R' "$shown"; c_tool_end $'\t'
  t_expect_buffer "$s"
  c_clear
  t_type 'printf abc |> f()'; c_tool $'\C-R' Search; c_tool_end $'\e'
  t_expect_buffer 'printf abc |> f()'
  t_run ''; t_spy_calls; t_eq $REPLY 4 "the line that was kept"
}

# Its default binding of Up opens the same search.
_c_atuin_up() {  # configuration order [t_session option...]
  c_session "$@"
  local s shown="'|>' 'String.upcase()'"; _c_stored; s=$REPLY
  t_run 'printf abc |> String.upcase()'
  _w_until $T_TIMEOUT "Atuin has the command" _c_atuin_has upcase
  c_tool $'\e[A' "$shown"; c_tool_end $'\t'
  t_expect_buffer "$s"
  t_run ''; t_spy_calls; t_eq $REPLY 2 "runs once"
  # Ctrl+P is still Zsh's own: there expipe shows the typed line.
  c_settle; t_type $'\C-P'; t_expect_buffer 'printf abc |> String.upcase()'
}

# Atuin puts its own strategy first; with the one of expipe set afterwards the
# suggestions are the lines as typed.
_c_atuin_suggest() {  # atuin|expipe
  local a=() s; [[ $1 == atuin ]] || a=(-a 'ZSH_AUTOSUGGEST_STRATEGY=(expipe history)')
  c_session as after -a "$C_ATUIN" $a
  _c_stored; s=$REPLY; [[ $1 == atuin ]] || s='printf abc |> String.upcase()'
  t_run 'printf abc |> String.upcase()'
  _w_until $T_TIMEOUT "Atuin has the command" _c_atuin_has upcase
  t_type 'printf a'; c_settle; c_wait_post "${s#printf a}"
  t_type $'\e[C'; t_expect_buffer "$s"
  t_run ''; t_spy_calls; t_eq $REPLY 2 "an accepted suggestion runs once"
  t_spy_arg 2 2; t_eq "$REPLY" 'String.upcase()' "expression"
}
test_K05_atuin_suggest_atuin() { _c_atuin_suggest atuin }
test_K05_atuin_suggest_expipe() { _c_atuin_suggest expipe }

# --- Plugins that search the history ---

_c_substring() {  # configuration order
  c_session $1 $2
  local s; _c_stored; s=$REPLY
  t_run 'printf abc |> String.upcase()'; t_run 'print -r -- other'
  # It compares and shows the stored command.
  t_type upcase; t_type $'\e[A'; c_settle; t_expect_buffer "$s"
  t_run ''; t_spy_calls; t_eq $REPLY 2 "a found entry runs once"
  t_type '|> Str'; t_type $'\e[A'; c_settle; t_expect_buffer '|> Str'
  c_clear
  t_type $'\e[A'; c_settle; t_expect_buffer 'printf abc |> String.upcase()'
}

# zsh-autocomplete has a menu of the history on Up: the second one goes to the older entry.
_c_menu() {  # configuration order
  c_session $1 $2
  t_run 'printf abc |> String.upcase()'; t_run 'print -r -- other'
  c_settle; t_type $'\e[A'; c_settle; t_type $'\e[A'; c_settle
  t_type $'\r'; c_settle       # closes the menu, also without expipe
  t_run ''; t_spy_calls; t_eq $REPLY 2 "an entry chosen in the menu runs once"
  t_spy_arg 2 2; t_eq "$REPLY" 'String.upcase()' "expression"
}

# Its Ctrl+R lists the history while you type; Down goes into the list, and Enter runs the
# entry at once, also without expipe.
_c_menu_search() {  # configuration order
  c_session $1 $2
  t_run 'printf abc |> String.upcase()'; t_run 'print -r -- other'; c_settle
  t_ready_count; local -i n=$REPLY
  t_type $'\C-R'; c_settle; t_type upcase; t_settle 1; t_type $'\e[B'; t_settle 1
  t_type $'\r'; t_wait_ready $(( n + 1 )); c_settle
  t_spy_calls; t_eq $REPLY 2 "an entry chosen after Ctrl+R runs once"
  t_spy_arg 2 2; t_eq "$REPLY" 'String.upcase()' "expression"
  t_expect_buffer ''
}

() {
  local c o t
  for o in before after; do
    for c in $C_MANAGERS $C_SEARCH; do
      [[ $c == atuin_up ]] || functions[test_K03_real_core_${c}__$o]="_c_core $c $o"
    done
    for c in $C_MANAGERS; do
      functions[test_K03_deferred_${c}__$o]="_c_deferred_load $c $o"
      functions[test_K03_deferred_reload_${c}__$o]="_c_deferred_reload $c $o"
      for t in hooks keys paste history search suggest suggest_typed display chosen_and_typed; do
        functions[test_K03_${t}_${c}__$o]="_c_$t $c $o"
      done
    done
    for c in fzf atuin hss zac; do
      for t in hooks keys paste history search display chosen_and_typed; do
        [[ $c == zac && $t == history ]] && continue     # its keys differ
        functions[test_K0${${${${c/fzf/4}/atuin/5}/hss/6}/zac/6}_${t}_${c}__$o]="_c_$t $c $o"
      done
    done
    functions[test_K04_fzf_history__$o]="_c_fzf_history fzf $o"
    functions[test_K04_fzf_files__$o]="_c_fzf_files fzf $o"
    functions[test_K05_atuin_search__$o]="_c_atuin atuin $o"
    functions[test_K05_atuin_up__$o]="_c_atuin_up atuin_up $o"
    functions[test_K06_substring_search__$o]="_c_substring hss $o"
    functions[test_K06_menu_zac__$o]="_c_menu zac $o"
    functions[test_K06_menu_search_zac__$o]="_c_menu_search zac $o"
  done
}
# The same with Oh My Zsh and both plugins; fzf and Atuin come last, as they ask for.
test_K04_fzf_history_omz_full() { _c_fzf_history omz_full after -a "$C_FZF" }
test_K04_fzf_files_omz_full()   { _c_fzf_files omz_full after -a "$C_FZF" }
test_K05_atuin_search_omz_full() { _c_atuin omz_full after -a "$C_ATUIN" }
test_K05_atuin_up_omz_full()     { _c_atuin_up omz_full after -a "$C_ATUIN_UP" }
