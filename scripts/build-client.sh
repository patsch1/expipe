#!/bin/sh
# Produces bin/expipe, called by `make build`: the native client when a C
# compiler works, otherwise a symlink to the one-shot launcher. Says which.
#
# Environment:
#   CC               C compiler, may contain arguments (default cc)
#   CPPFLAGS, CFLAGS, LDFLAGS  passed on after the project's own flags
#   EXPIPE_NATIVE=0  do not compile, use the one-shot launcher

set -eu

root=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd -P)
cd "$root"
mkdir -p bin _build
flags='-std=c99 -O2 -Wall -Wextra -Wpedantic'

# Never write to bin/expipe itself: it can be a symlink to the launcher in
# libexec, or a client that is running. A rename replaces it safely. The new
# file has the same name in a directory of its own, because on macOS the name
# becomes part of the content.
# mktemp makes the directory or fails; only what it has made is removed.
dir=
trap '[ -z "$dir" ] || rm -rf "$dir"' EXIT
trap 'exit 1' HUP INT TERM
made=$(mktemp -d bin/.expipe.XXXXXX) || {
  echo "expipe: cannot create a temporary directory in $root/bin" >&2
  exit 1
}
dir=$made
new=$dir/expipe

if [ "${EXPIPE_NATIVE:-1}" = 0 ]; then
  reason='EXPIPE_NATIVE=0'
# CC and the flags are word lists.
# shellcheck disable=SC2086
elif ! command -v ${CC:-cc} >/dev/null 2>&1; then
  reason="no C compiler '${CC:-cc}'"
elif ${CC:-cc} $flags ${CPPFLAGS:-} ${CFLAGS:-} \
  -o "$new" client/expipe.c ${LDFLAGS:-}; then
  # The same file again would be another build for a running runtime.
  if [ -h bin/expipe ] || [ ! -x bin/expipe ] || ! cmp -s "$new" bin/expipe; then
    mv -f "$new" bin/expipe
  fi
  # For the header of the benchmark report.
  printf '%s, %s %s\n' "$(${CC:-cc} --version 2>/dev/null | head -n 1)" "${CC:-cc}" \
    "$(echo $flags ${CPPFLAGS:-} ${CFLAGS:-} ${LDFLAGS:-})" > _build/client.txt
  echo 'bin/expipe: native client'
  exit 0
else
  reason="C compiler '${CC:-cc}' failed"
fi

rm -f "$new"
ln -s ../libexec/expipe-oneshot "$new"
mv -f "$new" bin/expipe
echo "bin/expipe: one-shot launcher ($reason)"
if [ "${EXPIPE_NATIVE:-1}" != 0 ]; then
  echo "Everything works, but every call starts its own VM. For the resident runtime,"
  echo "install a C compiler or set CC, then run 'make build' again."
fi
