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

step "environment"
uname -sm
if command -v sw_vers >/dev/null; then sw_vers -productVersion; else . /etc/os-release && echo "$PRETTY_NAME"; fi
brew --version | head -n 1
# The terminal part below is driven by a Python script.
python3 --version || { echo "FAIL python3 is needed"; exit 1; }

step "brew install $formula"
brew install "$formula" || { echo "FAIL brew install"; exit 1; }
tap=$(brew --repository patsch1/expipe)
echo "tap: $(git -C "$tap" remote get-url origin 2>/dev/null || echo 'no remote') at $(git -C "$tap" rev-parse HEAD)"
if [ -n "${EXPECT_TAP_COMMIT:-}" ]; then
  check "the tap that Homebrew fetched is at the commit under test" same "$EXPECT_TAP_COMMIT" "$(git -C "$tap" rev-parse HEAD)"
fi
# The plugin is for Zsh. macOS has one; on Linux the formula test needs Homebrew's.
command -v zsh >/dev/null || brew install zsh || { echo "FAIL brew install zsh"; exit 1; }

step "brew test, style, audit"
check "brew test" brew test "$formula"
check "brew style" brew style "$formula"
check "brew audit --strict" brew audit --strict "$formula"

step "installed files"
prefix=$(brew --prefix)
version=$(brew list --versions expipe | awk '{print $2}' | sed 's/_[0-9]*$//')
echo "formula version: $version"
check "expipe --version is the version of the formula" same "expipe $version" "$(expipe --version)"
check "the license is installed" test -s "$prefix/share/expipe/LICENSE"
check "the plugin is installed" test -s "$prefix/share/expipe/expipe.plugin.zsh"
check "the native client is installed, not the fallback script" test ! -L "$(brew --prefix expipe)/bin/expipe"

step "CLI"
check "a string" same "HELLO" "$(printf 'hello' | expipe 'String.upcase()')"
check "several stages" same '["db", "web"]' "$(printf 'web\ndb\nweb\n' | expipe 'lines() |> Enum.frequencies() |> Map.keys() |> Enum.sort()')"
check "JSON" same "6" "$(printf '{"a":[1,2,3]}' | expipe 'json() |> Map.fetch!("a") |> Enum.sum()')"
check "a failing expression gives a non-zero status" bash -c '! printf x | expipe "raise \"no\"" >/dev/null 2>&1'

step "plugin in a fresh interactive Zsh, with typed keys (pseudo-terminal)"
out=$(python3 "$here/pty-session.py" "source $prefix/share/expipe/expipe.plugin.zsh" \
  "printf 'a b c' § String.split() § length()" \
  "printf 'x\\ny\\nx\\n' |> lines() |> Enum.frequencies()" \
  "printf '{\"n\":[1,2,3]}' § json() § Map.fetch!(\"n\") § Enum.sum()" \
  "expipe-zsh status | tail -n 1" \
  "pgrep -f 'beam.*[E]xpipe' >/dev/null && echo runtime-seen-\$((40+2))" \
  "exit")
printf '%s\n' "$out" | tail -n 20
has() { case $out in *"$1"*) return 0 ;; esac; return 1; }
check "the § key inserts the pipe operator" has "printf 'a b c' |> "
check "two stages typed with § give 3" has $'\n3\n'
check "the typed |> line gives the frequencies" has '%{"x" => 2, "y" => 1}'
check "JSON through three stages gives 6" has $'\n6\n'
check "the resident runtime served the calls" has 'runtime: running'
# The typed line prints 42 only as a result, so the text below is not the echo of the keys.
check "the runtime is a process of its own while the shell runs" has 'runtime-seen-42'
sleep 8
no_runtime() { ! pgrep -f 'beam.*[E]xpipe' >/dev/null; }
check "no runtime is left after the shell has ended" no_runtime

step "uninstall"
check "brew uninstall" brew uninstall expipe
check "brew untap" brew untap patsch1/expipe
check "nothing of expipe is left" bash -c "! ls -d '$prefix/bin/expipe' '$prefix/share/expipe' '$prefix/Cellar/expipe' '$prefix/opt/expipe' 2>/dev/null | grep -q ."

step "result: $passed passed, $failed failed"
[ "$failed" -eq 0 ]
