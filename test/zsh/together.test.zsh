# The line editor, the resident runtime and the CLI together (W25): what the tests of one
# part alone do not show. With the real plugin, native client and VM.

# A session with this display. `expipe` leads to the build `one`; see _g_select.
_g_session() {  # typed|command [t_session option...]
  local display=$1; shift
  [[ -z $T_REAL_SKIP ]] || t_skip "$T_REAL_SKIP"
  T= T_FD=
  t_tmp; _w_build one; _w_build two
  _g_select one
  _w_session -e EXPIPE_DISPLAY=$display -e EXPIPE_DEBUG=1 -r 'exec 3>&2' "$@"
}
_g_select() { ln -sfn $T/$1/bin/expipe $T/bin/expipe }

# Types a line whose expression begins with `then`, `byte_size` or the like, and checks the
# rows on the screen, the statuses, what Zsh ran and recorded, and what Up shows.
_g_line() {  # typed|command typed-line statuses row...
  local display=$1 line=$2 statuses=$3 made; shift 3
  made="${line%%\|> *}| expipe '|>' ${(qq)line#*\|> }"
  t_type "$line"; t_run ''
  t_last_status; t_eq "$REPLY" "$statuses" "statuses with $display: $line"
  if [[ $display == typed ]]; then t_rows 200 "PROMPT% $line" "$@" 'PROMPT%'; _d_never
  else t_rows 200 "PROMPT% $made" "$@" 'PROMPT%'; fi
  t_exec_lines; t_eq "$reply[-1]" "$made" "the command that ran"
  t_type $'\e[A'; t_expect_buffer "$line"; t_type $'\C-U'
  t_history_file; t_eq "$reply[-1]" "$made" "the entry in the history"
  # The screen of the next line begins at a prompt of its own.
  _t_drain 1; T_OUT=; t_cancel
}

# The runtime belongs to another build: the line runs once, by the selected build.
test_W25_real_another_build() {
  local d vm
  local note='expipe: one-shot: the runtime refused the request (code 7): it belongs to another build'
  local add='then(&(File.write!("ran", &1, [:append]) && &1))'
  for d in typed command; do
    _g_session $d -r 'setopt inc_append_history'
    _g_line $d "printf 1 |> $add" '0|0 0' 1
    _w_running "$d: first build"; vm=$W_INFO[os_pid]
    t_eq $W_INFO[ebin] $T/one/lib/expipe/ebin "$d: first build"
    _g_select two
    _g_line $d "printf 2 |> $add" '0|0 0' "$note" 2
    _g_line $d "printf 3 |> $add" '0|0 0' 3
    t_file ran; t_eq "$REPLY" 123 "$d: each line was evaluated once"
    _w_running "$d: second build"
    t_eq "$W_INFO[ebin] $W_INFO[requests]" "$T/two/lib/expipe/ebin 1" "$d: second build"
    [[ $W_INFO[os_pid] != $vm ]] || t_fail "$d: the old VM still serves"
    t_exit
  done
}

# Status 3 of --check reaches $? and pipestatus of the typed line: from the command before
# the operator, and from a CLI of the user's that adds the option.
test_W25_real_failed_check() {
  local d
  for d in typed command; do
    # Two calls at once: one of them runs one-shot, and the note about it is not wanted here.
    _g_session $d -r 'setopt inc_append_history; unset EXPIPE_DEBUG'
    print -rl -- '#!/bin/sh' "exec ${(qq)T}/one/bin/expipe --check \"\$@\"" > $T/check; chmod +x $T/check
    _g_line $d "printf abc | command expipe --check 'byte_size() > 3' |> String.trim()" '0|0 3 0' false
    t_run 'setopt pipefail'
    _g_line $d "printf abc | command expipe --check 'byte_size() > 3' |> String.upcase()" '3|0 3 0' FALSE
    ln -sfn $T/check $T/bin/expipe
    t_run 'unsetopt pipefail'
    _g_line $d 'printf abc |> byte_size() |> Kernel.>(3)' '3|0 3' false
    _g_line $d 'printf abc |> byte_size() |> Kernel.<(4)' '0|0 0' true
    _g_line $d 'printf abc |> Enum.map(' '2|0 2' 'expipe: 1:9: syntax error: missing terminator: )'
    t_exit
  done
}

# All lines of the status at once, in their order: the editor, the CLI and its runtime, the
# session. Nothing in it controls the terminal, whatever the variables hold.
test_W25_real_status_with_everything() {
  local version
  _g_session command -r 'setopt inc_append_history'
  _t_ask $'\C-T'; _t_rc 0
  t_run 'expipe-zsh display typed'
  _g_line typed 'printf abc |> byte_size()' '0|0 0' 3
  _w_running "first build"; version=$W_INFO[version]
  _g_select two
  t_run "EXPIPE_KEY=\$'\\e]0;a\\a' EXPIPE_DISPLAY=\$'\\e[31m'; expipe-zsh status > st"
  t_file st
  [[ ${REPLY//$'\n'/} != *[[:cntrl:]]* ]] || t_fail "control characters: ${(V)REPLY}"
  local -a lines=(${(f)REPLY})
  t_eq "${(F)lines[1,2]%% has no effect*}" "key: ^T"$'\n'"EXPIPE_KEY: \$'\\C-[]0;a\\C-G'" "key"
  t_eq "${(F)lines[3,6]}" "cli: $T/bin/expipe"$'\n'"elixir: ${commands[elixir]}"$'\n'"accept-line: user:_expipe_accept"$'\n'"display: typed" "editor"
  t_eq "${lines[7]%% has no effect*}" "EXPIPE_DISPLAY: \$'\\C-[[31m'" "display"
  t_eq "${(F)lines[8,-1]}" "cli version: $version
runtime version: $version
warning: the runtime belongs to another build than the CLI: $T/one/lib/expipe/ebin
  to end it, so that the next call starts the selected build: $T/bin/expipe --runtime stop
session: $W_SOCKET
runtime: running, process $W_INFO[os_pid], 1 calls" "runtime"
}

# Unload after all of it leaves the shell as it was, and no VM.
test_W25_real_nothing_left() {
  local i
  _g_session typed -n -r "$_t_dump_all" -r 'autoload -Uz add-zsh-hook add-zle-hook-widget; zmodload zsh/system
_t_user_hook() { : }; for w in history-line-set isearch-update line-pre-redraw line-finish; do add-zle-hook-widget $w _t_user_hook; done'
  t_run '_t_all > before 2>&1'; t_run '_t_all > before 2>&1'     # the first one loads modules
  for i in 1 2; do
    _g_select one
    t_run "source ${(qq)T_PLUGIN}; print -r -- \$EXPIPE_SOCKET > \$T/ctl/socket"
    W_SOCKET=$(<$T/ctl/socket)
    _t_ask $'\C-T'; _t_rc 0
    t_type 'printf abc'; t_type $'\C-T'; t_type 'byte_size()'; t_run ''
    _w_running "first build"
    _g_select two
    t_run 'printf abc |> String.upcase()'
    t_run 'expipe-zsh display command'; t_run 'expipe-zsh status > st'
    t_run "printf abc | command expipe --check 'false' |> String.trim()"
    _w_running "second build"; t_eq $W_INFO[ebin] $T/two/lib/expipe/ebin "second build"
    t_run 'expipe-zsh unload'
    _w_until 10 "the VM ends" _w_gone
    t_run '_t_all > after 2>&1'
    diff -a $T/work/before $T/work/after > $T/work/diff || t_fail "left after unload $i:"$'\n'"$(head -c 3000 $T/work/diff)"
    _w_clean || t_fail "left in the runtime directory: $(ls -A $T_RT/*)"
  done
}
