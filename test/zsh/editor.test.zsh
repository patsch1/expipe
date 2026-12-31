# Editor tests: a real interactive Zsh in a pty with the spy CLI.
# Test names carry the acceptance IDs; X marks editor checks without an ID.

test_B01_one_key_workflow() {
  t_session
  t_type 'printf abc'
  t_type '§'
  t_type 'String.upcase()'
  t_expect_buffer 'printf abc |> String.upcase()' 29
  t_run ''
  t_spy_calls; t_eq $REPLY 1 "one CLI invocation"
  t_spy_argc 1; t_eq $REPLY 2 "argc"
  t_spy_arg 1 1; t_eq "$REPLY" "|>" "marker argument"
  t_spy_arg 1 2; t_eq "$REPLY" 'String.upcase()' "suffix argument"
  t_eq "$(<$T/spy/1.stdin)" abc "stdin is the producer output"
  t_visible SPY-OUT-1
  # Up recalls the mixed line; edit it and run again.
  t_type $'\e[A'
  t_expect_buffer 'printf abc |> String.upcase()'
  t_type ' |> String.reverse()'
  t_run ''
  t_spy_calls; t_eq $REPLY 2 "second invocation"
  t_spy_arg 2 2; t_eq "$REPLY" 'String.upcase() |> String.reverse()' "edited suffix"
  # Up, Up: newest first, each line exactly once, as typed.
  t_type $'\e[A'
  t_expect_buffer 'printf abc |> String.upcase() |> String.reverse()'
  t_type $'\e[A'
  t_expect_buffer 'printf abc |> String.upcase()'
  t_type $'\e[A'
  t_expect_buffer 'printf abc |> String.upcase()'
  t_exit
  t_history_file
  t_eq "${(F)reply}" "printf abc | '$T/bin/spy' '|>' 'String.upcase()'"$'\n'"printf abc | '$T/bin/spy' '|>' 'String.upcase() |> String.reverse()'" "persisted history"
}

test_B02_typed_and_pasted_line() {
  t_session
  t_run 'printf abc |> String.upcase()'
  t_spy_calls; t_eq $REPLY 1 "typed line runs"
  t_spy_arg 1 2; t_eq "$REPLY" 'String.upcase()' "typed suffix"
  # Bracketed paste inserts, never executes; § stays literal in a paste.
  t_type $'\e[200~printf abc |> String.upcase()\e[201~'
  t_settle
  t_expect_buffer 'printf abc |> String.upcase()'
  t_spy_calls; t_eq $REPLY 1 "paste did not execute"
  t_run ''
  t_spy_calls; t_eq $REPLY 2 "pasted line runs on Enter"
  t_spy_arg 2 2; t_eq "$REPLY" 'String.upcase()' "pasted suffix"
  t_type $'\e[200~printf abc |> String.replace("a", "§")\n\e[201~'
  t_settle
  t_expect_buffer $'printf abc |> String.replace("a", "§")\n'
  t_spy_calls; t_eq $REPLY 2 "paste with a newline did not execute"
}

test_B03_marker_inside_string() {
  t_session
  t_run "printf '%s' 'left |> right' |> String.upcase()"
  t_spy_calls; t_eq $REPLY 1 "one invocation"
  t_spy_arg 1 2; t_eq "$REPLY" 'String.upcase()' "suffix"
  t_eq "$(<$T/spy/1.stdin)" 'left |> right' "the quoted marker belongs to the producer"
  t_type $'\e[A'
  t_expect_buffer "printf '%s' 'left |> right' |> String.upcase()"
}

# The same lines with and without the plugin: identical effects, no runner.
test_B04_ordinary_lines_unchanged() {
  local -a lines=(
    "echo 'x § y' > o1"
    'echo "x |> y" > o2'
    'echo x \|> o3'
    'echo hi | tr a-z A-Z > o4'
    'echo ${#:-|>} "$(echo "a |> b")" > o5'
  )
  local l with without
  t_session
  for l in $lines; t_run "$l"
  t_spy_calls; t_eq $REPLY 0 "no CLI invocation"
  t_exit
  with=$T
  t_tmp
  t_session -n
  for l in $lines; t_run "$l"
  t_exit
  without=$T
  local f
  for f in o1 o2 o3 o4 o5; do
    t_eq "$(<$with/work/$f)" "$(<$without/work/$f)" "file $f matches a plain shell"
  done
  t_eq "$(<$with/home/.zsh_history)" "$(<$without/home/.zsh_history)" "history matches a plain shell"
}

test_B05_marker_in_substitution() {
  t_session
  t_run "printf '%s' \"\$(printf 'x |> y')\" |> String.length()"
  t_spy_calls; t_eq $REPLY 1 "one invocation"
  t_spy_arg 1 2; t_eq "$REPLY" 'String.length()' "suffix"
  t_eq "$(<$T/spy/1.stdin)" 'x |> y' "substitution output is the input"
}

# Markers that are data inside or next to a substitution: the same files,
# commands and history as in a session without the plugin.
test_B05_nested_data_like_stock() {
  local -a lines=(
    "echo \"\$(printf 'x |> y')\" > o1"
    'echo $(printf "x |> y") > o2'
    "echo '\$(a |> b)' \$'\$(a |> b)' > o3"
    'echo "\$(a |> b)" > o4'
    'echo "$(echo date) |> x" > o5'
    "echo \"\$(echo ')') |> x\" > o6"
    "echo \`echo 'x |> y'\` > o7"
    "cat <(echo 'x |> y') > o8"
    "echo \$(( 1 + \$(printf 'x |> y' | wc -c) )) > o9"
    $'echo $(echo ok # |> x\C-V\C-J) > o10'
  )
  local l with
  t_session -r 'setopt interactivecomments'
  for l in $lines; t_run "$l"
  t_spy_calls; t_eq $REPLY 0 "no CLI invocation"
  t_exit
  with=$T
  t_tmp
  t_session -n -r 'setopt interactivecomments'
  for l in $lines; t_run "$l"
  t_exit
  [[ -s $T/work/o10 ]] || t_fail "the lines did not run"
  diff -r $with/work $T/work >&2 || t_fail "files differ from a plain shell"
  t_eq "$(<$with/ctl/exec)" "$(<$T/ctl/exec)" "executed commands match a plain shell"
  t_eq "$(<$with/ctl/status)" "$(<$T/ctl/status)" "statuses match a plain shell"
  t_eq "$(<$with/home/.zsh_history)" "$(<$T/home/.zsh_history)" "history matches a plain shell"
}

# The key next to and inside data words that contain a marker.
test_B07_key_after_nested_data() {
  t_session
  t_type "echo \"\$(printf 'x |> y')\"§f()"
  t_expect_buffer "echo \"\$(printf 'x |> y')\" |> f()"; t_type $'\C-U'
  t_type "echo \"\$(printf 'x |> y§"
  t_expect_buffer "echo \"\$(printf 'x |> y§"; t_type $'\C-U'
  t_type "echo 'x |> y' \"\$(date)§"
  t_expect_buffer "echo 'x |> y' \"\$(date)§"; t_type $'\C-U'
}

test_B06_interactive_comments() {
  t_session -r 'setopt interactivecomments'
  t_run 'echo ok # |> ignored'
  t_spy_calls; t_eq $REPLY 0 "comment: no invocation"
  t_visible $'\nok\n'
  t_run 'unsetopt interactivecomments'
  # Without comments `#` is an argument and the marker is top level.
  t_run 'echo ok # |> ignored'
  t_spy_calls; t_eq $REPLY 1 "no comments: the marker is a boundary"
  t_spy_arg 1 2; t_eq "$REPLY" ignored "suffix"
  t_eq "$(<$T/spy/1.stdin)" $'ok #' "producer output"
  [[ -e $T/work/ignored ]] && t_fail "a file was created"
  return 0
}

test_B07_key_contexts() {
  t_session -r 'setopt interactivecomments'
  t_type "echo '§"; t_expect_buffer "echo '§"; t_type $'\C-U'
  t_type 'echo "a§'; t_expect_buffer 'echo "a§'; t_type $'\C-U'
  t_type 'echo $(printf x§'; t_expect_buffer 'echo $(printf x§'; t_type $'\C-U'
  t_type 'echo a\§'; t_expect_buffer 'echo a\§'; t_type $'\C-U'
  t_type 'echo a # b§'; t_expect_buffer 'echo a # b§'; t_type $'\C-U'
  t_type '§'; t_expect_buffer '§'; t_type $'\C-U'
  t_type '  §'; t_expect_buffer '  §'; t_type $'\C-U'
  # In an Elixir string the key is literal; after a complete term it is the
  # next stage (U08).
  t_type 'printf abc |> String.replace("a", "§'
  t_expect_buffer 'printf abc |> String.replace("a", "§'; t_type $'\C-U'
  t_type 'printf abc §String.upcase() §'
  t_expect_buffer 'printf abc |> String.upcase() |> '; t_type $'\C-U'
  # Cursor in the middle: text to the right is kept, no doubled spaces.
  local back15=${(pl:15::\C-B:)} back16=${(pl:16::\C-B:)}
  t_type 'printf abc String.upcase()'
  t_type $back15                      # backward-char x15: before "String"
  t_type '§'
  t_expect_buffer 'printf abc |> String.upcase()' 14
  t_type $'\C-U'
  t_type 'printf abc String.upcase()'
  t_type $back16                      # right after "abc"
  t_type '§'
  t_expect_buffer 'printf abc |> String.upcase()' 13
  t_type $'\C-U'
  t_type 'printf abcString.upcase()'
  t_type $back15
  t_type '§'
  t_expect_buffer 'printf abc |> String.upcase()' 14
  t_type $'\C-U'
  # Literal § at top level: quoted-insert, or press the key twice.
  t_type $'printf abc\C-V§'; t_expect_buffer 'printf abc§'; t_type $'\C-U'
  t_type 'printf abc§§'; t_expect_buffer 'printf abc§' 11; t_type $'\C-U'
  t_type 'printf abc §§x'; t_expect_buffer 'printf abc §x'; t_type $'\C-U'
}

# A file descriptor handler that calls a widget, as zsh-autosuggestions does when
# a suggestion arrives. Zsh 5.9 then reports that widget in LASTWIDGET.
test_X_key_twice_around_an_async_widget() {
  t_session -a '
_as_do() { zle -R; print x >> $T/ctl/async }; zle -N _as_do
_as_cb() { zle -F $1; exec {1}<&-; zle _as_do }
_as_arm() { local fd; exec {fd}< <(sleep 0.3; print x); zle -F $fd _as_cb }
zle -N _as_arm; bindkey "^Xa" _as_arm'
  t_type $'printf abc\C-Xa§'      # no t_expect_buffer here: it presses a key
  _t_wait_lines $T/ctl/async 1 "asynchronous widget"
  t_type '§'; t_expect_buffer 'printf abc§' 11; t_type $'\C-U'
  # Another key in between: not pressed twice.
  t_type $'printf abc\C-Xa§'
  _t_wait_lines $T/ctl/async 2 "asynchronous widget"
  t_type $'\C-B\C-F§'; t_expect_buffer 'printf abc |> §'; t_type $'\C-U'
  # Without the redraw hook, as under SH_GLOB.
  t_run 'zle -D zle-line-pre-redraw'
  t_type 'printf abc§§'; t_expect_buffer 'printf abc§' 11; t_type $'\C-U'
  t_type $'printf abc§\C-B\C-F§'; t_expect_buffer 'printf abc |> §'
}

test_B08_load_twice_change_key_unload() {
  t_session \
    -r "zle -N _t_prev; _t_prev() { LBUFFER+=PREV }; bindkey -M emacs '§' _t_prev; bindkey -M emacs -s '^Xp' 'MACRO'" \
    -a "source ${(qq)T_PLUGIN}"
  t_run 'print -rl -- $widgets[accept-line] $widgets[._expipe_orig_accept-line] ${#zshaddhistory_functions} > state1; add-zle-hook-widget -L | grep -c _expipe >> state1'
  t_file state1; t_eq "$REPLY" $'user:_expipe_accept\nbuiltin\n0\n4\n' "one integration after two loads"
  t_type 'printf abc§String.upcase()'
  t_expect_buffer 'printf abc |> String.upcase()'
  t_run ''
  t_spy_calls; t_eq $REPLY 1 "one invocation"
  # Change the key: § is restored, the new key inserts.
  t_run "expipe-zsh key '^Xp'"
  t_type 'printf abc§'; t_expect_buffer 'printf abcPREV'; t_type $'\C-U'
  t_type $'printf abc\C-Xp'; t_expect_buffer 'printf abc |> '; t_type $'\C-U'
  # Disable: typed operators still work.
  t_run 'expipe-zsh key off'
  t_type $'printf abc\C-Xp'; t_expect_buffer 'printf abcMACRO'; t_type $'\C-U'
  t_run 'printf abc |> String.upcase()'
  t_spy_calls; t_eq $REPLY 2 "typed operator works without a key"
  t_run "expipe-zsh key \$'\\u00a7'"     # typing § here would run _t_prev
  t_type 'printf abc§'; t_expect_buffer 'printf abc |> '; t_type $'\C-U'
  # Unload restores the widget, the binding and leaves nothing behind.
  t_run 'expipe-zsh unload'
  t_run 'print -rl -- $widgets[accept-line] $widgets[accept-and-hold] ${#zshaddhistory_functions} ${(k)functions[(I)*expipe*]} ${(k)parameters[(I)_expipe*]} ${(k)widgets[(I)*expipe*]} > state2; add-zle-hook-widget -L | grep _expipe >> state2'
  t_file state2; t_eq "$REPLY" $'builtin\nbuiltin\n0\n' "state after unload: no functions, parameters or widgets"
  t_type 'printf abc§'; t_expect_buffer 'printf abcPREV'; t_type $'\C-U'
  t_type $'x\C-Xp'; t_expect_buffer 'xMACRO'; t_type $'\C-U'
  # Loading again after unload works.
  t_run "source ${(qq)T_PLUGIN}"
  t_type 'printf abc§String.upcase()'; t_run ''
  t_spy_calls; t_eq $REPLY 3 "reloaded"
}

# A user accept-line widget installed before loading is chained while
# loaded and is the active accept-line again after unload.
test_B08_user_accept_line_restored() {
  t_session -r '_t_acc() { print -n a >> $T/acc; zle .accept-line }; zle -N accept-line _t_acc'
  t_run 'echo x'
  t_run 'printf abc |> String.upcase()'
  t_spy_calls; t_eq $REPLY 1 "|> line runs through the user widget"
  t_run 'print -r -- $widgets[accept-line] $widgets[._expipe_orig_accept-line] > state1'
  t_file state1; t_eq "$REPLY" $'user:_expipe_accept user:_t_acc\n' "chained while loaded"
  t_run 'expipe-zsh unload'
  t_run 'print -r -- $widgets[accept-line] ${+widgets[._expipe_orig_accept-line]} > state2'
  t_file state2; t_eq "$REPLY" $'user:_t_acc 0\n' "user widget active after unload"
  t_run 'echo y'
  t_eq "$(<$T/acc)" aaaaaa "the user widget ran for every Enter"
}

# `bindkey` output for the old key (and the new one) in emacs and viins
# equals the pre-load output after `key off`, `key <other>` and `unload`:
# with previous user bindings (a widget, a string) and with none.
_t_key_restore() {  # rc-line-with-bindings expected-vi-insertion
  local dump='_t_keys() { local k f=$T/ctl/$1; for k in $'\''\u00a7'\'' "^Xp"; do { bindkey -M emacs -- $k; bindkey -M viins -- $k; bindkey -L -M emacs -- $k; bindkey -L -M viins -- $k; } > $f; f+=.x; done }'
  t_session -r "$dump" -r "$1" -r '_t_keys k0'
  local k sec="\$'\\u00a7'" before
  local -a steps=('expipe-zsh key off' "expipe-zsh key $sec; expipe-zsh key '^Xp'"
                  "expipe-zsh key $sec; expipe-zsh unload")
  local -i n=0
  [[ -s $T/ctl/k0 && -s $T/ctl/k0.x ]] || t_fail "no pre-load bindings recorded"
  before=$(<$T/ctl/k0)
  t_type 'x§'; t_expect_buffer 'x |> '; t_type $'\C-U'
  for k in $steps; do
    (( ++n ))
    t_run "$k; _t_keys k$n"
    [[ -s $T/ctl/k$n ]] || t_fail "no bindings recorded after: $k"
    t_eq "$(<$T/ctl/k$n)" "$before" "bindings of the old key after: $k"
  done
  t_eq "$(<$T/ctl/k3.x)" "$(<$T/ctl/k0.x)" "bindings of the other key after unload"
  t_run 'bindkey -v'
  t_type 'x§'; t_expect_buffer "x$2"
}
test_B08_key_restored_user_bindings() {
  _t_key_restore "zle -N _t_prev; _t_prev() { LBUFFER+=PREV }; bindkey -M emacs '§' _t_prev; bindkey -M viins -s '§' 'VI'; bindkey -M viins -s '^Xp' 'MACRO'" VI
}
test_B08_key_restored_default_bindings() { _t_key_restore ':' '§' }

test_B09_hist_ignore_space() {
  t_session -r 'setopt histignorespace'
  t_run ' printf abc |> String.upcase()'
  t_spy_calls; t_eq $REPLY 1 "excluded line still runs"
  t_run 'echo normal'
  t_type $'\e[A'; t_expect_buffer 'echo normal'
  t_type $'\e[A'; t_expect_buffer 'echo normal'
  t_type $'\C-U'
  t_exit
  t_history_file
  t_eq "${(F)reply}" 'echo normal' "persisted history"
}

test_B10_alias_producer_runs_once() {
  t_tmp; t_session -r "alias prod=${(qq)T}/bin/counting-producer"
  t_run 'prod |> String.upcase()'
  t_file producer-count; t_eq "$REPLY" 1 "producer ran once"
  t_eq "$(<$T/spy/1.stdin)" abc "alias output"
  t_type $'\e[A'; t_run ''
  t_file producer-count; t_eq "$REPLY" 2 "once per submission"
  t_spy_calls; t_eq $REPLY 2 "two invocations"
}

test_B11_quoting_regression() {
  local line='printf '\''{}'\'' |> JSON.decode!() |> then(fn _ -> "$USER $(touch SHOULD_NOT_EXIST) '\''quoted'\'' ! &1" end)'
  t_session -r 'setopt banghist'
  t_run "$line"
  t_spy_calls; t_eq $REPLY 1 "one invocation"
  t_spy_argc 1; t_eq $REPLY 2 "argc"
  t_spy_arg 1 2
  t_eq "$REPLY" 'JSON.decode!() |> then(fn _ -> "$USER $(touch SHOULD_NOT_EXIST) '\''quoted'\'' ! &1" end)' "suffix byte exact"
  t_eq "$(<$T/spy/1.stdin)" '{}' "stdin"
  [[ -e $T/work/SHOULD_NOT_EXIST ]] && t_fail "SHOULD_NOT_EXIST was created"
  t_type $'\e[A'; t_expect_buffer "$line"
  t_type $'\C-U'
  t_exit
  t_history_file
  t_eq "${(F)reply}" "printf '{}' | '$T/bin/spy' '|>' 'JSON.decode!() |> then(fn _ -> \"\$USER \$(touch SHOULD_NOT_EXIST) '\\''quoted'\\'' ! &1\" end)'" "persisted history"
}

# Byte-exact suffixes with tricky characters, with RC_QUOTES off and on.
_t_suffixes() {
  local rc=$1 s n=0
  local -a sufs=(
    "'" "''" "'it''s'" '!x' '!!' 'a\b\' '$x ${y} $(z)' '`id`' '§ x' $'a\tb'
    '"q" '\''r'\'' \"' '#{1+1} # not a comment'
  )
  t_session -r "setopt banghist interactivecomments $rc"
  local tab=$'\t' qtab=$'\C-V\t'      # a typed TAB would complete
  for s in $sufs; do
    (( ++n ))
    t_type "printf x |> ${s//$tab/$qtab}"
    t_run ''
    t_spy_calls; t_eq $REPLY $n "invocation for ${(qqqq)s}"
    t_spy_arg $n 2; t_eq "$REPLY" "$s" "suffix ${(qqqq)s} ($rc)"
  done
}
test_B11_suffix_bytes_rcquotes_off() { _t_suffixes norcquotes }
test_B11_suffix_bytes_rcquotes_on()  { _t_suffixes rcquotes }

# `!` in the producer: expanded and shown for confirmation, never run blind.
test_B11_history_expansion_in_producer() {
  t_session -r 'setopt banghist'
  t_run 'echo first'
  t_type 'printf %s !! |> String.upcase()'
  t_enter_refused
  t_expect_buffer 'printf %s echo first |> String.upcase()'
  t_visible 'history expanded'
  t_spy_calls; t_eq $REPLY 0 "nothing ran"
  t_run ''
  t_spy_calls; t_eq $REPLY 1 "runs after confirmation"
  t_eq "$(<$T/spy/1.stdin)" 'echofirst' "expanded producer ran"
  t_type $'\e[A'; t_expect_buffer 'printf %s echo first |> String.upcase()'
  t_type $'\C-U'
  # Quoted or escaped history characters are not expanded.
  t_run "printf '%s' 'a!!' |> String.upcase()"
  t_spy_calls; t_eq $REPLY 2 "single-quoted !! runs directly"
  t_eq "$(<$T/spy/2.stdin)" 'a!!' "literal !!"
  # An unknown event: Zsh reports it, nothing runs, and as in stock
  # Zsh the event is missing from the history entry.
  t_run 'printf x !nonexistent |> String.upcase()'
  t_visible 'event not found'
  t_spy_calls; t_eq $REPLY 2 "nothing ran for an unknown event"
  t_type $'\e[A'; t_expect_buffer 'printf x |> String.upcase()'
  t_type $'\C-U'
  t_exit
  t_history_file
  local gen="| '$T/bin/spy' '|>' 'String.upcase()'"
  t_eq "${(F)reply}" "echo first"$'\n'"printf %s echo first $gen"$'\n'"printf '%s' 'a!!' $gen"$'\n'"printf x $gen" "persisted history"
}

# History files of older versions hold the typed |> line, so an event without
# a literal |> can expand into one. Stock Zsh would read that as a pipe into
# a redirection
# and truncate the file named by the suffix. The expansion is shown first.
_t_sentinel_check() {
  t_eq "$(<$T/work/String.upcase; print -n x)" $'precious\nx' "sentinel byte-identical"
  [[ -e $T/work/String.downcase ]] && t_fail "String.downcase was created"
  return 0
}
_t_legacy_history() { t_tmp; print -rl -- "$@" > $T/home/.zsh_history }
_t_confirmed() {  # call-number suffix: one more CLI call, argv byte exact
  t_spy_calls; t_eq $REPLY $(( $1 - 1 )) "nothing ran before confirmation"
  t_run ''
  t_spy_calls; t_eq $REPLY $1 "one invocation after confirmation"
  t_spy_argc $1; t_eq $REPLY 2 "argc"
  t_spy_arg $1 1; t_eq "$REPLY" "|>" "marker argument"
  t_spy_arg $1 2; t_eq "$REPLY" "$2" "suffix byte exact"
  _t_sentinel_check
}
test_B11_history_event_expands_to_boundary() {
  _t_legacy_history 'printf abc |> String.upcase' 'echo mid' 'echo mid2'
  t_session -r 'print precious > String.upcase'
  local spy="'$T/bin/spy'"
  t_type '!-3'; t_enter_refused
  t_expect_buffer 'printf abc |> String.upcase' 27
  t_visible 'expipe: history expanded; press Enter to run'
  _t_sentinel_check
  _t_confirmed 1 'String.upcase'
  t_type '!-4'; t_enter_refused
  t_expect_buffer 'printf abc |> String.upcase'
  _t_confirmed 2 'String.upcase'
  # Ctrl+O (accept-line-and-down-history) expands as well and runs nothing.
  t_type $'!-5\C-O'; t_settle
  t_expect_buffer 'printf abc |> String.upcase'
  t_visible 'press Enter'
  _t_confirmed 3 'String.upcase'
  # `!` in the Elixir suffix of a literal |> line stays literal.
  t_run 'printf abc |> String.replace("a", "!! !-2 ^a^b")'
  t_spy_calls; t_eq $REPLY 4 "literal line runs directly"
  t_spy_arg 4 2; t_eq "$REPLY" 'String.replace("a", "!! !-2 ^a^b")' "suffix with ! byte exact"
  _t_sentinel_check
  t_exit
  t_history_file
  local l="printf abc | $spy '|>' 'String.upcase'"
  t_eq "${(F)reply}" $'printf abc |> String.upcase\necho mid\necho mid2\n'"$l"$'\n'"$l"$'\n'"$l"$'\n'"printf abc | $spy '|>' 'String.replace(\"a\", \"!! !-2 ^a^b\")'" "persisted history"
  # At the primary prompt right after a legacy entry.
  _t_legacy_history 'printf abc |> String.upcase'
  t_session -r 'print precious > String.upcase'
  t_type '!!'; t_enter_refused
  t_expect_buffer 'printf abc |> String.upcase' 27
  t_type $'\C-U'
  t_type '^upcase^downcase'; t_enter_refused
  t_expect_buffer 'printf abc |> String.downcase'
  _t_confirmed 1 'String.downcase'
}

# Expansions without a boundary, and unknown events, are left to Zsh: the
# same files, commands and history as in a shell without the plugin.
test_B11_history_expansion_without_boundary_like_stock() {
  local -a lines=(
    'echo one'
    'echo !! > o1'
    '^one^two'
    'echo !nosuchevent > o2'
    'echo !echo:s/echo/X/ > o3'
    'echo hi! > o4'
    'print -r -- !$ > o5'
  )
  local l with without screen
  t_session
  for l in $lines; t_run "$l"
  t_visible 'event not found'
  t_spy_calls; t_eq $REPLY 0 "no CLI invocation"
  t_screen; screen=$REPLY
  t_exit
  with=$T
  t_tmp
  t_session -n
  for l in $lines; t_run "$l"
  t_visible 'event not found'
  t_screen; t_eq "$screen" "$REPLY" "terminal output matches a plain shell"
  t_exit
  without=$T
  local f
  for f in o1 o3 o4 o5; do
    t_eq "$(<$with/work/$f)" "$(<$without/work/$f)" "file $f matches a plain shell"
  done
  [[ -e $with/work/o2 || -e $without/work/o2 ]] && t_fail "unknown event ran"
  t_eq "$(<$with/ctl/exec)" "$(<$without/ctl/exec)" "executed commands match a plain shell"
  t_eq "$(<$with/ctl/status)" "$(<$without/ctl/status)" "statuses match a plain shell"
  t_eq "$(<$with/home/.zsh_history)" "$(<$without/home/.zsh_history)" "history matches a plain shell"
}

test_B11_history_expansion_hist_verify() {
  _t_legacy_history 'printf abc |> String.upcase'
  t_session -r 'setopt histverify' -r 'print precious > String.upcase'
  t_type '!!'; t_enter_refused
  t_expect_buffer 'printf abc |> String.upcase'
  t_visible 'history expanded'
  _t_confirmed 1 'String.upcase'
  # The entry written now is an ordinary command: Zsh's own HIST_VERIFY.
  t_run '!!'
  t_expect_buffer "printf abc | '$T/bin/spy' '|>' 'String.upcase'"
  t_spy_calls; t_eq $REPLY 1 "nothing ran"
  t_run ''
  t_spy_calls; t_eq $REPLY 2 "runs after confirmation"
  _t_sentinel_check
  # An ordinary line gets Zsh's own HIST_VERIFY.
  t_run 'echo one > o1'
  t_exec_lines; local -i n=$#reply
  t_run '!!'
  t_expect_buffer 'echo one > o1'
  t_exec_lines; t_eq $#reply $n "HIST_VERIFY: nothing ran"
  t_run ''
  t_exec_lines; t_eq "$reply[-1]" 'echo one > o1' "runs after confirmation"
}

test_B11_history_expansion_options() {
  # NO_BANG_HIST: no expansion; `!!` is a command name, as in stock Zsh.
  _t_legacy_history 'printf abc |> String.upcase'
  t_session -r 'setopt nobanghist' -r 'print precious > String.upcase'
  t_run '!!'
  t_spy_calls; t_eq $REPLY 0 "nothing ran for !!"
  t_exec_lines; t_eq "$reply[-1]" '!!' "!! is literal"
  t_visible 'command not found: !!'
  _t_sentinel_check
  t_exit
  # Custom histchars.
  _t_legacy_history 'printf abc |> String.upcase'
  t_session -r "histchars='@,#'" -r 'print precious > String.upcase'
  t_type ',upcase,downcase'; t_enter_refused
  t_expect_buffer 'printf abc |> String.downcase'
  t_type $'\C-U'
  t_type '@@'; t_enter_refused
  t_expect_buffer 'printf abc |> String.upcase'
  _t_confirmed 1 'String.upcase'
  t_run '!!'
  t_spy_calls; t_eq $REPLY 1 "!! is not an event"
  t_exec_lines; t_eq "$reply[-1]" '!!' "!! is literal with other histchars"
  _t_sentinel_check
}

# A continuation whose earlier lines hold a top-level |> (here from a
# history event) is refused on every Enter; the message names the way out.
test_C04_continuation_refusal_names_ctrl_c() {
  _t_legacy_history 'printf abc |> String.upcase' ': mid'
  t_session -r 'print precious > String.upcase'
  t_run '{ x="'       # inside quotes |> is data, so this line is accepted
  t_run '!-2'
  t_type '"; !-2; }'; t_enter_refused
  t_visible 'press Ctrl+C'
  t_cancel
  t_run 'echo next > o'
  t_file o; t_eq "$REPLY" $'next\n' "usable after Ctrl+C"
  t_spy_calls; t_eq $REPLY 0 "nothing ran from the continuation"
  _t_sentinel_check
}

test_C01_missing_side_keeps_input() {
  t_session
  t_refused 'printf abc |>' 'missing Elixir expression'
  t_refused 'printf abc |>   ' 'missing Elixir expression'
  t_refused '|> String.upcase()' 'missing shell command'
  t_refused '   |> String.upcase()' 'missing shell command'
  t_refused 'printf abc|> String.upcase()' 'space on both sides'
  t_refused 'printf abc |>String.upcase()' 'space on both sides'
  t_refused 'printf abc | |> String.upcase()' 'missing command'
  t_refused 'printf abc > |> String.upcase()' 'missing redirection target'
  ls $T/work | grep -q . && t_fail "files were created: $(ls $T/work)"
  return 0
}

_t_victim_check() {
  t_eq "$(<$T/work/victim; print -n x)" $'precious\nx' "victim byte-identical"
  [[ -e $T/work/producer-count ]] && t_fail "a producer ran"
  return 0
}

test_C04_unsupported_producer_refused() {
  t_tmp; t_session -p "$T/stub:$T/bin:/usr/bin:/bin" -r 'print precious > victim'
  local p=counting-producer
  t_refused "$p && $p |> victim" 'not supported'
  t_refused "$p || $p |> victim" 'not supported'
  t_refused "$p; $p |> victim" 'not supported'
  t_refused "$p & $p |> victim" 'not supported'
  t_refused "{ $p; } |> victim" 'not supported'
  t_refused "($p) |> victim" 'not supported'
  t_refused "if true; then $p; fi |> victim" 'not supported'
  t_refused "for i in 1; do $p; done |> victim" 'not supported'
  t_refused "$p <<EOF |> victim" 'not supported'
  t_refused "f() { $p } |> victim" 'not supported'
  t_refused "[[ -n x ]] |> victim" 'not supported'
  _t_victim_check
}

test_C04_multiline_refused() {
  t_tmp; t_session -p "$T/stub:$T/bin:/usr/bin:/bin" -r 'print precious > victim'
  # A PS2 continuation line.
  t_run 'counting-producer "'
  t_type '" |> victim'
  t_enter_refused
  t_visible 'single line'
  t_cancel
  # A newline inside the buffer (quoted-insert of ^J).
  t_type $'counting-producer\C-V\C-Jcounting-producer |> victim'
  t_enter_refused
  t_visible 'single line'
  t_type $'\C-U'
  t_spy_calls; t_eq $REPLY 0 "no invocation"
  _t_victim_check
}

test_C04_missing_cli_refused() {
  t_tmp; t_session -p "$T/stub:$T/bin:/usr/bin:/bin" -b $T/nonexistent/expipe -r 'print precious > victim'
  t_refused 'counting-producer |> victim' 'CLI not found'
  _t_victim_check
}

test_C04_missing_elixir_refused() {
  t_tmp; t_session -p "$T/bin:/usr/bin:/bin" -r 'print precious > victim'
  t_refused 'counting-producer |> victim' 'elixir not found'
  _t_victim_check
}

test_C05_pipeline_statuses() {
  t_tmp; t_session -p "$T/stub:$T/bin:/usr/bin:/bin"
  t_run 'status7-producer |> String.upcase()'
  t_last_status; t_eq "$REPLY" '0|7 0' "status and pipestatus without PIPE_FAIL"
  t_eq "$(<$T/spy/1.stdin)" abc "stderr is not piped"
  t_visible producer-notice
  t_run 'setopt pipefail'
  t_run 'status7-producer |> String.upcase()'
  t_last_status; t_eq "$REPLY" '7|7 0' "status and pipestatus with PIPE_FAIL"
}

test_C06_ctrl_c_slow_producer() {
  t_tmp; t_session -p "$T/stub:$T/bin:/usr/bin:/bin"
  t_ready_count; local -i n=$REPLY
  t_type $'sleep 30 |> String.upcase()\r'
  local -F deadline=$(( EPOCHREALTIME + T_TIMEOUT ))
  while [[ ! -s $T/spy/1.pid ]]; do
    (( EPOCHREALTIME > deadline )) && t_fail "CLI did not start"
    _t_drain 2
  done
  local spypid=$(<$T/spy/1.pid)
  t_type $'\C-C'
  t_wait_ready $(( n + 1 ))
  kill -0 $spypid 2>/dev/null && t_fail "runner still alive"
  t_last_status; [[ $REPLY == 130\|* ]] || t_fail "status after ^C: $REPLY"
  t_run 'echo next'
  t_visible $'\nnext\n'
  t_type $'\e[A'; t_expect_buffer 'echo next'
  t_type $'\e[A'; t_expect_buffer 'sleep 30 |> String.upcase()'
  t_type $'\C-U'
  t_exit
  t_history_file
  t_eq "${(F)reply}" "sleep 30 | '$T/bin/spy' '|>' 'String.upcase()'"$'\necho next' "persisted history"
}

test_C07_noninteractive_source_is_noop() {
  t_tmp; t_install_spy
  local out
  out=$(cd $T/work && HOME=$T/home SPY_DIR=$T/spy PATH=$T/bin:/usr/bin:/bin \
    $T_ZSH -f -c '
      before=(${(kv)options} ${(k)functions} ${(k)aliases} ${(k)parameters[(I)*expipe*]} $(zmodload))
      source $1 || print "source failed"
      after=(${(kv)options} ${(k)functions} ${(k)aliases} ${(k)parameters[(I)*expipe*]} $(zmodload))
      [[ "$before" == "$after" ]] && print same || print -l "changed:" ${after:|before} ${before:|after}
      printf abc | spy "String.upcase()"
    ' c07 $T_PLUGIN </dev/null)
  t_eq "$out" $'same\nSPY-OUT-1' "no trace; the explicit CLI still works"
  t_spy_arg 1 1; t_eq "$REPLY" 'String.upcase()' "explicit CLI argument"
}

test_A12_input_never_in_argv_or_history() {
  t_tmp
  head -c 4194304 /dev/zero | tr '\0' a > $T/work/big
  { head -c 4194303 /dev/zero | tr '\0' b; print } > $T/work/big-lf
  t_session
  t_run 'cat big |> byte_size()'
  t_run 'cat big-lf |> byte_size()'
  t_spy_calls; t_eq $REPLY 2 "two invocations"
  local -a st
  zstat -A st +size $T/spy/1.stdin; t_eq $st[1] 4194304 "stdin size without LF"
  zstat -A st +size $T/spy/2.stdin; t_eq $st[1] 4194304 "stdin size with LF"
  cmp -s $T/work/big-lf $T/spy/2.stdin || t_fail "stdin differs from the file"
  local f
  for f in $T/spy/*.arg.*; do
    zstat -A st +size $f; (( st[1] < 100 )) || t_fail "large argv element $f"
  done
  t_exit
  grep -q 'aaaa\|bbbb' $T/home/.zsh_history && t_fail "input in history"
  return 0
}

test_X_ctrl_o_and_accept_and_hold_guarded() {
  t_session
  t_type $'printf abc |> String.upcase()\C-O'
  t_settle; t_expect_buffer 'printf abc |> String.upcase()'
  t_visible 'press Enter'
  t_type $'\ea'
  t_settle; t_expect_buffer 'printf abc |> String.upcase()'
  t_spy_calls; t_eq $REPLY 0 "nothing ran"
  t_type $'\C-U'
  t_ready_count; local -i n=$REPLY
  t_type $'echo held\ea'
  t_wait_ready $(( n + 1 ))
  t_expect_buffer 'echo held'
  t_visible $'\nheld\n'
}

test_X_vared_untouched() {
  t_session
  t_run "x='a |> b'"
  t_run 'vared x'
  t_type $'\r'
  t_wait_ready 4
  t_run 'print -r -- "$x" > out'
  t_file out; t_eq "$REPLY" $'a |> b\n' "vared value"
  t_spy_calls; t_eq $REPLY 0 "nothing ran"
}

test_X_vi_keymaps() {
  t_session -r 'bindkey -v'
  t_type 'printf abc§String.upcase()'
  t_expect_buffer 'printf abc |> String.upcase()'
  t_type $'\e'; t_settle 0.2          # vicmd
  t_run ''
  t_spy_calls; t_eq $REPLY 1 "Enter in vicmd runs the line"
  t_spy_arg 1 2; t_eq "$REPLY" 'String.upcase()' "suffix"
  t_type $'\e'; t_settle 0.2
  t_type 'k'; t_expect_buffer 'printf abc |> String.upcase()'
}

# Highlighters wrap every widget whose name has no leading dot, and take an
# alias of a builtin widget (what we keep of accept-line) for the builtin.
test_X_all_widgets_wrapped_by_a_highlighter() {
  t_session -a 'for w in ${${(k)widgets}:#(.*|zle-*|_t_*)}; do
  case $widgets[$w] in
    (user:*) zle -A $w orig-$w; eval "_wrap_$w() { zle orig-$w -- \"\$@\" }" ;;
    (builtin) eval "_wrap_$w() { zle .$w -- \"\$@\" }" ;;
    (*) continue ;;
  esac
  zle -N $w _wrap_$w
done'
  t_type 'print -r -- ordinary > out'; t_type $'\r'; t_settle
  t_file out; t_eq "$REPLY" $'ordinary\n' "an ordinary command"
  t_run 'printf abc |> String.upcase()'
  t_spy_calls; t_eq $REPLY 1 "a |> line"
}

# Frameworks define zle-line-finish with a plain `zle -N`, also when the
# startup file is read again. Zsh's dispatcher and the hooks in it are then off.
test_X_line_finish_replaced_by_a_framework() {
  t_session -a '_t_direct() { zle .accept-line }; zle -N _t_direct; bindkey "^Xd" _t_direct' \
    -a 'zle-line-finish() { print -n x >> $T/fin }; zle -N zle-line-finish'
  local -i n
  for n in 1 2 3; do
    t_type 'printf abc |> upcase'; t_type $'\C-Xd'; t_wait_ready $(( 2 * n ))
    [[ -e $T/work/upcase ]] && t_fail "the raw operator created a file ($n)"
    t_spy_calls; t_eq $REPLY $n "lowered ($n)"
    if (( n < 3 )); then t_run 'source $ZDOTDIR/.zshrc'; else t_run 'expipe-zsh unload'; fi
  done
  t_run 'print -r -- $#precmd_functions > hooks'; t_file hooks; t_eq "$REPLY" $'1\n' "no precmd hook stays"
  local -i before=${#$(<$T/fin)}
  t_run 'true'
  (( ${#$(<$T/fin)} > before )) || t_fail "the other hook is gone after unload"
}

# A highlighter wraps the dispatcher itself. Zsh's add-zle-hook-widget takes
# that wrapper for a hook, and the dispatcher then calls itself.
test_X_hook_dispatcher_wrapped() {
  t_session -a '_t_direct() { zle .accept-line }; zle -N _t_direct; bindkey "^Xd" _t_direct' \
    -a 'zle -A zle-line-finish _t_orig; _t_wrap() { print -n x >> $T/fin; zle _t_orig -- "$@" }; zle -N zle-line-finish _t_wrap'
  local -i n
  for n in 1 2 3; do
    t_type 'printf abc |> upcase'; t_type $'\C-Xd'; t_wait_ready $(( 3 * n - 1 ))
    [[ -e $T/work/upcase ]] && t_fail "the raw operator created a file ($n)"
    t_spy_calls; t_eq $REPLY $n "lowered ($n)"
    (( n < 3 )) || break
    t_run 'expipe-zsh unload'
    t_run "source ${(qq)T_PLUGIN}"
  done
  t_screen; [[ $REPLY != *'nested function'* ]] || t_fail "the dispatcher calls itself"
  [[ -s $T/fin ]] || t_fail "the wrapper is not called"
}

# bracketed-paste-magic replays the pasted keys. A bound multibyte key loses
# bytes in it, and a character with the same first byte makes it wait forever.
test_X_paste_magic_keeps_the_key() {
  t_session -r 'autoload -Uz bracketed-paste-magic url-quote-magic
zle -N bracketed-paste bracketed-paste-magic; zle -N self-insert url-quote-magic
_t_pi() { print -n i >> $T/hooks }; zstyle :bracketed-paste-magic paste-init _t_pi' \
    -a '_t_pf() { print -n f >> $T/hooks }; zstyle :bracketed-paste-magic paste-finish _t_pf'
  local l
  for l in 'print a§b § °£' $'nbsp:\u00a0©' 'printf abc §x' '§' 'printf abc |> f("§")'; do
    t_type $'\e[200~'"$l"$'\e[201~'; t_settle
    t_expect_buffer "$l"
    t_type $'\C-U'
  done
  t_eq "$(<$T/hooks)" ififififif "the user's paste hooks ran"
  t_type 'printf abc§'; t_expect_buffer 'printf abc |> '; t_type $'\C-U'
  # The key comes back after a paste that did not reach its end.
  t_run '_t_pi() { zle .send-break }'
  t_type $'\e[200~x\e[201~'; t_settle; t_type $'\C-C'; t_settle
  t_type 'printf abc§'; t_expect_buffer 'printf abc |> '; t_type $'\C-U'
  t_run 'expipe-zsh unload'
  t_run '{ zstyle -L ":bracketed-paste-magic" paste-finish; zstyle -L ":bracketed-paste-magic" paste-init } > styles; bindkey "§" >> styles'
  t_file styles
  t_eq "$REPLY" $'zstyle :bracketed-paste-magic paste-finish _t_pf\nzstyle :bracketed-paste-magic paste-init _t_pi\n"\\M-B\\M-\'" undefined-key\n' "after unload"
}

# The plugin file of a development version, from before the saved widgets were
# renamed and before the hook check. It must stay as it was, or these tests no longer
# show an upgrade, so its checksum is compared: a search and replace in the whole
# repository would change it as well.
typeset -g _t_old_plugin=$T_ROOT/fixtures/old-plugin.zsh
_t_old_is_old() {
  t_eq "$(cksum < $_t_old_plugin)" '4237785297 33151' "checksum and size of old-plugin.zsh"
}

# `git pull`, then `source ~/.zshrc`: the old code stays, without a word.
test_X_new_file_over_old_version() {
  _t_old_is_old
  t_session -n -r "source ${(qq)_t_old_plugin}"
  t_run "source ${(qq)T_PLUGIN} 2> err; print \$? >> err"
  t_file err; t_eq "$REPLY" $'0\n' "nothing printed"
  T_OUT=
  t_run 'printf abc |> String.upcase()'; t_run 'true'
  t_spy_calls; t_eq $REPLY 1 "the old version still works"
  t_screen; [[ $REPLY != *_expipe_* ]] || t_fail "an error at the prompt"
  t_run 'print -r -- ${#precmd_functions:#_t_precmd} ${(M)precmd_functions:#_expipe*} > hooks'
  t_file hooks; [[ $REPLY != *_expipe* ]] || t_fail "a precmd hook without a function: $REPLY"
}

# The same after an unload that had to leave the old version in the chain.
test_X_new_version_after_unloading_the_old() {
  t_session -n -r "source ${(qq)_t_old_plugin}" \
    -a 'zle -A accept-line _t_other_orig; _t_other() { print -n x >> $T/other; zle _t_other_orig }; zle -N accept-line _t_other' \
    -a 'zle -A accept-and-hold _t_hold_orig; _t_hold() { zle _t_hold_orig }; zle -N accept-and-hold _t_hold'
  t_run 'expipe-zsh unload'
  t_run "source ${(qq)T_PLUGIN}"
  T_OUT=
  t_run 'print -r -- ordinary > out'
  t_file out; t_eq "$REPLY" $'ordinary\n' "an ordinary command"
  t_run 'printf abc |> String.upcase()'
  t_spy_calls; t_eq $REPLY 1 "a |> line runs once"
  t_type 'printf abc |> x()'; t_type $'\ea'; t_settle; t_expect_buffer 'printf abc |> x()'; t_type $'\C-U'
  t_screen; [[ $REPLY != *'nested function'* ]] || t_fail "the chain contains itself"
  t_run 'print -r -- ${(k)widgets[(I)_expipe_orig*]} > left'; t_file left
  t_eq "$REPLY" $'\n' "no widget under the old name"
  t_run 'expipe-zsh unload'; t_run 'print -r -- again > out'
  t_file out; t_eq "$REPLY" $'again\n' "after unload"
}

# Two repairs: a framework replaces the special widget, later a highlighter
# wraps the dispatcher. The hook saved by the first one stays.
test_X_hooks_saved_by_two_repairs() {
  t_session -a 'zle-line-finish() { print -n a >> $T/fin }; zle -N zle-line-finish'
  t_run 'zle -A zle-line-finish _t_orig; _t_wrap() { print -n b >> $T/fin; zle _t_orig -- "$@" }; zle -N zle-line-finish _t_wrap'
  t_run 'expipe-zsh unload'
  t_run "source ${(qq)T_PLUGIN}"
  t_run 'rm -f $T/fin'; : > $T/fin
  t_run 'true'
  t_eq "${(j::)${(os::)$(<$T/fin)}}" ab "each hook runs once per line"
  # Reading the startup file again and again adds nothing.
  t_run 'zle -N zle-line-finish; source $ZDOTDIR/.zshrc'
  t_run 'zle -N zle-line-finish; source $ZDOTDIR/.zshrc'
  : > $T/fin
  t_run 'true'
  t_eq "${(j::)${(os::)$(<$T/fin)}}" ab "each hook runs once per line after two reloads"
}

typeset -g _t_magic='autoload -Uz bracketed-paste-magic url-quote-magic
zle -N bracketed-paste bracketed-paste-magic; zle -N self-insert url-quote-magic'

# The user's own paste-finish replaced ours, so only the next prompt can give
# the key back. A second paste on the line must not make it forget the key.
test_X_paste_magic_twice_without_finish() {
  t_session -r $_t_magic
  t_run '_t_pf() { : }; zstyle :bracketed-paste-magic paste-finish _t_pf'
  t_type $'\e[200~print a\e[201~'; t_settle
  t_type $'\e[200~ b\e[201~'; t_settle
  t_run ''
  t_type 'printf abc§'; t_expect_buffer 'printf abc |> '
}

# A style under a pattern is still the one that counts after unload.
test_X_paste_magic_pattern_style() {
  t_session -r $_t_magic \
    -r '_t_p1() { print -n 1 >> $T/pi }; _t_p2() { print -n 2 >> $T/pi }; zstyle ":bracketed-paste-*" paste-init _t_p1'
  t_type $'\e[200~x\e[201~'; t_settle; t_type $'\C-U'
  t_run 'expipe-zsh unload'
  t_run 'zstyle ":bracketed-paste-*" paste-init _t_p2'
  t_type $'\e[200~x\e[201~'; t_settle; t_type $'\C-U'
  t_eq "$(<$T/pi)" 12 "the user's function, before and after unload"
}

# The paste functions together with the rules for the key and for newlines.
test_X_paste_magic_and_first_use_rules() {
  t_session -r $_t_magic
  t_type $'\e[200~printf abc |> f("§")\n\e[201~'; t_settle
  t_spy_calls; t_eq $REPLY 0 "pasting runs nothing"
  t_expect_buffer $'printf abc |> f("§")\n'
  t_run ''
  t_spy_arg 1 2; t_eq "$REPLY" 'f("§")' "expression without the newline"
  # The key is changed while a paste is replayed: refused, off, another one.
  t_run '_t_pi() { expipe-zsh key ${=what} 2>/dev/null }; zstyle :bracketed-paste-magic paste-init _t_pi'
  t_run 'what=F5';  t_type $'\e[200~a§\e[201~'; t_settle; t_expect_buffer 'a§'; t_type $'\C-U'
  t_type 'x§'; t_expect_buffer 'x |> '; t_type $'\C-U'
  t_run 'what=off'; t_type $'\e[200~a§\e[201~'; t_settle; t_expect_buffer 'a§'; t_type $'\C-U'
  t_type 'x§'; t_expect_buffer 'x§'; t_type $'\C-U'
  t_run "what='^Xp'"; t_type $'\e[200~a§\e[201~'; t_settle; t_type $'\C-U'
  t_type 'x§'; t_expect_buffer 'x§'; t_type $'\C-U'
  t_type $'x\C-Xp'; t_expect_buffer 'x |> '
}
test_X_paste_magic_without_a_key() {
  t_session -r $_t_magic -r 'EXPIPE_KEY=off'
  t_type $'\e[200~a§ °\e[201~'; t_settle; t_expect_buffer 'a§ °'; t_type $'\C-U'
  t_type 'x§'; t_expect_buffer 'x§'; t_type $'\C-U'
  t_run 'bindkey "" > empty 2>&1; bindkey | grep -c expipe >> empty'
  t_file empty; [[ $REPLY != *insert-boundary* && $REPLY == *$'0\n' ]] || t_fail "a binding was made: $REPLY"
}

# A widget with another name gets the function between two prompts: same names, same number.
test_X_paste_widget_changed_in_place() {
  t_session -r 'autoload -Uz bracketed-paste-magic; noop() { : }; zle -N hidden noop; front() { zle hidden }; zle -N bracketed-paste front'
  t_run 'zle -N hidden bracketed-paste-magic'
  t_run 'print -r -- $widgets[hidden] > h'; t_file h; t_eq "$REPLY" $'user:_expipe_paste\n' "the widget"
  t_type $'\e[200~print hello§x\e[201~'; t_settle 0.15; t_expect_buffer 'print hello§x'
  t_type $'\C-U'; t_run 'expipe-zsh unload; print -r -- $widgets[hidden] > h'
  t_file h; t_eq "$REPLY" $'user:bracketed-paste-magic\n' "after unload"
}

# --- The styles of bracketed-paste-magic belong to the user ---
#
# _t_paste_session STYLES: paste hooks `_t_NAME` that append NAME to $T/hooks,
# the styles, and the plugin loaded by hand after a snapshot of the styles
# (all but those in which add-zle-hook-widget keeps its lists).
# A dynamic style (zstyle -e) can count its evaluations in $T/evals.
_t_paste_session() {
  t_tmp; : > $T/hooks
  t_session -n -r $_t_magic -r 'for _t_h in i j k f g h; do functions[_t_$_t_h]="print -n $_t_h >> \$T/hooks"; done' -r "$1"
  # The first paste loads bracketed-paste-magic, which adds a style of its own.
  _t_magic_paste one
  t_run '_t_styles() { print -rl -- ${${(f)"$(zstyle -L)"}:#zstyle zle-(hook|line-|isearch|history)*} }; _t_styles > before'
  _t_hooks_ran; T_STOCK=$REPLY
}
typeset -g T_STOCK      # hooks and evaluations of a paste without expipe
_t_load() { t_run "source ${(qq)T_PLUGIN}" }
_t_magic_paste() {
  t_type $'\e[200~'"$1 § °"$'\e[201~'; t_settle; t_expect_buffer "$1 § °"
  t_type $'\C-U'
}
_t_hooks_ran() {  # -> REPLY, and start again
  local f; REPLY=
  for f in hooks evals; do [[ ! -s $T/$f ]] || REPLY+="$f:$(<$T/$f) "; : > $T/$f; done
}
_t_same_styles() {  # when
  t_run '_t_styles > now'
  t_file before; local b=$REPLY; t_file now; t_eq "$REPLY" "$b" "zstyle -L $1"
}
_t_key_works() { t_type 'printf abc§'; t_expect_buffer 'printf abc |> '; t_type $'\C-U' }

# Loaded, during two pastes and unloaded: nothing differs from Zsh without
# expipe. $1 is what one paste does there (hooks, evaluations).
_t_styles_untouched() {  # styles stock
  _t_paste_session "$1"
  t_eq "$T_STOCK" "$2" "hooks of a paste without expipe"
  _t_load; _t_same_styles "loaded"
  _t_hooks_ran; t_eq "$REPLY" '' "nothing runs at load"
  local -i n
  for n in 1 2; do
    _t_magic_paste two; _t_hooks_ran; t_eq "$REPLY" "$2" "hooks of paste $n with expipe"
  done
  _t_key_works
  t_run 'expipe-zsh unload'; _t_same_styles "after unload"
  _t_hooks_ran; t_eq "$REPLY" '' "nothing runs at unload"
  _t_magic_paste three; _t_hooks_ran; t_eq "$REPLY" "$2" "hooks of a paste after unload"
}
test_X_paste_style_static_init() {
  _t_styles_untouched 'zstyle :bracketed-paste-magic paste-init _t_i' 'hooks:i '
}
test_X_paste_style_static_finish() {
  _t_styles_untouched 'zstyle :bracketed-paste-magic paste-finish _t_f' 'hooks:f '
}
test_X_paste_style_dynamic_init() {
  _t_styles_untouched "zstyle -e :bracketed-paste-magic paste-init 'reply=(_t_i)'" 'hooks:i '
}
test_X_paste_style_dynamic_finish() {
  _t_styles_untouched "zstyle -e :bracketed-paste-magic paste-finish 'reply=(_t_f)'" 'hooks:f '
}
test_X_paste_style_evaluated_once_per_paste() {
  _t_styles_untouched "zstyle -e :bracketed-paste-magic paste-init 'print -n I >> \$T/evals; reply=(_t_i)'
zstyle -e :bracketed-paste-magic paste-finish 'print -n F >> \$T/evals; reply=(_t_f)'" 'hooks:if evals:IF '
}
test_X_paste_style_dynamic_pattern() {
  _t_styles_untouched "zstyle -e ':bracketed-paste-*' paste-init 'print -n I >> \$T/evals; reply=(_t_i)'
zstyle ':bracketed-*' paste-init _t_j; zstyle ':bracketed-*' paste-finish _t_g" 'hooks:ig evals:I '
}
test_X_paste_style_several_hooks_in_order() {
  _t_styles_untouched "zstyle :bracketed-paste-magic paste-init _t_k _t_i _t_j
zstyle -e :bracketed-paste-magic paste-finish 'reply=(_t_h _t_f _t_g)'" 'hooks:kijhfg '
}
# The result of a dynamic style changes from paste to paste.
test_X_paste_style_dynamic_result_changes() {
  _t_paste_session "typeset -gi _t_c=0
zstyle -e :bracketed-paste-magic paste-init 'if (( _t_c++ % 2 )); then reply=(_t_j); else reply=(_t_i _t_k); fi'"
  _t_load
  _t_magic_paste a; _t_magic_paste b; _t_magic_paste c
  t_run 'expipe-zsh unload'
  _t_magic_paste d; _t_magic_paste e
  _t_hooks_ran; t_eq "$T_STOCK$REPLY" 'hooks:ik hooks:jikjikj ' "the result alternates"
}
test_X_paste_style_loaded_twice_and_again() {
  _t_paste_session "zstyle -e :bracketed-paste-magic paste-init 'print -n I >> \$T/evals; reply=(_t_i)'"
  t_run 'print -r -- $widgets[bracketed-paste] > widget'
  _t_load; _t_load; _t_same_styles "loaded twice"
  _t_magic_paste a; _t_hooks_ran; t_eq "$REPLY" "$T_STOCK" "loaded twice"
  _t_key_works
  t_run 'expipe-zsh unload'; _t_same_styles "after the first unload"
  _t_load; _t_magic_paste b; _t_hooks_ran; t_eq "$REPLY" "$T_STOCK" "loaded again"
  _t_key_works
  t_run 'expipe-zsh unload'; _t_same_styles "after the second unload"
  t_run 'print -r -- $widgets[bracketed-paste] >> widget; print -rl -- ${(k)functions[(I)_expipe*]} ${(k)parameters[(I)_expipe*]} ${(M)precmd_functions:#_expipe*} >> widget'
  # One function stays, because a user's widget can call it by name; see
  # X_paste_name_kept_by_a_user_widget.
  t_file widget; t_eq "$REPLY" $'user:bracketed-paste-magic\nuser:bracketed-paste-magic\n_expipe_paste\n' "nothing else is left"
}
# What the user sets while expipe is loaded is there after unload.
test_X_paste_style_changed_after_load() {
  _t_paste_session "zstyle -e :bracketed-paste-magic paste-init 'reply=(_t_i)'; zstyle :bracketed-paste-magic paste-finish _t_f"
  _t_load
  t_run "zstyle -e :bracketed-paste-magic paste-init 'reply=(_t_j)'; zstyle -d :bracketed-paste-magic paste-finish; _t_styles > before"
  _t_magic_paste a; _t_hooks_ran; t_eq "$REPLY" 'hooks:j ' "the new style counts"
  _t_key_works
  t_run 'expipe-zsh unload'; _t_same_styles "after unload"
  _t_magic_paste b; _t_hooks_ran; t_eq "$REPLY" 'hooks:j ' "and after unload"
}
# Ctrl+C while bracketed-paste-magic waits for a key, in a paste hook of the
# user, and in a paste whose end never comes.
test_X_paste_interrupted() {
  _t_paste_session "zstyle -e :bracketed-paste-magic paste-init 'reply=(_t_i \$_t_more)'
_t_wait() { print >> \$T/waiting; zle .read-command }"
  _t_load
  local -i n
  for n in 1 2; do
    t_run '_t_more=_t_wait'
    t_type $'\e[200~x §\e[201~'; _t_wait_lines $T/waiting $n "the paste hook"
    t_ready_count; local -i r=$REPLY
    t_type $'\C-C'; t_wait_ready $(( r + 1 ))
    _t_key_works
    t_run '_t_more='
    _t_magic_paste a; _t_key_works
  done
  t_ready_count; r=$REPLY
  t_type $'\e[200~x'; t_settle; t_type $'\C-C'; t_settle
  t_type $'\e[201~'; t_settle; t_type $'\C-C'; t_settle
  _t_key_works; _t_magic_paste b; _t_key_works
  t_run 'expipe-zsh unload'; _t_same_styles "after unload"
}
# url-quote-magic quotes a pasted URL, with expipe as without.
test_X_paste_url_quote_magic() {
  _t_paste_session "zstyle -e :bracketed-paste-magic paste-init 'reply=(_t_i)'"
  local url=$'\e[200~http://example.com/?a=1&b=°§\e[201~' stock
  t_type 'print '; t_type $url; t_settle; t_buffer; stock=$T_BUF; t_type $'\C-U'
  [[ $stock == *'\?a\=1\&b\=°§' ]] || t_fail "url-quote-magic is not active: $stock"
  _t_load
  t_type 'print '; t_type $url; t_settle; t_expect_buffer "$stock"; t_type $'\C-U'
  _t_key_works
}
# A framework defines the widget again after expipe, another plugin has
# wrapped it, and both happen at a later prompt.
test_X_paste_widget_replaced_or_wrapped() {
  _t_paste_session ''
  local wrap='zle -N _t_saved ${widgets[bracketed-paste]#user:}; _t_wrap() { print -n i >> $T/hooks; zle _t_saved -- "$@" }; zle -N bracketed-paste _t_wrap'
  t_run "$wrap"; _t_load
  _t_magic_paste a; _t_key_works
  t_run 'zle -N bracketed-paste bracketed-paste-magic'; _t_magic_paste b; _t_key_works
  t_run "$wrap"; _t_magic_paste c; _t_key_works
  _t_hooks_ran; t_eq "$REPLY" 'hooks:ii ' "the other widget ran"
  t_run 'expipe-zsh unload'
  _t_magic_paste d
  t_run 'print -r -- $widgets[bracketed-paste] $widgets[_t_saved] > w'
  t_file w; t_eq "$REPLY" $'user:_t_wrap user:bracketed-paste-magic\n' "after unload"
}

# A widget of the user keeps the name of the function that `bracketed-paste`
# runs, and calls it after unload. If that fails, Zsh reads the paste as keys.
test_X_paste_name_kept_by_a_user_widget() {
  _t_paste_session "_t_i() { print -r -- \"\$WIDGET \$#\" >> \$T/seen; \${_t_more:-:} }; zstyle :bracketed-paste-magic paste-init _t_i
_t_wait() { print >> \$T/waiting; zle .read-command }
_t_w() { \$_t_orig \"\$@\"; print -r -- \"status \$?\" >> \$T/seen }
_t_v() { local v; \$_t_orig v; print -r -- \"parameter \$v\" >> \$T/seen }; zle -N _t_v; bindkey '^Xv' _t_v"
  local take='_t_orig=${widgets[bracketed-paste]#user:}; zle -N bracketed-paste _t_w'
  local lines=$'print ran > ran1\nprint second § °' stock
  # What the widget does: a paste, one with a numeric argument, one into a parameter.
  _t_three_pastes() {  # -> REPLY
    : > $T/seen
    t_type $'\e[200~'"$lines"$'\e[201~'; t_settle; t_expect_buffer "$lines"; t_type $'\C-U'
    t_type $'\e3\e[200~a b\e[201~'; t_settle; t_buffer; t_type $'\C-U'
    t_type $'\C-Xv'"a b"$'\e[201~'; t_settle; t_type $'\C-U'; t_settle 0.1   # it ends with the next key
    [[ ! -e $T/work/ran1 ]] || t_fail "a pasted line ran"
    REPLY="$T_BUF|$(<$T/seen)"
  }
  t_run "$take"; _t_three_pastes; stock=$REPLY
  [[ $stock == *status*status*'parameter a b' ]] || t_fail "the widgets did not run: $stock"
  t_run 'zle -N bracketed-paste bracketed-paste-magic'
  local -i n
  for n in 1 2; do
    _t_load; t_run "$take; print -r -- \$_t_orig > name"
    t_file name; t_eq "$REPLY" $'_expipe_paste\n' "the name while loaded ($n)"
    _t_three_pastes; t_eq "$REPLY" "$stock" "loaded ($n)"
    _t_key_works
    t_run 'expipe-zsh unload'
    _t_three_pastes; t_eq "$REPLY" "$stock" "after unload ($n)"
    t_run '_t_more=_t_wait'
    t_type $'\e[200~x\e[201~'; _t_wait_lines $T/waiting $n "the paste hook"
    t_ready_count; local -i r=$REPLY
    t_type $'\C-C'; t_wait_ready $(( r + 1 ))
    t_run '_t_more='
    _t_three_pastes; t_eq "$REPLY" "$stock" "after an interrupted paste ($n)"
    t_run 'print -rl -- ${(k)functions[(I)_expipe*]} ${(k)parameters[(I)_expipe*]} > left; zle -N bracketed-paste bracketed-paste-magic'
    t_file left; t_eq "$REPLY" $'_expipe_paste\n' "one function is left ($n)"
  done
}
# A paste hook starts a second paste. The key is off until the outer one ends
# and comes back then.
test_X_paste_in_a_paste_hook() {
  _t_paste_session "_t_i() { (( _t_depth || ! _t_nest )) && return; local -i _t_depth=1; zle -U \$'in\\e[201~'; zle _t_second }
zle -N _t_second bracketed-paste-magic; zstyle :bracketed-paste-magic paste-init _t_i"
  _t_load; t_run '_t_nest=1'
  local -i n
  for n in 1 2; do
    t_type $'\e[200~a§b °\e[201~'; t_settle; t_expect_buffer 'ina§b °'; t_type $'\C-U'
    _t_key_works
  done
}

# --- The user's ERR trap sees only the commands of the user ---
#
# The trap adds a line to $T/err. _t_errors NUMBER WHAT: so many since the last call.
typeset -g _t_err_def='_t_err() { print -r -- "${(j: < :)funcstack[2,-1]}" >> $T/err }'
_t_errors() {
  local -a l
  [[ ! -s $T/err ]] || l=("${(@f)$(<$T/err)}")
  (( $#l == $1 )) || t_fail "$2: the trap ran $#l times, not $1:"$'\n'"${(F)l/#/#   }"
  : > $T/err
}
_t_err_trap() {  # command that sets the trap
  t_session -n -r $_t_magic -r $_t_err_def
  t_run "$1"; : > $T/err
  t_run 'true'; _t_errors 0 "stock prompt"
  # Commands fail in Zsh's own paste function, too. The first paste loads it.
  local -i n stock
  for n in 1 2; do
    : > $T/err
    t_type $'\e[200~a§b\e[201~'; t_settle; t_expect_buffer 'a§b'; t_type $'\C-U'
    _t_lines $T/err; stock=$REPLY
  done
  : > $T/err
  for n in 1 2; do
    _t_load; _t_errors 0 "load ($n)"
    t_run 'true'; t_run 'print x | tr x y'; _t_errors 0 "ordinary commands"
    t_run 'false'; _t_errors 1 "a command that fails"
    t_type 'printf abc§'; t_expect_buffer 'printf abc |> '; _t_errors 0 "the key"
    t_type 'String.trim()§'; t_expect_buffer 'printf abc |> String.trim() |> '; _t_errors 0 "the key for the next stage"
    t_type 'f("§'; t_expect_buffer 'printf abc |> String.trim() |> f("§'; _t_errors 0 "the key in a string"
    t_type $'\C-Uprintf abc |> '
    t_type $'String.upcase()\r'; t_settle; _t_errors 0 "Enter on a |> line"
    t_spy_calls; t_eq $REPLY $(( 2 * n - 1 )) "the line ran"
    t_type $'\e[A'; t_expect_buffer 'printf abc |> String.upcase()'; t_type $'\C-U'; _t_errors 0 "recall"
    t_run 'printf a! |> x()'; _t_errors 0 "Enter on a |> line with !"
    t_refused 'a; b |> c' 'not supported before'; _t_errors 0 "a refused line"
    t_type $'\e[200~a§b\e[201~'; t_settle; t_expect_buffer 'a§b'; t_type $'\C-U'
    _t_errors $stock "a paste"
    t_run 'expipe-zsh status'; t_run 'expipe-zsh key "^Xp"'; t_run 'expipe-zsh key off'; _t_errors 0 "expipe-zsh"
    t_run 'expipe-zsh key F5'; _t_errors 1 "expipe-zsh key F5"
    t_run 'expipe-zsh unload'; _t_errors 0 "unload"
    t_type 'print -r -- x'; t_type $'\r'; t_settle; _t_errors 0 "keys and Enter after unload"
  done
  _t_load; t_exit; _t_errors 0 "exit"
}
test_X_err_trap_not_run()      { _t_err_trap 'trap _t_err ERR' }
test_X_err_function_not_run()  { _t_err_trap 'TRAPZERR() { _t_err }' }
# The repair of a hook that a framework has replaced, before the next prompt.
test_X_err_trap_hook_repaired() {
  t_session -n -r $_t_err_def
  t_run 'trap _t_err ERR'
  t_run "source ${(qq)T_PLUGIN}; zle-line-finish() { : }; zle -N zle-line-finish"
  t_run 'print -r -- $widgets[zle-line-finish] > w'
  t_file w; t_eq "$REPLY" $'user:azhw:zle-line-finish\n' "the hook was repaired"
  _t_errors 0 "the repair"
}
# These options end a function or the shell at a command that fails.
_t_err_option() {
  t_session -r $_t_magic -n
  t_run "setopt $1"; _t_load
  local -i n
  for n in 1 2; do
    t_type 'printf abc§'; t_expect_buffer 'printf abc |> '; t_type $'String.upcase()\r'; t_settle
    t_spy_calls; t_eq $REPLY $(( 2 * n - 1 )) "the line ran ($n)"
    t_run 'printf a! |> x()'; t_spy_calls; t_eq $REPLY $(( 2 * n )) "the line with ! ran ($n)"
    _t_magic_paste a; _t_key_works
    t_run 'expipe-zsh status'; t_run 'expipe-zsh unload'; t_run 'true'
    t_run 'print -r -- $widgets[accept-line] > w'; t_file w; t_eq "$REPLY" $'builtin\n' "unload is complete ($n)"
    _t_load
  done
}
test_X_err_return_set() { _t_err_option err_return }
test_X_err_exit_set()   { _t_err_option err_exit }

# --- Unload removes every binding to a widget that it deletes ---
#
# Zsh keeps a deleted widget while a key is bound to it, and can crash when
# something reads $widgets then. So these tests look at the bindings only.
# _t_maps FILE: the bindings of all keymaps. A name of an alias is one, too.
_t_maps() { t_run 'for k in ${(o)keymaps}; do print -r -- "[$k]"; bindkey -L -M $k; done > '$1; }
# Keymaps copied while expipe is loaded, with and without keys of the user, are
# afterwards like copies made without expipe.
test_X_unload_copied_keymaps() {
  local copy='bindkey -N mine emacs; bindkey -N vmine viins; bindkey -N cmine vicmd; bindkey -N "o d" emacs; bindkey -A mine main'
  t_session -n -e EXPIPE_KEY='^X|'
  t_run "$copy"; _t_maps before
  local -i n
  for n in 1 2; do
    t_run 'bindkey -A emacs main'; _t_load; t_run "$copy"
    if (( n == 2 )); then
      # The copies keep the first key when the key is changed.
      t_run 'expipe-zsh key "^Xp"'
      t_type 'printf a'; t_type $'\C-X|'; t_expect_buffer 'printf a |> '; t_type $'\C-U'
    fi
    t_run 'expipe-zsh unload'
    _t_maps after
    t_file before; local b=$REPLY; t_file after; t_eq "$REPLY" "$b" "the keymaps after unload ($n)"
  done
}
# Keys that the user has bound to the key's widget: a prefix of other keys, a
# range, a dash, quotes and a backslash; and to other widgets of expipe.
test_X_unload_other_keys() {
  t_session -n
  t_run 'bindkey -N mine emacs; bindkey -N "o d" vicmd; bindkey -M mine "^Xq" _t_dump; bindkey -M mine "^X^E" undo'
  t_run 'for k in "^X" "^X^X" "^T" "^U" "\"" "^X\\\\" "\$" "x y"; do bindkey -M mine -r -- $k; done; bindkey -M mine -r -- -; bindkey -M "o d" -r "\`"; bindkey -M vicmd -r "^Xk"; bindkey -r "^Xk"; bindkey -r "^X^K"; bindkey -r "^X^L"; bindkey -M mine -s "^Xs" "x expipe-insert-boundary"'
  _t_maps before
  _t_load
  t_run 'w=expipe-insert-boundary; for k in "^X" "^X^X" "^T" "^U" "\"" "^X\\\\" "\$" "x y"; do bindkey -M mine -- $k $w; done; bindkey -M mine -- - $w; bindkey -M "o d" "\`" $w; bindkey -M vicmd "^Xk" $w; bindkey "^Xk" $w; bindkey "^X^K" _expipe_finish; bindkey "^X^L" ._expipe_orig_accept-line'
  t_run 'expipe-zsh unload'
  _t_maps after
  t_file before; local b=$REPLY; t_file after; t_eq "$REPLY" "$b" "the keymaps after unload"
}
# What the key does then. In a keymap like emacs and viins § is text again.
test_X_unload_key_in_copied_keymap() {
  local from
  for from in emacs viins; do
    t_session -r $_t_magic -a "bindkey -N mine $from; bindkey -A mine main"
    t_run 'expipe-zsh unload'
    t_type 'x§y°'; t_expect_buffer 'x§y°'; t_type $'\C-U'
    t_type $'\e[200~a§b °\e[201~'; t_settle; t_expect_buffer 'a§b °'; t_type $'\C-U'
    t_exit; rm -f $T/ctl/*
  done
}

test_X_unload_when_wrapped_by_another_widget() {
  t_session -a 'zle -A accept-line _t_other_orig; _t_other() { print -n x >> $T/other; zle _t_other_orig }; zle -N accept-line _t_other'
  t_run 'printf abc |> String.upcase()'
  t_spy_calls; t_eq $REPLY 1 "chained: runs"
  t_run 'expipe-zsh unload'
  t_visible 'expipe stays loaded as a pass-through'
  t_run 'echo still-works'
  t_visible $'\nstill-works\n'
  t_eq "$(<$T/other)" xxx "the other widget kept running"
  t_run "source ${(qq)T_PLUGIN}"
  t_run 'printf abc |> String.upcase()'
  t_spy_calls; t_eq $REPLY 2 "reloaded inside the existing chain"
  t_run 'print -r -- $widgets[accept-line] $widgets[._expipe_orig_accept-line] > state'
  t_file state; t_eq "$REPLY" $'user:_t_other builtin\n' "chain intact"
}

# zsh-history-substring-search goes on only while the line is the one it showed last. If it
# does not know the line as typed, it takes it for a new search and stays there.
test_H6_recall_history_substring_search() {
  t_session -a '_history_substring_search_result=
_t_up() {
  [[ -z $BUFFER || $BUFFER == "$_history_substring_search_result" ]] || return 0
  zle up-line-or-history
  _history_substring_search_result=$BUFFER
}
zle -N _t_up; bindkey "^Xu" _t_up'
  t_run 'print -r -- one'; t_run 'printf abc |> f()'; t_run 'print -r -- two'
  t_type $'\C-Xu'; t_expect_buffer 'print -r -- two'
  t_type $'\C-Xu'; t_expect_buffer 'printf abc |> f()'
  t_type $'\C-Xu'; t_expect_buffer 'print -r -- one'
  t_type $'\C-U'
}

test_X_history_options_and_parameters() {
  t_session -r 'setopt histignoredups'
  t_run 'print -r -- "$HISTFILE $HISTSIZE $SAVEHIST" > before'
  t_run 'printf abc |> String.upcase()'
  t_run 'printf abc |> String.upcase()'
  t_run 'print -r -- "$HISTFILE $HISTSIZE $SAVEHIST" > after'
  t_run 'fc -ln 1 > fclist'
  t_file before; local b=$REPLY; t_file after; t_eq "$REPLY" "$b" "HISTFILE/HISTSIZE/SAVEHIST unchanged"
  t_file fclist
  t_eq "$REPLY" $'print -r -- "$HISTFILE $HISTSIZE $SAVEHIST" > before\nprintf abc | \''"$T/bin/spy"$'\' \'|>\' \'String.upcase()\'\nprint -r -- "$HISTFILE $HISTSIZE $SAVEHIST" > after\n' "fc -l: the generated line once (HIST_IGNORE_DUPS)"
}

# HISTFILE entries without EXTENDED_HISTORY timestamps (SHARE_HISTORY).
_t_hist_plain() { t_history_file; reply=("${(@)reply#: [0-9]##:[0-9]##;}") }

_t_hist_persist() {  # option
  t_session -r "setopt $1"
  t_run 'printf abc |> String.upcase()'
  _t_hist_plain; local now="${(F)reply}"
  t_run 'echo next'
  _t_hist_plain; local later="${(F)reply}"
  t_exit
  _t_hist_plain
  local want="printf abc | '$T/bin/spy' '|>' 'String.upcase()'"
  t_eq "$now" "$want" "written at once ($1)"
  t_eq "$later" "$want"$'\necho next' "written by the next command ($1)"
  t_eq "${(F)reply}" "$want"$'\necho next' "persisted history ($1)"
}
test_X_history_inc_append()  { _t_hist_persist incappendhistory }
test_X_history_share()       { _t_hist_persist sharehistory }

test_X_multibyte_typing() {
  t_session
  t_type 'echo °©äö€ §x'
  t_expect_buffer 'echo °©äö€ |> x'
  t_type $'\C-U'
  t_type '°©äö€'; t_expect_buffer '°©äö€'
  t_type $'\C-U'
  t_run "echo °©ä€ > mb"
  t_file mb; t_eq "$REPLY" $'°©ä€\n' "multibyte text through the shell"
}

test_X_user_aliases_do_not_break_loading() {
  t_session -r "alias local='echo LOCAL' print='echo PRINT' zle='echo ZLE' emulate=false typeset=false setopt=false bindkey=false unset=false"
  t_type 'printf abc§String.upcase()'
  t_expect_buffer 'printf abc |> String.upcase()'
  t_run ''
  t_spy_calls; t_eq $REPLY 1 "works with hostile aliases"
  t_run '[[ -o aliases ]] && builtin echo on > aliasopt; alias local >> aliasopt'
  t_file aliasopt; t_eq "$REPLY" $'on\nlocal=\'echo LOCAL\'\n' "alias option and aliases kept"
}

test_X_rc_quotes_in_producer() {
  t_session -r 'setopt rcquotes'
  t_run "printf '%s' 'it''s' |> String.upcase()"
  t_eq "$(<$T/spy/1.stdin)" "it's" "RC_QUOTES producer"
  t_spy_arg 1 2; t_eq "$REPLY" 'String.upcase()' "suffix"
}

# The first byte of § is shared with ° and ©. Bytes of one character that
# arrive further apart than KEYTIMEOUT must still form that character. There is
# a limit: Zsh waits KEYTIMEOUT for the rest of the key, runs self-insert for
# the single byte, and that waits KEYTIMEOUT once more for the rest of the
# character. So send the second byte when self-insert has begun, not after a
# pause that a slow machine makes longer. (Zsh reads KEYTIMEOUT once per line.)
test_X_multibyte_split_bytes() {
  t_session -r 'KEYTIMEOUT=200' \
    -r '_t_insert() { print >> $T/ctl/insert; zle .self-insert }; zle -N self-insert _t_insert'
  t_type 'echo '; t_expect_buffer 'echo '
  local byte
  local -i n
  local -F start
  for byte in $'\xb0' $'\xa7'; do
    _t_lines $T/ctl/insert; n=$REPLY
    start=$EPOCHREALTIME
    t_type $'\xc2'
    _t_wait_lines $T/ctl/insert $(( n + 1 )) "self-insert of the first byte"
    t_eq $(( EPOCHREALTIME - start >= 2 )) 1 "the bytes are further apart than KEYTIMEOUT"
    t_type $byte
  done
  t_expect_buffer 'echo °§'
}

# Scrollback: Enter replaces the line in place with the generated command (one row, no
# duplicate), then the output follows; with EXPIPE_DISPLAY=typed the typed line stays.
# display.test.zsh has the cases in detail.
_t_display_check() {  # prompt shown for the accepted line, end of the line
  t_run 'printf abc |> String.upcase()'
  t_spy_calls; t_eq $REPLY 1 "one invocation"
  t_screen
  local s=${REPLY%SPY-OUT-1*}; s=${s##*"$1"}
  [[ $s == *"$2"$'\n' ]] || t_fail "not the last text before the output: ${(qqqq)2}: ${(qqqq)s}"
  [[ ${s%$'\n'} != *$'\n'* ]] || t_fail "the command line spans more than one row: ${(qqqq)s}"
  t_type $'\e[A'; t_expect_buffer 'printf abc |> String.upcase()'
  t_type $'\C-U'
  t_exit
  t_history_file; t_eq "${(F)reply}" "printf abc | '$T/bin/spy' '|>' 'String.upcase()'" "history"
}
test_X_display_after_enter() {
  t_session; _t_display_check 'PROMPT% ' "'|>' 'String.upcase()'"
  T=; t_session -e EXPIPE_DISPLAY=typed; _t_display_check 'PROMPT% ' 'printf abc |> String.upcase()'
}

# Transient-prompt themes redraw the accepted line from zle-line-finish.
test_X_display_with_line_finish_reset_prompt() {
  local -a fin=(-a '_t_fin() { PS1="T> "; zle reset-prompt }; zle -N zle-line-finish _t_fin'
    -a '_t_restore() { PS1="PROMPT%# " }; precmd_functions+=(_t_restore)')
  t_session $fin; _t_display_check 'T> ' "'|>' 'String.upcase()'"
  T=; t_session $fin -e EXPIPE_DISPLAY=typed; _t_display_check 'T> ' 'printf abc |> String.upcase()'
}

test_X_status_and_usage() {
  t_session
  t_run 'expipe-zsh status > st; expipe-zsh bogus 2> err; print $? >> err'
  t_file st
  t_eq "$REPLY" "key: §"$'\n'"cli: $T/bin/spy"$'\n'"elixir: $T/stub/elixir"$'\n'"accept-line: user:_expipe_accept"$'\n'"display: command"$'\n'"cli version: unknown"$'\n'"session: off (the CLI is a script, not the native client)"$'\n' "status"
  t_file err; [[ $REPLY == *usage:*$'\n2\n' ]] || t_fail "usage error: $REPLY"
}

# What the status reads from files and from the runtime cannot control the terminal.
# The CLI here is a script without `#!`, so the plugin takes it for the client.
test_X_status_shows_control_characters() {
  t_tmp
  local bad=$'\e]0;a\a\e[2J' line
  local dir=$T/d$bad$'\n'e
  mkdir -p $dir/bin $dir/lib/expipe/ebin
  print -r -- "{application,expipe,[{vsn,\"1$bad"$'\n'"2\"}]}." > $dir/lib/expipe/ebin/expipe.app
  print -r -- 'if [ "$2" = stop ]; then printf %s "$0" > "$T/ctl/stopped"; exit; fi
for i in version os_pid requests ebin; do printf "%s=/%s\\033]0;a\\a\\033[2J\\n" $i $i; done' > $dir/bin/expipe
  chmod +x $dir/bin/expipe
  local short=$(mktemp -d /tmp/xw.XXXXXX); _t_own $short     # for the path of the socket
  t_session -r "export T XDG_RUNTIME_DIR=$short EXPIPE_BIN=${(qqqq)dir}/bin/expipe"
  t_run 'expipe-zsh status > st'
  t_file st
  [[ ${REPLY//$'\n'/} != *[[:cntrl:]]* ]] || t_fail "control characters: ${(V)REPLY}"
  local v='^[]0;a^G^[[2J'
  local -a lines=(${(f)REPLY})
  t_eq "$lines[2]" "cli: $T/d$v\\ne/bin/expipe" "path"
  t_eq "$lines[5]" "display: command" "display"
  t_eq "$lines[6]" "cli version: 1$v\\n2" "version"
  t_eq "${(F)lines[7,8]}" "runtime version: /version$v
warning: the runtime belongs to another build than the CLI: /ebin$v" "versions"
  t_eq $lines[11] "runtime: running, process /os_pid$v, /requests$v calls" "runtime"
  t_eq $#lines 11 "lines"
  # The recommended command still works as it is printed.
  t_run "${lines[9]#*selected build: }"
  t_eq "$(<$T/ctl/stopped)" "$dir/bin/expipe" "recommendation"
}

# Scripts read the end of the status, for example `expipe-zsh status | tail -n 1`. So
# its last two lines are those of 0.1.0-rc.1 for good; new lines go before them. If this
# test fails after a change of the status, move the new line, do not change the test.
test_X_status_ends_as_in_rc1() {
  local short plugin state sock
  local -A end
  for plugin in $T_PLUGIN $T_ROOT/fixtures/plugin-0.1.0-rc.1.zsh; do
    T= T_FD=
    t_tmp; mkdir -p $T/cli/bin $T/cli/ebin
    print -r -- '{application,expipe,[{vsn,"1"}]}.' > $T/cli/ebin/expipe.app
    # Without `#!`, so that the plugin takes it for the client.
    print -r -- '[ "$2" = status ] && cat "$T/ctl/info" && exit "$(cat "$T/ctl/exit")"' > $T/cli/bin/expipe
    chmod +x $T/cli/bin/expipe
    short=$(mktemp -d /tmp/xw.XXXXXX); _t_own $short
    T_PLUGIN=$plugin t_session -r "export T XDG_RUNTIME_DIR=$short EXPIPE_BIN=$T/cli/bin/expipe"
    for state in same version build protocol code stopping silent none failed off; do
      print 0 > $T/ctl/exit
      print -rl -- version=1 os_pid=77 requests=5 ebin=/x > $T/ctl/info
      case $state in
        (same) print refuses=no >> $T/ctl/info ;;
        (version) print -rl -- version=2 os_pid=77 requests=5 > $T/ctl/info ;;
        (build|protocol|code|stopping) print refuses=$state >> $T/ctl/info ;;
        (silent) : > $T/ctl/info; print 1 > $T/ctl/exit ;;
        (none|failed) print 'not running' > $T/ctl/info; print 1 > $T/ctl/exit ;;
      esac
      [[ $state != failed ]] || t_run 'mkdir -p ${EXPIPE_SOCKET:h}; : > $EXPIPE_SOCKET.nostart'
      [[ $state != off ]] || t_run 'EXPIPE_ONESHOT=1'
      t_run 'expipe-zsh status > st; print -r -- "${EXPIPE_SOCKET:t}" > sock'
      t_file st
      if [[ $plugin == $T_PLUGIN ]]; then
        [[ $state == (version|build|protocol|code) ]] && [[ $REPLY != *$'\nwarning: '* ]] && t_fail "$state: no warning: $REPLY"
        [[ $state == (same|silent|none|failed|off) && $REPLY == *$'\nwarning: '* ]] && t_fail "$state: warning: $REPLY"
      fi
      local -a lines=(${(f)REPLY})
      # The last two, or the only one that rc.1 has about a session that is off.
      [[ $state == off ]] && lines=("$lines[-1]")
      REPLY=${${(F)lines[-2,-1]}/$short/DIR}
      sock=$(<$T/work/sock); REPLY=${REPLY/$sock/SOCKET}
      if [[ $plugin == $T_PLUGIN ]]; then
        end[$state]=$REPLY
        [[ $state != same ]] || t_eq "${${(f)REPLY}[-1]}" 'runtime: running, process 77, 5 calls' "last line"
      else t_eq "$end[$state]" "$REPLY" "end of the status, $state"; fi
    done
    t_run 'unset EXPIPE_ONESHOT; rm -f $EXPIPE_SOCKET.nostart; rmdir ${EXPIPE_SOCKET:h}'
    t_exit
  done
}

# Loading under unusual options and hostile aliases prints nothing and
# leaves every option as it was (compared as `set -o` text, which does not
# depend on the options); the key, Enter and unload still work.
_t_user_options() {  # options...
  t_tmp
  t_session -n -r "$_t_hostile_aliases" -r "'builtin' 'setopt' $*" \
    -r "'builtin' 'set' -o > \"\$T/ctl/o1\"; 'builtin' 'bindkey' -M emacs '§' > \"\$T/ctl/k1\"" \
    -r "'builtin' 'source' ${(qq)T_PLUGIN} > \"\$T/ctl/src\" 2>&1; 'builtin' 'set' -o > \"\$T/ctl/o2\""
  t_eq "$(<$T/ctl/src)" '' "loading prints nothing ($*)"
  t_eq "$(<$T/ctl/o2)" "$(<$T/ctl/o1)" "options unchanged by loading ($*)"
  t_run "'builtin' 'set' -o > \"\$T/ctl/o3\""     # SHIN_STDIN differs from rc time
  t_type 'printf abc§String.upcase()'
  t_expect_buffer 'printf abc |> String.upcase()'
  t_run ''
  t_spy_calls; t_eq $REPLY 1 "|> line runs ($*)"
  t_spy_argc 1; t_eq $REPLY 2 "argc ($*)"
  t_spy_arg 1 1; t_eq "$REPLY" "|>" "marker argument ($*)"
  t_spy_arg 1 2; t_eq "$REPLY" 'String.upcase()' "suffix ($*)"
  t_run "expipe-zsh unload; 'builtin' 'set' -o > \"\$T/ctl/o4\"; 'builtin' 'bindkey' -M emacs '§' > \"\$T/ctl/k2\""
  t_eq "$(<$T/ctl/o4)" "$(<$T/ctl/o3)" "options unchanged by using and unloading the plugin ($*)"
  t_eq "$(<$T/ctl/k2)" "$(<$T/ctl/k1)" "key binding restored by unload ($*)"
  t_exit
}
typeset -g _t_hostile_aliases="alias local='echo LOCAL' print='echo PRINT' zle='echo ZLE' emulate=false typeset=false setopt=false bindkey=false unset=false unfunction=false add-zsh-hook=false add-zle-hook-widget=false"
typeset -ga _t_odd_options=(ksharrays shwordsplit nounset warncreateglobal errreturn
  extendedglob globsubst ignorebraces rcquotes cshjunkiequotes)
test_X_user_options_each_do_not_break_loading() {
  local o
  for o in $_t_odd_options; _t_user_options $o
}
test_X_user_options_all_do_not_break_loading() {
  _t_user_options $_t_odd_options kshglob ignoreclosebraces rcexpandparam noshortloops localoptions
}

# EXPIPE_BIN as a command name; `expipe` on PATH; EXPIPE_KEY empty.
test_X_cli_resolution_and_empty_key() {
  t_tmp; t_install_spy
  t_session -p "$T/stub:$T/bin:/usr/bin:/bin" -b spy -r 'EXPIPE_KEY='
  t_type 'printf abc§'; t_expect_buffer 'printf abc§'; t_type $'\C-U'
  t_run 'printf abc |> String.upcase()'
  t_spy_calls; t_eq $REPLY 1 "EXPIPE_BIN=spy found on PATH"
  t_run 'unset EXPIPE_BIN; ln -s spy $T/bin/expipe; expipe-zsh status > st'
  t_file st; t_eq "${${(f)REPLY}[1,2]}" "key: (none) cli: $T/bin/expipe" "status"
  t_run 'printf abc |> String.upcase()'
  t_spy_calls; t_eq $REPLY 2 "expipe on PATH"
}

# An operator glued to the marker would make stock Zsh truncate the file
# named by the suffix; it is refused like other unsupported producers.
test_C04_near_miss_operator_refused() {
  t_tmp; t_session -p "$T/stub:$T/bin:/usr/bin:/bin" -r 'print precious > victim'
  t_refused 'printf x ||> victim' 'ambiguous operator before >'
  t_refused 'counting-producer ||> victim' 'ambiguous operator'
  t_refused 'counting-producer >|> victim' 'ambiguous operator'
  t_refused 'counting-producer &|> victim' 'ambiguous operator'
  t_type $'counting-producer ||> victim\C-O'
  t_settle; t_expect_buffer 'counting-producer ||> victim'
  t_type $'\C-U'
  t_spy_calls; t_eq $REPLY 0 "no invocation"
  _t_victim_check
}

test_X_accept_and_infer_next_history_guarded() {
  t_session -a "bindkey -M emacs '^Xi' accept-and-infer-next-history"
  t_run 'echo one'
  t_run 'echo two'
  t_type $'printf abc |> String.upcase()\C-Xi'
  t_settle; t_expect_buffer 'printf abc |> String.upcase()'
  t_visible 'press Enter'
  t_spy_calls; t_eq $REPLY 0 "nothing ran"
  t_type $'\C-U'
  t_ready_count; local -i n=$REPLY
  t_type $'echo one\C-Xi'
  t_wait_ready $(( n + 1 ))
  t_expect_buffer 'echo two'
  t_visible $'\none\n'
}

# EXPIPE_BIN unset and `expipe` on PATH: the generated line (what the
# scrollback shows) names the CLI by its bare word.
test_X_generated_line_bare_word() {
  t_tmp; t_install_spy; ln -s spy $T/bin/expipe
  t_session -b - -p "$T/stub:$T/bin:/usr/bin:/bin"
  local line="printf abc |> String.replace(\"a\", \"it's\")"
  t_run "$line"
  t_spy_calls; t_eq $REPLY 1 "one invocation"
  t_spy_argc 1; t_eq $REPLY 2 "argc"
  t_spy_arg 1 1; t_eq "$REPLY" "|>" "marker argument"
  t_spy_arg 1 2; t_eq "$REPLY" "String.replace(\"a\", \"it's\")" "suffix byte exact"
  t_exec_lines
  t_eq "$reply[-1]" "printf abc | expipe '|>' 'String.replace(\"a\", \"it'\\''s\")'" "generated line"
  t_type $'\e[A'; t_expect_buffer "$line"; t_type $'\C-U'
  t_exit
  t_history_file; t_eq "${(F)reply}" "printf abc | expipe '|>' 'String.replace(\"a\", \"it'\\''s\")'" "history"
}

# Anything that shadows the word `expipe` forces the quoted absolute path;
# the shadowing definition never runs.
test_X_generated_line_shadowed_word() {
  t_tmp; t_install_spy; ln -s spy $T/bin/expipe
  t_session -b - -p "$T/stub:$T/bin:/usr/bin:/bin"
  local -a defs=(
    "alias expipe='print -r alias >> shadowed; :'"
    "expipe() { print -r function >> shadowed }"
    "alias -g expipe='print -r galias >> shadowed; :'"
  ) undefs=("unalias 'expipe'" "unfunction 'expipe'" "unalias 'expipe'") hist
  local line='printf abc |> String.upcase()'
  local gen="printf abc | '$T/bin/expipe' '|>' 'String.upcase()'"
  local -i k
  for k in {1..3}; do
    t_run "$defs[k]"
    t_run "$line"
    t_spy_calls; t_eq $REPLY $k "the PATH CLI ran (${defs[k]})"
    t_spy_arg $k 2; t_eq "$REPLY" 'String.upcase()' "suffix"
    t_exec_lines; t_eq "$reply[-1]" "$gen" "absolute form (${defs[k]})"
    t_run "$undefs[k]"
    hist+=("$defs[k]" "$gen" "$undefs[k]")
  done
  [[ -e $T/work/shadowed ]] && t_fail "a shadowing definition ran: $(<$T/work/shadowed)"
  t_exit
  t_history_file; t_eq "${(F)reply}" "${(F)hist}" "history"
}

# Global aliases named `|>` (like the marker argument) or `--` must not be
# expanded in the generated line (nor when the plugin reads key bindings).
test_X_global_alias_double_dash() {
  t_session -r "alias -g -- '--=; print PWNED > F;' '|>=; print PWNED > F;'"
  t_run 'printf abc |> String.upcase()'
  t_spy_calls; t_eq $REPLY 1 "one invocation"
  t_spy_argc 1; t_eq $REPLY 2 "argc"
  t_spy_arg 1 1; t_eq "$REPLY" "|>" "marker argument"
  t_spy_arg 1 2; t_eq "$REPLY" 'String.upcase()' "suffix"
  t_eq "$(<$T/spy/1.stdin)" abc "stdin"
  t_exec_lines; t_eq "$reply[1]" "printf abc | '$T/bin/spy' '|>' 'String.upcase()'" "generated line"
  t_type $'\e[A'; t_expect_buffer 'printf abc |> String.upcase()'; t_type $'\C-U'
  t_run "expipe-zsh key '^Xp'"
  t_run 'expipe-zsh key off'
  t_run 'expipe-zsh unload'
  [[ -e $T/work/F ]] && t_fail "the alias was expanded: F was created"
  t_exit
  t_history_file
  t_eq "${(F)reply}" "printf abc | '$T/bin/spy' '|>' 'String.upcase()'"$'\nexpipe-zsh key \'^Xp\'\nexpipe-zsh key off\nexpipe-zsh unload' "history"
}

# CLI fallback without EXPIPE_BIN: PATH, then bin/expipe next to the plugin
# (checkout), then $prefix/bin/expipe for $prefix/share/expipe (installed).
# The plugin's real location counts, also when it is sourced via symlinks.
_t_layout_cli() {  # plugin [t_session options] -> REPLY: "cli:" line of status
  local T_PLUGIN=$1; shift
  t_session -b - "$@"
  t_run 'expipe-zsh status > st'
  t_file st; REPLY=${(M)${(f)REPLY}:#cli: *}
}
_t_plugin_at() { mkdir -p $T/$1; cp $T_PLUGIN $T/$1/ }
_t_cli_at()    { mkdir -p $T/$1; cp $T/bin/spy $T/$1/expipe }

test_X_cli_installed_layout() {
  t_tmp; t_install_spy
  _t_plugin_at prefix/share/expipe; _t_cli_at prefix/bin
  mkdir $T/dots; ln -s prefix $T/plink
  ln -s ../plink/share/expipe/expipe.plugin.zsh $T/dots/expipe.plugin.zsh
  _t_layout_cli $T/dots/expipe.plugin.zsh
  t_eq "$REPLY" "cli: $T/prefix/bin/expipe" "installed layout via symlinks"
  t_run 'printf abc |> String.upcase()'
  t_spy_calls; t_eq $REPLY 1 "installed CLI ran"
  t_exec_lines
  t_eq "$reply[-1]" "printf abc | '$T/prefix/bin/expipe' '|>' 'String.upcase()'" "generated line"
  t_exit
  # Only a directory named share/expipe implies the installed layout.
  t_tmp; t_install_spy
  _t_plugin_at x/plugins/expipe; _t_cli_at x/bin
  _t_layout_cli $T/x/plugins/expipe/expipe.plugin.zsh
  t_eq "$REPLY" "cli: not found ($T/x/plugins/expipe/bin/expipe)" "other directories"
  t_refused 'printf abc |> String.upcase()' 'CLI not found'
}

test_X_cli_resolution_order() {
  # Checkout layout, sourced through a symlinked file.
  t_tmp; t_install_spy
  _t_plugin_at co; _t_cli_at co/bin
  mkdir $T/dots; ln -s ../co/expipe.plugin.zsh $T/dots/expipe.plugin.zsh
  _t_layout_cli $T/dots/expipe.plugin.zsh
  t_eq "$REPLY" "cli: $T/co/bin/expipe" "checkout layout via a symlink"
  t_run 'printf abc |> String.upcase()'
  t_spy_calls; t_eq $REPLY 1 "checkout CLI ran"
  t_exit
  # Checkout before installed.
  t_tmp; t_install_spy
  _t_plugin_at prefix/share/expipe; _t_cli_at prefix/share/expipe/bin; _t_cli_at prefix/bin
  _t_layout_cli $T/prefix/share/expipe/expipe.plugin.zsh
  t_eq "$REPLY" "cli: $T/prefix/share/expipe/bin/expipe" "checkout before installed"
  t_exit
  # PATH before both.
  t_tmp; t_install_spy
  _t_plugin_at prefix/share/expipe; _t_cli_at prefix/share/expipe/bin; _t_cli_at prefix/bin
  ln -s spy $T/bin/expipe
  _t_layout_cli $T/prefix/share/expipe/expipe.plugin.zsh -p "$T/stub:$T/bin:/usr/bin:/bin"
  t_eq "$REPLY" "cli: $T/bin/expipe" "PATH before the layouts"
}

# Inside a substitution |> is a pipe into a redirection: stock Zsh would
# truncate the file named by the first Elixir word.
test_C04_executable_nested_marker_refused() {
  t_tmp; t_session -p "$T/stub:$T/bin:/usr/bin:/bin" -r 'print precious > String.upcase'
  local m='|> String.upcase' p=counting-producer l
  local -a lines=(
    "x=\$($p $m)" "x=\$($p $m())" "x=\"\$($p $m)\"" "echo \"a \$($p $m)\""
    "echo \$($p $m) |> String.length()"
    "echo \`$p $m\`" "echo \"\`$p $m\`\""
    "cat <($p $m)" "echo x > >($p $m)" "cat =($p $m)"
    "echo \$(echo \$($p $m))" "echo \"\$(echo \"\$($p $m)\")\""
    "echo \${x:-\$($p $m)}" "echo \$($p $m"
    "echo \$(false |$m)" "echo \$(($p $m) )" "(($p $m) ; echo b)"
    "echo \${path['\$($p $m)']}"
  )
  for l in $lines; do
    t_refused "$l" 'inside a command substitution is not supported; use the CLI there'
    t_type "$l"$'\C-O'
    t_settle; t_expect_buffer "$l"
    t_visible 'press Enter'
    t_type $'\C-U'
    T_OUT=      # the next message must be a new one
  done
  t_refused "noglob $p *( $m" 'ambiguous |>'
  # Zsh ends or drops the quotes around these markers and runs them.
  lines=(
    "echo \"\${x:-\$(echo \$(echo \"\$[)}\" $m"
    "echo \"\$[\`echo \\\"a $m\`]\""
    "echo \${x:-=(echo 'a $m')}"
  )
  for l in $lines; do
    T_OUT=
    t_refused "$l" '|> inside a'
  done
  t_spy_calls; t_eq $REPLY 0 "no invocation"
  t_eq "$(<$T/work/String.upcase; print -n x)" $'precious\nx' "sentinel byte-identical"
  [[ -e $T/work/producer-count ]] && t_fail "a producer ran"
  t_eq "$(ls $T/work)" String.upcase "no other file"
}

# A widget that calls `zle .accept-line` bypasses the wrapper. Its line must be
# refused all the same: nothing runs, and the text is back at the next prompt.
_t_direct() {  # line message [text at the next prompt]
  local back=${3-$1}
  T_OUT=
  t_type $'\e[200~'"$1"$'\e[201~'       # pasted: tabs and newlines are text
  t_ready_count; local -i n=$REPLY
  t_type $'\C-Xd'; t_wait_ready $(( n + 1 )); t_settle 0.1
  t_expect_buffer "$back" $#back
  t_screen
  local s=${REPLY//"$2"/}
  (( $#REPLY - $#s == $#2 )) || t_fail "message not shown exactly once: $2"
  [[ $REPLY == *$'\n'"$2"$'\n'*"PROMPT% "* ]] || t_fail "message not on a line of its own: $2"
  [[ $REPLY != *'command not found'* ]] || t_fail "the line was run"
}
_t_direct_cancel() {
  t_cancel
  t_expect_buffer ''
}
_t_direct_rc="_t_direct() { zle .accept-line }; zle -N _t_direct; bindkey '^Xd' _t_direct"
test_C04_direct_accept_line_refused() {
  t_tmp; print precious > $T/work/String.upcase
  t_session -p "$T/stub:$T/bin:/usr/bin:/bin" -r $_t_direct_rc
  local m='|> String.upcase' p=counting-producer l msg
  local -a lines=(
    "true && $p $m"           'expipe: lists, jobs, heredocs'
    "x=\$($p $m)"             'expipe: |> inside a command substitution'
    "$p ||> String.upcase"    'expipe: ambiguous operator before >'
    " $m"                     'expipe: missing shell command before |>'
    "$p |>"                   'expipe: missing Elixir expression after |>'
    $' \t true && '"$p 'ä \\n %s %% \\\\ !' $m \\"$'\t ' 'expipe: lists, jobs, heredocs'
    "true"$'\n'"$p $m"        'expipe: |> works on a single line only'
  )
  for l msg in "${(@)lines}"; do
    case $msg in
      (*heredocs) msg+=" and compound commands are not supported before |>; use: ... | expipe '...'" ;;
      (*substitution) msg+=" is not supported; use the CLI there: \$(... | expipe '...')" ;;
      (*'before >') msg+="; write ' |> ' with spaces or separate the tokens" ;;
      (*only) msg+="; use: ... | expipe '...'" ;;
    esac
    _t_direct "$l" "$msg"
    T_OUT=
    t_enter_refused; t_expect_buffer "$l"; t_visible "$msg"
    _t_direct_cancel
  done
  t_spy_calls; t_eq $REPLY 0 "no invocation"
  t_eq "$(<$T/work/String.upcase; print -n x)" $'precious\nx' "sentinel byte-identical"
  t_eq "$(ls $T/work)" String.upcase "no other file, no producer ran"
  t_exec_lines; t_eq "${(F)reply}" '' "executed commands"
  # A valid line is lowered and run once; it is the only history entry.
  t_ready_count; local -i n=$REPLY
  t_type $'printf abc |> String.upcase()\C-Xd'; t_wait_ready $(( n + 1 ))
  t_spy_calls; t_eq $REPLY 1 "one invocation"
  t_expect_buffer ''
  t_exit
  t_history_file; t_eq "${(F)reply}" "printf abc | '$T/bin/spy' '|>' 'String.upcase()'" "history"
}

# On a continuation line the way out is Ctrl+C, as for a top-level marker.
test_C04_nested_marker_in_continuation_refused() {
  t_tmp; t_session -p "$T/stub:$T/bin:/usr/bin:/bin" -r 'print precious > victim'
  t_run 'x=$('
  t_type 'counting-producer |> victim)'
  t_enter_refused
  t_visible 'press Ctrl+C'
  t_cancel
  t_spy_calls; t_eq $REPLY 0 "no invocation"
  _t_victim_check
}

# First use (U cases of docs/ACCEPTANCE.md).

# Paste with bracketed paste; the text must be in the buffer, not executed.
_t_paste() { t_type $'\e[200~'"$1"$'\e[201~'; t_settle 0.1; t_expect_buffer "$1" }

# A line copied with its newline is still one line. The history holds what the
# hand-typed line holds, and Up shows the line without the newline.
test_U01_pasted_trailing_newline_runs() {
  t_session -r $_t_direct_rc
  local line='cat app.log |> lines() |> length()' nl
  local stored="cat app.log | '$T/bin/spy' '|>' 'lines() |> length()'"
  local -i n=0
  t_run "$line"
  for nl in $'\n' $'\n\n\n'; do
    _t_paste "$line$nl"
    t_spy_calls; t_eq $REPLY $(( n + 1 )) "the paste did not execute"
    t_run ''
    (( ++n ))
    t_spy_calls; t_eq $REPLY $(( n + 1 )) "the pasted line runs once"
    t_spy_arg $(( n + 1 )) 2; t_eq "$REPLY" 'lines() |> length()' "suffix without the newline"
    t_type $'\e[A'; t_expect_buffer "$line"; t_type $'\C-U'
  done
  # An entry with a newline in the quotes is not one that the plugin writes.
  _t_paste "printf abc | '$T/bin/spy' '|>' 'x"$'\n'"'"; t_run ''
  t_type $'\e[A'; t_expect_buffer "printf abc | '$T/bin/spy' '|>' 'x"$'\n'"'"; t_type $'\C-C'; t_settle 0.1
  # The same for a widget that accepts the line without the plugin's Enter.
  _t_paste "$line"$'\n'
  t_ready_count; n=$REPLY
  t_type $'\C-Xd'; t_wait_ready $(( n + 1 ))
  t_spy_arg 5 2; t_eq "$REPLY" 'lines() |> length()' "suffix, accepted directly"
  t_exit
  t_history_file
  t_eq "${(F)reply}" "$stored"$'\n'"$stored"$'\n'"$stored"$'\n'"printf abc | '$T/bin/spy' '|>' 'x\\"$'\n'"'"$'\n'"$stored" "history as for a typed line"
}

# Only newlines at the very end are ignored.
test_U01_other_newlines_stay_refused() {
  t_session
  local l
  for l in $'\nprintf abc |> String.upcase()' $'printf abc |> String.upcase()\n|> lines()' \
           $'printf abc |> String.upcase()\n \n' $'true\nprintf abc |> String.upcase()\n'; do
    _t_paste "$l"
    T_OUT=
    t_enter_refused; t_expect_buffer "$l"; t_visible 'works on a single line only'
    t_type $'\C-C'; t_settle 0.1
  done
  _t_paste $'printf abc |>\n'
  t_enter_refused; t_visible 'missing Elixir expression'
  t_type $'\C-C'; t_settle 0.1
  t_spy_calls; t_eq $REPLY 0 "no invocation"
}

# Ordinary lines with a trailing newline are left to Zsh, byte for byte.
test_U01_ordinary_paste_like_stock() {
  local mode expected= got
  for mode in -n ''; do
    T=; t_session $mode
    _t_paste $'echo one > o1\n';     t_run ''
    _t_paste $'echo two > o2 \n\n';  t_run ''
    t_type $'\e[A'; t_buffer
    t_exec_lines
    got="${(F)reply}|$T_BUF|$(<$T/work/o1)|$(<$T/work/o2)"
    # Ctrl+U alone clears one line of the recalled entry; the Ctrl+D of t_exit
    # would not end the shell, and the history would be written after a hangup.
    _h_clear; t_expect_buffer ''
    t_exit
    [[ -s $T/home/.zsh_history ]] || t_fail "no history file after the shell ended (t_session $mode)"
    got+="|$(<$T/home/.zsh_history)"
    if [[ -n $mode ]]; then expected=$got; else t_eq "$got" "$expected" "same as a stock shell"; fi
  done
}

test_U05_multiline_paste_names_the_single_line_rule() {
  t_session
  local l
  for l in $'printf abc\n|> lines()\n|> length()' $'printf abc |>\nlines() |>\nlength()' \
           $'printf abc\n  |> lines()\n  |> length()' $'printf abc |> lines()\n|> length()\n'; do
    _t_paste "$l"
    T_OUT=
    t_enter_refused; t_expect_buffer "$l"
    t_visible "expipe: |> works on a single line only; use: ... | expipe '...'"
    [[ $REPLY != *'space on both sides'* ]] || t_fail "the message about spaces is shown"
    t_type $'\C-C'; t_settle 0.1
  done
  t_spy_calls; t_eq $REPLY 0 "no invocation"
}

test_U06_key_name_refused() {
  t_session
  local k
  for k in F5 ctrl-x '<F5>' 'a b'; do
    t_run "expipe-zsh key '$k' 2> err; print \$? >> err; expipe-zsh status > st"
    t_file err
    [[ $REPLY == *"$k"*bindkey*"'^Xp'"*Ctrl+V*$'\n2\n' ]] || t_fail "message and status for $k: $REPLY"
    t_file st; t_eq "${${(f)REPLY}[1]}" 'key: §' "the key is still the old one"
  done
  t_type 'echo F5'; t_expect_buffer 'echo F5'; t_type $'\C-U'
  t_type 'echo x§'; t_expect_buffer 'echo x |> '; t_type $'\C-U'
  # Everything else is accepted, as before.
  for k in "'^Xp'" "'\\e[15~'" "'\\C-xp'" "'~'" "'§'" "'§§'" "\$'\\e[15~'" "'^'"; do
    t_run "expipe-zsh key $k 2> err; print \$? >> err"
    t_file err; t_eq "$REPLY" $'0\n' "accepted: $k"
  done
  t_run "expipe-zsh key '\\e[15~'"
  t_type $'echo x\e[15~'; t_expect_buffer 'echo x |> '
}

test_U06_invalid_expipe_key_binds_nothing() {
  t_session -r 'EXPIPE_KEY=F5; exec 3>&2 2> $T/ctl/load' -a 'exec 2>&3 3>&-'
  local out=$(<$T/ctl/load)
  [[ $out == *F5*bindkey*"no key is bound"* ]] || t_fail "message at load time: $out"
  _t_lines $T/ctl/load; t_eq $REPLY 1 "one line, printed once"
  t_run 'expipe-zsh status > st; print -r -- $? >> st'
  t_file st; t_eq "${${(f)REPLY}[1]}" 'key: (none)' "no key"
  t_type 'echo F5§'; t_expect_buffer 'echo F5§'; t_type $'\C-U'
  t_run 'printf abc |> String.upcase()'
  t_spy_calls; t_eq $REPLY 1 "the typed operator works"
}

# As `expipe-zsh key off`.
test_U06_expipe_key_off() {
  t_session -r 'EXPIPE_KEY=off; exec 3>&2 2> $T/ctl/load' -a 'exec 2>&3 3>&-'
  [[ -f $T/ctl/load ]] || t_fail "the output of loading was not recorded"
  t_eq "$(<$T/ctl/load)" '' "no message"
  t_run 'expipe-zsh status > st'
  t_file st; t_eq "${${(f)REPLY}[1]}" 'key: (none)' "no key"
  t_type 'echo off§'; t_expect_buffer 'echo off§'
}

# The key inserts further stages in the Elixir part.
_t_keys_give() {  # typed expected [cursor]
  t_type "$1"; t_expect_buffer "$2" "$3"; t_type $'\C-U'
}

test_U08_key_inserts_further_stages() {
  t_session
  local c
  for c in ${(s::):-'printf abc§String.trim()§String.upcase()'}; do t_type "$c"; done
  t_expect_buffer 'printf abc |> String.trim() |> String.upcase()' 46
  t_type '§String.reverse()'
  t_expect_buffer 'printf abc |> String.trim() |> String.upcase() |> String.reverse()'
  t_run ''
  t_spy_calls; t_eq $REPLY 1 "one CLI invocation"
  t_spy_argc 1; t_eq $REPLY 2 "argc"
  t_spy_arg 1 2; t_eq "$REPLY" 'String.trim() |> String.upcase() |> String.reverse()' "the whole chain is one argument"
  # In a recalled line, and after a first boundary typed by hand.
  t_type $'\e[A'; t_type '§String.length()'
  t_expect_buffer 'printf abc |> String.trim() |> String.upcase() |> String.reverse() |> String.length()'
  t_type $'\C-U'
  _t_keys_give 'printf abc |> String.trim()§String.upcase()' 'printf abc |> String.trim() |> String.upcase()'
  # After every kind of complete term, at any depth.
  _t_keys_give 'x |> json§' 'x |> json |> '
  _t_keys_give 'x |> f(1)["a"]§' 'x |> f(1)["a"] |> '
  _t_keys_give 'x |> then(&{&1, 2}§' 'x |> then(&{&1, 2} |> '
  _t_keys_give 'x |> f("#{a} # §"§' 'x |> f("#{a} # §" |> '
  _t_keys_give "x |> f('a'§" "x |> f('a' |> "
  _t_keys_give 'x |> f(~r/"/i§' 'x |> f(~r/"/i |> '
  _t_keys_give 'x |> then(fn s -> s§f()§g() end)§h()' 'x |> then(fn s -> s |> f() |> g() end) |> h()'
  _t_keys_give 'x |> Enum.map(&(&1§String.trim()§f?§' 'x |> Enum.map(&(&1 |> String.trim() |> f? |> '
}

test_U08_custom_key() {
  t_session -r "EXPIPE_KEY='^Xp'"
  _t_keys_give $'printf abc\C-Xpf()\C-Xpg()\C-Xp' 'printf abc |> f() |> g() |> '
  t_run "expipe-zsh key '~'"
  _t_keys_give 'printf abc~f()~g("~")~h(~' 'printf abc |> f() |> g("~") |> h(~'
}

test_U08_spacing() {
  t_session
  _t_keys_give 'x |> f() §g()' 'x |> f() |> g()'
  _t_keys_give 'x |> f()  §g()' 'x |> f()  |> g()'
  # Text to the right, with and without a space, and between two stages.
  _t_keys_give $'x |> f()g()\C-B\C-B\C-B§' 'x |> f() |> g()' 12
  _t_keys_give $'x |> f() g()\C-B\C-B\C-B§' 'x |> f() |> g()' 12
  _t_keys_give $'x |> f() g()\C-B\C-B\C-B\C-B§' 'x |> f() |> g()' 11
  _t_keys_give $'x |> f() |> h()\C-B\C-B\C-B\C-B\C-B\C-B\C-B§ g()' 'x |> f() |> g() |> h()' 15
}

test_U08_literal_contexts() {
  t_session
  local l
  local -a lines=(
    # strings, charlists, quoted atoms, an escaped quote
    'x |> String.replace("a", "§")' 'x |> f("a §' "x |> f('a§" 'x |> f(:"a§' 'x |> f("\"a§'
    # sigils with every delimiter, and before the delimiter
    'x |> f(~s(a§' 'x |> f(~r/a§' 'x |> f(~w[a§' 'x |> f(~S"a§' 'x |> f(~s|a§' 'x |> f(~s<a§'
    'x |> f(~s{a§' "x |> f(~s'a§" 'x |> f(~s§'
    # a comment; a character literal; interpolation, also in a sigil
    'x |> f() # a§' 'x |> f() # a)§' 'x |> f(?§' 'x |> f(?\§' 'x |> f("#{a§' 'x |> f("#{g("b")§' 'x |> f(~s(#{a§'
    # nothing complete to the left
    'x |> §' 'x |>§' 'x |> f() |> §' 'x |> f(§' 'x |> f([§' 'x |> f({§' 'x |> f(a,§' 'x |> f(a, §'
    'x |> f(fn a ->§' 'x |> f(a =§' 'x |> f(1 +§' 'x |> f(&§' 'x |> String.§' 'x |> f(a:§'
    'x |> f(fn§' 'x |> f(a and §' 'x |> f() |§'
    # not Elixir, or not certain
    'x |> f)§' 'x |> f(]§' 'x |> <<1>>§' 'x |> a§b§' 'x |> f("""a§'
    # not a line that runs: the boundary is refused or an error
    'a; x |> f()§' 'x|> f()§' 'x || y |> f()§'
  )
  # The first § of this one follows a term; it is there by quoted insert.
  lines=("${(@)lines/x |> a§b§/x |> a$'\C-V'§b§}")
  for l in $lines; do _t_keys_give "$l" "${l//$'\C-V'}"; done
  # Quoted insert and paste.
  _t_keys_give $'x |> f()\C-V§' 'x |> f()§'
  t_type $'\e[200~x |> f()§g()\e[201~'; t_settle; t_expect_buffer 'x |> f()§g()'; t_type $'\C-U'
}

test_U08_key_twice_in_a_later_stage() {
  t_session
  _t_keys_give 'x§§' 'x§' 2
  _t_keys_give 'x§f()§§' 'x |> f()§' 9
  _t_keys_give 'x |> f() §§' 'x |> f() §' 10
  _t_keys_give 'x§f()§g()§§' 'x |> f() |> g()§'
  # Not pressed twice in a row: the operator stays, and the key is literal.
  _t_keys_give $'x§f()§\C-B\C-F§' 'x |> f() |> §'
  # The literal key is no term: a third press adds another one.
  _t_keys_give 'x§f()§§§' 'x |> f()§§'
}

# Zsh then counts bytes; the key reads the expression as characters anyway.
test_U08_without_multibyte() {
  t_session -r 'unsetopt multibyte'
  t_type $'x |> \u00e9()§f(~s"\u00e9"§g()'
  t_run ''
  t_spy_arg 1 2; t_eq "$REPLY" $'\u00e9() |> f(~s"\u00e9" |> g()' "suffix"
  t_run '[[ -o multibyte ]]; print $? > o'
  t_file o; t_eq "$REPLY" $'1\n' "the option of the user"
}

# Zsh keeps a widget that was deleted while a key is bound to it, and reads memory that it
# has freed when $widgets is searched by value. The two variables make that visible: they
# overwrite freed memory, on macOS and with glibc.
test_X_deleted_widget_with_a_key() {
  t_session -e MallocScribble=1 -e MALLOC_PERTURB_=85 \
    -a 'my-widget() { : }
for i in {10..49}; do zle -N my-$i my-widget; bindkey "^Xq$i" my-$i; done; for i in {10..49}; do zle -D my-$i; done'
  t_run ': one'; t_run 'printf abc |> f()'; t_run ': two'
  t_run 'my-paste() { : }; zle -N bracketed-paste my-paste'       # the names are the same
  t_spy_calls; t_eq "$REPLY" 1 "calls"
  t_run 'expipe-zsh unload'; t_run 'print -r -- $+functions[_expipe_accept] > gone'
  t_file gone; t_eq "$REPLY" $'0\n' "unloaded, and the shell is alive"
}
