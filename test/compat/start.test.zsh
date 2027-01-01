# The start of a shell with a framework: the first one, without any cache, and one that
# never ends.

source ${${(%):-%x}:A:h}/lib.zsh

# The first start itself: Powerlevel10k has none of its files yet, and expipe works at the
# first prompt. (c_session goes on with the second start.)
_c_first_start() {  # configuration order
  C_FIRST=1
  c_session $1 $2
  t_eq "$(<$T/ctl/instant)" 0 "no instant prompt in the first start"
  t_visible '❯'
  t_type 'printf abc§String.upcase()'; t_expect_buffer 'printf abc |> String.upcase()'
  t_run ''
  t_spy_calls; t_eq $REPLY 1 "one call"
  t_spy_arg 1 2; t_eq "$REPLY" 'String.upcase()' "expression"
  c_settle
  local -a made=($T/home/.cache/p10k-{dump,instant-prompt}-*.zsh(N:t))
  t_eq $#made 2 "files for the next start: $made"
  c_exit
}
test_K07_first_start_p10k__after()       { _c_first_start p10k after }
test_K07_first_start_p10k_full__before() { _c_first_start p10k_full before }

# Runs a suite of its own, with short limits: 4 seconds for a wait, 12 for the first start of
# a framework. Sets K_OUT, K_RC and K_TOOK.
typeset -g K_OUT K_RC
typeset -gF K_TOOK
_c_inner_suite() {  # definitions of the tests
  t_tmp
  mkdir $T/suite
  print -r -- "source ${(qq)T_REPO}/test/compat/lib.zsh"$'\n'"$1" > $T/suite/inner.test.zsh
  local -F t0=$EPOCHREALTIME
  K_OUT=$(env TMPDIR=$T EXPIPE_TEST_SUITE=$T/suite EXPIPE_TEST_REQUIRE_REAL= EXPIPE_TEST_ZSH=$T_ZSH \
    EXPIPE_TEST_TIMEOUT=4 EXPIPE_TEST_START_TIMEOUT=12 $T_ZSH $T_ROOT/run.zsh 2>&1)
  K_RC=$?
  K_TOOK=$(( EPOCHREALTIME - t0 ))
  local -a left=($T/expipe-*(N))
  t_eq "$left" '' "directories left behind"
}

# The limit of the first start is longer than that of other waits, but it is a limit: a
# Powerlevel10k that hangs in its first prompt fails the test. It is used up only once for
# each configuration and load order: the later tests with the same one fail at once, and
# name the first. Tests with another one run as usual.
test_K07_start_that_hangs_fails() {
  _c_inner_suite "test_1_hangs() { c_session p10k -a '_p9k_init() { sleep 617 }' }
test_2_same() { c_session p10k; t_eq 1 1 }
test_3_same_again() { c_session p10k after; t_eq 1 1 }
test_4_other_order() { c_session p10k before; t_eq 1 1; c_exit }
test_5_other() { c_session plain; t_eq 1 1; c_exit }"
  t_eq $K_RC 1 "exit status, output: $K_OUT"
  [[ $K_OUT == *'not ok 1 - '*'did not start within 12s'*'.zshrc ended after '*'alive: '*'sleep 617'*'not ok 2 - '*'not started: '*'p10k, expipe after'*'1 hangs'*'not ok 3 - '*'not started: '*'1 hangs'*$'\nok 4 - '*$'\nok 5 - '*'# pass 2, fail 3, skip 0' ]] ||
    t_fail "output: $K_OUT"
  (( K_TOOK > 12 && K_TOOK < 60 )) || t_fail "it took $K_TOOK seconds"
}

# The longer limit is only for the first start of a framework.
test_K07_other_starts_keep_the_usual_limit() {
  _c_inner_suite "test_1_second() { c_session p10k -a '[[ ! -e \$T/second ]] || _p9k_init() { sleep 618 }; : > \$T/second' }
test_2_plain() { c_session plain -a 'sleep 619' }"
  t_eq $K_RC 1 "exit status, output: $K_OUT"
  [[ $K_OUT == *'not ok 1 - '*'timeout waiting for editor ready (#1): the shell did not start within 4s'*'sleep 618'*'not ok 2 - '*'did not start within 4s'*'sleep 619'*'# slowest start of a shell: '*' in 1 second'*'# pass 0, fail 2, skip 0' ]] ||
    t_fail "output: $K_OUT"
}
