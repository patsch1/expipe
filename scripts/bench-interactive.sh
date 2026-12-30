#!/bin/sh
# Interactive benchmark: the time from pressing Enter to the first byte of
# the result and to the next prompt, in a real interactive Zsh.
#
#   scripts/bench-interactive.sh [--runs N] [--warmup N] [--first-runs N] [--out DIR]
#   scripts/bench-interactive.sh --selftest
#
#   --runs N        timed samples per case (default 100)
#   --warmup N      untimed calls before them (default 10)
#   --first-runs N  timed samples per case of the variant `first` (default 20)
#   --out DIR       keep the raw samples (VARIANT.tsv, nanoseconds) and the
#                   report (report.txt) in DIR
#   --selftest      check the measurement itself with commands of known timing
#
# Every variant gets a fresh Zsh under a temporary HOME:
#   plain    an ordinary command, plugin not loaded
#   plugin   the same command, plugin loaded
#   oneshot  expipe with EXPIPE_ONESHOT=1: a new BEAM per call
#   first    expipe when the resident VM is not running: it is stopped before
#            every sample, untimed, and the call starts it (no prewarm: the
#            operator is typed as text, not with the key)
#   warm     expipe with the resident VM running
#   cli      the pipeline that the plugin generates, typed as it is, plugin not
#            loaded, resident VM running; warm minus cli is the plugin's part
# The last three are skipped if the CLI has no resident runtime. They fail if
# a call was not served by the VM: after every case the VM must be the same
# process and must have counted every call (first: a new VM with one call).
#
# bench/ptybench.c does the timing and explains it. It checks output and exit
# status of every call, and this script fails if one is wrong. It never fails
# because of a time.
#
# Environment:
#   EXPIPE_BENCH_BIN  directory of the `expipe` to measure (default: bin of
#                     this checkout, which uses the prod build; run
#                     `make build` first). The plugin that belongs to it is used.
#   CC                C compiler (default cc)

set -eu

usage() {
  sed -n '5,6s/^#  /usage:/p' "$0" >&2
  exit 2
}
die() {
  printf 'bench-interactive: %s\n' "$1" >&2
  exit "${2:-1}"
}

runs=100 warmup=10 first_runs=20 out='' selftest=''
while [ $# -gt 0 ]; do
  case $1 in
    --selftest) selftest=1; shift; continue ;;
    --runs|--warmup|--first-runs|--out) [ $# -ge 2 ] && [ -n "$2" ] || usage ;;
    *) usage ;;
  esac
  if [ "$1" != --out ]; then
    case $2 in *[!0-9]*|0*) usage ;; esac
  fi
  case $1 in
    --runs) runs=$2 ;;
    --warmup) warmup=$2 ;;
    --first-runs) first_runs=$2 ;;
    --out) out=$2 ;;
  esac
  shift 2
done

root=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd -P)
zsh=$(command -v zsh) || die "zsh not found" 127
if [ -n "$out" ]; then
  mkdir -p -- "$out"
  out=$(CDPATH='' cd -- "$out" && pwd -P)
fi

driver=$root/_build/bench/ptybench
if [ -z "$(find "$driver" -newer "$root/bench/ptybench.c" 2>/dev/null)" ]; then
  mkdir -p "$root/_build/bench"
  "${CC:-cc}" -std=c99 -O2 -Wall -Wextra -Wpedantic -o "$driver" "$root/bench/ptybench.c" ||
    die "cannot build the driver"
fi

tmp=${TMPDIR:-/tmp}
work=$(mktemp -d "${tmp%/}/xb.XXXXXX")
# The runtime directory, below /tmp for the same reason.
run=$(mktemp -d /tmp/xb.XXXXXX)
cleanup() {
  # Shells with the plugin stop their VM; the variant cli has nobody else.
  for s in "$run"/*/*.sock; do
    [ ! -S "$s" ] || EXPIPE_SOCKET=$s "${bin:-$root/bin}/expipe" --runtime stop || :
  done
  rm -rf "$work" "$run"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
mkdir "$work/home" "$work/cwd" "$work/tmp"

locale=C.UTF-8
for l in C.UTF-8 en_US.UTF-8 C.utf8 en_US.utf8; do
  if LC_ALL=$l locale charmap 2>/dev/null | grep -qi 'utf-*8'; then
    locale=$l
    break
  fi
done

path=/usr/bin:/bin
ps1="PS1='<<expipe-bench:%?>> '"

# Runs the plan on stdin. zsh -d skips the global startup files (except
# /etc/zshenv); there is no history file. Usage: session VARIANT [OPTION...]
session() {
  variant=$1
  shift
  cat > "$work/plan"
  (
    cd "$work/cwd"
    exec env -i HOME="$work/home" ZDOTDIR="$work/zdot-$variant" TMPDIR="$work/tmp" XDG_RUNTIME_DIR="$run" \
      PATH="$path" TERM=xterm-256color LANG="$locale" LC_ALL="$locale" \
      "$driver" "$@" "$variant" "$work/plan" "$zsh" -d -i
  )
}

# One line of a plan: kind case count status before command result [other]
step() {
  printf '%s\t%s\t%s\t%s\t%s\t%s\t%s' "$1" "$2" "$3" "$4" "$5" "$6" "$7"
  [ $# -lt 8 ] || printf '\t%s' "$8"
  printf '\n'
}

if [ -n "$selftest" ]; then
  mkdir "$work/zdot-selftest"
  # delay: 50 ms by the clock, in the shell itself. An external `sleep 0.05`
  # is no reference: with process start and timer slack it can take 70 ms.
  cat > "$work/zdot-selftest/.zshrc" <<RC
$ps1
zmodload zsh/datetime
delay() {
  local -F end=\$(( EPOCHREALTIME + 0.05 ))
  while (( EPOCHREALTIME < end )); do :; done
}
RC
  failed=0
  report() { # name ok detail
    if [ "$2" = 1 ]; then echo "ok    $1: $3"; else echo "FAIL  $1: $3"; failed=1; fi
  }
  # 20 samples each. The bounds check the method: 50 ms plus what Zsh needs.
  timing() { # name awk-condition(first, prompt in ms) command result
    if step time t 20 0 '' "$3" "$4" | session selftest > "$work/t"; then
      set -- "$1" "$2" "$(awk "{ first = \$4 / 1e6; prompt = \$5 / 1e6; f += first; p += prompt
        if (!($2)) bad++ }
        END { good = (!bad && NR == 20); printf \"%d first %.2f ms, prompt %.2f ms (means of %d)\", good, f / NR, p / NR, NR }" "$work/t")"
      report "$1" "${3%% *}" "${3#* }"
    else
      report "$1" 0 "rejected"
    fi
  }
  rejects() { # name reason status command result
    if step time t 1 "$3" '' "$4" "$5" | session selftest -w 2 > "$work/t" 2> "$work/err"; then
      report "$1" 0 "accepted"
    elif [ -s "$work/t" ] || ! grep -q "ptybench: $2" "$work/err"; then
      report "$1" 0 "unexpected: $(head -n 1 "$work/err")"
    else
      report "$1" 1 "rejected, exit status 1, no sample ($2)"
    fi
  }
  timing 'delay before the result' 'first >= 50 && first < 60 && prompt - first < 10' \
    'delay; print ok' ok
  timing 'delay after the result' 'first < 10 && prompt - first >= 49 && prompt < 60' \
    'print ok; delay' ok
  # The line, as typed and as redrawn on Enter, contains the result.
  timing 'result also in the echo' 'first >= 50 && first < 60' \
    'delay; print ok; : ok' ok
  # Enter replaces the line by one that contains the result, as the plugin does.
  printf '%s\n' 'swap() { BUFFER="delay; print ok; : ok"; zle .accept-line }' \
    'zle -N accept-line swap' >> "$work/zdot-selftest/.zshrc"
  timing 'result also in a rewritten line' 'first >= 50 && first < 60' 'x' ok
  sed '/swap/d' "$work/zdot-selftest/.zshrc" > "$work/t"
  mv "$work/t" "$work/zdot-selftest/.zshrc"
  rejects 'wrong output' 'wrong output' 0 'print ok' no
  rejects 'result only in the echo' 'wrong output' 0 ': ok' ok
  rejects 'extra output' 'wrong output' 0 'print ok; print more' ok
  rejects 'wrong status' 'wrong exit status' 0 'print ok; false' ok
  rejects 'no prompt' 'watchdog' 0 'print ok; sleep 9' ok
  rejects 'shell exits' 'the shell exited' 0 'print ok; exit' ok
  exit "$failed"
fi

elixir=$(command -v elixir) || die "elixir not found" 127
erl=$(command -v erl) || die "erl not found" 127
bin=${EXPIPE_BENCH_BIN:-$root/bin}
[ -x "$bin/expipe" ] || die "CLI not executable: $bin/expipe" 127
bin=$(CDPATH='' cd -- "$bin" && pwd -P)
plugin=$bin/../expipe.plugin.zsh
[ -f "$plugin" ] || plugin=$bin/../share/expipe/expipe.plugin.zsh
[ -f "$plugin" ] || die "no expipe.plugin.zsh found for $bin" 127
if [ -n "${EXPIPE_BENCH_BIN:-}" ]; then
  label="$bin/expipe, build mode as installed"
  client='as installed'
else
  label='bin/expipe (this checkout), prod build (MIX_ENV=prod)'
  client=$(cat "$root/_build/client.txt" 2>/dev/null) || client='unknown build'
fi
[ ! -h "$bin/expipe" ] || client='none, the CLI is the one-shot launcher'
path=$bin:$(dirname -- "$elixir"):$(dirname -- "$erl"):$path

# The A11 fixture and expression of scripts/bench.sh.
printf '%s\n' '{"items":[{"status":{"phase":"Running"}},{"status":{"phase":"Failed"}},{"status":{"phase":"Running"}}]}' > "$work/cwd/pods.json"
a11='json() |> get_in(["items"]) |> Enum.frequencies_by(& &1["status"]["phase"]) |> to_json()'

ordinary_cmd="printf 'abc\\n' | tr a-z A-Z"
empty_cmd="printf '' |> lines()"
upcase_cmd="printf 'abc\\n' |> String.upcase()"
a11_cmd="cat pods.json |> $a11"
direct_cmd="printf 'abc\\n' | expipe '|>' 'String.upcase()'"     # upcase_cmd as generated

for v in plain plugin oneshot first warm cli; do
  mkdir "$work/zdot-$v"
  {
    printf '%s\n' "$ps1"
    [ "$v" != oneshot ] || echo 'export EXPIPE_ONESHOT=1'
    if [ "$v" = cli ]; then
      echo 'export EXPIPE_SOCKET=$XDG_RUNTIME_DIR/expipe/cli.sock EXPIPE_SESSION_PID=$$'
    elif [ "$v" != plain ]; then
      printf "source '%s'\n" "$(printf '%s' "$plugin" | sed "s/'/'\\\\''/g")"
    fi
    # bench_info: what the resident VM says about itself. bench_mark and
    # bench_same N: since then the same VM has served exactly N calls.
    # bench_stop: stop it and wait until its socket is gone. bench_new: the
    # last call was the first one of a new VM; stop that.
    cat <<'RC'
bench_info() {
  local info
  info=$(expipe --runtime status) || return
  typeset -gA vm=(${(@s:=:)${(f)info}})
}
bench_mark() { bench_info && was=($vm[os_pid] $vm[requests]) }
bench_same() { bench_info && [[ $vm[os_pid] == $was[1] ]] && (( vm[requests] == was[2] + $1 )) }
bench_new() { bench_info && (( vm[requests] == 1 )) && bench_stop }
bench_stop() {
  local -i i
  expipe --runtime stop >/dev/null 2>&1
  [[ -n $EXPIPE_SOCKET ]] || return 1
  for (( i = 0; i < 500; i++ )); do
    [[ -e $EXPIPE_SOCKET ]] || return 0
    sleep 0.01
  done
  return 1
}
RC
  } > "$work/zdot-$v/.zshrc"
done

# Steps for one case: untimed calls, then timed ones.
calls() { # case warmup runs [before]
  case $1 in
    ordinary) set -- "$@" '' ; command=$ordinary_cmd result=ABC other= ;;
    empty) command=$empty_cmd result='[]' other= ;;
    upcase) command=$upcase_cmd result=ABC other= ;;
    direct) command=$direct_cmd result=ABC other= ;;
    a11) command=$a11_cmd result='{"Running":2,"Failed":1}' other='{"Failed":1,"Running":2}' ;;
  esac
  step run "$1" "$2" 0 "${4:-}" "$command" "$result" ${other:+"$other"}
  step time "$1" "$3" 0 "${4:-}" "$command" "$result" ${other:+"$other"}
}
check() { step run check 1 0 '' "$1" ''; } # a silent command that must succeed

measure() { # VARIANT, plan on stdin
  echo "bench-interactive: $1" >&2
  session "$1" > "$work/$1.tsv" || die "variant $1 failed; no report"
  [ -z "$out" ] || cp "$work/$1.tsv" "$out/"
}

# Does this CLI have a resident runtime? Asked in the same kind of session as
# the benchmark. `expipe --runtime status` exits with 0 (running), 1 (not
# running) or 2 (not supported).
check 'expipe --runtime status </dev/null >/dev/null 2>&1; print $? >status.rc' | session warm ||
  die "cannot query the runtime"
case $(cat "$work/cwd/status.rc") in
  0|1) resident=1 ;;
  2) resident='' ;;
  *) die "unexpected exit status of expipe --runtime status" ;;
esac

[ -z "$out" ] || rm -f "$out/first.tsv" "$out/warm.tsv" "$out/cli.tsv"

{ check '(( ! $+functions[expipe-zsh] ))'; calls ordinary "$warmup" "$runs"; } | measure plain
{ check '(( $+functions[expipe-zsh] ))'; calls ordinary "$warmup" "$runs"; } | measure plugin
{
  check '[[ -z $EXPIPE_SOCKET ]]'
  for c in empty upcase a11; do calls "$c" "$warmup" "$runs"; done
} | measure oneshot
if [ -n "$resident" ]; then
  # The first call, untimed, fills the file cache; every call starts a new VM.
  {
    step run upcase 1 0 '' "$upcase_cmd" ABC
    calls upcase 1 "$first_runs" bench_new
    check bench_new
  } | measure first
  verified() { # CASE...
    step run upcase 1 0 '' "$direct_cmd" ABC # starts the VM
    for c in "$@"; do
      check bench_mark
      calls "$c" "$warmup" "$runs"
      check "bench_same $((warmup + runs))"
    done
    check bench_stop
  }
  verified empty upcase a11 | measure warm
  verified direct | measure cli
fi

# Machine description, as in scripts/bench.sh.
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

# Milliseconds of one metric, sorted. Usage: values VARIANT CASE COLUMN
values() {
  awk -F'\t' -v c="$2" -v col="$3" '$2 == c { printf "%.6f\n", $col / 1e6 }' "$work/$1.tsv" | sort -n
}
stats='{ v[NR] = $1 }
  END {
    n = NR
    med = n % 2 ? v[(n + 1) / 2] : (v[n / 2] + v[n / 2 + 1]) / 2
    r = int(0.95 * n); if (r < 0.95 * n) r++
    if (just_median) printf "%.6f\n", med
    else printf "%-8s %-9s %-7s %5d %9.2f %9.2f %9.2f %9.2f\n", variant, name, metric, n, med, v[r], v[1], v[n]
  }'
rows() { # VARIANT CASE...
  variant=$1
  shift
  for c in "$@"; do
    values "$variant" "$c" 4 | awk -v variant="$variant" -v name="$c" -v metric=first "$stats"
    values "$variant" "$c" 5 | awk -v variant="$variant" -v name="$c" -v metric=prompt "$stats"
  done
}
median() { values "$1" "$2" "$3" | awk -v just_median=1 "$stats"; } # VARIANT CASE COLUMN
added() { # LABEL VARIANT CASE minus VARIANT CASE
  printf '%-34s' "$1"
  for col in 4 5; do
    printf '%s\n' "$(median "$2" "$3" $col)" "$(median "$4" "$5" $col)" |
      awk 'NR == 1 { a = $1 } END { printf " %+9.2f", a - $1 }'
  done
  printf '\n'
}

{
  printf '# expipe interactive benchmark, %s\n' "$(date '+%Y-%m-%d %H:%M %z')"
  printf '# machine: %s, %s CPUs, %s, %s\n' "$cpu" "$ncpu" "$osname" "$(uname -m)"
  printf '# elixir %s, OTP %s, %s\n' "$elixir_v" "$otp_v" "$("$zsh" --version)"
  printf '# CLI: %s\n' "$label"
  printf '# native client: %s\n' "$client"
  printf '# real interactive Zsh in a pseudo-terminal, monotonic clock, milliseconds after Enter\n'
  printf '# first: first byte of the result; prompt: next prompt complete; p95: nearest rank\n'
  printf '# per case: %s untimed calls (variant first: 1), then n timed ones\n' "$warmup"
  printf '# commands typed:\n'
  printf '#   %-9s %s\n' ordinary "$ordinary_cmd" empty "$empty_cmd" upcase "$upcase_cmd" a11 "$a11_cmd" \
    direct "$direct_cmd"
  printf '%-8s %-9s %-7s %5s %9s %9s %9s %9s\n' variant case metric n median p95 min max
  rows plain ordinary
  rows plugin ordinary
  rows oneshot empty upcase a11
  if [ -n "$resident" ]; then
    rows first upcase
    rows warm empty upcase a11
    rows cli direct
  else
    printf '%-8s skipped: this build has no resident runtime\n' first warm cli
  fi
  printf '#\n# added per call by the plugin on Enter (differences of medians, ms)\n'
  printf '%-34s %9s %9s\n' '' first prompt
  added 'ordinary command (plugin - plain)' plugin ordinary plain ordinary
  [ -z "$resident" ] || added '|> line (warm upcase - cli)' warm upcase cli direct
} > "$work/report.txt"
cat "$work/report.txt"
[ -z "$out" ] || cp "$work/report.txt" "$out/"
