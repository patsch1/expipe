#!/bin/sh
# Fetch the upstream code for `make test-compat`, as pinned in
# test/compat/manifest: download each archive, compare its SHA-256 and unpack
# it. Everything stays in _build/compat of this checkout; nothing is installed
# and nothing of the archives is run. Only the items for this platform are
# fetched, and only those that are missing.
#
#   scripts/fetch-compat.sh            download what is missing (network)
#   scripts/fetch-compat.sh --check    only check the cache (no network); exit
#                                      status 1 if it is missing or incomplete
#
# _build/compat/NAME is the unpacked archive, _build/compat/NAME.sha256 the
# checksum it was unpacked from (written last, so it marks a complete item).

set -eu

case $#:${1-} in
  0:) check='' ;;
  1:--check) check=1 ;;
  *) echo 'usage: scripts/fetch-compat.sh [--check]' >&2; exit 2 ;;
esac

root=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd -P)
manifest=$root/test/compat/manifest
cache=$root/_build/compat
platform=$(uname -s)-$(uname -m)
[ "$platform" != Linux-arm64 ] || platform=Linux-aarch64

die() { printf 'fetch-compat: %s\n' "$1" >&2; exit 1; }

sha256() {
  if command -v sha256sum >/dev/null 2>&1; then sha256sum < "$1"; else shasum -a 256 < "$1"; fi |
    cut -d ' ' -f 1
}

part=$cache/.part
[ -n "$check" ] || trap 'rm -rf "$part"' EXIT

missing=''
while read -r name version for sum url; do
  case $name in ''|'#'*) continue ;; esac
  [ "$for" = any ] || [ "$for" = "$platform" ] || continue
  if [ -d "$cache/$name" ] && [ "$(cat "$cache/$name.sha256" 2>/dev/null)" = "$sum" ]; then
    continue
  elif [ -n "$check" ]; then
    missing="$missing $name-$version"
    continue
  fi
  printf 'fetch-compat: %s %s\n' "$name" "$version"
  rm -rf "$part" "${cache:?}/$name" "$cache/$name.sha256"
  mkdir -p "$part/tree"
  curl -fsSL --proto '=https' --proto-redir '=https' --retry 3 -o "$part/archive" "$url" ||
    die "cannot download $url"
  got=$(sha256 "$part/archive")
  [ "$got" = "$sum" ] || die "wrong checksum for $url
  expected $sum
  got      $got"
  tar -xzf "$part/archive" -C "$part/tree"
  # Source archives have a single top directory.
  set -- "$part/tree"/*
  if [ $# = 1 ] && [ -d "$1" ]; then mv "$1" "$cache/$name"; else mv "$part/tree" "$cache/$name"; fi
  printf '%s\n' "$sum" > "$cache/$name.sha256"
done < "$manifest"

# The programs are binaries: is there one of each for this platform?
absent=$(awk -v p="$platform" '
  $1 ~ /^#/ || NF < 5 || $3 == "any" { next }
  { names[$1]; if ($3 == p) here[$1] }
  END { for (n in names) if (!(n in here)) print n }' "$manifest" | sort | tr '\n' ' ')
[ -z "$absent" ] || die "no pinned binary for $platform: $absent"
[ -z "$missing" ] ||
  die "the cache _build/compat is incomplete, run \`make fetch-compat\` (network); missing:$missing"
