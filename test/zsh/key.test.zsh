# Choosing a key: `expipe-zsh key` without an argument, what a key did before, the
# second default key, and an EXPIPE_KEY that comes too late.
#
# All keys here are synthetic: the bytes that a terminal sends for a key are written to
# a pseudo-terminal. No keyboard, keyboard layout or terminal program is involved.

typeset -g _t_ctrl_xp=$'\C-Xp'

# Run `expipe-zsh key`, wait until it reads, send bytes, and wait for the prompt.
# The output is in work/out, the status in work/rc.
_t_ask() {  # bytes [bytes after the question for the next key]
  _t_drain 1; T_OUT=
  t_ready_count; local -i n=$REPLY
  t_type $'expipe-zsh key > out 2>&3; print -r -- $? > rc\r'
  _t_until_visible 'Press the key'
  t_type "$1"
  if (( $# > 1 )); then _t_until_visible 'press the next key'; t_type "$2"; fi
  t_wait_ready $(( n + 1 ))
}
_t_until_visible() {
  local -F deadline=$(( EPOCHREALTIME + T_TIMEOUT ))
  while t_screen; [[ $REPLY != *"$1"* ]]; do
    (( EPOCHREALTIME < deadline )) || t_fail "timeout waiting for the text: $1"
    _t_drain 2
  done
}
_t_key_session() { t_session -r 'exec 3>&2; stty -a > $T/ctl/tty0' "$@" }
_t_rc() { t_file rc; t_eq "$REPLY" "$1"$'\n' "status${2:+: $2}" }
# The bindings of all keymaps, for a comparison.
_t_bindings() { t_run "for m in emacs viins vicmd; do bindkey -L -M \$m; done > $1" }
_t_same() { local a; t_file $1; a=$REPLY; t_file $2; t_eq "$REPLY" "$a" "$3" }
_t_inserts() { t_type 'printf abc'; t_type "$1"; t_expect_buffer 'printf abc |> '; t_type $'\C-U' }
_t_tty() { t_run 'stty -a > '$1 }

# name of the case, bytes, the line for ~/.zshrc
typeset -ga _t_good_keys=(
  '§: German and British layouts'   '§'         "EXPIPE_KEY='§'"
  'another multibyte character'     'π'         "EXPIPE_KEY='π'"
  'three bytes'                     '€'         "EXPIPE_KEY='€'"
  'four bytes'                      '😀'         "EXPIPE_KEY='😀'"
  'same first byte as §'            '°'         "EXPIPE_KEY='°'"
  'control character'               $'\C-T'     "EXPIPE_KEY='^T'"
  'Ctrl+]'                          $'\C-]'     "EXPIPE_KEY='^]'"
  'Ctrl+Space'                      $'\0'       "EXPIPE_KEY='^@'"
  'discard character of macOS'      $'\C-O'     "EXPIPE_KEY='^O'"
  'literal-next of the terminal'    $'\C-V'     "EXPIPE_KEY='^V'"
  'F5, xterm'                       $'\e[15~'   "EXPIPE_KEY='^[[15~'"
  'F1, xterm'                       $'\eOP'     "EXPIPE_KEY='^[OP'"
  'F1, Linux console'               $'\e[[A'    "EXPIPE_KEY='^[[[A'"
  'Shift+F5, xterm'                 $'\e[15;2~' "EXPIPE_KEY='^[[15;2~'"
  'Shift+F11, rxvt'                 $'\e[23$'   "EXPIPE_KEY='^[[23\$'"
  'Alt+p, Alt as Esc'               $'\ep'      "EXPIPE_KEY='^[p'"
  'Alt+p, CSI u'                    $'\e[112;3u' "EXPIPE_KEY='^[[112;3u'"
  'Alt+F5, Esc before the sequence' $'\e\e[15~' "EXPIPE_KEY='^[^[[15~'"
  'Alt+é'                           $'\eé'      "EXPIPE_KEY='^[é'"
  "Alt+'"                           $'\e\''     "EXPIPE_KEY='^['\\'''"
  'Alt+\'                           $'\e\\'     "EXPIPE_KEY='^[\\\\'"
  'Alt+^'                           $'\e^'      "EXPIPE_KEY='^[\\^'"
)

# The key works at once, and the printed line, taken as it is, gives the same bindings
# in a new shell. The terminal is as it was.
test_U09_key_press_is_bound() {
  _t_key_session
  local name bytes line
  _t_tty tty1
  for name bytes line in $_t_good_keys; do
    _t_ask "$bytes"
    _t_rc 0 "$name"
    t_file out
    [[ ${${(f)REPLY}[-1]} == "$line" ]] || t_fail "$name: expected the line $line in: $REPLY"
    [[ $REPLY == *'~/.zshrc'*above*source*$'\n'"$line"$'\n' ]] || t_fail "$name: where the line goes: $REPLY"
    _t_tty tty2; _t_same tty1 tty2 "$name: the settings of the terminal"
    _t_inserts "$bytes"
    [[ $bytes == '§' ]] || { t_type 'x§'; t_expect_buffer 'x§'; t_type $'\C-U'; }
  done
}

test_U09_printed_line_reproduces_the_key() {
  _t_key_session
  local name bytes line
  for name bytes line in $_t_good_keys; do
    _t_ask "$bytes"; _t_rc 0 "$name"
    _t_bindings b1
    # As a startup file does: the last line of the output, then the plugin.
    t_run 'expipe-zsh unload; tail -n 1 out > line; source ./line; source '${(qq)T_PLUGIN}
    _t_bindings b2; _t_same b1 b2 "$name: bindings from the printed line"
    _t_inserts "$bytes"
    t_run 'expipe-zsh unload; unset EXPIPE_KEY; source '${(qq)T_PLUGIN}
  done
}

# Ctrl+X starts key sequences, so it asks for the second key; so does any other
# control character with that role in the keymap in use.
test_U09_sequence_of_two_keys() {
  _t_key_session -r 'bindkey -s "^Gx" GX'
  _t_ask $'\C-X' 'j'; _t_rc 0
  t_file out; [[ $REPLY == *$'\n'"EXPIPE_KEY='^Xj'"$'\n' ]] || t_fail "output: $REPLY"
  _t_inserts $'\C-Xj'
  # Both keys at once, as from a quick typist.
  _t_ask $'\C-Xi'; _t_rc 0; _t_inserts $'\C-Xi'
  _t_ask $'\C-X' $'\e[15~'; _t_rc 0; _t_inserts $'\C-X\e[15~'
  _t_ask $'\C-G' 'k'; _t_rc 0; _t_inserts $'\C-Gk'
  _t_bindings b1
  _t_ask $'\C-X' $'\C-C'; _t_rc 130; _t_bindings b2; _t_same b1 b2 "cancelled at the second key"
  _t_ask $'\C-X' $'\e'; _t_rc 1; _t_bindings b2; _t_same b1 b2 "Escape as the second key"
}

test_U09_cancel_changes_nothing() {
  _t_key_session -r "EXPIPE_KEY='^T'"
  _t_bindings b1; _t_tty tty1
  _t_ask $'\C-C'; _t_rc 130
  t_file out; t_eq "$REPLY" '' "no line is printed"
  t_visible 'nothing was changed'
  _t_bindings b2; _t_same b1 b2 "bindings after Ctrl+C"
  _t_tty tty2; _t_same tty1 tty2 "terminal after Ctrl+C"
  t_run 'expipe-zsh status > st'; t_file st; t_eq "${${(f)REPLY}[1]}" 'key: ^T' "the key"
  _t_inserts $'\C-T'
}

# A signal from outside, not the character of the terminal.
test_U09_interrupt_signal_restores_the_terminal() {
  _t_key_session
  _t_bindings b1; _t_tty tty1
  t_ready_count; local -i n=$REPLY
  t_type $'expipe-zsh key\r'; _t_until_visible 'Press the key'
  kill -INT ${T_PIDS[$T_NAME]}
  t_wait_ready $(( n + 1 ))
  _t_bindings b2; _t_same b1 b2 "bindings after SIGINT"
  _t_tty tty2; _t_same tty1 tty2 "terminal after SIGINT"
  _t_inserts '§'
}

test_U09_unsuitable_keys_are_refused() {
  _t_key_session
  _t_bindings b1; _t_tty tty1
  local name bytes text
  for name bytes text in \
    letter p 'ordinary character' digit 7 'ordinary character' space ' ' 'ordinary character' \
    bar '|' 'ordinary character' quote "'" 'ordinary character' \
    Enter $'\r' Enter linefeed $'\n' Enter Tab $'\t' Tab Backspace $'\x7f' Backspace Ctrl-H $'\C-H' Backspace \
    Escape $'\e' Esc Ctrl-D $'\C-D' Ctrl Ctrl-Z $'\C-Z' Ctrl Ctrl-backslash $'\C-\\' Ctrl \
    Ctrl-S $'\C-S' Ctrl Ctrl-Q $'\C-Q' Ctrl \
    Up $'\e[A' 'moves the cursor' Up-application $'\eOA' 'moves the cursor' Home $'\e[H' 'moves the cursor' \
    Alt-bracket $'\e[' 'begins' Alt-O $'\eO' 'begins' \
    'no-break space' $'\xc2\xa0' 'cannot be shown' 'byte that is no character' $'\xc2' 'cannot be shown' \
    'two characters' ab 'more than one key' 'two keys' $'\e[15~§' 'more than one key' \
    'pasted lines' $'print a > ran\rprint b > ran\r' 'more than one key' \
    'bracketed paste' $'\e[200~print a > ran\r\e[201~' 'more than one key'
  do
    _t_ask "$bytes"; _t_rc 1 "$name"
    t_file out; t_eq "$REPLY" '' "$name: no line for ~/.zshrc"
    t_visible "$text"; t_visible 'nothing was changed'
    t_expect_buffer ''
    _t_bindings b2; _t_same b1 b2 "$name: bindings"
    _t_tty tty2; _t_same tty1 tty2 "$name: terminal"
  done
  [[ ! -e $T/work/ran ]] || t_fail "pasted text ran as a command"
}

# The parts of one key can arrive separately, for example over a slow connection.
test_U09_key_in_several_parts() {
  _t_key_session
  t_ready_count; local -i n=$REPLY
  t_type $'expipe-zsh key > out\r'; _t_until_visible 'Press the key'
  local c
  for c in $'\e' '[' 1 5 '~'; do t_type $c; t_settle 0.05; done
  t_wait_ready $(( n + 1 ))
  t_file out; t_eq "${${(f)REPLY}[-1]}" "EXPIPE_KEY='^[[15~'" "one key"
  _t_inserts $'\e[15~'
}

test_U09_no_terminal_no_hang() {
  _t_key_session
  _t_bindings b1
  local c
  for c in 'expipe-zsh key < /dev/null' 'print x | { expipe-zsh key; }' 'expipe-zsh key | cat' 'x=$(expipe-zsh key)' '(expipe-zsh key)'; do
    t_run "{ $c; } 2> err"
    t_file err; [[ $REPLY == *'needs a terminal'*"expipe-zsh key '^Xp'"* ]] || t_fail "message of $c: $REPLY"
    _t_lines $T/work/err; t_eq $REPLY 1 "one line"
  done
  t_run 'expipe-zsh key < /dev/null 2> /dev/null; print $? > rc'; _t_rc 2
  t_run '_t_w() { expipe-zsh key 2> err; }; zle -N _t_w; bindkey "^Xw" _t_w'
  t_type $'\C-Xw'; t_expect_buffer ''
  t_file err; [[ $REPLY == *'needs a terminal'* ]] || t_fail "in a widget: $REPLY"
  t_run 'bindkey -r "^Xw"'
  _t_bindings b2; _t_same b1 b2 "bindings"
}

# `ttyctl -f` makes Zsh undo every change of the terminal by a command.
test_U09_frozen_terminal() {
  _t_key_session -a 'ttyctl -f'
  _t_tty tty1
  _t_ask $'\C-T'; _t_rc 0; _t_inserts $'\C-T'
  t_run 'ttyctl > st'; t_file st; t_eq "$REPLY" $'tty is frozen\n' "still frozen"
  _t_tty tty2; _t_same tty1 tty2 "the settings of the terminal"
}

# Aliases, options and traps of the user.
test_U09_unusual_session() {
  _t_key_session -a "alias stty=false command=false read=false print='echo P'; setopt ksh_arrays sh_word_split no_unset err_return; trap 'echo err >> \$T/ctl/err' ERR"
  t_ready_count; local -i n=$REPLY
  t_type $'expipe-zsh key > out\r'; _t_until_visible 'Press the key'
  t_type $'\e[15~'; t_wait_ready $(( n + 1 ))
  t_file out; [[ $REPLY == *$'\n'"EXPIPE_KEY='^[[15~'"$'\n' ]] || t_fail "output: $REPLY"
  _t_inserts $'\e[15~'
  [[ ! -e $T/ctl/err ]] || t_fail "the ERR trap ran"
}

# --- What the key did before ---

test_U10_replaced_binding_is_named() {
  _t_key_session -r 'zle -N my-widget undo; bindkey -M viins "^T" my-widget; bindkey -M emacs -s "^Y" "MACRO"; bindkey -M viins -r "^Y"; for m in emacs viins; do bindkey -M $m "^O" my-widget; done; bindkey -M emacs "^P" up-history'
  _t_bindings b0
  local key text
  for key text in '^[p' 'history-search-backward (emacs)' '^T' 'transpose-chars (emacs), my-widget (viins)' \
                  '^Y' '"MACRO" (emacs)' '^O' 'my-widget (emacs, viins)'; do
    t_run "expipe-zsh key '$key' > out 2>&1"
    _t_lines $T/work/out; t_eq $REPLY 1 "one line for $key"
    t_file out; [[ $REPLY == *"$text"* ]] || t_fail "$key: $REPLY"
    # The same when the key is pressed.
    t_run 'expipe-zsh key off'
    _t_ask "${(g:ceo:)key}"; t_file out; [[ $REPLY == *"$text"* ]] || t_fail "$key pressed: $REPLY"
    # Chosen once more: what it did before expipe, not expipe itself.
    _t_ask "${(g:ceo:)key}"; t_file out; [[ $REPLY == *"$text"* ]] || t_fail "$key pressed again: $REPLY"
    t_run 'expipe-zsh key off'
  done
  # A free key, and one that only typed itself.
  for key in '^Xj' '§' '~' '^[[15~'; do
    t_run "expipe-zsh key '$key' > out 2>&1"; t_file out; t_eq "$REPLY" '' "nothing to say about $key"
  done
  t_run 'expipe-zsh unload'; _t_bindings b1
  t_run 'bindkey -M emacs -r "^Xp"; bindkey -M viins -r "^Xp"'; _t_bindings b2; _t_same b1 b2 "no key left"
  t_run 'source '${(qq)T_PLUGIN}'; expipe-zsh key off'; _t_bindings b3
  _t_same b1 b3 "bindings with the key off are those after unload"
}

# Loading prints nothing, whatever the key did, and a startup file that calls
# `expipe-zsh key KEY` prints nothing either.
test_U10_startup_is_silent() {
  t_session -r 'exec 4>&1 5>&2 > $T/ctl/load 2>&1' -r "EXPIPE_KEY='^[p'" \
    -a "expipe-zsh key '^T'" -a 'exec >&4 2>&5'
  t_eq "$(<$T/ctl/load)" '' "output of the startup file"
  _t_inserts $'\C-T'
}

# In the vi keymaps; the previous binding of each keymap comes back.
test_U10_emacs_and_vi() {
  t_session -n -r 'exec 3>&2; bindkey -v; bindkey -M viins "^T" redo; bindkey -M vicmd "^T" undo'
  local i
  _t_bindings b0
  for i in 1 2; do
    t_run "source ${(qq)T_PLUGIN}"
    _t_ask $'\C-T'; _t_rc 0
    t_file out; [[ $REPLY == *'transpose-chars (emacs), redo (viins)'* ]] || t_fail "output: $REPLY"
    _t_inserts $'\C-T'
    t_run 'bindkey -e'; _t_inserts $'\C-T'; t_run 'bindkey -v'
    t_run 'bindkey -M vicmd "^T" > k'; t_file k; t_eq "$REPLY" $'"^T" undo\n' "vicmd is left alone"
    t_run 'expipe-zsh unload'
    _t_bindings b1; _t_same b0 b1 "all bindings after unload ($i)"
  done
}

# --- Paste ---

# Text with the key in it, also a key that begins with Escape, stays text and runs
# nothing, with Zsh's own paste widget and with bracketed-paste-magic.
test_U09_paste_with_a_chosen_key() {
  local magic bytes
  local -a rc
  for magic in '' 1; do
    rc=(); [[ -z $magic ]] || rc=(-r 'autoload -Uz bracketed-paste-magic; zle -N bracketed-paste bracketed-paste-magic')
    _t_key_session $rc
    for bytes in $'\e[15~' $'\ep' '€' $'\C-T' $_t_ctrl_xp; do
      t_run 'expipe-zsh key off'
      t_type $'\e[200~print a'$bytes$'b € °\e[201~'; t_settle; t_buffer; local want=$T_BUF
      t_type $'\C-U'
      if [[ $bytes == $'\C-X'* ]]; then _t_ask $'\C-X' p; else _t_ask "$bytes"; fi
      _t_rc 0
      t_type $'\e[200~print a'$bytes$'b € °\e[201~'; t_settle
      t_expect_buffer "$want"; t_type $'\C-U'
      [[ $want != *'|>'* ]] || t_fail "the paste inserted an operator"
      t_type $'\e[200~printf abc |> f("€")\n\e[201~'; t_settle
      t_expect_buffer $'printf abc |> f("€")\n'; t_type $'\C-U'
      _t_inserts "$bytes"
    done
    t_spy_calls; t_eq $REPLY 0 "nothing ran"
    t_exit; rm -f $T/ctl/*
  done
}

# --- The second default key ---

test_U11_second_default_key() {
  t_session -n
  _t_bindings b0
  local i
  for i in 1 2; do
    t_run "source ${(qq)T_PLUGIN} > load 2>&1"; t_file load; t_eq "$REPLY" '' "loading prints nothing"
    _t_inserts '§'; _t_inserts $_t_ctrl_xp
    t_type 'printf abc'; t_type $_t_ctrl_xp; t_type 'f()'; t_type $_t_ctrl_xp; t_type 'g()'
    t_expect_buffer 'printf abc |> f() |> g()'; t_type $'\C-U'
    # Pressed twice, the operator goes again. In quotes nothing is inserted.
    t_type 'printf abc'; t_type $_t_ctrl_xp; t_type $_t_ctrl_xp; t_expect_buffer 'printf abc'; t_type $'\C-U'
    t_type "printf 'a"; t_type $_t_ctrl_xp; t_expect_buffer "printf 'a"; t_type $'\C-U'
    t_run 'bindkey -v'; _t_inserts $_t_ctrl_xp; _t_inserts '§'; t_run 'bindkey -e'
    t_run 'bindkey -M vicmd "^Xp" > k'; t_file k; t_eq "$REPLY" $'"^Xp" undefined-key\n' "not in vicmd"
    t_run 'expipe-zsh status > st'; t_file st
    t_eq "${(F)${(f)REPLY}[1,2]}" $'key: §\nsecond key: ^Xp (emacs, viins)' "status"
    t_run 'expipe-zsh unload'
    _t_bindings b1; _t_same b0 b1 "all bindings after unload ($i)"
  done
}

# Every choice of a key, also of the default one, is the only key.
test_U11_a_chosen_key_is_the_only_one() {
  local set
  for set in "EXPIPE_KEY='§'" "EXPIPE_KEY='^T'" 'EXPIPE_KEY=off' 'EXPIPE_KEY='; do
    t_session -r "$set"
    t_run 'bindkey "^Xp" > k; expipe-zsh status > st'
    t_file k; t_eq "$REPLY" $'"^Xp" undefined-key\n' "$set"
    t_file st; [[ $REPLY != *'second key'* && $REPLY != *EXPIPE_KEY* ]] || t_fail "status with $set: $REPLY"
    t_exit; rm -f $T/ctl/*
  done
  for set in 'expipe-zsh key §' "expipe-zsh key '^T'" 'expipe-zsh key off'; do
    t_session -a "$set"
    t_run 'bindkey "^Xp" > k; bindkey -M viins "^Xp" >> k'
    t_file k; t_eq "$REPLY" $'"^Xp" undefined-key\n"^Xp" undefined-key\n' "$set"
    t_exit; rm -f $T/ctl/*
  done
}

# It takes nothing: neither the sequence nor Ctrl+X alone, which would get a delay.
test_U11_second_key_takes_no_binding() {
  local dump='for m in emacs viins; do bindkey -L -M $m "^X"; bindkey -L -M $m "^Xp"; done'
  t_session -r 'bindkey -M emacs "^Xp" undo; bindkey -M viins "^X" redo' -r "{ $dump; } > \$T/ctl/k0"
  t_run "{ $dump; } > k1; expipe-zsh status > st"
  t_file k1; t_eq "$REPLY" "$(<$T/ctl/k0)"$'\n' "bindings of the user"
  t_file st; [[ $REPLY != *'second key'* ]] || t_fail "status: $REPLY"
  _t_inserts '§'
  t_exit; rm -f $T/ctl/*
  # In use in one keymap only; a macro counts as well.
  t_session -r 'bindkey -M viins -s "^Xp" MACRO'
  t_run 'expipe-zsh status > st; bindkey -M viins "^Xp" > k'
  t_file st; [[ $REPLY == *$'\nsecond key: ^Xp (emacs)\n'* ]] || t_fail "status: $REPLY"
  t_file k; t_eq "$REPLY" $'"^Xp" "MACRO"\n' "the macro"
  # Bound by the user afterwards: it is theirs, also after unload.
  t_run 'bindkey -M emacs "^Xp" undo; expipe-zsh status > st; expipe-zsh unload; bindkey -M emacs "^Xp" > k'
  t_file st; [[ $REPLY != *'second key'* ]] || t_fail "status: $REPLY"
  t_file k; t_eq "$REPLY" $'"^Xp" undo\n' "binding made later"
}

test_U11_second_key_in_a_paste() {
  t_session -r 'autoload -Uz bracketed-paste-magic; zle -N bracketed-paste bracketed-paste-magic'
  t_type $'\e[200~print a§b\C-Xpc\e[201~'; t_settle
  t_buffer; [[ $T_BUF != *'|>'* && $T_BUF == 'print a§b'* ]] || t_fail "pasted: ${(qqqq)T_BUF}"
  t_type $'\C-U'
  _t_inserts '§'; _t_inserts $_t_ctrl_xp
}

# --- EXPIPE_KEY that comes too late ---

_t_late() {  # expected line of the status, or nothing
  t_run 'expipe-zsh status > st'; t_file st
  local -a l=(${(M)${(f)REPLY}:#EXPIPE_KEY*})
  t_eq "${(F)l}" "$1" "status"
}
test_U12_expipe_key_set_too_late() {
  local note=' has no effect: it was set after the plugin was loaded. For this shell: expipe-zsh key'
  local rest='. For new ones: put it above the source line in ~/.zshrc'
  t_session -a "EXPIPE_KEY='^T'"
  _t_late "EXPIPE_KEY: '^T'$note '^T'$rest"
  t_run "EXPIPE_KEY=off"; _t_late "EXPIPE_KEY: off$note off$rest"
  t_run "EXPIPE_KEY="; _t_late "EXPIPE_KEY: ''$note off$rest"
  t_run "EXPIPE_KEY=\$'\\u00a7'"; _t_late ''
  # The advice works, and another notation of the same key is the same key.
  t_run "EXPIPE_KEY='^T'"; t_run "expipe-zsh key '^T'"; _t_late ''
  t_run "EXPIPE_KEY='\\C-t'"; _t_late ''
  t_run "EXPIPE_KEY=\$'\\C-t'"; _t_late ''
  t_run 'unset EXPIPE_KEY'; _t_late ''
  t_exit; rm -f $T/ctl/*
  # Set in time, and another key chosen since: nothing came too late.
  t_session -r "EXPIPE_KEY='^T'"
  _t_late ''
  t_run "expipe-zsh key '^Xj'"; _t_late ''
  # The startup file read again after an edit: loading twice has no effect.
  t_run "EXPIPE_KEY='^Xk'; source ${(qq)T_PLUGIN}"; _t_late "EXPIPE_KEY: '^Xk'$note '^Xk'$rest"
  t_run "expipe-zsh unload; source ${(qq)T_PLUGIN}"; _t_late ''; _t_inserts $'\C-Xk'
}

# A key given as raw bytes does not reach the terminal as a control sequence.
test_U12_status_shows_a_raw_key() {
  t_session
  t_run "expipe-zsh key \$'\\e[15~'; expipe-zsh status > st"
  t_file st; t_eq "${${(f)REPLY}[1]}" 'key: ^[[15~' "status"
}
