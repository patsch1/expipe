# End-to-end tests: the interactive editor with the real CLI and real
# Elixir. Skipped (not passed) when no usable CLI exists; see t_real_probe.

_t_real_case() {  # line expected-stdout
  t_real_session
  t_run "$1"
  t_real_result 1 "$2"
  t_type $'\e[A'; t_expect_buffer "$1"
}

test_A01_real_trim_upcase() { _t_real_case "printf '  ab  ' |> String.trim() |> String.upcase()" $'AB\n' }
test_A02_real_lines_crlf()  { _t_real_case "printf 'a\\r\\n\\r\\nb\\n' |> lines()" $'["a", "", "b"]\n' }
test_A03_real_empty_lines() { _t_real_case "printf '' |> lines()" $'[]\n' }
test_A04_real_sum()         { _t_real_case "printf '1\\n2\\n' |> lines() |> Enum.map(&String.to_integer/1) |> Enum.sum()" $'3\n' }
test_A05_real_json_ints()   { _t_real_case "printf '[65,66]' |> json()" $'[65, 66]\n' }
test_A06_real_unix_pipe()   { _t_real_case "printf 'a\\nb\\na\\n' | sort |> lines() |> Enum.uniq() |> Enum.join(\",\")" $'a,b\n' }
test_A07_real_unicode()     { _t_real_case "printf 'äöü\\n' |> String.upcase()" $'ÄÖÜ\n' }
test_A08_real_marker_in_elixir_string() { _t_real_case "printf 'x' |> String.replace(\"x\", \"a |> b\")" $'a |> b\n' }
test_A09_real_regex()       { _t_real_case "printf 'a1b2' |> String.replace(~r/[0-9]/, \"\")" $'ab\n' }
test_A10_real_then()        { _t_real_case "printf '42' |> String.to_integer() |> then(fn x -> x + 1 end)" $'43\n' }

test_A11_real_api_json() {
  t_tmp
  print -rn -- '{"items":[{"status":{"phase":"Running"}},{"status":{"phase":"Failed"}},{"status":{"phase":"Running"}}]}' > $T/work/pods.json
  t_real_session
  t_run 'cat pods.json |> json() |> get_in(["items"]) |> Enum.frequencies_by(& &1["status"]["phase"]) |> to_json()'
  local out=$(<$T/rec/1.out)
  [[ $out == '{"Running":2,"Failed":1}' || $out == '{"Failed":1,"Running":2}' ]] ||
    t_fail "A11 output: $out"
  t_eq "$(<$T/rec/1.rc)" 0 "status"
}

test_A12_real_large_input() {
  t_tmp
  head -c 4194304 /dev/zero | tr '\0' a > $T/work/big
  { head -c 4194303 /dev/zero | tr '\0' b; print } > $T/work/big-lf
  t_real_session
  t_run 'cat big |> byte_size()'
  t_run 'cat big-lf |> byte_size()'
  t_real_result 1 $'4194304\n'
  t_real_result 2 $'4194304\n'
  t_exit
  grep -q 'aaaa\|bbbb' $T/home/.zsh_history && t_fail "input in history"
  return 0
}

test_B01_real_one_key_workflow() {
  t_real_session
  t_type 'printf abc§String.upcase()'
  t_expect_buffer 'printf abc |> String.upcase()'
  t_run ''
  t_real_result 1 $'ABC\n'
  t_type $'\e[A'; t_expect_buffer 'printf abc |> String.upcase()'
  t_type ' |> String.reverse()'; t_run ''
  t_real_result 2 $'CBA\n'
  t_exit
  t_history_file
  t_eq "${(F)reply}" "printf abc | '$T/bin/rec' '|>' 'String.upcase()'"$'\n'"printf abc | '$T/bin/rec' '|>' 'String.upcase() |> String.reverse()'" "history"
}

# Replaying the entry without the line editor prints the result again.
test_X_real_replay_with_r() {
  t_real_session
  t_run 'printf abc |> String.upcase'
  t_real_result 1 $'ABC\n'
  t_run 'r'
  t_real_result 2 $'ABC\n'
  t_eq "$(ls $T/work)" '' "no file was created"
}

# No EXPIPE_BIN and no expipe on PATH: the plugin runs bin/expipe next to
# itself (only meaningful when the bundled CLI is the one under test).
test_B01_real_bundled_cli_resolution() {
  [[ -z $T_REAL_SKIP ]] || t_skip "$T_REAL_SKIP"
  [[ ${T_REAL_BIN:h:A}/${T_REAL_BIN:t} == ${T_REPO}/bin/expipe ]] || t_skip "EXPIPE_TEST_REAL_BIN is not the bundled CLI"
  t_tmp
  # Without the resident runtime, like the rest of this file.
  t_session -b - -p "${commands[elixir]:h}:${commands[erl]:h}:/usr/bin:/bin" -r 'export EXPIPE_ONESHOT=1'
  t_run 'printf abc |> String.upcase()'
  t_visible $'\nABC\n'
  t_run 'expipe-zsh status > st'
  t_file st; [[ $REPLY == *"cli: $T_REPO/bin/expipe"* ]] || t_fail "status: $REPLY"
}

test_B03_real_marker_in_string() { _t_real_case "printf '%s' 'left |> right' |> String.upcase()" $'LEFT |> RIGHT\n' }
test_B05_real_marker_in_substitution() { _t_real_case "printf '%s' \"\$(printf 'x |> y')\" |> String.length()" $'6\n' }

test_B11_real_quoting_regression() {
  local line='printf '\''{}'\'' |> JSON.decode!() |> then(fn _ -> "$USER $(touch SHOULD_NOT_EXIST) '\''quoted'\'' ! &1" end)'
  t_real_session -r 'setopt banghist'
  t_run "$line"
  t_real_result 1 '$USER $(touch SHOULD_NOT_EXIST) '\''quoted'\'' ! &1'$'\n'
  [[ -e $T/work/SHOULD_NOT_EXIST ]] && t_fail "SHOULD_NOT_EXIST was created"
  return 0
}

test_B12_real_data_stays_data() {
  t_real_session
  t_run "printf '%s\\n' 'raise(\"unexpected\")' '\$(touch SHOULD_NOT_EXIST)' '#{1+1}' |> lines() |> Enum.join(\",\")"
  t_real_result 1 'raise("unexpected"),$(touch SHOULD_NOT_EXIST),#{1+1}'$'\n'
  [[ -e $T/work/SHOULD_NOT_EXIST ]] && t_fail "SHOULD_NOT_EXIST was created"
  return 0
}

test_C05_real_pipeline_statuses() {
  t_real_session
  t_run 'status7-producer |> String.upcase()'
  t_real_result 1 $'ABC\n'
  t_last_status; t_eq "$REPLY" '0|7 0' "statuses without PIPE_FAIL"
  t_visible producer-notice
  t_run 'setopt pipefail'
  t_run 'status7-producer |> String.upcase()'
  t_real_result 2 $'ABC\n'
  t_last_status; t_eq "$REPLY" '7|7 0' "statuses with PIPE_FAIL"
}

test_C02_real_syntax_error_status() {
  t_real_session
  t_run 'printf x |> Enum.map('
  t_eq "$(<$T/rec/1.rc)" 2 "syntax error exits 2"
  [[ -s $T/rec/1.out ]] && t_fail "output on failure: $(<$T/rec/1.out)"
  t_last_status; t_eq "$REPLY" '2|0 2' "pipeline status"
}

test_A14_real_readme_frequencies() {
  t_real_session
  t_run "printf 'web\\ndb\\nweb\\n' |> lines() |> Enum.frequencies()"
  local out=$(<$T/rec/1.out)
  [[ $out == *'"db" => 1'* && $out == *'"web" => 2'* ]] || t_fail "output: $out"
  t_eq "$(<$T/rec/1.rc)" 0 "status"
}

# C06 with the real CLI: press Ctrl+C $2 seconds after the BEAM appears.
# The prompt returns, the next command and history work, and no process
# started from the session's terminal (sleep, beam.smp, erl_child_setup)
# survives. Processes are found by controlling terminal, so nothing
# unrelated is touched.
_t_real_interrupt() {  # line delay
  t_real_session -r 'tty > $T/ctl/tty; print -rn -- $$ > $T/ctl/pid'
  local tty=$(<$T/ctl/tty) zpid=$(<$T/ctl/pid)
  tty=${tty#/dev/}
  t_ready_count; local -i n=$REPLY
  t_type "$1"$'\r'
  local -F deadline=$(( EPOCHREALTIME + 30 ))
  until [[ $(ps -t $tty -o comm= 2>/dev/null) == *beam* ]]; do
    (( EPOCHREALTIME > deadline )) && t_fail "the BEAM did not start"
    _t_drain 5
  done
  t_settle $2
  local -F t0=$EPOCHREALTIME
  t_type $'\C-C'
  t_wait_ready $(( n + 1 ))
  (( EPOCHREALTIME - t0 < 3 )) || t_fail "prompt returned after $(( EPOCHREALTIME - t0 ))s"
  local -a left
  deadline=$(( EPOCHREALTIME + 3 ))
  while :; do
    left=(${(f)"$(ps -t $tty -o pid=,comm= 2>/dev/null)"})
    left=(${left:#[[:space:]]#${zpid}[[:space:]]*})
    (( $#left )) || break
    if (( EPOCHREALTIME > deadline )); then
      kill -9 ${${left##[[:space:]]#}%%[[:space:]]*} 2>/dev/null
      t_fail "processes survived Ctrl+C: ${(j:, :)left}"
    fi
    _t_drain 10
  done
  t_run 'echo next'
  t_visible $'\nnext\n'
  t_type $'\e[A'; t_expect_buffer 'echo next'
  t_type $'\e[A'; t_expect_buffer "$1"
  t_type $'\C-U'
  t_exit
  t_history_file
  t_eq "${(F)reply}" "${1%%\|>*}| '$T/bin/rec' '|>' ${(qq)1#*\|> }"$'\necho next' "persisted history"
}
test_C06_real_ctrl_c_slow_producer() { _t_real_interrupt 'sleep 30 |> String.upcase()' 0.5 }
test_C06_real_ctrl_c_slow_elixir()   { _t_real_interrupt 'printf x |> then(fn _ -> Process.sleep(30_000) end)' 2 }

# A call without a pipe reads the terminal, up to Ctrl+D. The text is typed when
# the VM is there; what it does then is the same as for text typed earlier.
_t_real_terminal_call() {  # expression
  t_real_session -r 'tty > $T/ctl/tty'
  local tty=$(<$T/ctl/tty)
  t_type "\"\$EXPIPE_REAL\" --one-shot '$1' > result"$'\r'
  local -F deadline=$(( EPOCHREALTIME + 30 ))
  until [[ $(ps -t ${tty#/dev/} -o comm= 2>/dev/null) == *beam* ]]; do
    (( EPOCHREALTIME > deadline )) && t_fail "the BEAM did not start"
    _t_drain 5
  done
}
test_A15_real_terminal_input() {
  _t_real_terminal_call 'then(fn s -> [s, IO.read(:stdio, :eof)] end)'
  t_ready_count; local -i n=$REPLY
  t_type $'one\nzwei ä\n'
  t_settle 0.5
  t_type $'\C-D'
  t_wait_ready $(( n + 1 ))
  t_last_status; t_eq "$REPLY" '0|0' "status"
  t_file result; t_eq "$REPLY" $'["one\\nzwei ä\\n", :eof]\n' "input"
}
# The open file of the terminal belongs to every program that uses it. Two times
# Ctrl+D ends input that does not end with a line feed. Standard error goes to a file,
# because on OTP 26 and 27 the VM itself changes the mode of that.
test_A15_real_terminal_nonblocking() {
  t_real_session
  print -r -- 'use Fcntl; sub f { fcntl STDIN, F_GETFL, 0 }
    fcntl STDIN, F_SETFL, f() | O_NONBLOCK or die; system @ARGV;
    open F, ">", "mode"; print F f() & O_NONBLOCK ? "non-blocking" : "blocking"; close F;
    fcntl STDIN, F_SETFL, f() & ~O_NONBLOCK or die; exit $? >> 8' > $T/work/hold.pl
  t_type "perl hold.pl \"\$EXPIPE_REAL\" --one-shot 'String.upcase()' > result 2> errors"$'\r'
  t_ready_count; local -i n=$REPLY
  t_settle 1.5
  t_type $'one\ntwo'
  t_settle 0.5
  t_type $'\C-D\C-D'
  t_wait_ready $(( n + 1 ))
  t_last_status; t_eq "$REPLY" '0|0' "status"
  t_file result; t_eq "$REPLY" $'ONE\nTWO\n' "input"
  t_file mode; t_eq "$REPLY" 'non-blocking' "mode of the terminal"
}
test_C06_real_ctrl_c_terminal_input() {
  _t_real_terminal_call 'then(fn _ -> File.write!("ran", "") end)'
  t_ready_count; local -i n=$REPLY
  t_type $'one\n'
  t_settle 1
  t_type $'\C-C'
  t_wait_ready $(( n + 1 ))
  t_last_status; t_eq "$REPLY" '130|130' "status"
  t_eq "$(<$T/work/result)" '' "output"
  [[ ! -e $T/work/ran ]] || t_fail "the expression ran"
}

# First use: the pasted newline is not part of the call.
test_U01_real_pasted_trailing_newline() {
  t_real_session
  t_type $'\e[200~printf \'a\\nb\\n\' |> lines() |> length()\n\e[201~'
  t_run ''
  t_real_result 1 $'2\n'
}

# Three stages, all typed with the key.
test_U08_real_three_stages() {
  t_real_session
  local line='counting-producer |> String.upcase() |> String.reverse() |> String.replace("B", "§")' n
  local typed='counting-producer§String.upcase()§String.reverse()§String.replace("B", "§")'
  t_type "$typed"
  t_expect_buffer "$line"
  for n in 1 2; do
    t_run ''
    t_real_result $n $'C§A\n'
    t_last_status; t_eq "$REPLY" '0|0 0' "statuses of run $n"
    t_file producer-count; t_eq "$REPLY" $n "the producer ran once per Enter"
    t_type $'\e[A'; t_expect_buffer "$line"
  done
  t_type $'\C-U'
  t_run 'fc -ln -1 > last'
  t_file last
  t_eq "$REPLY" "counting-producer | '$T/bin/rec' '|>' ${(qq)line#*\|> }"$'\n' "generated command"
}
