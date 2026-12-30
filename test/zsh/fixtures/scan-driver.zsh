# Child side of the scanner table test: scan-driver.zsh PLUGIN TABLE
# Runs in `zsh -f -i -c` so that the plugin loads; prints mismatches and
# exits non-zero if there are any.
emulate -L zsh
setopt extendedglob
source $2 || exit 99
local exp mode input line m off got want_off
local -i bad=0 n=0
local -a _expipe_on modes
while IFS= read -r line; do
  exp=${line%% *}; line=${line#* }; line=${line## #}
  mode=${line%% *}; input=${line#* }; input=${input## #}
  input=${input//<TAB>/$'\t'}
  input=${input//<NL>/$'\n'}
  want_off=0
  if [[ $input == *⟪\|\>⟫* ]]; then
    want_off=$(( ${#${input%%⟪*}} + 1 ))
    input=${input/⟪\|\>⟫/|>}
  fi
  case $mode in (both) modes=(off on) ;; (*) modes=($mode) ;; esac
  for m in $modes; do
    (( n++ ))
    _expipe_on=(); [[ $m == on ]] && _expipe_on=(interactivecomments)
    _expipe_scan "$input"
    got=$REPLY off=$_expipe_off; [[ $got == none ]] && off=0
    if [[ $got != $exp || $off != $want_off ]]; then
      (( bad++ ))
      print -r -- "# comments $m: ${(qqqq)input}: expected $exp@$want_off, got $got@$off ($_expipe_msg)"
    fi
  done
done < $3
print -r -- "# $n scanner cases, $bad mismatches"
exit $(( bad > 0 || n == 0 ))
