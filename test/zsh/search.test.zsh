# Searching the history for the line as it was typed (S): the two widgets that a user can
# bind, and the strategy for zsh-autosuggestions (called directly here; with the real
# plugin in test/compat). The cases are in docs/ACCEPTANCE.md.

typeset -g _s_keys='bindkey "^Xp" expipe-history-search-backward; bindkey "^Xn" expipe-history-search-forward'
# Press the key for `earlier` or `later`; no dump between two presses, it is a key, too.
_s_back() { local i; for i in {1..${1:-1}}; do t_type $'\C-Xp'; done }
_s_forth() { local i; for i in {1..${1:-1}}; do t_type $'\C-Xn'; done }

test_S01_search_as_typed() {
  t_session -a "$_s_keys"
  local -a lines=("printf one |> lines() |> f('it')" 'print -r -- "a |> b"' 'printf two |> lines()'
    "printf 'it'\\''s' |> g('x', \"y\")" 'print lines' 'printf two |> h()')
  local l; for l in $lines; do t_run "$l"; done
  t_spy_calls; local calls=$REPLY
  local needle want
  for needle want in '|> lines' "$lines[3]" ' |> lines() |> ' "$lines[1]" 'one |>' "$lines[1]" \
      "f('it')" "$lines[1]" "|> g('x', \"y\")" "$lines[4]" "'it'\\''s' |>" "$lines[4]" \
      'lines' "$lines[5]" 'a |> b' "$lines[2]" 'two |>' "$lines[6]"; do
    t_type "$needle"; _s_back; t_expect_buffer "$want" $#want
    t_type $'\e>\C-U'
  done
  # Again and again, there and back; at the end the line stays.
  t_type 'two |>'; _s_back 2; t_expect_buffer "$lines[3]"; t_type $'\e>\C-U'
  t_type 'two |>'; _s_back 5; t_expect_buffer "$lines[3]"
  t_visible 'expipe: no earlier line contains: two |>'
  t_type $'\e>\C-U'
  t_type 'two |>'; _s_back 2; _s_forth; t_expect_buffer "$lines[6]"; t_type $'\e>\C-U'
  t_type 'two |>'; _s_back 2; _s_forth 3; t_expect_buffer "$lines[6]"
  t_visible 'expipe: no later line contains: two |>'
  t_type $'\e>\C-U'
  # What is stored but not shown is not found; no match leaves the line.
  t_type "'|>' 'lines"; _s_back; t_expect_buffer "'|>' 'lines"; t_type $'\C-U'
  # Characters that mean something in a pattern.
  t_type '*[|> (?#'; _s_back; t_expect_buffer '*[|> (?#'; t_type $'\C-U'
  t_spy_calls; t_eq $REPLY $calls "searching runs nothing"
  # Edit a hit and run it; then run one as it is.
  t_type '|> lines'; _s_back; t_type ' |> k()'; t_run ''
  t_spy_arg $(( calls + 1 )) 2; t_eq "$REPLY" 'lines() |> k()' "edited hit"
  t_type 'one |>'; _s_back; t_run ''
  t_spy_arg $(( calls + 2 )) 2; t_eq "$REPLY" "lines() |> f('it')" "hit"
  t_spy_calls; t_eq $REPLY $(( calls + 2 )) "one call each"
}

# Another key in between begins a new search, with the line that is there.
test_S01_new_text() {
  t_session -a "$_s_keys"
  t_run 'printf abc |> f()'; t_run 'printf abc |> f() |> g()'; t_run 'printf x |> f()'
  t_type 'abc |>'; _s_back 2; t_expect_buffer 'printf abc |> f()'
  _s_forth; t_expect_buffer 'printf abc |> f() |> g()'
  t_type $'\e>\C-U'; _s_back; t_expect_buffer 'printf x |> f()'       # empty: any line
  t_type $'\e>\C-U'
  # Not on a continuation line.
  t_type $'true &&\r'; t_settle; t_type 'abc |>'; _s_back; t_expect_buffer 'abc |>'
  t_cancel
  t_spy_calls; t_eq $REPLY 3 "nothing ran"
}

test_S01_vi_and_odd_options() {
  t_session -r 'setopt ksharrays shwordsplit nounset rcquotes interactivecomments; bindkey -v' \
    -a 'bindkey -M vicmd K expipe-history-search-backward; bindkey -M viins "^Xp" expipe-history-search-backward'
  t_run "printf abc |> f('x') # c"; t_run 'print x'
  t_type "|> f('x'"; _s_back; t_expect_buffer "printf abc |> f('x') # c"
  t_type $'\C-U'; t_cancel
  t_type '|> f'; t_type $'\e'; t_settle 0.6; t_type K; t_expect_buffer "printf abc |> f('x') # c"
  t_run ''
  t_spy_calls; t_eq $REPLY 2 "run from the vi command mode"
}

# An entry of another CLI is searched as it is shown, that is, as stored.
test_S01_other_cli() {
  t_session -a "$_s_keys"
  t_run "printf abc | 'cat' '|>' 'f()' 2> /dev/null"; t_run "printf abc | '/bin/echo' '|>' 'f()'"; t_run :
  t_type '|> f'; _s_back; t_expect_buffer '|> f'; t_type $'\C-U'
  t_type "'|>' 'f"; _s_back; t_expect_buffer "printf abc | '/bin/echo' '|>' 'f()'"
}

# The plugin binds neither the widgets nor Ctrl+R; the list and the file stay as they are.
test_S02_nothing_taken_over() {
  T=; t_session -n
  t_run 'for m in $keymaps; do bindkey -M $m; done > keys'; t_file keys; local before=$REPLY; t_exit
  T=; t_session -e EXPIPE_KEY=off -a 'true'
  t_run 'for m in $keymaps; do bindkey -M $m; done > keys'; t_file keys; t_eq "$REPLY" "$before" "bindings"
  t_run "$_s_keys"; t_run 'printf abc |> f()'; t_run 'fc -l 1 > l1'
  t_type '|> f'; _s_back 3; _s_forth 2; t_type $'\e>\C-U'
  t_run 'fc -l 1 > l2'
  t_file l1; local l1=$REPLY; t_file l2
  t_eq "$REPLY" "$l1    4  fc -l 1 > l1"$'\n' "history list"
  # Ctrl+R goes on searching the stored command, and shows the typed line afterwards.
  t_type $'\C-R'; t_type "'|>' 'f"; t_settle; t_type $'\C-E'; t_expect_buffer 'printf abc |> f()'
}

test_S02_unload() {
  t_session -a "$_s_keys"
  t_run 'expipe-zsh unload'
  t_run 'print -r -- ${(k)widgets[(I)*expipe*]} ${(k)functions[(I)*expipe*]} > left; bindkey "^Xp" >> left'
  t_file left; t_eq "$REPLY" $'\n"^Xp" undefined-key\n' "left after unload"
}

test_S03_suggestion_strategy() {
  t_session
  t_run 'printf abc |> lines()'; t_run 'printf abc |> f() |> g()'; t_run 'printf x'
  t_run 's() { local suggestion; _zsh_autosuggest_strategy_expipe "$1"; print -r -- "[$suggestion]" >> out }'
  t_run "s 'printf a'; s 'printf abc |> l'; s 'printf'; s 'abc'; s 'printf abc |> f()  '; s 'printf [a'"
  t_run "ZSH_AUTOSUGGEST_HISTORY_IGNORE='*g[(]*'; s 'printf a'"
  t_file out
  t_eq "$REPLY" "[printf abc |> f() |> g()]
[printf abc |> lines()]
[printf x]
[]
[]
[]
[printf abc |> lines()]
" "suggestions"
}

# --- The search and the choice of a key (key.test.zsh has the helpers) ---

# A chosen key after a search and a search after the key; each keeps its own state.
test_S04_with_a_chosen_key() {
  _t_key_session -a "$_s_keys"
  t_run 'printf abc |> f()'; t_run 'printf abc |> g()'
  _t_ask $'\e[15~'; _t_rc 0
  # Search for a text that the key has completed.
  t_type 'printf abc'; t_type $'\e[15~'; _s_back 2; t_expect_buffer 'printf abc |> f()'
  # The key adds a stage to the hit; then a new search begins with that line.
  t_type $'\e[15~'; t_expect_buffer 'printf abc |> f() |> '
  _s_back; t_expect_buffer 'printf abc |> f() |> '; t_visible 'no earlier line contains: printf abc |> f() |> '
  t_type 'h()'; t_run ''
  t_spy_arg 3 2; t_eq "$REPLY" 'f() |> h()' "the hit with one more stage"
  # A search that finds nothing, between two presses of the key: the operator stays.
  t_type 'print none'; t_type $'\e[15~'; _s_back; t_type $'\e[15~'; t_expect_buffer 'print none |> '
  t_type $'\C-U'
  t_run 's() { local suggestion; _zsh_autosuggest_strategy_expipe "$1"; print -r -- "[$suggestion]" > sug }'
  t_run "s 'printf abc |> f'"; t_file sug; t_eq "$REPLY" $'[printf abc |> f() |> h()]\n' "suggestion"
}

# The key of a search widget is chosen for the operator, and given back.
test_S04_key_of_a_search_widget() {
  _t_key_session -a 'bindkey "^[[15~" expipe-history-search-backward'
  t_run 'printf abc |> f()'
  t_run 'expipe-zsh key off'; _t_bindings b1
  _t_ask $'\e[15~'; _t_rc 0
  t_file out; [[ $REPLY == *'was bound to expipe-history-search-backward (emacs) before'* ]] || t_fail "output: $REPLY"
  _t_inserts $'\e[15~'
  t_run 'expipe-zsh key off'; _t_bindings b2; _t_same b1 b2 "bindings after off"
  t_type 'abc |>'; t_type $'\e[15~'; t_expect_buffer 'printf abc |> f()'; t_type $'\e>\C-U'
  # Chosen when unloading: the widget goes with the plugin, and its binding, too.
  _t_ask $'\e[15~'; _t_rc 0
  t_run 'expipe-zsh unload; bindkey "^[[15~" > left; print -r -- ${(k)widgets[(I)*expipe*]} >> left'
  t_file left; t_eq "$REPLY" $'"^[[15~" undefined-key\n\n' "after unload"
}

# The cost of a search is that of reading the list once, however many entries contain the
# text. Counted, not timed: the conversions of an entry.
typeset -g _s_many='_t_many() { local i; for i in {$1..$2}; do print -rs -- "cat $i.json | ${(qq)EXPIPE_BIN} '\''|>'\'' '\''take($i)'\''"; done }
functions[_t_view]=$functions[_expipe_view]; _expipe_view() { (( ++_t_conv )); _t_view "$@" }; typeset -gi _t_conv
_t_s() { local suggestion; _t_conv=0; _zsh_autosuggest_strategy_expipe "$1"; print -r -- "$_t_conv [$suggestion]" >> out }'
test_S05_many_entries() {
  t_session -a 'HISTSIZE=10000; setopt hist_ignore_space' -a "$_s_many" -a "$_s_keys"
  t_run ' _t_many 1 3000'
  t_run " _t_s e; _t_s 'cat 7'; _t_s 'cat 17.json |> t'; _t_s 'cat 5.json |> x'; _t_s 'cat 5.json | s'"
  t_file out
  t_eq "$REPLY" $'0 []\n1 [cat 799.json |> take(799)]\n1 [cat 17.json |> take(17)]\n0 []\n0 []\n' "conversions and suggestions"
  t_run ' _t_conv=0'; t_type 'xpip'; _s_back; t_expect_buffer 'xpip'; t_type $'\C-U'
  t_run ' print $_t_conv > n; _t_conv=0'; t_file n; (( REPLY <= 100 )) || t_fail "conversions: $REPLY"
  t_type '17.json |>'; _s_back 2; t_expect_buffer 'cat 2817.json |> take(2817)'
  t_type $'\e>\C-U'; t_run ' print $_t_conv > n'; t_file n; (( REPLY < 10 )) || t_fail "conversions: $REPLY"
  # The same line again and again counts once.
  t_run ' repeat 300 print -rs -- "cat 2917.json | ${(qq)EXPIPE_BIN} '\''|>'\'' '\''take(2917)'\''"; _t_conv=0'
  t_type '917.json |>'; _s_back 2; t_expect_buffer 'cat 1917.json |> take(1917)'
  # Text that begins or ends inside the operator.
  t_type $'\e>\C-U'; t_type '> take(12)'; _s_back; t_expect_buffer 'cat 12.json |> take(12)'
  t_type $'\e>\C-U'; t_type 'cat 12.json |'; _s_back; t_expect_buffer 'cat 12.json |> take(12)'
}

# A suggestion looks at about the newest 20,000 entries, a search at all of them.
test_S05_very_long_history() {
  t_session -a "$_s_many" -a "$_s_keys" -a 'HISTSIZE=100000 SAVEHIST=0; setopt hist_ignore_space'
  t_run " print -rs -- \"cat first | \${(qq)EXPIPE_BIN} '|>' 'f()'\"; _t_many 1 19900"
  t_run " _t_s 'cat first'"
  t_run " _t_many 30001 30300; _t_s 'cat first'; _t_s 'cat 19900.'"
  t_file out; t_eq "$REPLY" $'1 [cat first |> f()]\n1 []\n1 [cat 19900.json |> take(19900)]\n' "suggestions"
  t_type 'cat first'; _s_back; t_expect_buffer 'cat first |> f()'
}
