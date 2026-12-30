# The examples of docs/COOKBOOK.md, typed at the prompt of a real interactive
# Zsh: real plugin, real native client, real VM. What appears must be the output
# shown in the document. The document describes the format of its blocks in its
# last section. One warm shell serves all examples, as in daily use. The name
# of the last test puts it with the other tests of the resident runtime (W).

typeset -g K_DOC=$T_REPO/docs/COOKBOOK.md
typeset -g K_DATA=$T_REPO/test/fixtures/cookbook
# Change this number when you add or remove an example. It is here so that a
# slip in the format of the document cannot drop one unnoticed.
typeset -gi K_COUNT=42

# Read a document. Status 1 and K_ERROR if its format is wrong.
#   k_line, k_out, k_exit, k_title  the examples
#   k_input                         file and excerpt, alternating
#   k_standin                       command -> file
typeset -ga k_line k_out k_exit k_title k_input
typeset -gA k_standin
typeset -g K_ERROR
_k_parse() {  # file
  k_line=() k_out=() k_exit=() k_title=() k_input=() k_standin=() K_ERROR=
  local row kind= body= title= file cmd
  local -a info
  local -i nr=0 numbered=0
  while IFS= read -r row; do
    (( ++nr ))
    if [[ -n $kind && $row != '```' ]]; then
      body+=$row$'\n'
      continue
    fi
    case $kind in
      (example)
        [[ $body == *' |> '*$'\n' && $body != *$'\n'*$'\n' ]] ||
          { K_ERROR="line $nr: an example is one line with |>"; return 1 }
        k_line+=("${body%$'\n'}") k_title+=("$title") ;;
      (output)
        [[ -n $body ]] || { K_ERROR="line $nr: empty output"; return 1 }
        k_out+=("$body") ;;
      (input) k_input+=("$file" "$body") ;;
    esac
    if [[ -n $kind ]]; then kind= body=; continue; fi
    case $row in
      ('```'*)
        info=(${=row#'```'})
        if (( $#k_line > $#k_out )) && [[ $info[2] != output ]]; then
          K_ERROR="line $nr: no output after: $k_line[-1]"; return 1
        fi
        case "$info[2,-1]" in
          (example)
            [[ $info[1] == sh ]] || { K_ERROR="line $nr: an example is a sh block"; return 1 }
            kind=example ;;
          (output|output\ exit=<1-255>)
            (( $#k_line == $#k_out + 1 )) || { K_ERROR="line $nr: output without an example"; return 1 }
            kind=output k_exit+=(${${info[3]#exit=}:-0}) ;;
          (input\ [^/\ ]##) kind=input file=$info[3] ;;
          ('') [[ $info[1] == text ]] || { K_ERROR="line $nr: a $info[1] block needs a role"; return 1 }
            kind=other ;;
          (*) K_ERROR="line $nr: unknown block: $row"; return 1 ;;
        esac ;;
      ('### '<->'. '*)
        (( $#k_line == $#k_out )) || { K_ERROR="line $nr: no output after: $k_line[-1]"; return 1 }
        (( $#k_line == numbered )) || { K_ERROR="line $nr: not one example in: $title"; return 1 }
        title=${row#'### '}
        [[ $title == $(( ++numbered )).* ]] || { K_ERROR="line $nr: wrong number: $title"; return 1 }
        ;;
      ('| `'*'` | ['*'](../test/fixtures/cookbook/'*') |')
        file=${row##*/} cmd=${row#'| `'}
        cmd=${cmd%%'` |'*}
        k_standin[$cmd]=${file%') |'} ;;
    esac
  done < $1
  [[ -z $kind ]] || { K_ERROR="a block is not closed"; return 1 }
  (( $#k_line == $#k_out )) || K_ERROR="no output after: $k_line[-1]"
  (( $#k_line == numbered )) || K_ERROR="$#k_line examples under $numbered numbered headings"
  [[ -z $K_ERROR ]]
}

_k_read() { _k_parse $K_DOC || t_fail "docs/COOKBOOK.md: $K_ERROR" }

test_K01_cookbook_format() {
  _k_read
  t_eq $#k_line $K_COUNT "number of examples (K_COUNT in cookbook.test.zsh)"
  local file text cmd
  local -a users
  for file text in "${(@)k_input}"; do
    [[ -f $K_DATA/$file ]] || t_fail "no such input file: $file"
    [[ $'\n'"$(<$K_DATA/$file)"$'\n' == *$'\n'"$text"* ]] || t_fail "not an excerpt of $file:"$'\n'"$text"
  done
  for cmd file in "${(@kv)k_standin}"; do
    [[ -f $K_DATA/$file ]] || t_fail "no such file for $cmd: $file"
    users=(${(M)k_line:#$cmd *})
    (( $#users )) || t_fail "no example uses: $cmd"
  done
}

# The reader must notice what would drop or weaken an example.
test_K02_cookbook_format_errors() {
  t_tmp
  local ex=$'### 1. A\n```sh example\na |> b\n```\n' out=$'```text output\nx\n```\n'
  local bar='|>' fence=$'```\n' two=$'a\na '
  local -a cases=(
    "$ex" 'no output'
    "$ex$ex$out" 'no output'
    "$ex"$'```text output\n```\n' 'empty output'
    "$out" 'output without an example'
    "${ex/ example/}$out" 'needs a role'
    "${ex/ example/ exmaple}$out" 'unknown block'
    "${ex/$bar/|}$out" 'one line with |>'
    "${ex/a $bar/$two$bar}$out" 'one line with |>'
    "$ex$out"$'### 2. B\n' '1 examples under 2'
    "${ex/1. A/2. A}$out" 'wrong number'
    "$ex${out%$fence}" 'not closed'
  )
  local doc msg
  for doc msg in "${(@)cases}"; do
    print -rn -- "$doc" > $T/doc
    _k_parse $T/doc && t_fail "accepted: $doc"
    [[ $K_ERROR == *$msg* ]] || t_fail "expected '$msg', got '$K_ERROR' for: $doc"
  done
  print -rn -- "$ex$out" > $T/doc
  _k_parse $T/doc || t_fail "$K_ERROR"
  t_eq "$k_line|$k_out|$k_exit" $'a |> b|x\n|0' "a correct document"
}

# The example under "Try it" in the README, as typed and as it goes to the history,
# is the one that test_A14_real_readme_frequencies (e2e.test.zsh) runs. The line is
# taken from the body of that test, so that there is no second copy of it.
test_A14_readme_shows_the_tested_example() {
  local -a lines=(${(M)${(f)"$(functions test_A14_real_readme_frequencies)"}:#[[:space:]]#t_run *})
  t_eq $#lines 1 "lines that the end-to-end test runs"
  local line=${(Q)${(z)lines[1]}[2]} readme="$(<$T_REPO/README.md)"
  local producer=${line%%' |> '*} expression=${line#*' |> '}
  [[ -n $producer && $expression != $line ]] || t_fail "no example in: $line"
  local text
  for text in "Type \`$producer\`, press §, type \`$expression\`" \
              $'\n'"$producer | expipe '|>' '$expression'"$'\n'; do
    [[ $readme == *"$text"* ]] || t_fail "not in README.md: ${text//$'\n'/}"
  done
}

# A small repository in the current directory: fixed authors, dates and texts.
_k_commit() {  # author date message
  local mail=${(L)1%% *}@example.com
  git add -A . &&
    GIT_AUTHOR_NAME=$1 GIT_AUTHOR_EMAIL=$mail GIT_AUTHOR_DATE="$2T12:00:00+0000" \
    GIT_COMMITTER_NAME=$1 GIT_COMMITTER_EMAIL=$mail GIT_COMMITTER_DATE="$2T12:00:00+0000" \
    git commit -q -m "$3" || t_fail "git commit"
}
_k_repository() {
  local -x HOME=$T/home GIT_CONFIG_NOSYSTEM=1
  unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE
  git -c init.defaultBranch=main init -q . || t_fail "git init"
  print '*.log\n*.txt\n*.csv\n*.json\n*.ndjson' > .git/info/exclude     # the other data
  mkdir docs src
  print -l '# Shop' '' 'A demo.' > README.md
  print -l 'all: shop' > Makefile
  _k_commit 'Ada Example' 2026-09-03 'Start the project'
  print -l 'int total;' 'int count;' > src/cart.c
  _k_commit 'Ada Example' 2026-09-17 'Add the cart'
  print -l 'int order;' 'int state;' 'int paid;' > src/order.c
  _k_commit 'Ben Example' 2026-10-02 'Add orders'
  print -l '# Guide' '' 'Run make.' 'Then run shop.' > docs/guide.md
  _k_commit 'Cleo Example' 2026-10-05 'Write a guide'
  print 'int discount;' >> src/cart.c
  _k_commit 'Ben Example' 2026-10-20 'Support discounts'
  print 'int refund;' >> src/order.c; print 'int tax;' >> src/cart.c
  _k_commit 'Ada Example' 2026-11-04 'Add refunds and taxes'
}

# A session that prints a mark right before each command runs, so that the output
# can be told from the redrawn line, however the editor drew it -> REPLY.
_k_session() {
  _w_session -a '_k_mark() { print -rn -- "<<OUTPUT>>" }; preexec_functions+=(_k_mark)'
}
_k_output() {
  _t_drain 0
  REPLY=${${T_OUT##*'<<OUTPUT>>'}%%$'\e[1m\e[7m'*}
  REPLY=${REPLY//$'\r'/}
}

test_W_cookbook_real_examples() {
  _k_read
  t_tmp
  (( ${+commands[git]} )) || t_skip "git not on PATH"
  cp $K_DATA/* $T/work/ || t_fail "cannot copy the data"
  ( cd $T/work && _k_repository ) || exit 1

  # The commands of the document that need a cluster, an account or a network
  # are played by scripts. Any other arguments are an error.
  local cmd prog
  for prog in ${(u)${(k)k_standin}%% *}; do
    {
      print -r -- '#!/bin/sh'
      print -r -- 'case "${0##*/}${*:+ $*}" in'
      for cmd in ${(M)${(k)k_standin}:#$prog(| *)}; do
        print -r -- "  ${(qq)cmd}) exec cat ${(qq)K_DATA}/${(qq)k_standin[$cmd]} ;;"
      done
      print -r -- '  *) echo "no stand-in for: ${0##*/} $*" >&2; exit 99 ;;'
      print -r -- 'esac'
    } > $T/bin/$prog
    chmod +x $T/bin/$prog
  done

  _k_session
  local -i i bad=0
  local out st
  for (( i = 1; i <= $#k_line; ++i )); do
    _t_drain 1; T_OUT=
    t_run "$k_line[i]"
    _k_output; out=$REPLY
    t_last_status; st=$REPLY
    if [[ $out != "$k_out[i]" || $st != $k_exit[i]\|(0 )#$k_exit[i] ]]; then
      (( ++bad ))
      t_log "example $k_title[i]"
      t_log "  typed:    $k_line[i]"
      t_log "  expected: ${(qqqq)k_out[i]} exit $k_exit[i]"
      t_log "  actual:   ${(qqqq)out} statuses $st"
    fi
  done
  (( bad == 0 )) || { t_log "FAIL: $bad of $#k_line examples"; exit 1 }
  _w_running "after the examples"
  t_eq ${W_INFO[requests]} $#k_line "every example went to the VM"
}
