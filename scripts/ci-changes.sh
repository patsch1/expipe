#!/bin/sh
# Which checks does a change need? The only place with the rules by which CI
# (.github/workflows/ci.yml, job `check`) chooses them from the changed paths.
#
#   scripts/ci-changes.sh BASE HEAD       the paths that differ between two commits
#   git diff --no-renames --name-only BASE | scripts/ci-changes.sh
#
# Prints one line each:
#   docs=true      only documentation changed: `make ci-docs` instead of `make ci`
#   sanitize=true  also `make test-client-sanitize`
#   compat=true    also `make test-compat-quick`
#
# A path that no rule knows gets the normal checks (`make ci`), which include the
# tests of installation and packaging. If the changed paths are not known (a new
# branch, a missing commit, an empty list), the answer is everything.

set -eu

docs=true sanitize=false compat=false

case $# in
  0) paths=$(cat) ;;
  2)
    # Without renames: a renamed file counts by its old and by its new name.
    paths=$(
      git rev-parse --quiet --verify "$1^{commit}" >/dev/null &&
        git rev-parse --quiet --verify "$2^{commit}" >/dev/null &&
        git -c core.quotePath=false diff --no-renames --name-only "$1" "$2" --
    ) || paths=''
    ;;
  *) echo 'usage: scripts/ci-changes.sh [BASE HEAD]' >&2; exit 2 ;;
esac

if [ -z "$paths" ]; then
  echo 'ci-changes: the changed paths are not known, so everything is checked' >&2
  docs=false sanitize=true compat=true
fi

# The first pattern that matches counts, and * also matches a slash.
while IFS= read -r path; do
  case $path in
    '') ;;

    # Infrastructure, which can break any of the checks. Git quotes a path with
    # special characters, and no rule can judge that.
    .github/* | Makefile | mix.exs | \
      scripts/ci-changes.sh | scripts/doc-tests.sh | \
      scripts/container-test.sh | test/container/* | \
      test/zsh/lib.zsh | test/zsh/run.zsh | test/support/* | test/test_helper.exs | \
      '"'*)
      docs=false sanitize=true compat=true ;;

    # The native client, its build and the tests that the sanitizer run consists of.
    client/* | scripts/build-client.sh | test/expipe/client_test.exs)
      docs=false sanitize=true ;;

    # The plugin and the compatibility suite, which takes helpers from
    # runtime.test.zsh.
    expipe.plugin.zsh | test/compat/* | scripts/fetch-compat.sh | test/zsh/runtime.test.zsh)
      docs=false compat=true ;;

    # Next to code also a *.md is data or a source, not a document.
    test/* | lib/* | client/* | libexec/* | scripts/* | bench/*) docs=false ;;

    # Documentation.
    *.md | docs/* | LICENSE | LICENSE.* | LICENSE-*) ;;

    *) docs=false ;;
  esac
done <<EOF
$paths
EOF

printf '%s\n' "docs=$docs" "sanitize=$sanitize" "compat=$compat"
