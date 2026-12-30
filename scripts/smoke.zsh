#!/usr/bin/env zsh
# Clean-session smoke test: install expipe into a temporary prefix, start a
# real interactive `zsh -f` in a pseudo-terminal with a temporary HOME and
# no startup files, and type a short session. Prints a transcript with
# terminal escape sequences removed and the temporary directory shown as
# $SMOKE and its runtime directory as $RUN. Nothing else is touched.
#
#   zsh scripts/smoke.zsh            (run `make build` first)
#
# EXPIPE_TEST_ZSH is the zsh to start (default: zsh on PATH).
# Exit status 0 when every expected output appeared.

emulate -R zsh
setopt extendedglob
zmodload zsh/zpty zsh/zselect zsh/datetime || exit 1

repo=${0:A:h:h}
zsh_=${EXPIPE_TEST_ZSH:-${commands[zsh]:-zsh}}
tmp=$(mktemp -d "${TMPDIR:-/tmp}/expipe-smoke.XXXXXX") || exit 1
tmp=${tmp:A}
# Of its own, because the address of a socket is limited to about 100 bytes.
run_=$(mktemp -d /tmp/xs.XXXXXX) || exit 1
trap 'zpty -d smoke 2>/dev/null; rm -rf $tmp $run_' EXIT INT TERM
mkdir -p $tmp/home $tmp/work

make -s -C $repo install PREFIX=$tmp/prefix > $tmp/install.log 2>&1 ||
  { cat $tmp/install.log; exit 1 }

(( ${+commands[elixir]} )) || { print -u2 "smoke: elixir not on PATH"; exit 127 }
path_=$tmp/prefix/bin:${commands[elixir]:h}
[[ -n ${commands[erl]} ]] && path_+=:${commands[erl]:h}
path_+=:/usr/bin:/bin

locale_=C.UTF-8
LC_ALL=$locale_ locale charmap 2>/dev/null | grep -qi 'utf-*8' || locale_=en_US.UTF-8

out=
drain() {
  local chunk
  zselect -t ${1:-0} -r $fd || return 0
  while zpty -rt smoke chunk; do out+=$chunk; done
  return 0
}
screen() {
  local s=$out
  s=${s//$'\e'\[[0-9;?>=]#[a-zA-Z@]/}
  s=${s//$'\e'\][^$'\a']#$'\a'/}
  s=${s//$'\e'[()][A-Z0-9]/}
  s=${s//$'\e'[=>]/}
  s=${s//$'\r'/}
  s=${s//\%[ ](#c20,)/}               # PROMPT_SP filler
  s=${s//$tmp/\$SMOKE}
  s=${s//$run_/\$RUN}
  s=${s//${commands[elixir]:h}/<elixir-dir>}
  REPLY=$s
}
# Minimal terminal model, enough for zle's output: printable characters,
# CR, LF, BS, CSI cursor movement (A B C D), erase (K J); everything else is
# dropped. Renders $1 into REPLY as the screen a user would see.
render() {
  local -a ch=("${(@s::)1}") L=('')
  local c seq line
  local -i i=1 n=${#ch} row=1 col=0 cols=120 k num
  while (( i <= n )); do
    c=${ch[i]}
    if [[ $c == $'\e' ]]; then
      if [[ ${ch[i+1]} == '[' ]]; then
        k=i+2
        while [[ ${ch[k]} == [0-9\;\?\>=] ]]; do (( k++ )); done
        seq=${(j::)ch[i+2,k-1]}
        num=${${seq//[^0-9;]/}%%;*}
        (( num < 1 )) && num=1
        case ${ch[k]} in
          (A) (( row = row > num ? row - num : 1 )) ;;
          (B) (( row += num )) ;;
          (C) (( col += num )) ;;
          (D) (( col = col > num ? col - num : 0 )) ;;
          (K) (( ${#L} >= row )) && L[row]=${L[row][1,col]} ;;
          (J) (( ${#L} >= row )) && { L[row]=${L[row][1,col]}; L=("${(@)L[1,row]}") } ;;
        esac
        (( i = k + 1 ))
      elif [[ ${ch[i+1]} == ']' ]]; then
        while (( i <= n )) && [[ ${ch[i]} != $'\a' ]]; do (( i++ )); done
        (( i++ ))
      elif [[ ${ch[i+1]} == [\(\)] ]]; then
        (( i += 3 ))
      else
        (( i += 2 ))
      fi
      continue
    fi
    case $c in
      ($'\r') col=0 ;;
      ($'\n') (( row++ )) ;;
      ($'\b') (( col > 0 )) && (( col-- )) ;;
      ([[:cntrl:]]) ;;
      (*)
        if (( col >= cols )); then (( row++ )); col=0; fi
        while (( ${#L} < row )); do L+=(''); done
        line=${L[row]}
        (( ${#line} < col )) && line=${(r:col:)line}
        L[row]="${line[1,col]}$c${line[col+2,-1]}"
        (( col++ )) ;;
    esac
    (( i++ ))
  done
  REPLY=${(F)${L%%[ ]#}}
  REPLY=${REPLY//$tmp/\$SMOKE}
  REPLY=${REPLY//$run_/\$RUN}
  REPLY=${REPLY//${commands[elixir]:h}/<elixir-dir>}
}
# Wait until the transcript contains $1 at least $2 times.
wait_for() {
  local -F deadline=$(( EPOCHREALTIME + 30 ))
  local -i n
  while :; do
    screen
    n=$(( (${#REPLY} - ${#${REPLY//"$1"/}}) / ${#1} ))
    (( n >= $2 )) && return 0
    (( EPOCHREALTIME > deadline )) && { print -u2 "smoke: timeout waiting for ${(qq)1}"; screen; print -r -- $REPLY; exit 1 }
    drain 5
  done
}
prompts=0
type_() { zpty -w -n smoke "$1"; drain 2 }
# Type a line and press Enter, then wait for the next prompt (and for zle to
# take over the terminal, so the first key is not echoed twice).
run() { type_ "$1"$'\r'; wait_for 'demo% ' $(( ++prompts )); settle 0.3 }
settle() { local -F end=$(( EPOCHREALTIME + ${1:-0.5} )); while (( EPOCHREALTIME < end )); do drain 5; done }

zpty -b smoke "cd ${(qq)tmp}/work && stty rows 40 cols 120 2>/dev/null; exec env -i PS1='demo%% ' SMOKE=${(qq)tmp} XDG_RUNTIME_DIR=$run_ HOME=${(qq)tmp}/home TERM=xterm LANG=$locale_ LC_ALL=$locale_ PATH=${(qq)path_} ${(qq)zsh_} -f -i" ||
  exit 1
fd=$REPLY
wait_for 'demo% ' $(( ++prompts )); settle 0.3

run "source \$SMOKE/prefix/share/expipe/expipe.plugin.zsh"
run "expipe-zsh status"
# The one-key workflow: type the producer, press §, type Elixir, Enter.
type_ "printf 'web\\ndb\\nweb\\n'"; type_ '§'; type_ 'lines() |> Enum.frequencies()'
run ''
# Up recalls the line as typed; extend it and run again.
type_ $'\e[A'; settle 0.3
recalled_raw=$out
type_ ' |> map_size()'
run ''
# The history itself holds the commands that ran.
run 'fc -ln -2'
# Replaying an entry without the line editor is safe.
run 'r printf'
run 'ls -A'
# An unsupported line is refused before anything runs.
type_ 'printf x && printf y |> String.upcase()'$'\r'; settle 1
dump_raw=$out
type_ $'\C-U'; settle 0.3
# Failure semantics: the producer's status stays visible in pipestatus.
run "false |> String.length()"
run 'print -r -- $pipestatus'
run "printf '{\"a\":1}' |> json() |> Map.keys()"
# All these calls went to one resident VM. It ends with the shell.
run "expipe-zsh status | tail -n 2"
vm=
[[ -h $tmp/prefix/bin/expipe ]] || vm=1     # else a build without the client
zpty -w -n smoke $'exit\r'
for i in {1..30}; do zpty -t smoke 2>/dev/null || break; drain 10 2>/dev/null; done
stopped=
for i in {1..100}; do
  left=($run_/expipe-*/*(ND)); (( $#left )) || { stopped=1; break }
  zselect -t 10
done

render $dump_raw
refused=$REPLY
render $recalled_raw
recalled=${${(f)REPLY}[-1]}
render $out
final=$REPLY
print -r -- "# zsh $($zsh_ --version | awk '{print $2}'), $(uname -sm), locale $locale_"
print -r -- "# install: make install PREFIX=\$SMOKE/prefix"
print -r -- "# session: env -i PS1='demo%% ' SMOKE=\$SMOKE XDG_RUNTIME_DIR=\$RUN HOME=\$SMOKE/home PATH=\$SMOKE/prefix/bin:<elixir>:/usr/bin:/bin zsh -f -i"
print -r -- $final
# zle shows the refusal below the line until the next redraw; Ctrl+U then
# cleared the line, so it is not part of the final screen.
print -r -- "# screen while the refused line was still in the editor (last 2 lines):"
print -rl -- "${(@)${(f)refused}[-2,-1]}"
print -r -- "# line recalled with Up:"
print -r -- $recalled
[[ -n $vm && -n $stopped ]] && print -r -- "# after exit: the resident runtime has stopped"

rc=0
check() { [[ $1 == *"$2"* ]] || { print -u2 "smoke: missing: $2"; rc=1 } }
check $final '%{"db" => 1, "web" => 2}'
check $final $'\n2\n'
typed='printf '\''web\ndb\nweb\n'\'' |> lines() |> Enum.frequencies()'
stored='printf '\''web\ndb\nweb\n'\'' | expipe '\''|>'\'' '\''lines() |> Enum.frequencies()'
check $recalled "demo% $typed"
check $final "$stored'"$'\n'"$stored |> map_size()'"$'\n'
check $final "demo% r printf"$'\n'"$stored |> map_size()'"$'\n2\n'
check $final $'demo% ls -A\ndemo% '
check $final $'\n1 0\n'
check $final $'\n["a"]\n'
check $final 'cli: $SMOKE/prefix/bin/expipe'
if [[ -n $vm ]]; then
  # Four |> lines and the replayed one.
  check $final 'session: $RUN/expipe-'
  [[ $final == *$'\nruntime: running, process '<->', 5 calls'* ]] ||
    { print -u2 "smoke: not all calls used the resident runtime"; rc=1 }
  [[ -n $stopped ]] || { print -u2 "smoke: the runtime did not stop with the shell"; rc=1 }
else
  check $final 'session: off (the CLI is a script, not the native client)'
fi
check $refused $'demo% printf x && printf y |> String.upcase()\nexpipe: lists, jobs, heredocs and compound commands are not supported'
(( rc == 0 )) && print -r -- "# smoke: all checks passed"
exit $rc
