# The examples of README.md, typed and pasted at the prompt of a real interactive
# Zsh, and the script example in a plain `sh`. What appears must be the output shown
# in the document. This is the lightweight sibling of cookbook.test.zsh, which also
# has the helpers with the prefix _k_. One warm shell serves all examples.
#
# The second word after ``` in the README says what a block is; GitHub does not show it:
#   example         one line for the prompt, followed by its output
#   recall          text added to the previous line after Up, followed by the output
#   script          lines for a shell script, followed by the output
#   output          the exact output of the block before
#   input FILE      an excerpt of docs/demo/FILE
#   session         lines that begin with `$ ` are typed, the others are the output
#
# The example of the quick start is in its sentences: what to type, and "The result is".

typeset -g R_DOC=$T_REPO/README.md
typeset -g R_DATA=$T_REPO/docs/demo
# Change these numbers when you add or remove an example or a line of the session.
# They are here so that a slip in the format cannot drop one unnoticed.
typeset -gA R_COUNT=(example 4 recall 1 script 1 session 3 quick 1)

# Commands of the examples that need a cluster -> data of the cookbook.
typeset -gA R_STANDIN=(
  'kubectl get pods -A -o json' pods.json
)

# Read a document. Status 1 and R_ERROR if its format is wrong.
#   r_kind, r_text, r_out  the examples; r_input: file and excerpt, alternating
typeset -ga r_kind r_text r_out r_input
typeset -g R_ERROR
_r_parse() {  # file
  r_kind=() r_text=() r_out=() r_input=() R_ERROR=
  local row kind= body= file= line
  local -a info
  local -i nr=0
  while IFS= read -r row; do
    (( ++nr ))
    if [[ -n $kind && $row != '```' ]]; then body+=$row$'\n'; continue; fi
    case $kind in
      (example|recall)
        [[ $body == *' |> '* && $body != *$'\n'*$'\n' ]] ||
          { R_ERROR="line $nr: an example is one line with |>"; return 1 }
        r_kind+=($kind) r_text+=("${body%$'\n'}") ;;
      (script)
        [[ $body == *'| expipe '* && $body != *' |> '*'| expipe '* ]] ||
          { R_ERROR="line $nr: a script uses the command expipe"; return 1 }
        r_kind+=(script) r_text+=("$body") ;;
      (output)
        [[ -n $body ]] || { R_ERROR="line $nr: empty output"; return 1 }
        r_out+=("$body") ;;
      (input) r_input+=("$file" "$body") ;;
      (session)
        [[ $body == '$ '* ]] || { R_ERROR="line $nr: a session begins with \$"; return 1 }
        for line in "${(@f)${body%$'\n'}}"; do
          if [[ $line == '$ '* ]]; then
            r_kind+=(session) r_text+=("${line#??}") r_out+=("")
          else
            r_out[-1]+=$line$'\n'
          fi
        done ;;
      (other)
        [[ $body != *' |> '* || $body == *"| expipe '|>' "* ]] ||
          { R_ERROR="line $nr: an example without a role"; return 1 } ;;
    esac
    if [[ -n $kind ]]; then kind= body=; continue; fi
    [[ $row == [[:space:]]#'```'* ]] || continue
    # An indented block, as in a numbered list, holds no example.
    if [[ $row != '```'* ]]; then
      while IFS= read -r row; do
        (( ++nr ))
        [[ $row != *' |> '* ]] || { R_ERROR="line $nr: an example in an indented block"; return 1 }
        [[ $row != [[:space:]]#'```' ]] || continue 2
      done
      R_ERROR="a block is not closed"; return 1
    fi
    info=(${=row#'```'})
    if (( $#r_kind > $#r_out )) && [[ $info[2] != output ]]; then
      R_ERROR="line $nr: no output after: $r_text[-1]"; return 1
    fi
    case "$info[2,-1]" in
      (example|recall|script|session) kind=$info[2] ;;
      (output)
        (( $#r_kind == $#r_out + 1 )) || { R_ERROR="line $nr: output without an example"; return 1 }
        kind=output ;;
      (input\ [^/\ ]##) kind=input file=$info[3] ;;
      ('') kind=other ;;
      (*) R_ERROR="line $nr: unknown block: $row"; return 1 ;;
    esac
  done < $1
  [[ -z $kind ]] || { R_ERROR="a block is not closed"; return 1 }
  (( $#r_kind == $#r_out )) || { R_ERROR="no output after: $r_text[-1]"; return 1 }
}
_r_read() {
  _r_parse $R_DOC || t_fail "README.md: $R_ERROR"
  _r_quick "$(<$R_DOC)" || t_fail "README.md: no example in the quick start"
}
_r_quick() {  # text
  local -a match mbegin mend
  [[ "${(j: :)${=1}}" == (#b)*' Type `'([^\`]##)'`, press §, type `'([^\`]##)'` and press Enter.'*' The result is `'([^\`]##)'`.'* ]] ||
    return 1
  r_kind+=(quick) r_text+=("$match[1] |> $match[2]") r_out+=("$match[3]"$'\n')
}

test_A14_readme_format() {
  _r_read
  local kind file text
  local -a users
  for kind in ${(k)R_COUNT}; do
    t_eq ${#${(M)r_kind:#$kind}} $R_COUNT[$kind] "number of $kind blocks (R_COUNT in readme.test.zsh)"
  done
  (( $#r_input )) || t_fail "no input file is shown"
  for file text in "${(@)r_input}"; do
    [[ -f $R_DATA/$file ]] || t_fail "no such input file: $file"
    [[ $'\n'"$(<$R_DATA/$file)"$'\n' == *$'\n'"$text"* ]] || t_fail "not an excerpt of $file:"$'\n'"$text"
  done
  for text in ${(k)R_STANDIN}; do
    users=(${(M)r_text:#$text *})
    (( $#users )) || t_fail "no example uses: $text"
  done
}

# The reader must notice what would drop or weaken an example.
test_A14_readme_format_errors() {
  t_tmp
  local ex=$'```sh example\na |> b\n```\n' out=$'```text output\nx\n```\n' fence=$'```\n'
  local two=$'a\na '
  local -a cases=(
    "$ex" 'no output'
    "$ex$ex$out" 'no output'
    "$ex"$'```text output\n```\n' 'empty output'
    "$out" 'output without an example'
    "${ex/ example/}$out" 'without a role'
    "${ex/ example/ exmaple}$out" 'unknown block'
    "${ex/|>/|}$out" 'one line with |>'
    "${ex/a |/$two|}$out" 'one line with |>'
    $'```sh script\na |> b\n```\n'"$out" 'uses the command expipe'
    $'   ```sh\n   a |> b\n   ```\n' 'indented block'
    $'```text session\nx\n```\n' 'begins with $'
    "$ex${out%$fence}" 'not closed'
  )
  local doc msg
  for doc msg in "${(@)cases}"; do
    print -rn -- "$doc" > $T/doc
    _r_parse $T/doc && t_fail "accepted: $doc"
    [[ $R_ERROR == *$msg* ]] || t_fail "expected '$msg', got '$R_ERROR' for: $doc"
  done
  print -rn -- "$ex$out"$'```text session\n$ c\n1\n2\n$ d\n3\n```\n' > $T/doc
  _r_parse $T/doc || t_fail "$R_ERROR"
  t_eq "${(j:/:)r_kind} ${(j:/:)r_text} ${(j:/:)r_out}" \
    $'example/session/session a |> b/c/d x\n/1\n2\n/3\n' "a correct document"
}

test_W_readme_real_examples() {
  _r_read
  t_tmp
  local file cmd
  for file in ${(M)$(print -r -- $R_DATA/*):#*.(log|json)}; do
    cp $file $T/work/ || t_fail "cannot copy the data"
  done
  # Any other arguments are an error.
  for cmd file in "${(@kv)R_STANDIN}"; do
    print -rl -- '#!/bin/sh' \
      "[ \"\${0##*/} \$*\" = ${(qq)cmd} ] || { echo \"no stand-in for: \$0 \$*\" >&2; exit 99; }" \
      "exec cat ${(qq)K_DATA}/$file" > $T/bin/${cmd%% *}
    chmod +x $T/bin/${cmd%% *}
  done

  _k_session
  local -i i bad=0 calls=0
  local how out line= previous= st
  for (( i = 1; i <= $#r_kind; ++i )); do
    if [[ $r_kind[i] == script ]]; then
      _w_path
      out=$(cd $T/work && HOME=$T/home PATH=$REPLY sh -c "$r_text[i]" 2>&1; print -n x)
      _r_compare script "${out%x}" '0|0'
      # Without expipe the script must stop instead of reporting a wrong number.
      out=$(cd $T/work && PATH=/usr/bin:/bin sh -c "$r_text[i]" 2>/dev/null)
      t_eq "$?|$out" '1|' "the script without expipe on PATH"
      continue
    fi
    previous=$line line=$r_text[i]
    [[ $r_kind[i] != recall ]] || line=$previous$r_text[i]
    # A line that is copied often brings its newline along. A paste runs nothing.
    for how in typed pasted; do
      _t_drain 1; T_OUT=
      if [[ $r_kind[i] == recall ]]; then
        # The line in the history is the one that the example before has run.
        [[ $how == typed ]] || { t_run "$previous"; (( ++calls )); _t_drain 1; T_OUT= }
        t_type $'\e[A'; t_expect_buffer "$previous"
        if [[ $how == typed ]]; then t_type "$r_text[i]"; else t_type $'\e[200~'"$r_text[i]"$'\e[201~'; fi
        t_expect_buffer "$line"
        t_run ''
      elif [[ $how == typed ]]; then
        t_run "$line"
      else
        _t_paste "$line"$'\n'
        t_run ''
      fi
      _k_output; out=$REPLY
      t_last_status; st=$REPLY
      _r_compare $how "$out" "$st"
      [[ $line != *' |> '* ]] || (( ++calls ))
    done
  done
  (( bad == 0 )) || { t_log "FAIL: $bad runs of examples"; exit 1 }
  _w_running "after the examples"
  t_eq ${W_INFO[requests]} $calls "every |> line went to the VM"
}
_r_compare() {  # how output statuses
  [[ $2 == "$r_out[i]" && $3 == 0\|0(\ 0)# ]] && return
  (( ++bad ))
  t_log "README example, $1: $r_text[i]"
  t_log "  expected: ${(qqqq)r_out[i]}"
  t_log "  actual:   ${(qqqq)2} statuses $3"
}
