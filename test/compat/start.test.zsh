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
test_K03_first_start_p10k__after()       { _c_first_start p10k after }
test_K03_first_start_p10k_full__before() { _c_first_start p10k_full before }

# The limit of the first start is longer than that of other waits, but it is a limit: a
# Powerlevel10k that hangs in its first prompt fails the test.
test_K03_start_that_hangs_fails() {
  t_tmp
  mkdir $T/suite
  print -r -- "source ${(qq)T_REPO}/test/compat/lib.zsh
test_hang() { c_session p10k -a '_p9k_init() { sleep 617 }' }" > $T/suite/hang.test.zsh
  local -F t0=$EPOCHREALTIME took
  local out rc
  out=$(env TMPDIR=$T EXPIPE_TEST_SUITE=$T/suite EXPIPE_TEST_REQUIRE_REAL= EXPIPE_TEST_ZSH=$T_ZSH \
    EXPIPE_TEST_TIMEOUT=2 EXPIPE_TEST_START_TIMEOUT=6 $T_ZSH $T_ROOT/run.zsh 2>&1)
  rc=$?
  took=$(( EPOCHREALTIME - t0 ))
  t_eq $rc 1 "exit status, output: $out"
  [[ $out == *'did not start within 6s'*'.zshrc ended after '*'alive: '*'sleep 617'*'# pass 0, fail 1, skip 0' ]] ||
    t_fail "output: $out"
  (( took > 6 && took < 40 )) || t_fail "it took $took seconds"
  local -a left=($T/expipe-*(N))
  t_eq "$left" '' "directories left behind"
}
