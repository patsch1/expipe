# The core cases of docs/ACCEPTANCE.md in every configuration and load order:
# real plugin, real client, real runtime, real upstream code.
source ${${(%):-%x}:A:h}/lib.zsh

_c_core() {  # configuration order
  local up=$'\e[A' vm n
  t_tmp
  print -rn -- 'keep' > $T/work/keep
  c_real $1 $2

  # B01: the key inserts the operator once.
  t_type 'printf abc'; t_type '§'
  t_expect_buffer 'printf abc |> ' 14
  t_type 'String.upcase()'
  t_expect_buffer 'printf abc |> String.upcase()'
  c_run '' ABC
  c_line; t_eq "$REPLY" "printf abc | expipe '|>' 'String.upcase()'" "B01: executed line"
  # H6: recall shows the typed line; Enter runs it once.
  c_settle
  t_type $up; c_has zac && c_settle
  # The history menu that zsh-autocomplete has on this key inserts the stored command.
  if c_has zac; then t_expect_buffer "printf abc | expipe '|>' 'String.upcase()'"
  else t_expect_buffer 'printf abc |> String.upcase()'; fi
  c_run '' ABC
  _w_running "after two calls"; vm=$W_INFO[os_pid]
  t_eq $W_INFO[requests] 2 "one call per Enter"

  # B03, B11: a marker in quotes is data, on both sides of the boundary.
  c_run "printf '%s' 'left |> right' |> String.upcase()" 'LEFT |> RIGHT'
  c_run "printf abc |> then(fn s -> s <> \" '|>' \$USER\" end)" "abc '|>' \$USER"
  c_line; t_eq "$REPLY" "printf abc | expipe '|>' 'then(fn s -> s <> \" '\\''|>'\\'' \$USER\" end)'" "B11: executed line"

  # C04: ordinary commands and pipelines reach Zsh unchanged.
  for n in "print -r -- 'x |> y'  \"a |> b\"" "print -rl b  a c |  sort | head -n 1" \
           "print -r -- \$((1+2)) \${HOME:+set} \$(print sub)" 'true && print -r -- yes; print -r -- no'; do
    t_run "$n"
    c_line; t_eq "$REPLY" "$n" "C04: unchanged"
  done
  c_run "print -r -- 'x |> y'  \"a |> b\"" 'x |> y a |> b' '0|0'
  # Refused before anything runs.
  t_type 'print x > keep; print y |> String.upcase()'; t_enter_refused
  t_expect_buffer 'print x > keep; print y |> String.upcase()'
  c_clear
  t_file keep; t_eq "$REPLY" keep "a refused line runs nothing"

  # $? and $pipestatus.
  c_run "status7-producer |> String.upcase()" '' '0|7 0'
  c_run 'printf x |> String.nope()' '' '1|0 1'
  c_run 'print -r -- $?' 1 '0|0'
  c_run 'false | true' '' '0|1 0'

  # Ctrl+C at the prompt and during a run.
  t_type 'printf abc |> String.up'; c_clear
  t_expect_buffer ''
  t_ready_count; n=$REPLY
  t_type $'printf abc |> then(fn _ -> Process.sleep(60_000) end)\r'
  t_settle 1
  t_type $'\C-C'; t_wait_ready $(( n + 1 ))
  t_last_status; t_eq "${REPLY%%|*}" 130 "status after Ctrl+C"
  # The prompt is back before the cancelled VM has ended. A call in between would run
  # one-shot, and no runtime would be there for the status below.
  _w_until 5 "the runtime has settled after Ctrl+C" _w_settled
  c_run 'printf abc |> String.upcase()' ABC

  # Status is truthful.
  _w_running "before status"
  t_run 'expipe-zsh status > st; print -r -- "accept-line: $widgets[accept-line]" > acc'
  t_file st
  [[ $REPLY == *"cli: $T/bin/expipe"* && $REPLY == *"$(<$T/work/acc)"* &&
     $REPLY == *"session: $W_SOCKET"* &&
     $REPLY == *"runtime: running, process $W_INFO[os_pid], $W_INFO[requests] calls"* ]] ||
    t_fail "expipe-zsh status: $REPLY"

  # Unload: the rest goes on working, the runtime is gone.
  t_run 'expipe-zsh unload > un'
  _w_until 5 "the runtime ends after unload" _w_gone
  c_run 'print -r -- still  here | sort' 'still here' '0|0 0'
  t_type 'printf abc§'; t_expect_buffer 'printf abc§'; c_clear
  _c_others_work

  # Load again.
  t_run "source ${(qq)T_PLUGIN}"
  t_run 'print -r -- "$EXPIPE_SOCKET" > $T/ctl/socket'; W_SOCKET=$(<$T/ctl/socket)
  t_type 'printf abc§String.upcase()'; t_expect_buffer 'printf abc |> String.upcase()'
  c_run '' ABC
  c_run 'printf abc |> String.upcase()' ABC
  _w_running "after loading again"
  t_eq $W_INFO[requests] 2 "warm after loading again"
  c_exit
  _w_until 5 "nothing is left after exit" _w_clean
}

# The features of the other plugins, seen from outside.
_c_others_work() {
  if c_as; then
    t_run 'print -r -- suggest-me'
    t_type 'print -r -- sug'; c_settle; c_wait_post 'gest-me'
    c_clear
  fi
  if c_sh; then
    t_type 'print -r -- "x"'; c_settle; t_buffer
    [[ -s $T/ctl/hl.$T_DUMPS && $(<$T/ctl/hl.$T_DUMPS) == *zsh-syntax-highlighting* ]] || t_fail "no syntax highlighting"
    c_clear
  fi
  if c_has 'omz*|p10k_full'; then
    # The prefix search on the arrows.
    t_run 'print -r -- prefix-one'
    t_run 'true'
    t_type 'print -r'; t_type $'\e[A'; t_expect_buffer 'print -r -- prefix-one'
    c_clear
  fi
  if c_vi; then
    t_type 'print ab'; t_type $'\e'; t_settle 0.6; t_type '0x'
    t_expect_buffer 'rint ab'
    t_type i            # zsh-vi-mode keeps the mode for the next line
    c_clear
  fi
}

() {
  local c o
  for c in $C_CONFIGS $C_EXTRA; do
    for o in before after; do
      [[ $c == plain && $o == before ]] && continue
      functions[test_K01_real_core_${c}__$o]="_c_core $c $o"
    done
  done
}
