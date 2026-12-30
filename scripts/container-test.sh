#!/bin/sh
# Reproducible Linux check: build a test image and run a command in it with
# networking disabled.
#
#   scripts/container-test.sh [COMMAND...]
#
# COMMAND defaults to `make build && make test` and runs with /bin/sh -c in
# a fresh copy of this checkout (without _build, bin, tmp, .git and deps). The
# checkout itself is mounted read-only and never modified.
#
# Environment:
#   CONTAINER_ENGINE  podman or docker (default: podman if found, else docker)
#   BASE_IMAGE        base image with Elixir on Debian (default below)
#   IMAGE             tag for the test image (default: derived from BASE_IMAGE)
#   EXPIPE_TEST_REQUIRE_REAL  passed to COMMAND (default 1: the Zsh suite fails
#                     if an end-to-end test is skipped; 0 allows skips)
#
# Network use: only `build` (pulling BASE_IMAGE, apt-get install zsh make
# gcc git libc6-dev and what they need).
# The test run uses --network none.

set -eu

root=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd -P)

engine=${CONTAINER_ENGINE:-}
if [ -z "$engine" ]; then
  if command -v podman >/dev/null 2>&1; then
    engine=podman
  elif command -v docker >/dev/null 2>&1; then
    engine=docker
  else
    echo "container-test: neither podman nor docker found; set CONTAINER_ENGINE" >&2
    exit 127
  fi
fi

base=${BASE_IMAGE:-docker.io/hexpm/elixir:1.20.4-erlang-29.1.1-debian-trixie-20261005-slim}
# expipe-test:<tag of the base image>, e.g. expipe-test:1.18.4-erlang-27...
tag=${base##*/}
case $tag in
  *:*) tag=${tag#*:} ;;
  *) tag=latest ;;
esac
image=${IMAGE:-localhost/expipe-test:$tag}

if [ $# -eq 0 ]; then
  set -- 'make build && make test'
fi

echo "container-test: engine=$engine base=$base image=$image" >&2
"$engine" build --build-arg "BASE_IMAGE=$base" \
  -f "$root/test/container/Containerfile" -t "$image" "$root/test/container"

# Copy the checkout into the container so that _build, bin and tmp of the host
# (possibly another OS) are not used, and the host tree stays untouched.
inner='set -eu
mkdir -p "$HOME/expipe"
cd /src
tar --exclude=./_build --exclude=./bin --exclude=./tmp --exclude=./.git --exclude=./deps -cf - . |
  tar -C "$HOME/expipe" -xf -
cd "$HOME/expipe"
printf "# %s, %s\n" "$(uname -sm)" "$(zsh --version)"
elixir --version | tail -n 1
printf "# OTP %s\n" "$(erl -noshell -eval "io:put_chars(erlang:system_info(otp_release)), halt().")"
'"$*"

# The :z label lets SELinux hosts share the mount; it is ignored elsewhere.
exec "$engine" run --rm --network none \
  -e "EXPIPE_TEST_REQUIRE_REAL=${EXPIPE_TEST_REQUIRE_REAL:-1}" \
  -v "$root:/src:ro,z" "$image" /bin/sh -c "$inner"
