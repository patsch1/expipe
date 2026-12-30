#!/bin/sh
# Makes a formula for a commit of this repository, to test before a release:
# an archive of the commit, as a release would have it, and a formula that
# points to this file. Installs nothing and runs no brew command.
#
#   local-formula.sh [--revision N] [COMMIT]
#
# COMMIT defaults to HEAD; changes that are not committed are not included.
# With --revision 1 the formula is an upgrade of the one without, from the same
# source. Prints the path of the formula. Both files are in a new temporary
# directory, which the caller deletes.

set -eu

# Patterns and messages do not depend on the language of the user.
LC_ALL=C
export LC_ALL

die() {
  printf 'local-formula: %s\n' "$1" >&2
  exit 2
}

revision=0
if [ "${1-}" = --revision ]; then
  [ $# -ge 2 ] || die '--revision needs a number'
  revision=$2
  shift 2
fi
[ $# -le 1 ] || die 'usage: local-formula.sh [--revision N] [COMMIT]'

here=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd -P)
root=$(git -C "$here" rev-parse --show-toplevel) || die 'needs a git checkout'
commit=$(git -C "$root" rev-parse --verify --quiet "${1:-HEAD}^{commit}") ||
  die "no such commit: ${1:-HEAD}"
version=$(git -C "$root" show "$commit:mix.exs" | sed -n 's/^  @version "\(.*\)"$/\1/p')
[ -n "$version" ] || die "no @version in mix.exs of $commit"

out=$(mktemp -d "${TMPDIR:-/tmp}/expipe-formula.XXXXXX")
out=$(CDPATH='' cd -- "$out" && pwd -P)
archive=$out/expipe-$version.tar.gz
# Until the formula is complete, leave nothing behind.
trap 'rm -f "$archive" "$out/expipe.rb"; rmdir "$out"' EXIT
trap 'exit 1' HUP INT TERM
git -C "$root" archive --format=tar.gz --prefix="expipe-$version/" -o "$archive" "$commit"
if command -v sha256sum >/dev/null 2>&1; then
  sha=$(sha256sum "$archive")
else
  sha=$(shasum -a 256 "$archive")
fi

sh "$here/fill-formula.sh" "file://$archive" "${sha%% *}" "$version" "$revision" > "$out/expipe.rb"
printf 'commit %s, version %s, revision %s\n' "$commit" "$version" "$revision" >&2
trap - EXIT
printf '%s\n' "$out/expipe.rb"
