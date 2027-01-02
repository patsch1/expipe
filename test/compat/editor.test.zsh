# Cases that matter in some configurations only. `after` and `before` say
# whether expipe is loaded after or before everything else.

source ${${(%):-%x}:A:h}/lib.zsh

# --- Line editor hooks ---

# Every hook of expipe is reached, whatever a framework did to the special
# widgets: a widget that accepts the line itself cannot pass a raw |> on.
_c_hooks() {  # configuration order
  # (Not ^Xd: compinit, which zinit runs later, binds that.)
  c_session $1 $2 -a '_t_direct() { zle .accept-line }; zle -N _t_direct; bindkey -M emacs "^Xj" _t_direct; bindkey -M viins "^Xj" _t_direct'
  local -i n
  t_type 'printf abc |> upcase'; c_settle
  t_ready_count; n=$REPLY
  t_type $'\C-Xj'; t_wait_ready $(( n + 1 ))
  [[ -e $T/work/upcase ]] && t_fail "the raw operator reached Zsh and created a file"
  t_spy_calls; t_eq $REPLY 1 "lowered by the line-finish hook"
  c_has zac && return 0      # Up is its history menu
  c_settle; t_type $'\e[A'; c_settle
  t_expect_buffer 'printf abc |> upcase'
}

# --- Key ---

_c_keys() {  # configuration order
  c_session $1 $2
  t_type 'printf abc'; t_type '§'; c_settle
  t_expect_buffer 'printf abc |> ' 14
  c_clear
  # Pressed again, also after suggestions have arrived: a literal key.
  t_type 'printf abc'; c_settle; t_type '§'; c_settle; t_type '§'; t_expect_buffer 'printf abc§' 11
  c_clear
  # The next stage, also after a suggestion has arrived, and a literal key again.
  t_type 'printf abc§f()'; c_settle; t_type '§'; c_settle; t_expect_buffer 'printf abc |> f() |> ' 21
  t_type 'g("§")§'; c_settle; t_type '§'; t_expect_buffer 'printf abc |> f() |> g("§")§'
  c_clear
  t_type "printf '"; t_type '§'; t_expect_buffer "printf '§"
  c_clear
  # Characters that begin with the same byte as the key.
  t_type 'print °£§ é'; t_expect_buffer 'print °£ |>  é'
  c_clear
  t_run "expipe-zsh key '^Xp'"
  t_type 'printf abc'; t_type $'\C-Xp'; t_expect_buffer 'printf abc |> '
  c_clear
  t_type 'printf abc'; t_type '§'; t_expect_buffer 'printf abc§'
  c_clear
  t_run 'for m in emacs viins vicmd; do bindkey -M $m "^Xp"; bindkey -M $m "§"; done > keys'
  t_file keys
  t_eq "$REPLY" $'"^Xp" expipe-insert-boundary\n"\\M-B\\M-\'" undefined-key\n"^Xp" expipe-insert-boundary\n"\\M-B\\M-\'" undefined-key\n"^Xp" undefined-key\n"\\M-B\\M-\'" undefined-key\n' "bindings"
}

# `expipe-zsh key` without an argument: a key is chosen by
# pressing it (F5 and Alt+l, as the bytes that a terminal sends), next to the bindings
# of the framework, which come back afterwards.
_c_choose() {  # configuration order
  c_session $1 $2
  local dump='for m in ${(o)keymaps}; do bindkey -L -M $m; done' before key
  t_run "expipe-zsh key off; { $dump } > b1"; t_file b1; before=$REPLY
  for key in $'\e[15~' $'\el'; do
    _t_drain 1; T_OUT=
    t_ready_count; local -i n=$REPLY
    t_type $'expipe-zsh key > out\r'
    local -F deadline=$(( EPOCHREALTIME + T_TIMEOUT ))
    while t_screen; [[ $REPLY != *'Press the key'* ]]; do
      (( EPOCHREALTIME < deadline )) || t_fail "no question for the key"
      _t_drain 2
    done
    t_type $key; t_wait_ready $(( n + 1 )); c_settle
    t_file out; [[ $REPLY == *$'\n'"EXPIPE_KEY='^["*"'"$'\n' ]] || t_fail "output: $REPLY"
    if c_has 'omz*|p10k_full' && [[ $key == $'\el' ]]; then
      [[ $REPLY == *'was bound to "^Q ls^J" (emacs)'* ]] || t_fail "the macro of Oh My Zsh is not named: $REPLY"
    fi
    t_type 'printf abc'; t_type $key; t_expect_buffer 'printf abc |> '
    c_clear
    t_run "expipe-zsh key off; { $dump } > b2"; t_file b2; t_eq "$REPLY" "$before" "bindings with the key off"
  done
}

# Enter from the vi command mode, and recall there.
_c_vicmd() {  # configuration order
  c_session $1 $2
  t_type 'printf abc |> String.upcase()'; c_settle
  t_type $'\e'; t_settle 0.8
  t_run ''
  t_spy_calls; t_eq $REPLY 1 "Enter in command mode"
  t_spy_arg 1 2; t_eq "$REPLY" 'String.upcase()' "expression"
  c_settle
  t_type $'\e'; t_settle 0.8; t_type k; c_settle
  t_expect_buffer 'printf abc |> String.upcase()'
  t_type A; t_type ' |> x()'; t_expect_buffer 'printf abc |> String.upcase() |> x()'
  t_run ''
  t_spy_arg 2 2; t_eq "$REPLY" 'String.upcase() |> x()' "edited expression"
}

# --- Paste ---

_c_paste() {  # configuration order
  c_session $1 $2
  local on=$'\e[200~' off=$'\e[201~' l
  for l in 'printf abc |> String.upcase()' 'print a§b § °' "printf '%s' 'x |> y' |> f(\"ä\", 'q')"; do
    t_type "$on$l$off"; c_settle
    t_expect_buffer "$l"
    c_clear
  done
  t_spy_calls; t_eq $REPLY 0 "pasting runs nothing"
  t_type "${on}printf abc |> String.upcase()$off"; c_settle; t_run ''
  t_spy_arg 1 2; t_eq "$REPLY" 'String.upcase()' "pasted line runs"
  # Several lines: nothing runs before Enter, and Enter refuses.
  t_type "${on}printf abc |> f()"$'\r'"print x$off"; c_settle
  t_enter_refused; t_buffer
  t_eq "$T_BUF" $'printf abc |> f()\nprint x' "pasted lines stay"
  t_spy_calls; t_eq $REPLY 1 "refused"
}

# The user's dynamic styles, set before the framework, stay as they are.
_c_paste_dynamic() {  # configuration order
  c_session $1 $2 -r "_t_i() { print -n i >> \$T/hooks }; _t_f() { print -n f >> \$T/hooks }
zstyle -e :bracketed-paste-magic paste-init 'print -n I >> \$T/hooks; reply=(_t_i)'
zstyle -e ':bracketed-paste-*' paste-finish 'print -n F >> \$T/hooks; reply=(_t_f)'
_t_styles() { zstyle -L ':bracketed-paste*' paste-init; zstyle -L ':bracketed-paste*' paste-finish }; _t_styles > \$T/work/before"
  local on=$'\e[200~' off=$'\e[201~' when
  for when in loaded unloaded; do
    t_type "${on}print a§b °$off"; c_settle; t_expect_buffer 'print a§b °'
    c_clear
    t_eq "$(<$T/hooks)" IiFf "hooks and evaluations of a paste, $when"
    rm $T/hooks
    [[ $when == loaded ]] || break
    t_type 'printf abc§'; t_expect_buffer 'printf abc |> '
    c_clear
    t_run 'expipe-zsh unload'
  done
  t_run '_t_styles > now; print -r -- ${(M)widgets:#user:_expipe_paste*} >> now'
  t_file before; local b=$REPLY; t_file now; t_eq "$REPLY" "$b"$'\n' "styles after unload"
  [[ -n $b ]] || t_fail "no styles"
}

# --- Continuation lines ---

_c_continuation() {  # configuration order
  c_session $1 $2
  local -i n
  t_run 'print -r -- first'
  t_type $'true &&\r'; t_settle 0.5
  t_type 'printf abc |> f()'; t_type $'\r'; t_settle 0.5
  t_expect_buffer 'printf abc |> f()'
  t_visible 'works on a single line only'
  c_clear
  t_type $'for i in 1 2; do\r'; t_settle 0.4; t_type $'print -r -- n$i\r'; t_settle 0.4; t_run 'done'
  c_result n1 loop; c_result n2 loop
  t_spy_calls; t_eq $REPLY 0 "no call"
  # H2: an event that expands to a raw operator (an old entry).
  t_run "print -s 'printf old |> legacy'"
  c_settle
  t_type $'true &&\r'; t_settle 0.5
  t_type '!printf'; t_type $'\r'; t_settle 0.5
  t_buffer; [[ $T_BUF == ('!printf'|'printf old |> legacy') ]] || t_fail "event on a continuation line: $T_BUF"
  c_clear
  [[ -e $T/work/legacy ]] && t_fail "the raw operator reached Zsh"
  return 0
}

# --- History ---

_c_history() {  # configuration order
  c_session $1 $2
  local up=$'\e[A' down=$'\e[B' l='printf abc |> String.upcase()'
  t_run 'print -r -- one'
  t_run "$l"
  t_run 'print -r -- two'
  c_settle
  # (No dump between the keys: the prefix search of Oh My Zsh goes on only
  # directly after itself.)
  t_type $up; c_settle; t_type $up; t_expect_buffer "$l"
  c_clear
  t_type $up; c_settle; t_type $up; c_settle; t_type $up; t_expect_buffer 'print -r -- one'
  c_clear
  t_type $up; c_settle; t_type $up; c_settle; t_type $up; c_settle; t_type $down; t_expect_buffer "$l"
  c_clear
  # The arrows search for the prefix in Oh My Zsh, else go line by line.
  if c_has 'omz*|p10k_full'; then
    t_type 'printf'; t_type $up; t_expect_buffer "$l"
    c_clear
  fi
  # Incremental search
  if c_isearch; then
    t_type $'\C-R'; t_type 'upcase'; t_settle 0.5
    t_type $'\e[C'; c_settle       # leave the search with the entry
    t_expect_buffer "$l"
    t_run ''
    t_spy_calls; t_eq $REPLY 2 "run from the search"
  fi
}

# Two shells with one history file and the options of the configuration.
_c_two_shells() {  # configuration order
  local l='printf abc |> String.upcase()' a
  local -i n=2
  [[ $1 == (omz*|p10k_full) ]] && n=1     # it sets HIST_IGNORE_DUPS
  c_session $1 $2 -a 'setopt extended_history share_history'
  t_run "$l"
  # The second one, with the same files.
  _w_use one; T=${W_SHELLS[.T]}; a=$T
  mv $a/ctl $a/ctl1; mkdir $a/ctl; W_SHELLS[.T]=$a
  T_NAME=expipe_two T_DUMPS=0
  _c_start
  c_settle; t_type $'\e[A'; t_expect_buffer "$l" ; t_run ''
  t_spy_calls; t_eq $REPLY 2 "the entry of the other shell runs"
  c_exit
  t_eq "$(sed 's/^: [0-9]*:[0-9]*;//' $T/home/.zsh_history | grep -c "^printf abc | .*'|>' 'String.upcase()'$")" $n "entries in the file"
  grep -q 'abc |>' $T/home/.zsh_history && t_fail "raw operator in the history file"
  return 0
}

# --- Suggestions ---

_c_suggest() {  # configuration order
  c_session $1 $2
  local s="printf abc | '$T/bin/spy' '|>' 'String.upcase()'"
  t_run 'printf abc |> String.upcase()'
  # History holds the generated command, so that is what is suggested.
  t_type 'printf a'; c_settle; c_wait_post "${s#printf a}"
  t_type $'\e[C'; t_expect_buffer "$s"        # accept all
  t_run ''
  t_spy_calls; t_eq $REPLY 2 "an accepted suggestion runs once"
  t_spy_arg 2 2; t_eq "$REPLY" 'String.upcase()' "expression"
  # Accept a word, then go on with the operator.
  t_type 'pri'; c_settle; c_wait_post "${s#pri}"
  t_type $'\e[1;5C'; t_buffer                 # in Oh My Zsh: forward-word
  if [[ $T_BUF == 'printf '* ]]; then
    t_type 'abc'; t_type '§'; t_type 'x()'
    c_settle; t_expect_buffer 'printf abc |> x()'
    c_post; t_eq "$REPLY" '' "nothing suggested for a typed operator"
    t_run ''
    t_spy_arg 3 2; t_eq "$REPLY" 'x()' "expression after a partial accept"
  else
    c_clear
  fi
  # Enter takes what was typed, not what is suggested.
  t_type 'printf abc'; c_settle; t_run ''
  c_line; t_eq "$REPLY" 'printf abc' "the suggestion is not run"
}

# With the strategy of expipe: suggestions as typed, also after a typed operator. The display is
# `typed`, so the generated command is not drawn after an accepted suggestion either.
_c_suggest_typed() {  # configuration order
  c_session $1 $2 -a 'ZSH_AUTOSUGGEST_STRATEGY=(expipe history)'
  local l='printf abc |> String.upcase()'
  t_run 'expipe-zsh display typed'; c_settle
  t_run "$l"
  t_type 'printf a'; c_settle; c_wait_post "${l#printf a}"
  t_type $'\e[C'; t_expect_buffer "$l"        # accept all
  c_settle; T_OUT=; t_run ''
  t_spy_calls; t_eq $REPLY 2 "an accepted suggestion runs once"
  t_spy_arg 2 2; t_eq "$REPLY" 'String.upcase()' "expression"
  c_not_drawn "after a suggestion"
  t_type 'printf abc |> S'; c_settle; c_wait_post 'tring.upcase()'
  c_clear
  # Several blanks and tabs after the operator are suggested and run as they were typed.
  local -i n=2
  for l in 'printf two |>  f()' $'printf tab\t|>\tg()'; do
    t_type $'\e[200~'"$l"$'\e[201~'; t_expect_buffer "$l"; t_run ''; c_settle
    t_type "${l[1,9]}"; c_settle; c_wait_post "${l[10,-1]}"
    t_type $'\e[C'; t_expect_buffer "$l"; c_settle; t_run ''
    t_spy_calls; t_eq $REPLY $(( n += 2 )) "an accepted suggestion runs once"
    t_spy_arg $n 2; t_eq "$REPLY" "${l#*\|>}" "expression"
  done
  t_type 'printf two |>  '; c_settle; c_wait_post 'f()'
  c_clear
  t_run 'print -r -- ordinary'
  t_type 'print -r'; c_settle; c_wait_post ' -- ordinary'
  c_clear
  # Unloaded: ordinary suggestions, and no error message.
  t_run 'expipe-zsh unload'; T_OUT=
  t_type 'print -r'; c_settle; c_wait_post ' -- ordinary'
  t_screen; [[ $REPLY != *'not found'* ]] || t_fail "the strategy is missing"
}

# The search widgets of expipe, bound by the user.
_c_search() {  # configuration order
  c_session $1 $2 -a 'for m in emacs viins; do bindkey -M $m "^Xp" expipe-history-search-backward; done'
  t_run 'printf abc |> lines()'; t_run 'print lines'; t_run 'printf x |> lines() |> f()'; t_run 'print z'
  t_type '|> lines'; c_settle; t_type $'\C-Xp'; c_settle; t_expect_buffer 'printf x |> lines() |> f()'
  c_clear
  t_type '|> lines'; c_settle; t_type $'\C-Xp'; c_settle; t_type $'\C-Xp'; c_settle
  t_expect_buffer 'printf abc |> lines()'
  t_run ''; t_spy_calls; t_eq $REPLY 3 "one call"
  # Two spaces after the operator, and a search that begins inside it.
  t_run 'printf abc |>  two()'; c_settle
  t_type '>  t'; c_settle; t_type $'\C-Xp'; c_settle; t_expect_buffer 'printf abc |>  two()'
}

# --- Loading again ---

_c_reload() {  # configuration order
  c_session $1 $2 -a '_t_direct() { zle .accept-line }; zle -N _t_direct; bindkey -M emacs "^Xd" _t_direct; bindkey -M viins "^Xd" _t_direct'
  local -i n
  t_run 'source $ZDOTDIR/.zshrc'
  t_run 'source $ZDOTDIR/.zshrc'
  c_settle
  t_type 'printf abc§String.upcase()'; t_expect_buffer 'printf abc |> String.upcase()'
  t_run ''
  t_spy_calls; t_eq $REPLY 1 "one call"
  c_settle; t_type $'\e[A'; t_expect_buffer 'printf abc |> String.upcase()'
  c_clear
  # All hooks are still there.
  t_type 'printf abc |> upcase'; c_settle
  t_ready_count; n=$REPLY
  t_type $'\C-Xd'; t_wait_ready $(( n + 1 ))
  [[ -e $T/work/upcase ]] && t_fail "the raw operator reached Zsh and created a file"
  t_spy_calls; t_eq $REPLY 2 "lowered by the line-finish hook"
  # Unload and load in turn.
  for n in 3 4; do
    t_run 'expipe-zsh unload'
    t_run 'print -r -- plain'; c_result plain 'print'
    t_run "source ${(qq)T_PLUGIN}"
    t_run 'printf abc |> String.upcase()'
    t_spy_calls; t_eq $REPLY $n "after loading again"
  done
}

# --- A new version ---

# An older version is loaded, was unloaded, and had to stay in the chain.
_c_upgrade() {  # configuration
  c_session $1 none -r "source ${(qq)T_ROOT}/fixtures/old-plugin.zsh"
  t_run 'expipe-zsh unload'
  t_run "source ${(qq)T_PLUGIN}"
  T_OUT=
  t_run 'print -r -- ordinary'; c_result ordinary print
  t_run 'printf abc |> String.upcase()'
  t_spy_calls; t_eq $REPLY 1 "one call"
  t_screen; [[ $REPLY != *'nested function'* ]] || t_fail "the chain contains itself"
}
test_K02_upgrade_as() { _c_upgrade as }
test_K02_upgrade_omz_full() { _c_upgrade omz_full }

# expipe, then Oh My Zsh; a highlighter by hand; expipe unloaded and loaded.
test_K02_highlighter_loaded_at_the_prompt() {
  c_session omz before -a 'functions[_c_lf]=$functions[zle-line-finish]; zle-line-finish() { print -n x >> $T/fin; _c_lf }'
  t_run "source $C_ROOT/fast-syntax-highlighting/fast-syntax-highlighting.plugin.zsh"
  t_run 'expipe-zsh unload'
  t_run "source ${(qq)T_PLUGIN}"
  c_settle
  : > $T/fin; T_OUT=
  t_run 'print -r -- ordinary'; c_result ordinary print
  t_eq "$(<$T/fin)" x "the hook of Oh My Zsh runs once per line"
  t_screen; [[ $REPLY != *'nested function'* ]] || t_fail "the dispatcher calls itself"
}

# --- Prompts ---

# Nothing of expipe disturbs the instant prompt.
_c_p10k_instant() {  # configuration order
  c_session $1 $2
  t_screen
  [[ $REPLY != *(WARNING|'console output'|expipe:)* ]] || t_fail "output during the start"
  t_eq "$(<$T/ctl/instant)" 1 "the instant prompt was used"
}

# With `expipe-zsh display typed` the typed line stays after Enter, once, with the prompt that the theme leaves there
# (with the transient prompt of Powerlevel10k the short one), directly above the
# output. The generated command is not drawn, not even for a moment; with
# the default, `command`, it is drawn instead of the typed line. The order `late`: expipe is
# loaded at a prompt, after zsh-autosuggestions has wrapped accept-line, which then draws
# the line itself before Zsh does.
_c_display() {  # configuration order
  local l='printf abc |> String.upcase()' low when p='*' want
  if [[ $2 == late ]]; then
    c_session $1 none; t_run "source ${(qq)T_PLUGIN}"
    t_run '[[ $widgets[._expipe_orig_accept-line] == user:_zsh_autosuggest* ]] && : > wrapped'
    [[ -e $T/work/wrapped ]] || t_fail "zsh-autosuggestions has not wrapped accept-line"
  else
    c_session $1 $2
  fi
  low="printf abc | '$T/bin/spy' '|>' 'String.upcase()'"
  c_has 'p10k*' && p='❯ '
  local -i n=0
  local -a cut
  t_run 'expipe-zsh display > shown; expipe-zsh display typed'
  t_file shown; t_eq "$REPLY" $'display: command\n' "the default"
  c_settle; T_OUT=; t_run ''
  for when in typed typed command; do
    [[ $when == typed ]] || t_run 'expipe-zsh display command'
    c_settle
    t_type "$l"; c_settle; t_run ''; c_settle
    (( ++n )); t_spy_calls; t_eq $REPLY $n "one call"
    c_line; t_eq "$REPLY" "$low" "executed line"
    t_vt
    cut=("${(@)VT[1,(r)SPY-OUT-$n]}")
    [[ $when == typed ]] || l=$low
    [[ $cut[-2] == $~p"$l" ]] || t_fail "the row above the output: ${(qqqq)cut[-2]}"
    # Right prompts and earlier lines aside: no other copy of this line.
    [[ $when == typed ]] && want=$n || want=1
    t_eq ${#${(@M)VT:#*"$l"*}} $want "copies of the line, $when"
    [[ $when == command ]] || c_not_drawn "$when"
  done
  # Enter in an incremental search
  if c_isearch; then
    t_run 'expipe-zsh display typed'; t_run 'print z'; c_settle
    l='printf abc |> String.upcase()'
    t_type $'\C-R'; t_type 'upcase'; t_settle 0.5; t_run ''; c_settle
    (( ++n )); t_spy_calls; t_eq $REPLY $n "one call from the search"
    t_vt; cut=("${(@)VT[1,(r)SPY-OUT-$n]}")
    [[ $cut[-2] == $~p"$l" ]] || t_fail "the row above the output after a search: ${(qqqq)cut[-2]}"
  fi
  # A long line, over several rows.
  t_run 'expipe-zsh display typed'; c_settle
  l="printf abc |> f(\"äé€ ${(l:450::z:)}\")"
  t_type "$l"; c_settle; t_run ''; c_settle
  t_vt; cut=("${(@)VT[1,(r)SPY-OUT-$(( n + 1 ))]}")
  [[ ${(j::)cut} == *"${l}SPY-OUT-$(( n + 1 ))" ]] || t_fail "long line: ${(F)cut}"
  t_eq ${#${(@M)VT:#*'z")'*}} 1 "the end of the long line, once"
}

# Both together: a key chosen by pressing it writes the operator, the suggestion and the
# search show the typed line, and with `display typed` the screen keeps it.
_c_chosen_and_typed() {  # configuration order
  c_session $1 $2 -a 'ZSH_AUTOSUGGEST_STRATEGY=(expipe history)' \
    -a 'for m in emacs viins; do bindkey -M $m "^Xp" expipe-history-search-backward; done'
  local l='printf abc |> String.upcase()' p='*' how
  c_has 'p10k*' && p='❯ '
  t_ready_count; local -i r=$REPLY n=0
  t_type $'expipe-zsh key > out\r'
  local -F deadline=$(( EPOCHREALTIME + T_TIMEOUT ))
  while t_screen; [[ $REPLY != *'Press the key'* ]]; do
    (( EPOCHREALTIME < deadline )) || t_fail "no question for the key"
    _t_drain 2
  done
  t_type $'\e[15~'; t_wait_ready $(( r + 1 )); t_run 'expipe-zsh display typed'; c_settle
  for how in typed suggested searched; do
    case $how in
      (searched) t_type '|> Str'; c_settle; t_type $'\C-Xp'; c_settle ;;
      (suggested) c_as || continue
        t_type 'printf abc'; c_settle; t_type $'\e[15~'; c_settle; c_wait_post 'String.upcase()'
        t_type $'\e[C' ;;
      (*) t_type 'printf abc'; t_type $'\e[15~'; t_type 'String.upcase()' ;;
    esac
    t_expect_buffer "$l"; c_settle; t_run ''; c_settle
    (( ++n )); t_spy_calls; t_eq $REPLY $n "one call, $how"
    c_line; t_eq "$REPLY" "printf abc | '$T/bin/spy' '|>' 'String.upcase()'" "executed line, $how"
    t_vt; local -a cut=("${(@)VT[1,(r)SPY-OUT-$n]}")
    [[ $cut[-2] == $~p"$l" ]] || t_fail "the row above the output, $how: ${(qqqq)cut[-2]}"
    t_eq ${#${(@M)VT:#*"$l"*}} $n "copies of the line, $how"
    c_not_drawn "$how"
  done
}

# --- Highlighting ---

# Colours of a |> line. The highlighters know nothing about Elixir; what
# counts is that input and execution are the same. After a recall they show
# the line on the screen only if their hook runs after that of expipe, that is,
# if expipe is loaded before them; else the colours are right from the next key.
_c_colours() {  # configuration order
  c_session $1 $2
  local -i n=0
  local r
  t_type 'printf abc |> String.upcase()'; c_settle; t_buffer
  [[ $(<$T/ctl/hl.$T_DUMPS) == *'0 6 fg=green'* ]] || t_fail "the command is not highlighted"
  t_expect_buffer 'printf abc |> String.upcase()'
  t_run ''; c_settle
  t_type $'\e[A'; c_settle; t_expect_buffer 'printf abc |> String.upcase()'
  for r in ${(f)"$(<$T/ctl/hl.$T_DUMPS)"}; do (( ${${=r}[2]} > $#T_BUF )) && n=1; done
  [[ $2 == after ]] || t_eq $n 0 "colours of the stored command after a recall"
}

# --- Directories ---

_c_cd() {  # configuration order
  c_real $1 $2
  mkdir -p $T/work/one/two $T/work/other
  local q='printf x |> then(fn _ -> Path.basename(File.cwd!()) <> "=" <> Path.basename(System.get_env("PWD")) end)'
  c_run "$q" 'work=work'
  t_run 'cd one/two'; c_run "$q" 'two=two'
  t_run 'cd -';       c_run "$q" 'work=work'
  if c_has 'omz*|p10k_full'; then
    t_run 'one';      c_run "$q" 'one=one'       # AUTO_CD
    t_run '..';       c_run "$q" 'work=work'
    t_run 'cd other'; t_run 'cd -1'; c_run "$q" 'work=work'   # AUTO_PUSHD
  fi
  _w_running "after the calls"
  (( W_INFO[requests] >= 3 )) || t_fail "not one runtime for all calls: $W_INFO[requests]"
  c_exit
  _w_until 5 "nothing is left after exit" _w_clean
}

# --- Oh My Zsh's space key ---

# Documents a limitation: it is bound to magic-space, which expands history
# events in the whole line, also in the expression, while the user types.
_c_magic_space() {  # configuration order
  c_session $1 $2
  t_run 'xyz() { : }'
  t_type 'print -r -- "a" |> f(!!'; t_type ' '
  t_expect_buffer 'print -r -- "a" |> f(xyz() { : } '
  c_clear
  # No event: nothing changes.
  t_type 'print a |> f(fn q -> !q end, 1 != 2)'
  t_expect_buffer 'print a |> f(fn q -> !q end, 1 != 2)'
  t_run ''
  t_spy_arg 1 2; t_eq "$REPLY" 'f(fn q -> !q end, 1 != 2)' "expression"
}

() {
  local c o t
  local -A tests=(
    hooks "$C_CONFIGS $C_EXTRA" keys "$C_CONFIGS $C_EXTRA" choose "$C_CONFIGS $C_EXTRA"
    vicmd 'vi omz_vi vi_full omz_vi_full zvm'
    paste 'plain omz as sh omz_full p10k_full vi_full'
    paste_dynamic 'omz omz_full'
    continuation 'plain omz p10k starship omz_full p10k_full vi_full'
    history "$C_CONFIGS $C_EXTRA"
    two_shells 'plain omz omz_full p10k_full'
    suggest 'as omz_full p10k_full starship_full vi_full omz_vi_full'
    suggest_typed 'as omz_full p10k_full starship_full vi_full omz_vi_full'
    search "$C_CONFIGS $C_EXTRA"
    reload "$C_CONFIGS"
    p10k_instant 'p10k p10k_full'
    display "$C_CONFIGS $C_EXTRA"
    chosen_and_typed 'plain as omz_full p10k_full omz_vi_full zvm'
    cd 'plain omz p10k_full'
    colours 'sh fsh omz_full'
    magic_space omz
  )
  for t in ${(k)tests}; do
    for c in ${=tests[$t]}; do
      for o in before after; do
        [[ $c == plain && $o == before ]] && continue
        functions[test_K02_${${t:#cd}:-real_cd}_${c}__$o]="_c_$t $c $o"
      done
    done
  done
  for c in as omz_full p10k_full starship_full vi_full; do
    functions[test_K02_display_${c}__late]="_c_display $c late"
  done
}
