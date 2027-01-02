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
  t_run 'true &&'; t_type 'abc |>'; _s_back; t_expect_buffer 'abc |>'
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
  t_session -a 'HISTSIZE=10000; setopt hist_ignore_space' -a "$_s_many" -a "$_s_alike" -a "$_s_keys"
  t_run ' _t_many 1 3000'
  t_run " _t_s e; _t_s 'cat 7'; _t_s 'cat 17.json |> t'; _t_s 'cat 5.json |> x'; _t_s 'cat 5.json | s'"
  t_file out
  t_eq "$REPLY" $'0 []\n1 [cat 799.json |> take(799)]\n1 [cat 17.json |> take(17)]\n0 []\n0 []\n' "conversions and suggestions"
  t_run ' _t_conv=0'; t_type 'xpip'; _s_back; t_expect_buffer 'xpip'; t_type $'\C-U'
  t_run ' print $_t_conv > n; _t_conv=0'; t_file n; t_eq "$REPLY" $'0\n' "conversions of entries that cannot match"
  # Text that the pattern cannot tell from a match: no more than 100 are converted at once.
  t_run ' _t_alike 1 130; _t_conv=0'; t_type '|> f()'; _s_back; t_expect_buffer '|> f()'; t_type $'\C-U'
  t_run ' print $_t_conv > n; _t_conv=0'; t_file n; t_eq "$REPLY" $'100\n' "conversions of entries that only look alike"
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
  t_file out; t_eq "$REPLY" $'1 [cat first |> f()]\n0 []\n1 [cat 19900.json |> take(19900)]\n' "suggestions"
  t_type 'cat first'; _s_back; t_expect_buffer 'cat first |> f()'
}

# The limit is a position in the list, whatever texts are near it; an ignored entry is never
# suggested; and the second newest match is found if the newest line hides behind it.
typeset -g _s_sug='HISTSIZE=100000 SAVEHIST=0; setopt hist_ignore_space
s() { local suggestion; _zsh_autosuggest_strategy_expipe "$1"; print -r -- "[$suggestion]" >> out }'
test_S05_limit_is_a_position() {
  t_session -a "$_s_sug"
  # The texts just beyond the limit come again as the newest line.
  t_run ' repeat 30 print -rs -- "abc"; repeat 19970 print -rs -- "x"; print -rs -- "target line"; print -rs -- "abc"'
  t_run ' s target; ZSH_AUTOSUGGEST_HISTORY_IGNORE=abc; s abc; unset ZSH_AUTOSUGGEST_HISTORY_IGNORE; s abc; s ab; s none'
  t_file out; t_eq "$REPLY" $'[target line]\n[]\n[abc]\n[abc]\n[]\n' "repeated texts"
  # Exactly at the limit: the 20,000 newest entries, and none beyond.
  t_run ' fc -p; HISTSIZE=100000; print -rs -- "old one"; print -rs -- "old two"; repeat 19999 print -rs -- "y"; rm out; print $HISTCMD > h; s "old o"; s "old t"'
  t_file h; local -i first=$(( REPLY - 20000 ))
  t_file out; t_eq "$REPLY $first" $'[]\n[old two]\n 1' "the limit"
}
test_S05_suggestion_behind_a_lookalike() {
  t_session -a "$_s_sug"
  t_run ' print -rs -- "true && cat x | ${(qq)EXPIPE_BIN} '\''|>'\'' '\''f()'\''"; print -rs -- "printf a | ${(qq)EXPIPE_BIN} '\''|>'\'' '\''g()'\''"; print -rs -- "printf a | ${(qq)EXPIPE_BIN} '\''|>'\'' '\'' g()'\''"'
  t_run ' s "true && c"; s "printf a |> "; s "printf a | "; s "printf a |> x"'
  t_file out; t_eq "$REPLY" "[true && cat x | '$T/bin/spy' '|>' 'f()']
[printf a |> g()]
[printf a | '$T/bin/spy' '|>' ' g()']
[]
" "suggestions"
}

# The search stops after 100 lines that look like a match and are none; it says so, and the
# next press goes on from there, in both directions, until there is a match or none is left.
typeset -g _s_alike='_t_alike() { local i; for i in {$1..$2}; do print -rs -- "true && cat $i | ${(qq)EXPIPE_BIN} '\''|>'\'' '\''f()'\''"; done }'
test_S06_stops_and_goes_on() {
  t_session -a "$_s_many" -a "$_s_alike" -a "$_s_keys" -a 'HISTSIZE=1000 SAVEHIST=0; setopt hist_ignore_space'
  t_run 'printf abc |> f()'
  t_run ' _t_alike 1 230; _t_conv=0'
  t_type '|> f()'; _s_back; t_expect_buffer '|> f()'
  t_visible 'expipe: not found yet, after 100 similar lines; press the key again to go on: |> f()'
  t_screen; [[ $REPLY != *'no earlier line'* ]] || t_fail "it says that there is none"
  t_type $'\C-U'; t_run ' print $_t_conv > n'; t_file n; t_eq "$REPLY" $'100\n' "conversions"
  t_type '|> f()'; _s_back 3; t_expect_buffer 'printf abc |> f()'
  t_type $'\e>\C-U'; t_type '|> f()'; _s_back 3; _s_forth 3; t_expect_buffer 'printf abc |> f()'
  t_visible 'no later line contains: |> f()'
  # Another key begins from the end again.
  t_type $'\e>\C-U'; t_type '|> f('; _s_back; t_type ')'; _s_back; t_expect_buffer '|> f()'
  t_type $'\C-U'; t_type '|> q()'; _s_back 4; t_expect_buffer '|> q()'; t_visible 'no earlier line contains: |> q()'
  t_spy_calls; t_eq $REPLY 1 "nothing ran"
}

# The search finds what a look at every entry, as Up shows it, finds: nothing more, nothing
# less, and the nearest first. The same for the suggestions.
test_S06_same_as_every_entry() {
  t_session -a 'HISTSIZE=1000 SAVEHIST=0; setopt hist_ignore_space' -a "$_s_cmp"
  t_run ' _t_corpus'
  t_run ' _t_compare > out'
  t_file out; t_eq "$REPLY" "" "differences"
  t_file n; (( REPLY > 300 )) || t_fail "too few comparisons: $REPLY"
}
typeset -g _s_cmp='_t_corpus() {
  local p a c=${(qq)EXPIPE_BIN}
  for p in "cat x " "printf '\''a b'\'' " "true && cat x " "cat x | jq . " "repeat 3 cat x " "coproc cat x " "time " "noglob cat x " "cat x" "  " \
      "{ cat x } " "cat <(ls) " "print '\''|>'\'' " "print \"a |> b\" " "cat x; cat y " "a=1 cat x " "./x-y_z.sh a:b,c%d+e@f~ " "! cat x " "[[ -f x ]] " "- cat x "; do
    for a in "'\''f()'\''" "'\''f(\"x\") |> g()'\''" "'\'' f()'\''" "'\'''\''" "'\'' '\''" "'\''f('\''\\'\'''\''x'\''\\'\'''\'')'\''" "'\''f'\''\"x\"'\''y'\''" "'\''f('\''" "'\''f() # c'\''"; do
      print -rs -- "$p| $c '\''|>'\'' $a"
    done
  done
  print -rs -- "print plain"; print -rs -- "cat x | '\''/bin/echo'\'' '\''|>'\'' '\''f()'\''"; print -rs -- "expipe --help"; print -rs -- "cat x |> f()"
}
_t_compare() {
  emulate -L zsh; setopt extendedglob
  local -a _expipe_on=(${(k)options[(R)on]}) reply; local REPLY _expipe_off _expipe_msg pattern literal x q i want got; local -A shown; local -i _expipe_hit n=0 max=$((HISTCMD+1))
  for i in ${(k)history}; do _expipe_view "$history[$i]" || REPLY=$history[$i]; shown[$i]=$REPLY; done
  for q in "f()" "|> f()" "x |> f" "'\''|>'\'' '\''f" "'\''|>'\'' " "| '\''" spy "spy'\'' " "() |> g" "cat x |" "cat x " "> f" "> " "|>" "'\''" "'\'''\''" "|>  f" "'\'' f()'\''" "f('\''x" "f('\''\\" \
      "# c" "&& cat" "repeat" "b'\'' |> f" "print \"a |> b\" |> f" expipe plain "/bin/echo'\'' '\''|>" "\"x\"" " " "a b" "[" "{ cat" "time |"; do
    for i in $max 150 60 5; do
      # backward and forward from i
      for x in -1 1; do
        want=; for got in ${${(M)x:#-1}:+${(Onk)shown}} ${${(M)x:#1}:+${(onk)shown}}; do
          (( (got - i) * x > 0 )) && [[ $shown[$got] == *"$q"* ]] && { want="$got $shown[$got]"; break }
        done
        _expipe_pattern "$q"; pattern=$REPLY; got=
        _expipe_find $x $i "" && got="$_expipe_hit $REPLY"
        (( ++n )); [[ $got == "$want" ]] || print -r -- "[$q] $x $i: found [$got], not [$want]"
      done
    done
    for x in "" "*g()*" "*(f|x)*"; do
      ZSH_AUTOSUGGEST_HISTORY_IGNORE=$x
      want=; for i in ${(Onk)shown}; do [[ $shown[$i] == "$q"* && ( -z $x || $history[$i] != ${~x} ) ]] && { want=$shown[$i]; break }; done
      _zsh_autosuggest_strategy_expipe "$q"; (( ++n )); [[ $suggestion == "$want" ]] || print -r -- "suggestion for [$q] without [$x]: [$suggestion], not [$want]"
      q=${q#?}; [[ -n $q ]] || q="cat x |> f"
    done
  done
  print $n > n
}'

# Blanks after the operator are kept in the line, and so a search that begins inside the
# operator finds them: Zsh stores one space less only if exactly one is there.
_s_paste() { t_type $'\e[200~'"$1"$'\e[201~'; t_expect_buffer "$1" }     # a typed tab would complete
test_S07_blanks_after_the_operator() {
  t_session -a "$_s_keys"
  local -a lines=('printf abc |>  lines()' $'printf abc\t|>\tf()' $'printf x  |> \t g() |>  h()' 'printf abc |> k()')
  local l needle want; local -i i
  for l in $lines; do _s_paste "$l"; t_run ''; t_type $'\e[A'; t_expect_buffer "$l"; t_type $'\e>\C-U'; done
  for needle want in '>  l' "$lines[1]" '|>  l' "$lines[1]" '>  ' "$lines[3]" $'>\tf' "$lines[2]" $'>\t' "$lines[2]" $'\t|>\t' "$lines[2]" \
      $'> \t' "$lines[3]" $'> \t g() |>  h' "$lines[3]" '>  h' "$lines[3]" '> k' "$lines[4]" '>' "$lines[4]"; do
    _s_paste "$needle"; _s_back; t_expect_buffer "$want" $#want; t_type $'\e>\C-U'
  done
  # There and back.
  _s_paste '>  '; _s_back 2; t_expect_buffer "$lines[1]"; t_type $'\e>\C-U'
  _s_paste '>  '; _s_back 2; _s_forth; t_expect_buffer "$lines[3]"; t_type $'\e>\C-U'
  _s_paste '>  l'; _s_back 2; t_expect_buffer "$lines[1]"; t_visible 'no earlier line contains: >  l'; t_type $'\e>\C-U'
  # A blank too many or too few is another text.
  for needle in '>   l' '> l' $'>\tl' $'> \tf' '>k'; do _s_paste "$needle"; _s_back; t_expect_buffer "$needle"; t_type $'\C-U'; done
  t_spy_calls; t_eq $REPLY 4 "searching runs nothing"
}
test_S07_suggestion_with_blanks() {
  t_session
  local l; for l in 'printf a |>  f()' $'printf b |>\tf()' $'printf c\t|> \tf()'; do _s_paste "$l"; t_run ''; done
  t_run 's() { local suggestion; _zsh_autosuggest_strategy_expipe "$1"; print -r -- "[$suggestion]" >> out }'
  t_run "s 'printf a |>'; s 'printf a |> '; s 'printf a |>  '; s 'printf a |>  f'; s 'printf a |> f'; s \$'printf b |>\\t'; s 'printf b |> '; s \$'printf c\\t|> '; s \$'printf c\\t|> \\tf'"
  t_file out
  t_eq "$REPLY" $'[printf a |>  f()]\n[printf a |>  f()]\n[printf a |>  f()]\n[printf a |>  f()]\n[]\n[printf b |>\tf()]\n[]\n[printf c\t|> \tf()]\n[printf c\t|> \tf()]\n' "suggestions"
}

# The first selection of entries may take too many, but never leaves one out: for each part of
# each line that the editor shows, and for each beginning of a line (suggestions). The reference
# knows nothing of the patterns: the lines are those below, as they were typed (and Up shows
# them so), and a part is in a line if it is in the text.
typeset -g _s_parts='_t_parts() {
  emulate -L zsh; setopt extendedglob
  local -a _expipe_on=(${(k)options[(R)on]}) reply shown hits; local REPLY _expipe_off _expipe_msg pattern literal q l
  local -i i j k n=0; local -A seen
  shown=("${(@f)$(<shown)}")
  (( $#shown == $#history )) || print -r -- "$#shown lines, $#history entries"
  for l in "$shown[@]"; do
    for (( i = 1; i <= $#l; i++ )); do
      for (( j = i; j <= $#l; j++ )); do
        q=${l[i,j]}; [[ -z ${seen[x$q]} ]] || continue; seen[x$q]=1
        _expipe_pattern "$q"; hits=(${(k)history[(R)$REPLY]}); (( ++n ))
        for (( k = 1; k <= $#shown; k++ )); do
          [[ $shown[k] != *"$q"* ]] || (( ${hits[(Ie)$k]} )) || print -r -- "[${(V)q}] leaves out [${(V)shown[k]}]"
        done
      done
      q=${l[1,i]}; _expipe_pattern "$q" prefix; hits=(${(k)history[(R)$REPLY]}); (( ++n ))
      for (( k = 1; k <= $#shown; k++ )); do
        [[ $shown[k] != "$q"* ]] || (( ${hits[(Ie)$k]} )) || print -r -- "beginning [${(V)q}] leaves out [${(V)shown[k]}]"
      done
    done
  done
  print $n > n
}'
_s_every_part() {  # smallest-number [t_session options]
  local -i least=$1; shift
  local -a typed=('p a |> f()' 'p a |>  f()' $'p\t|>\tf()' $'p  |> \t f()' $'p |>\t  f() |>  g()' "p 'a b' |> f(\"x\", 'y')" 'p é漢 |> f("ä") |> 漢'
    'p "*?[a](b)|#^~<>\" |> x" |> ~s(*?[a]|#^<\)' "p '|>  a' |> '|>  b'" 'p "a|b" | p |> f ')
  # Shown as they are stored: another CLI, and lines that Enter would not write like that.
  local -a stored=("p a | 'cat' '|>' '  f()'" "p a | '/o t/expipe' '|>' 'f()'" "p a | expipe '|>  f()'" 'p |>  raw' "a; p | CLI '|>' ' f()'" "if p | CLI '|>' 'f()'"
    "function p | CLI '|>' 'f()'" "p| CLI '|>' 'f()'" "p | CLI  '|>' 'f()'")
  local l
  t_session -a 'setopt hist_ignore_space; p() { : }' -a "$_s_parts" "$@"
  for l in "$typed[@]"; do _s_paste "$l"; t_run ''; t_type $'\e[A'; t_expect_buffer "$l"; t_type $'\e>\C-U'; done
  t_run ' _expipe_cli; print -r -- $reply[1] > cli'; t_file cli; local cli=${REPLY%$'\n'}
  # Each word that the scanner refuses as the first one, and each that it skips, with a refused
  # one behind it. Once is enough, with the short name. The words are written out here: the
  # plugin has one list for the scanner and the pattern, and this fails if a word is missing there.
  if [[ $cli == expipe ]]; then
    for l in for foreach while until repeat case select coproc {time,noglob,nocorrect,command,builtin,exec,-}' if'; do
      stored+=("$l p | CLI '|>' 'f()'")
    done
  fi
  stored=("${(@)stored//CLI/$cli}")
  for l in "$stored[@]"; do t_run " print -rs -- ${(qq)l}"; done
  print -rl -- "$typed[@]" "$stored[@]" > $T/work/shown
  t_run ' _t_parts > out'
  t_file out; t_eq "$REPLY" '' "left out"
  t_file n; (( ++T_CHECKS, REPLY > least )) || t_fail "too few parts: $REPLY"
}
test_S07_every_part() { T_TIMEOUT=60; _s_every_part 5000 }
test_S07_every_part_cli_with_blanks() {
  T_TIMEOUT=60; t_tmp; t_install_spy; mkdir "$T/a  b'c"; cp $T/bin/spy "$T/a  b'c/spy"
  _s_every_part 5000 -b "$T/a  b'c/spy"
}
test_S07_every_part_bare_word() {
  T_TIMEOUT=60; t_tmp; t_install_spy; cp $T/bin/spy $T/stub/expipe
  _s_every_part 3000 -b -
}
