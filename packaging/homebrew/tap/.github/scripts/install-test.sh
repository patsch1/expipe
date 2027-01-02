#!/bin/bash
# Installs expipe with `brew install patsch1/expipe/expipe`, checks the installed program,
# and removes it again. Meant for a machine that is thrown away afterwards (a CI runner, a
# container): it installs and removes packages with Homebrew.
#
# EXPECT_TAP_COMMIT, if set, is the commit that the tap fetched by Homebrew must have.
set -u
export HOMEBREW_NO_ANALYTICS=1 HOMEBREW_NO_ENV_HINTS=1 HOMEBREW_NO_INSTALL_CLEANUP=1
here=$(cd "$(dirname "$0")" && pwd)
formula=patsch1/expipe/expipe
passed=0 failed=0
step() { printf '\n===== %s\n' "$*"; }
check() { # check NAME COMMAND...
  local name=$1; shift
  if "$@"; then printf 'ok   %s\n' "$name"; passed=$((passed + 1))
  else printf 'FAIL %s\n' "$name"; failed=$((failed + 1)); fi
}
same() { # same EXPECTED ACTUAL
  [ "$1" = "$2" ] || { printf '     expected: %s\n     got:      %s\n' "$1" "$2"; return 1; }
}
# A check must not pass because something did not run at all. So a status is looked at before
# it gets lost in $(...) or behind a `!`, and what brew says about its places is not empty.
ask() { # ask BREW-ARGUMENT...
  local answer
  answer=$(brew "$@") && [ -n "$answer" ] || { echo "FAIL brew $*" >&2; return 1; }
  printf '%s\n' "$answer"
}

step "environment"
uname -sm
if command -v sw_vers >/dev/null; then sw_vers -productVersion; else . /etc/os-release && echo "$PRETTY_NAME"; fi
brew --version | head -n 1
# The terminal part below is driven by a Python script.
python3 --version || { echo "FAIL python3 is needed"; exit 1; }

step "brew install $formula"
brew install "$formula" || { echo "FAIL brew install"; exit 1; }
tap=$(ask --repository patsch1/expipe) || exit 1
prefix=$(ask --prefix) || exit 1
keg=$(ask --prefix expipe) || exit 1
echo "tap: $(git -C "$tap" remote get-url origin 2>/dev/null || echo 'no remote') at $(git -C "$tap" rev-parse HEAD)"
if [ -n "${EXPECT_TAP_COMMIT:-}" ]; then
  check "the tap that Homebrew fetched is at the commit under test" same "$EXPECT_TAP_COMMIT" "$(git -C "$tap" rev-parse HEAD)"
else
  echo "the commit of the tap is not checked: EXPECT_TAP_COMMIT is not set"
fi
# The plugin is for Zsh. macOS has one; on Linux the formula test needs Homebrew's.
command -v zsh >/dev/null || brew install zsh || { echo "FAIL brew install zsh"; exit 1; }

step "brew test, style, audit"
check "brew test" brew test "$formula"
check "brew style" brew style "$formula"
check "brew audit --strict" brew audit --strict "$formula"

step "installed files"
native() { [ -f "$1" ] && [ -x "$1" ] && [ ! -L "$1" ]; }
version=$(ask list --versions expipe) || exit 1
version=$(printf '%s\n' "$version" | awk '{print $2}' | sed 's/_[0-9]*$//')
echo "formula version: $version"
# The checks below call `expipe`, as a user does.
installed() {
  local found
  found=$(command -v expipe)
  same "$prefix/bin/expipe" "$found" && [ "$found" -ef "$keg/bin/expipe" ]
}
version_is() { # version_is VERSION
  local got status
  got=$(expipe --version)
  status=$?
  same "expipe $1" "$got" && same "exit status 0" "exit status $status"
}
check "the expipe on PATH is the installed one" installed
check "expipe --version is the version of the formula" version_is "$version"
check "the license is installed" test -s "$prefix/share/expipe/LICENSE"
check "the plugin is installed" test -s "$prefix/share/expipe/expipe.plugin.zsh"
check "the native client is installed, not the fallback script" native "$keg/bin/expipe"

step "CLI"
gives() { # gives EXPECTED INPUT EXPRESSION
  local got status
  got=$(printf "$2" | expipe "$3")
  status=$?
  same "$1" "$got" && same "exit status 0" "exit status $status"
}
fails() { # fails STATUS MESSAGE EXPRESSION
  local got status
  got=$(printf x | expipe "$3" 2>&1)
  status=$?
  same "$2" "$got" && same "exit status $1" "exit status $status"
}
check "a string" gives "HELLO" 'hello' 'String.upcase()'
check "several stages" gives '["db", "web"]' 'web\ndb\nweb\n' 'lines() |> Enum.frequencies() |> Map.keys() |> Enum.sort()'
check "JSON" gives "6" '{"a":[1,2,3]}' 'json() |> Map.fetch!("a") |> Enum.sum()'
check "a failing expression gives status 1 and its message" fails 1 'expipe: ** (RuntimeError) no' 'then(fn _ -> raise("no") end)'

step "plugin in a fresh interactive Zsh, with typed keys (pseudo-terminal)"
# The home of that shell is a new directory, and the socket of its runtime is in it. The
# runtime has the path of the socket in its arguments, which tells it from every other
# runtime and from other Erlang programs.
home= socket= runtime= process=
runtimes() { # the processes with a path below $home in their arguments; fails if ps does
  local list pid arguments complete=
  list=$(ps -A -ww -o pid= -o args=) || return 1
  while read -r pid arguments; do
    [ "$pid" != $$ ] || complete=1
    case " $arguments" in *" $home/"*) echo "$pid" ;; esac
  done <<< "$list"
  # A list without this script is not the list of all processes.
  [ -n "$complete" ]
}
cleanup() {
  local pid
  [ -n "$home" ] || return
  for pid in $(runtimes); do kill -KILL "$pid"; done
  rm -rf "$home"
}
trap cleanup EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM
# A call waits 5 seconds for the start of the runtime and then does without it, which is no
# defect on a slow machine, but would change the number of calls below.
export EXPIPE_START_TIMEOUT="${EXPIPE_START_TIMEOUT:-30}"
home=$(mktemp -d "${TMPDIR:-/tmp}/expipe.XXXXXX") || { echo "FAIL mktemp"; exit 1; }
out=$(python3 "$here/pty-session.py" "$home" "source $prefix/share/expipe/expipe.plugin.zsh" \
  "printf 'a b c' § String.split() § length()" \
  "printf 'x\\ny\\nx\\n' |> lines() |> Enum.frequencies()" \
  "printf '{\"n\":[1,2,3]}' § json() § Map.fetch!(\"n\") § Enum.sum()" \
  "expipe-zsh status | tail -n 2" \
  "p=\$(expipe --runtime status | sed -n 's/^os_pid=//p'); ps -ww -o args= -p \$p | grep -F \" \$EXPIPE_SOCKET \" | grep -q Expipe.Runtime && echo runtime-process-\$p" \
  "exit")
typed=$?
while IFS= read -r line; do
  case $line in
    'session: '*) socket=${line#session: } ;;
    'runtime: '*) runtime=$runtime${runtime:+, }$line ;;
  esac
done <<< "$out"
pattern='^runtime: running, process ([0-9]+), '
[[ $runtime =~ $pattern ]] && process=${BASH_REMATCH[1]}
completed() {
  [ "$typed" -eq 0 ] || { echo "     pty-session.py: exit status $typed"; return 1; }
}
served() { # served CALLS
  same "runtime: running, process ${process:-N}, $1 calls" "$runtime"
}
has() { case $out in *"$1"*) return 0 ;; esac; return 1; }
before=$failed
check "every typed line succeeded and came to its next prompt, and exit ended the shell" completed
check "the § key inserts the pipe operator" has "printf 'a b c' |> "
check "two stages typed with § give 3" has $'\n3\n'
check "the typed |> line gives the frequencies" has $'\n%{"x" => 2, "y" => 1}\n'
check "JSON through three stages gives 6" has $'\n6\n'
check "the resident runtime served exactly the three calls" served 3
# The typed line names no number, so the text below is not the echo of the keys.
check "the runtime is a process of its own while the shell runs" has $'\n'"runtime-process-${process:-N}"$'\n'
sleep 8
ended() {
  local left
  case $socket in
    "$home"/*) ;;
    *) echo "     the socket is not in the home of the shell: ${socket:-not known}"; return 1 ;;
  esac
  left=$(runtimes) || { echo "     the list of processes could not be read"; return 1; }
  [ -z "$left" ] || { echo "     still running:" $left; return 1; }
}
check "no runtime of that shell is left after it has ended" ended
# All of it if something is wrong. It shows no more than the lines above and their output.
if [ "$failed" -eq "$before" ]; then printf '%s\n' "$out" | tail -n 20
else printf '\n--- what the terminal showed\n%s\n---\n' "$out"; fi

step "uninstall"
check "brew uninstall" brew uninstall expipe
check "brew untap" brew untap patsch1/expipe
gone() { # gone PATH...
  local path left=0
  for path; do
    if [ -e "$path" ] || [ -L "$path" ]; then echo "     left: $path"; left=1; fi
  done
  return $left
}
check "nothing of expipe is left" gone "$prefix/bin/expipe" "$prefix/share/expipe" "$prefix/Cellar/expipe" "$prefix/opt/expipe"

step "result: $passed passed, $failed failed"
[ "$failed" -eq 0 ]
