#!/bin/sh
# Cold-start benchmark for the expipe CLI.
#
#   scripts/bench.sh [RUNS]          (default 30, minimum 20)
#
# Times real CLI invocations, each a fresh BEAM, for
#   empty   printf '' | expipe 'lines()'
#   A11     the API-response case from docs/ACCEPTANCE.md
#   large   expipe 'byte_size()' with 21 MB of text from a file
#   elixir  elixir -e ':ok'   (reference: VM boot without expipe)
# For each case the first call is reported separately; median and p95
# (nearest rank) are computed over the RUNS calls after it.
#
# Environment:
#   EXPIPE   CLI to measure (default: bin/expipe of this checkout, which
#            uses the prod build; run `make build` first)
#
# Requirements: POSIX sh and awk, plus zsh for its EPOCHREALTIME clock
# (zsh is already required by expipe; it gives the same microsecond clock
# on macOS and Linux, where `date +%N` is not portable).

set -eu

runs=${1:-30}
case $runs in
  ''|*[!0-9]*) echo "usage: scripts/bench.sh [RUNS]" >&2; exit 2 ;;
esac
if [ "$runs" -lt 20 ]; then
  echo "bench: RUNS must be at least 20" >&2
  exit 2
fi

root=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd -P)
cli=${EXPIPE:-$root/bin/expipe}
cli_label=${EXPIPE:-bin/expipe (this checkout, prod build)}
command -v zsh >/dev/null 2>&1 || { echo "bench: zsh not found" >&2; exit 127; }
command -v elixir >/dev/null 2>&1 || { echo "bench: elixir not found" >&2; exit 127; }
[ -x "$cli" ] || { echo "bench: CLI not executable: $cli" >&2; exit 127; }

# Measure the CLI as configured, not a test build.
unset EXPIPE_EBIN

work=$(mktemp -d "${TMPDIR:-/tmp}/expipe-bench.XXXXXX")
trap 'rm -rf "$work"' EXIT INT TERM
mkdir "$work/home"
cd "$work"
printf '%s\n' '{"items":[{"status":{"phase":"Running"}},{"status":{"phase":"Failed"}},{"status":{"phase":"Running"}}]}' > pods.json
: > empty
yes 'an invented line of forty characters or so' | head -c 21000000 > large
a11='json() |> get_in(["items"]) |> Enum.frequencies_by(& &1["status"]["phase"]) |> to_json()'

# Correctness check before timing.
out=$(HOME="$work/home" "$cli" -- 'lines()' < empty)
[ "$out" = "[]" ] || { echo "bench: unexpected output for empty input: $out" >&2; exit 1; }
out=$(HOME="$work/home" "$cli" -- "$a11" < pods.json)
case $out in
  '{"Running":2,"Failed":1}'|'{"Failed":1,"Running":2}') ;;
  *) echo "bench: unexpected A11 output: $out" >&2; exit 1 ;;
esac

out=$(HOME="$work/home" "$cli" -- 'byte_size()' < large)
[ "$out" = "21000000" ] || { echo "bench: unexpected size of the large input: $out" >&2; exit 1; }

# One zsh process runs all calls of a case and prints one duration in
# milliseconds per line, the first call first.
timer='zmodload zsh/datetime
n=$1 input=$2; shift 2
for (( i = 0; i <= n; i++ )); do
  t0=$EPOCHREALTIME
  "$@" < $input > /dev/null || { print -u2 "bench: call failed: $*"; exit 1 }
  t1=$EPOCHREALTIME
  printf "%.1f\n" $(( (t1 - t0) * 1000 ))
done'

measure() { # name input command...
  name=$1
  shift
  HOME="$work/home" zsh -f -c "$timer" zsh "$runs" "$@" > "$work/$name.ms"
}

measure empty empty "$cli" -- 'lines()'
measure a11 pods.json "$cli" -- "$a11"
measure large large "$cli" -- 'byte_size()'
measure elixir empty elixir -e ':ok'

# Machine description.
os=$(uname -s)
case $os in
  Darwin)
    osname="macOS $(sw_vers -productVersion 2>/dev/null)"
    cpu=$(sysctl -n machdep.cpu.brand_string 2>/dev/null || uname -m)
    ;;
  *)
    osname=$( (. /etc/os-release 2>/dev/null && printf '%s' "${PRETTY_NAME:-}") || true)
    [ -n "$osname" ] || osname="$os $(uname -r)"
    cpu=$(awk -F': *' '/^model name/ { print $2; exit }' /proc/cpuinfo 2>/dev/null || true)
    [ -n "$cpu" ] || cpu="$(uname -m) CPU"
    ;;
esac
ncpu=$(getconf _NPROCESSORS_ONLN 2>/dev/null || echo '?')
elixir_v=$(elixir --version 2>/dev/null | awk '/^Elixir/ { print $2; exit }')
otp_v=$(erl -noshell -eval 'io:put_chars(erlang:system_info(otp_release)), halt().' 2>/dev/null || echo '?')

printf '# expipe cold-start benchmark\n'
printf '# machine: %s, %s CPUs, %s, %s\n' "$cpu" "$ncpu" "$osname" "$(uname -m)"
printf '# elixir %s, OTP %s, %s\n' "$elixir_v" "$otp_v" "$(zsh --version)"
printf '# CLI: %s\n' "$cli_label"
printf '# runs per case: first call + %s timed calls (wall clock, ms)\n' "$runs"
printf '%-8s %10s %10s %10s %10s %10s\n' case first median p95 min max
for name in empty a11 large elixir; do
  first=$(head -n 1 "$work/$name.ms")
  tail -n +2 "$work/$name.ms" | sort -n | awk -v name="$name" -v first="$first" '
    { v[NR] = $1 }
    END {
      n = NR
      if (n % 2) med = v[(n + 1) / 2]; else med = (v[n / 2] + v[n / 2 + 1]) / 2
      r = int(0.95 * n); if (r < 0.95 * n) r++
      printf "%-8s %10.1f %10.1f %10.1f %10.1f %10.1f\n", name, first, med, v[r], v[1], v[n]
    }'
done
