#!/bin/sh
# The tests that read a document, for `make test-docs`. They are found by what
# the test files say, so that no list can miss a new one: a test file belongs to
# them if a line that is not a comment names a document (*.md, docs, LICENSE).
#
#   scripts/doc-tests.sh exunit [ROOT]   test files for `mix test`
#   scripts/doc-tests.sh zsh [ROOT]      test names for test/zsh/run.zsh
#
# Exit status 1 with a message if the tests cannot be told: a document is named
# in a helper or a fixture, which any test may use, or in a Zsh file that computes the names
# of its tests.

set -eu

die() { printf 'doc-tests: %s\n' "$1" >&2; exit 1; }

kind=${1-}
case $kind in
  exunit | zsh) ;;
  *) echo 'usage: scripts/doc-tests.sh exunit|zsh [ROOT]' >&2; exit 2 ;;
esac
cd "${2:-$(dirname -- "$0")/..}"

# Not `.md5`, `heredocs` or `fetch_docs`.
names_document() {
  grep -v '^[[:space:]]*#' "$1" |
    grep -Eq '\.md([^[:alnum:]_]|$)|(^|[^[:alnum:]_])(docs|LICENSE)([^[:alnum:]_]|$)'
}

# Fixtures of any name, because a fake program or its data may name a document.
files=$(find test -type f \( -name '*.ex' -o -name '*.exs' -o -name '*.zsh' \
  -o -path 'test/fixtures/*' -o -path 'test/zsh/fixtures/*' \) | sort)

exunit='' zsh=''
while IFS= read -r file; do
  names_document "$file" || continue
  case $file in
    test/expipe/*_test.exs) exunit="$exunit $file" ;;
    test/zsh/fixtures/*) die "$file names a document, and any test may use it" ;;
    test/zsh/*.test.zsh)
      ! grep -q 'functions\[["'\'']*test_' "$file" ||
        die "$file names a document and computes the names of its tests"
      zsh="$zsh $(sed -n 's/^\(test_[[:alnum:]_]*\)[[:space:]]*().*/\1/p' "$file")" ;;
    *) die "$file names a document, and any test may use it" ;;
  esac
done <<EOF
$files
EOF

eval "found=\$$kind"
# shellcheck disable=SC2086
set -- $found
[ $# -gt 0 ] || die "no $kind test names a document"
printf '%s\n' "$@"
