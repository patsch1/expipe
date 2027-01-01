# Choosing a key: `expipe-zsh key` without an argument, what a key did before, the
# and an EXPIPE_KEY that comes too late.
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
# The same, for keys after which it waits for Ctrl+C: what comes meanwhile, also after a
# pause and with Enter, must not reach the editor.
_t_ask_held() {  # bytes [bytes after the question for the next key]
  _t_drain 1; T_OUT=
  t_ready_count; local -i n=$REPLY
  t_type $'expipe-zsh key > out 2>&3; print -r -- $? > rc\r'
  _t_until_visible 'Press the key'
  _t_send "$1"
  if (( $# > 1 )); then _t_until_visible 'press the next key'; _t_send "$2"; fi
  _t_until_visible 'press Ctrl+C to go back'
  _t_send $'print a > ran\r'; t_settle 0.7; _t_send $'print b > ran\r'; t_settle
  t_ready_count; t_eq $REPLY $n "it still waits"
  t_type $'\C-C'
  t_wait_ready $(( n + 1 ))
}
# More than the buffer of a pseudo-terminal holds: in pieces, without a pause.
_t_send() {
  local rest=$1
  while [[ -n $rest ]]; do zpty -w -n $T_NAME "${rest[1,400]}"; rest=${rest[401,-1]}; _t_drain 0; done
}
# Nothing ran, the editor is empty, the key, the terminal and bracketed paste are as before.
_t_unchanged() {  # name; b1 and tty1 are from before
  t_expect_buffer ''
  [[ ! -e $T/work/ran ]] || t_fail "$1: pasted text ran as a command"
  _t_bindings b2; _t_same b1 b2 "$1: bindings"
  _t_tty tty2; _t_same tty1 tty2 "$1: terminal"
}
# The question switched bracketed paste on, and off again before the next prompt.
_t_brackets() {
  [[ ${T_OUT#*Press the key} == *$'\e[?2004l'*$'\e[?2004h'* && ${T_OUT%%Press the key*} == *$'\e[?2004h' ]] ||
    t_fail "$1: bracketed paste: ${(qqqq)T_OUT}"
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
  _t_ask_held $'\C-X' $'\e'; _t_rc 1; _t_bindings b2; _t_same b1 b2 "Escape as the second key"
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
    Ctrl-D $'\C-D' Ctrl Ctrl-Z $'\C-Z' Ctrl Ctrl-backslash $'\C-\\' Ctrl \
    Ctrl-S $'\C-S' Ctrl Ctrl-Q $'\C-Q' Ctrl \
    Up $'\e[A' 'moves the cursor' Up-application $'\eOA' 'moves the cursor' Home $'\e[H' 'moves the cursor' \
    Home-numeric $'\e[1~' 'moves the cursor' Home-rxvt $'\e[7~' 'moves the cursor' \
    End-numeric $'\e[4~' 'moves the cursor' End-rxvt $'\e[8~' 'moves the cursor' \
    Up-modifier $'\e[1;1A' 'moves the cursor' Home-modifier $'\e[1;1~' 'moves the cursor' \
    Enter-CSI-u $'\e[13u' Enter Tab-CSI-u $'\e[9;1u' Tab Backspace-CSI-u $'\e[127u' Backspace \
    Escape-CSI-u $'\e[27u' Esc letter-CSI-u $'\e[112u' 'ordinary character' Shift-P-CSI-u $'\e[80;2u' 'ordinary character' \
    Ctrl-D-CSI-u $'\e[100;5u' Ctrl Ctrl-Z-modifyOtherKeys $'\e[27;5;122~' Ctrl Enter-keypad $'\eOM' Enter \
    'no-break space' $'\xc2\xa0' 'cannot be shown' 'byte that is no character' $'\xc2' 'cannot be shown' \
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
  # What is not a whole key, or more than one: the rest of a paste can follow.
  for name bytes text in \
    Escape $'\e' Esc 'two Escapes' $'\e\e' Esc Alt-bracket $'\e[' 'begins' Alt-O $'\eO' 'begins' \
    'two characters' ab 'more than one key' 'two keys' $'\e[15~§' 'more than one key' \
    'pasted lines' $'print a > ran\rprint b > ran\r' 'more than one key' \
    'half of F5' $'\e[15' 'not complete' 'half of Shift+F5' $'\e[15;' 'not complete' \
    'half of Alt+F5' $'\e\e[15' 'not complete' 'half of an SS3 key' $'\eO5' 'not complete' \
    'half of F1, Linux console' $'\e[[' 'begins' 'sequence with Enter in it' $'\e[15\r' 'not complete'
  do
    _t_ask_held "$bytes"; _t_rc 1 "$name"
    t_file out; t_eq "$REPLY" '' "$name: no line for ~/.zshrc"
    t_visible "$text"; t_visible 'nothing was changed'
    _t_unchanged "$name"
  done
}

# A paste is read to its end, whatever the gaps in it, and with Ctrl+C in it.
test_U09_paste_is_consumed_to_its_end() {
  _t_key_session
  _t_bindings b1; _t_tty tty1
  local lines=${(l:1050:: :)}$'\rprint a > ran\r' name rc part
  local -i n
  local -a parts
  for name rc parts in \
    'in one piece' 1 $'\e[200~HELLO'$lines$'\e[201~' \
    'Ctrl+C in it' 130 $'\e[200~HELLO\C-C'$lines$'\e[201~' \
    'a pause' 1 $'\e[200~HELLO|\rprint a > ran\r|print b > ran\r\e[201~' \
    'Ctrl+C between pauses' 130 $'\e[200~HELLO|\C-C|\rprint a > ran\r|\e[201~' \
    'pauses in the markers' 1 $'\e[200~HELLO\r|\e[20|1x|\rprint a > ran\r\e[2|01~' \
    'two pastes' 1 $'\e[200~x\r\e[201~\e[200~y|\rprint a > ran\r\e[201~'
  do
    _t_drain 1; T_OUT=
    t_ready_count; n=$REPLY
    t_type $'expipe-zsh key > out 2>&3; print -r -- $? > rc\r'; _t_until_visible 'Press the key'
    for part in ${(s:|:)parts}; do
      t_ready_count; t_eq $REPLY $n "$name: waits for the end of the paste"
      _t_send "$part"; [[ $parts != *'|'* ]] || t_settle 0.7
    done
    t_wait_ready $(( n + 1 ))
    _t_brackets "$name"
    _t_rc $rc "$name"; t_file out; t_eq "$REPLY" '' "$name: output"
    _t_unchanged "$name"
  done
  _t_inserts '§'
}

# A pause of any length in the opening marker: then it looks like an unfinished key.
test_U09_paste_with_a_split_marker() {
  _t_key_session
  _t_bindings b1; _t_tty tty1
  local open=$'\e[200~'
  local -i i n
  for (( i = 1; i < $#open; i++ )); do
    t_ready_count; n=$REPLY; T_OUT=
    t_type $'expipe-zsh key > out 2>&3; print -r -- $? > rc\r'; _t_until_visible 'Press the key'
    t_type "${open[1,i]}"; _t_until_visible 'press Ctrl+C to go back'
    t_type "${open[i+1,-1]}"$'x\r'; t_settle; t_type $'\C-C'; t_settle; t_type $'print a > ran\r'; t_settle
    t_ready_count; t_eq $REPLY $n "Ctrl+C in the paste does not end it"
    t_type $'\e[201~'; t_wait_ready $(( n + 1 ))
    _t_rc 1; _t_unchanged "marker split after $i"
  done
}

# Without the markers: a burst, with and without a pause, that begins like Ctrl+C or a key.
test_U09_unframed_burst_is_dropped() {
  _t_key_session
  _t_bindings b1; _t_tty tty1
  local start rc lines=${(l:1050:: :)}$'\rprint a > ran\r'
  for start rc in $'\C-C' 130 HELLO 1 $'\e[15~' 1 $'HE\C-CLLO' 130 $'\C-X' 1; do
    _t_ask_held "$start$lines"; _t_rc $rc "${(V)start}"
    _t_brackets "${(V)start}"
    _t_unchanged "${(V)start}"
  done
  _t_inserts '§'
}

# Ctrl+C right after a key, and as the sequences that some terminals send for it.
test_U09_ctrl_c_in_every_form() {
  _t_key_session
  _t_bindings b1; _t_tty tty1
  local bytes
  for bytes in $'\e[99;5u' $'\e[27;5;99~' $'\e[99;5:1u' $'\e[99;69u' $'\e[15~\C-C' $'§\C-C' $'\e\C-C' \
    $'\e[15\C-C' $'\eO\C-C' $'\xc2\C-C' $'\e[15~\e[99;5u' $'\e[15~\e[27;5;99~' $'\C-X\C-C' $'\C-C\C-C'
  do
    _t_ask "$bytes"; _t_rc 130 "${(V)bytes}"
    t_file out; t_eq "$REPLY" '' "no line is printed"
    t_visible 'nothing was changed'
    _t_unchanged "${(V)bytes}"
  done
  _t_ask $'\C-X' $'\e[99;5u'; _t_rc 130; _t_unchanged "second key"
}

# SIGINT in a paste, twice: the rest of the paste is still read.
test_U09_interrupt_signal_in_a_paste() {
  _t_key_session
  _t_bindings b1; _t_tty tty1
  t_ready_count; local -i n=$REPLY
  t_type $'expipe-zsh key\r'; _t_until_visible 'Press the key'
  t_type $'\e[200~HELLO'; t_settle
  kill -INT ${T_PIDS[$T_NAME]}; t_settle
  t_type $'\rprint a > ran\r'; t_settle
  kill -INT ${T_PIDS[$T_NAME]}; t_settle
  t_ready_count; t_eq $REPLY $n "it waits for the end of the paste"
  t_type $'print b > ran\r\e[201~'
  t_wait_ready $(( n + 1 ))
  _t_unchanged "SIGINT"; _t_inserts '§'
}

# A signal from outside while something was read that is not over: it cancels, but the
# question stays until the paste has ended, or Ctrl+C is pressed.
_t_ask_open() {  # -> n: prompts so far
  _t_drain 1; T_OUT=
  t_ready_count; n=$REPLY
  t_type $'expipe-zsh key > out 2>&3; print -r -- $? > rc\r'; _t_until_visible 'Press the key'
}
_t_signal() { kill -$1 ${T_PIDS[$T_NAME]}; t_settle ${2:-0.4} }
_t_still_waits() { t_ready_count; t_eq $REPLY $n "$1: it still waits" }
_t_over() {  # name; g1 is from before
  t_wait_ready $(( n + 1 ))
  _t_brackets "$1"
  _t_unchanged "$1"
  t_run 'stty -g > g2'; _t_same g1 g2 "$1: stty -g"
}

# In every place of the opening marker, before and after the message about Ctrl+C.
test_U09_signal_in_a_split_opening_marker() {
  _t_key_session
  _t_bindings b1; _t_tty tty1; t_run 'stty -g > g1'
  local open=$'\e[200~'
  local -i i n
  for (( i = 1; i < $#open; i++ )); do
    _t_ask_open
    t_type "${open[1,i]}"; t_settle 0.12
    _t_signal INT; _t_signal INT; _t_still_waits "$i bytes"
    t_type "${open[i+1,-1]}"$'HELLO\rprint a > ran\r'; t_settle; _t_still_waits "$i bytes, in the paste"
    t_type $'print b > ran\r\e[201~'
    _t_over "signal after $i bytes"
  done
  _t_inserts '§'
}

# Many signals at once: the second comes while the first is still handled.
test_U09_signals_in_a_row() {
  _t_key_session
  _t_bindings b1; _t_tty tty1; t_run 'stty -g > g1'
  local part
  local -i n
  repeat 5; do
    _t_ask_open
    for part in $'\e[2' 0 $'0~HELLO\r' $'print a > ran\r' $'\e[20'; do
      t_type "$part"
      repeat 30; do kill -INT ${T_PIDS[$T_NAME]}; done
      t_settle 0.12; _t_still_waits "${(V)part}"
    done
    t_type '1~'
    _t_over "signals in a row"
  done
}

test_U09_signal_in_a_split_closing_marker() {
  _t_key_session
  _t_bindings b1; _t_tty tty1; t_run 'stty -g > g1'
  local close=$'\e[201~'
  local -i i n
  for (( i = 1; i < $#close; i++ )); do
    _t_ask_open
    t_type $'\e[200~HELLO'"${close[1,i]}"; t_settle 0.12
    _t_signal INT; _t_signal INT; _t_still_waits "$i bytes"
    # Not the end after all: more of the paste, and then the marker in two parts.
    if (( i % 2 )); then
      t_type $'x\rprint a > ran\r'"${close[1,i]}"; t_settle 0.12; _t_signal INT; _t_still_waits "$i bytes again"
    fi
    t_type "${close[i+1,-1]}"
    _t_over "signal after $i bytes"
  done
}

# Without the markers nothing tells when the text is over.
test_U09_signal_after_several_keys() {
  _t_key_session
  _t_bindings b1; _t_tty tty1; t_run 'stty -g > g1'
  local bytes wait
  local -i n
  for bytes in ab $'\e[15' $'\e[15~x' $'\C-Xab'; do
    for wait in 0.02 0.7; do      # before and after the message about Ctrl+C
      _t_ask_open
      t_type "$bytes"; t_settle $wait
      _t_signal INT; _t_still_waits "${(V)bytes}"
      t_type $'\rprint a > ran\r'; _t_signal INT; _t_still_waits "${(V)bytes}, second signal"
      t_visible 'press Ctrl+C to go back'
      t_type $'\C-C'
      _t_over "${(V)bytes}"
    done
  done
  # Nothing is open after a key that asks for one more: it cancels at once.
  _t_ask_open; t_type $'\C-X'; _t_until_visible 'press the next key'; _t_signal INT
  _t_over 'Ctrl+X'
}

# A Ctrl+C character in the middle of the marker: no key sends that much of it.
test_U09_ctrl_c_in_a_split_marker() {
  _t_key_session
  _t_bindings b1; _t_tty tty1; t_run 'stty -g > g1'
  local open=$'\e[200~' ctrl_c
  local -i i n
  for ctrl_c in $'\C-C' $'\e[99;5u'; do
    for i in 3 4 5; do
      _t_ask_open
      t_type "${open[1,i]}$ctrl_c"; t_settle 0.7; _t_still_waits "$i bytes"
      t_type "${open[i+1,-1]}"$'HELLO\rprint a > ran\r'; t_settle; _t_still_waits "$i bytes, in the paste"
      t_type $'\e[201~'
      _t_over "$i bytes"; _t_rc 130
      # If nothing more comes, a second one ends it.
      _t_ask_open
      t_type "${open[1,i]}$ctrl_c"; t_settle 0.7; _t_still_waits "$i bytes"
      t_type "$ctrl_c"
      _t_over "$i bytes, twice"; _t_rc 130
    done
  done
}

# A trap of the user can make the reading function return.
test_U09_trap_that_returns_in_a_paste() {
  _t_key_session -a "trap 'return 1' USR1; trap 'return 0' USR2"
  _t_bindings b1; _t_tty tty1; t_run 'stty -g > g1'
  local sig
  local -i n
  for sig in USR1 USR2; do
    _t_ask_open
    t_type $'\e[200~HELLO'; t_settle 0.12
    repeat 7; do _t_signal $sig 0.05; done
    _t_still_waits "$sig"
    t_type $'\rprint a > ran\r'; t_settle; _t_signal $sig 0.1; _t_still_waits "$sig"
    t_type $'\e[201~'
    _t_over "$sig"; _t_rc 1
    _t_ask_open; t_type ab; _t_until_visible 'press Ctrl+C'; _t_signal $sig; _t_still_waits "$sig, two keys"
    t_type $'\C-C'; _t_over "$sig, two keys"
  done
}

# A trap function that returns a failure ends all functions that run. One signal, two, and
# two at once; in every place of the opening marker and in the paste, and after two keys.
_t_failing_trap() {  # signal
  local open=$'\e[200~' body
  local -i i n
  for body in 'return 1' false; do
    _t_key_session -a "TRAP$1() { : > \$T/ctl/ran_trap; $body }"
    _t_bindings b1; _t_tty tty1; t_run 'stty -g > g1'
    for (( i = 1; i <= $#open + 1; i++ )); do
      _t_ask_open
      t_type "${open[1,i]}${${(M)i:#7}:+HELLO}"; t_settle 0.12
      _t_signal $1 0.12
      if (( i % 3 )); then
        _t_signal $1 0.12
        repeat 2; do kill -$1 ${T_PIDS[$T_NAME]}; done; t_settle 0.12
      fi
      _t_still_waits "$body, $i bytes"
      t_type "${open[i+1,-1]}"$'\rprint a > ran\r'; t_settle 0.12; _t_still_waits "$body, $i bytes, in the paste"
      rm -f $T/ctl/ran_trap
      t_type $'\e[201~'
      _t_over "$body, $i bytes"
      [[ -e $T/ctl/ran_trap ]] || t_fail "$body, $i bytes: the trap of the user did not run afterwards"
    done
    _t_ask_open; t_type ab; _t_until_visible 'press Ctrl+C'
    repeat 2; do _t_signal $1 0.12; done; _t_still_waits "$body, two keys"
    t_type $'\C-C'; _t_over "$body, two keys"
    t_exit; rm -f $T/ctl/*
  done
}
test_U09_trap_function_that_fails_USR1() { _t_failing_trap USR1 }
test_U09_trap_function_that_fails_INT() { _t_failing_trap INT }

# Every signal that the shell survives with a trap, in both forms. The traps fail only
# while the terminal is not restored, so that the test can go on; they run afterwards.
test_U09_failing_traps_of_all_signals() {
  local all='USR1 USR2 WINCH ALRM TERM HUP QUIT PIPE CONT INT' form sig more=TRAPZERR
  local -i n
  for form in "eval \"TRAP\$s() { print \$s >> \$T/ctl/traps; [[ -z \\\$_expipe_tty ]] }\"" \
              "trap \"print \$s >> \$T/ctl/traps; [[ -z \\\$_expipe_tty ]] || return 1\" \$s"; do
    _t_key_session -a "for s in $all CHLD; do $form; done" \
      -a $more'() { [[ -z $_expipe_tty ]] }'
    more=TRAPDEBUG                      # with both, Zsh itself can lose TRAPEXIT
    _t_bindings b1; _t_tty tty1; t_run 'trap > t1; stty -g > g1'
    t_run 'setopt no_monitor; sleep 1.5 &'  # Zsh runs a trap for CHLD only if a job ends
    _t_ask_open
    : > $T/ctl/traps
    t_type $'\e[2'; t_settle 1.8
    repeat 2; do for sig in ${=all}; do kill -$sig ${T_PIDS[$T_NAME]}; done; t_settle 0.12; done
    _t_still_waits 'half a marker'
    [[ ! -s $T/ctl/traps ]] || t_fail "a trap ran while the question waited: $(<$T/ctl/traps)"
    t_type $'00~HELLO\rprint a > ran\r'; t_settle 0.12
    for sig in ${=all}; do kill -$sig ${T_PIDS[$T_NAME]}; done; t_settle 0.12
    _t_still_waits 'in the paste'
    t_type $'\e[201~'
    _t_over 'all signals'
    for sig in ${=all} CHLD; do
      [[ $'\n'$(<$T/ctl/traps)$'\n' == *$'\n'$sig$'\n'* ]] || t_fail "the trap for $sig did not run"
    done
    t_run 'trap > t2'; _t_same t1 t2 "traps"
    # A key can be chosen as well, and no file is left.
    _t_ask $'\C-T'; _t_rc 0; _t_inserts $'\C-T'
    local -a left=(/tmp/zshexpipe${T_PIDS[$T_NAME]}.*(N)); t_eq $#left 0 "files left"
    t_exit; rm -f $T/ctl/*
  done
}

# After a signal the reader looks at it again and again; that is no failure of the read.
test_U09_signal_and_a_long_pause() {
  _t_key_session
  _t_bindings b1; _t_tty tty1; t_run 'stty -g > g1'
  local first rest
  local -i n
  for first rest in $'\e[200~HELLO' $'\e[201~' ab $'\C-C'; do
    _t_ask_open
    t_type "$first"; t_settle 0.12; _t_signal INT 6; _t_still_waits "${(V)first}"
    t_type $'\rprint a > ran\r'; t_settle 0.12; _t_still_waits "${(V)first}, later"
    t_type "$rest"; _t_over "${(V)first}"
  done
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

# --- The end of the shell, other keymaps, and what loading binds ---

# The terminal can live on when the shell in it does not: here a sh that has started it.
test_U09_hangup_restores_the_terminal() {
  t_session -n
  print -r -- 'stty -a | sed "s, -*pendin,," > tty1; "$1" -dfi; echo $? > rc; stty -a | sed "s, -*pendin,," > tty2; : > done' > $T/work/outer
  local begin f
  for begin in '' $'\e[200~HELLO' ab; do
    rm -f $T/work/{done,pid,bye}
    t_ready_count; local -i n=$REPLY
    t_type "sh outer ${(qq)T_ZSH}"$'\r'
    t_settle; T_OUT=
    # The exit hook of the user still runs. (Zsh itself skips an EXIT trap in a function.)
    t_type $'zshexit() { : > bye; }; print -r -- $$ > pid; EXPIPE_ONESHOT=1; source '"${(qq)T_PLUGIN}"$'; expipe-zsh key\r'
    _t_until_visible 'Press the key'
    [[ -z $begin ]] || { t_type "$begin"; t_settle }
    t_file pid; kill -HUP ${REPLY%$'\n'}
    t_wait_ready $(( n + 1 ))
    for f in done bye; do [[ -e $T/work/$f ]] || t_fail "the end of the shell: no $f"; done
    _t_rc 1
    _t_same tty1 tty2 "the terminal after a hangup"
    [[ $T_OUT == *$'\e[?2004l'* ]] || t_fail "bracketed paste is still on"
  done
}

test_U09_traps_of_the_user_stay() {
  _t_key_session -a "trap ': hup' HUP; TRAPINT() { print x >> \$T/ctl/int; return 130 }; trap ': usr' USR1; trap ': exit' ZERR"
  t_run 'trap > t1; print -rl -- $zshexit_functions >> t1'
  _t_ask $'\C-T'; _t_rc 0
  t_run 'trap > t2; print -rl -- $zshexit_functions >> t2'
  _t_same t1 t2 "traps and exit hooks"
  # Their trap for SIGINT runs once the question is over.
  rm -f $T/ctl/int; local -i n
  _t_ask_open; _t_signal INT; t_wait_ready $(( n + 1 ))
  _t_lines $T/ctl/int; t_eq $REPLY 1 "the trap ran"
  t_run 'trap > t2; print -rl -- $zshexit_functions >> t2'; _t_same t1 t2 "after SIGINT"
}

# A widget name that `bindkey -L` prints in quotes, by name and by pressing the key.
test_U10_quoted_widget_name_comes_back() {
  _t_key_session -r 'my_w() { LBUFFER+=HI }; for w in "custom widget" "it'\''s" "-s x" "a\$(b)*"; do zle -N -- $w my_w; done
    bindkey -M emacs "^T" "custom widget"; bindkey -M viins "^T" "it'\''s"; bindkey -M emacs "^O" "-s x"; bindkey -M viins "^O" "a\$(b)*"'
  t_run 'expipe-zsh key off'; _t_bindings b1
  local key
  for key in '^T' '^O'; do
    t_run "expipe-zsh key '$key' > out 2>&1"; t_run 'expipe-zsh key off'
    _t_bindings b2; _t_same b1 b2 "$key by name"
    _t_ask "${(g:ceo:)key}"; _t_rc 0; t_run 'expipe-zsh key off'
    _t_bindings b2; _t_same b1 b2 "$key pressed"
  done
  t_type $'\C-T'; t_expect_buffer HI; t_type $'\C-U'
  t_run "expipe-zsh key '^T'"; t_run 'expipe-zsh unload'
  _t_bindings b2; _t_same b1 b2 "after unload"
}

# The key goes into emacs and viins. If another keymap is in use, do not claim more.
test_U10_keymap_of_the_user_in_use() {
  _t_key_session -r 'bindkey -N "my map" emacs; bindkey -A "my map" main'
  t_run 'bindkey -L -M main > m1'
  _t_ask $'\C-T'; _t_rc 0
  t_file out
  [[ $REPLY != *'in this shell'* ]] || t_fail "a false claim: $REPLY"
  [[ $REPLY == *"'^T' now inserts |> in the keymaps emacs and viins, but not in the one in use, 'my map'"* ]] || t_fail "output: $REPLY"
  [[ ${${(f)REPLY}[-1]} == "EXPIPE_KEY='^T'" ]] || t_fail "last line: $REPLY"
  t_run 'bindkey -L -M main > m2'; _t_same m1 m2 "the keymap of the user"
  # The command in the message works there.
  t_file out; t_run "${${REPLY#*To use it there, too: }%%$'\n'*}"
  _t_inserts $'\C-T'
  _t_ask $'\C-T'; t_file out; [[ $REPLY == *"'^T' now inserts |> in this shell"* ]] || t_fail "output: $REPLY"
}

# Loading binds the one key in emacs and viins, nothing else in any keymap.
test_U11_loading_binds_only_the_key() {
  t_session -n
  local dump='for m in ${(o)keymaps}; do print -r -- "[$m]"; bindkey -L -M $m; done'
  t_run "{ $dump } > b0"
  t_run "source ${(qq)T_PLUGIN}; { $dump } > b1"
  t_file b1
  local -a ours=(${(M)${(f)REPLY}:#*expipe-*})
  t_eq "${(F)ours}" $'bindkey -M emacs "\\M-B\\M-\'" expipe-insert-boundary\nbindkey "\\M-B\\M-\'" expipe-insert-boundary\nbindkey -M viins "\\M-B\\M-\'" expipe-insert-boundary' "only § in emacs, main (emacs) and viins"
  # Without the key all keymaps are as before the plugin was loaded.
  t_run "expipe-zsh key off; { $dump } > b2"; _t_same b0 b2 "the other bindings"
  t_run 'for m in emacs viins; do bindkey -M $m "^X"; bindkey -M $m "^Xp"; done > x'
  t_file x; t_eq "$REPLY" $'"^X" undefined-key\n"^Xp" undefined-key\n"^X" undefined-key\n"^Xp" undefined-key\n' "Ctrl+X"
  # A key that can be pressed on every keyboard is one command away.
  t_run "expipe-zsh key '^Xp'"; _t_inserts $_t_ctrl_xp
  t_run "expipe-zsh unload; { $dump } > b2"; _t_same b0 b2 "after unload"
}
