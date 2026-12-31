# expipe build, test and install. GNU make 3.81 compatible; macOS and Linux.
#
#   make build                 compile (offline, no dependencies); bin/expipe
#                              becomes the native client, or the one-shot
#                              launcher without a C compiler
#   EXPIPE_NATIVE=0 make build use the one-shot launcher in any case
#   make test                  build, ExUnit suite, then the complete Zsh pty
#                              suite; a skipped end-to-end test is a failure
#   make test-cli              ExUnit suite only
#   make test-client-sanitize  tests of the native client under ASan and UBSan
#                              (skipped if the C compiler lacks them)
#   make test-zsh              Zsh pty suite; end-to-end tests if built
#   make test-editor           Zsh pty suite without the end-to-end tests
#                              (needs neither Elixir nor a build)
#   make install [PREFIX=/usr/local] [DESTDIR=]
#                              for packages: ELIXIR_PATH=DIR:DIR, the
#                              directories of the `elixir` and `erl` to use
#   make uninstall [PREFIX=/usr/local] [DESTDIR=]
#                              V=1 shows the commands of both, -n only shows them
#   make bench [RUNS=30]       cold-start benchmark of the CLI
#   make bench-interactive     Enter-to-result times in a real interactive zsh
#                              (needs a C compiler)
#   make smoke                 clean-session demo in a real interactive zsh
#   make demo                  record and render the demonstration in the README
#                              (for maintainers; needs python3 and agg)
#   make test-container        build && test on Linux in podman or docker
#   EXPIPE_ZSH=/bin/zsh make test   with another Zsh; for all targets that run one
#   make check                 format check and warnings-as-errors compile
#   make ci                    what CI runs for a change of code: check, build with
#                              the native client, test, smoke
#   make ci-docs               what CI runs if only documents changed
#   make test-docs             only the tests that read a document
#   make test-compat-quick     part of test-compat (see the end of this file)

MIX ?= mix
# The Zsh that runs the tests, a path or a command name. It is also the shell under
# test, unless EXPIPE_TEST_ZSH names another one. The variable is not ZSH: Oh My Zsh
# exports that, as its directory. Only `make TARGET ZSH=...` still counts.
EXPIPE_ZSH ?= zsh
ifeq ($(origin ZSH),command line)
EXPIPE_ZSH = $(ZSH)
endif
RUN_ZSH = EXPIPE_TEST_ZSH="$${EXPIPE_TEST_ZSH:-$$(command -v "$(EXPIPE_ZSH)")}" "$(EXPIPE_ZSH)"
INSTALL ?= install
PREFIX ?= /usr/local
DESTDIR ?=
# Without it the launchers use the `elixir` that comes first on PATH. A package
# that depends on a certain Elixir sets it, because Erlang cannot load code that
# was compiled for a newer Erlang.
ELIXIR_PATH ?=
RUNS ?= 30
# CC (default cc), CPPFLAGS, CFLAGS and LDFLAGS apply to the native client.
EXPIPE_NATIVE ?= 1
SANITIZE = -fsanitize=address,undefined -fno-sanitize-recover=all -g
# For test-container; empty means the defaults of scripts/container-test.sh.
CONTAINER_ENGINE ?=
BASE_IMAGE ?=

BUILD_EBIN = _build/prod/lib/expipe/ebin
SOURCES = mix.exs $(wildcard lib/*.ex lib/*/*.ex lib/*/*/*.ex)
CLIENT_STAMP = _build/client.stamp

bindir = $(DESTDIR)$(PREFIX)/bin
libdir = $(DESTDIR)$(PREFIX)/lib/expipe
ebindir = $(libdir)/ebin
libexecdir = $(libdir)/libexec
sharedir = $(DESTDIR)$(PREFIX)/share/expipe

.PHONY: all build client test test-cli test-client-sanitize test-zsh test-editor check install uninstall bench \
	bench-interactive smoke test-container clean

all: build

define mix_compile
@command -v $(firstword $(MIX)) >/dev/null 2>&1 || { \
  echo "expipe: '$(firstword $(MIX))' not found; install Elixir 1.18 or newer and make sure 'mix' is on PATH" >&2; \
  exit 127; }
MIX_ENV=prod $(MIX) compile
endef

build: client
	$(mix_compile)

# Always compiles: it takes a moment, and CC or EXPIPE_NATIVE may differ from
# the last run.
BUILD_CLIENT = CC='$(CC)' CPPFLAGS='$(CPPFLAGS)' CFLAGS='$(CFLAGS)' \
	LDFLAGS='$(LDFLAGS)' EXPIPE_NATIVE='$(EXPIPE_NATIVE)' \
	sh scripts/build-client.sh && mkdir -p _build && touch $(CLIENT_STAMP)

client:
	@$(BUILD_CLIENT)

# `install` depends on the built files, not on `build`, so that
# `make build && sudo make install` runs neither Mix nor the C compiler as
# root. The stamp, not bin/expipe, carries the time: a symlink has the time
# of its target.
$(CLIENT_STAMP): client/expipe.c $(if $(wildcard bin/expipe),,client-missing)
	@$(BUILD_CLIENT)

.PHONY: client-missing
client-missing:

$(BUILD_EBIN)/Elixir.Expipe.CLI.beam: $(SOURCES)
	$(mix_compile)

# Process-level tests point bin/expipe at the test build via EXPIPE_EBIN,
# so they need the client but no prior `make build`.
test-cli: $(CLIENT_STAMP)
	$(MIX) test

# The client tests compile client/expipe.c themselves; the variable adds flags.
test-client-sanitize:
	@mkdir -p _build
	@if printf 'int main(void) { return 0; }\n' > _build/sanitize.c && \
	  $(CC) $(SANITIZE) -o _build/sanitize _build/sanitize.c >/dev/null 2>&1 && \
	  ./_build/sanitize; then \
	  EXPIPE_TEST_CLIENT_CFLAGS='$(SANITIZE)' $(MIX) test test/expipe/client_test.exs; \
	else \
	  echo "SKIP: '$(CC)' cannot build programs with $(SANITIZE)"; \
	fi

test-zsh:
	$(RUN_ZSH) test/zsh/run.zsh

test-editor:
	EXPIPE_TEST_REAL=0 EXPIPE_TEST_REQUIRE_REAL= $(RUN_ZSH) test/zsh/run.zsh

test: build test-cli
	EXPIPE_TEST_REQUIRE_REAL=1 $(RUN_ZSH) test/zsh/run.zsh

check:
	$(MIX) format --check-formatted
	$(MIX) compile --warnings-as-errors --force

# What CI runs (.github/workflows/ci.yml); scripts/ci-changes.sh chooses. Each line
# is a make of its own, so with -j a line still waits for the one before it. Within a
# line -j applies: `test` can then build while `mix test` runs. CI does not use -j.
.PHONY: ci ci-docs ci-build test-docs
ci: ci-build
	$(MAKE) test
	$(MAKE) smoke

ci-docs: ci-build
	$(MAKE) test-docs

# Without a working C compiler the build falls back to a symlink, and the tests
# of the client would be left out as not applicable.
ci-build:
	"$(EXPIPE_ZSH)" --version
	elixir --version
	$(MAKE) check
	$(MAKE) build
	@test ! -h bin/expipe || { echo 'ci: the native client was not built' >&2; exit 1; }

test-docs: build
	@files=$$(sh scripts/doc-tests.sh exunit) && set -x && $(MIX) test $$files
	@tests=$$(sh scripts/doc-tests.sh zsh) && set -x && \
	  EXPIPE_TEST_REQUIRE_REAL=1 $(RUN_ZSH) test/zsh/run.zsh $$tests

# Quiet, so that the instructions at the end are not buried.
V ?=
Q = $(if $(filter 1,$(V)),,@)

# Is PREFIX usable? A relative one would end up in the `source` line, and Zsh
# does not expand the tilde in PREFIX=~/.local. $@ is install or uninstall.
define check_prefix
@case "$(PREFIX)" in \
  /*) ;; \
  *) echo "expipe: PREFIX must be an absolute path, not '$(PREFIX)'; for example:" >&2; \
     echo "  make $@ PREFIX=\"\$$HOME/.local\"" >&2; \
     exit 1 ;; \
esac
endef

# For the messages: the variable prefix is PREFIX without a slash at the end,
# and quote prints its argument as one word for a shell.
shell_prefix = prefix="$(PREFIX)"; prefix="$${prefix%/}"; \
  quote() { printf '%s\n' "$$1" | sed "s/'/'\\\\''/g; s/^/'/; s/\$$/'/"; }

# Before anything is changed: may this user write there? Needs shell_prefix.
# With DESTDIR it suggests no command: a staged installation needs no root, and a
# command without DESTDIR would change the live system.
define check_permission
for dir in "$(bindir)" "$(ebindir)" "$(libexecdir)" "$(sharedir)"; do \
  while [ ! -e "$$dir" ] && [ "$$dir" != / ]; do dir=$$(dirname "$$dir"); done; \
  [ -w "$$dir" ] && continue; \
  echo "expipe: no permission to write to $(DESTDIR)$$prefix ($$dir); nothing was changed." >&2; \
  [ -z "$(DESTDIR)" ] || { \
    echo "Set DESTDIR to a directory that you can write to." >&2; exit 1; }; \
  dirs="$(ELIXIR_PATH)"; \
  [ -z "$$dirs" ] || dirs=" ELIXIR_PATH=$$(quote "$$dirs")"; \
  echo "Use a directory of your own:" >&2; \
  echo "  make $@ PREFIX=\"\$$HOME/.local\"$$dirs" >&2; \
  echo "or run this as root:" >&2; \
  echo "  sudo make $@ PREFIX=$$(quote "$$prefix")$$dirs" >&2; \
  exit 1; \
done
endef

# Installs exactly these files (uninstall removes exactly these):
#   $(PREFIX)/bin/expipe       native client, or a symlink to expipe-oneshot
#   $(PREFIX)/lib/expipe/ebin/Elixir.Expipe*.beam and expipe.app
#   $(PREFIX)/lib/expipe/libexec/expipe-oneshot
#   $(PREFIX)/lib/expipe/libexec/expipe-runtime
#   $(PREFIX)/share/expipe/expipe.plugin.zsh
#   $(PREFIX)/share/expipe/LICENSE
# Shell startup files are never edited. An existing bin/expipe is removed
# first: writing through an old symlink would hit the launcher behind it.
# The launchers come after the compiled code, so that no launcher is ever newer than the
# code it starts, also after an installation that was stopped.
# `install -d` on macOS resets the mode of a directory that is already there.
install: $(BUILD_EBIN)/Elixir.Expipe.CLI.beam $(CLIENT_STAMP)
	$(check_prefix)
	@$(shell_prefix); $(check_permission)
	$(Q)for dir in "$(bindir)" "$(ebindir)" "$(libexecdir)" "$(sharedir)"; do \
	  [ -d "$$dir" ] || $(INSTALL) -d "$$dir" || exit 1; \
	done
	$(Q)rm -f "$(ebindir)"/Elixir.Expipe.beam "$(ebindir)"/Elixir.Expipe.*.beam
	$(Q)$(INSTALL) -m 644 $(BUILD_EBIN)/*.beam $(BUILD_EBIN)/expipe.app "$(ebindir)"
	$(Q)$(INSTALL) -m 755 libexec/expipe-oneshot "$(libexecdir)/expipe-oneshot"
	$(Q)$(INSTALL) -m 755 libexec/expipe-runtime "$(libexecdir)/expipe-runtime"
	@$(shell_prefix); dirs="$(ELIXIR_PATH)"; \
	[ -n "$$dirs" ] || exit 0; \
	for name in expipe-oneshot expipe-runtime; do \
	  line="elixir_path=$$(quote "$$dirs")" \
	    awk '/^elixir_path=/ { print ENVIRON["line"]; next } { print }' \
	    "libexec/$$name" > "$(libexecdir)/$$name" || exit 1; \
	done
	$(Q)rm -f "$(bindir)/expipe"
	$(Q)if [ -h bin/expipe ]; then \
	  ln -s ../lib/expipe/libexec/expipe-oneshot "$(bindir)/expipe"; \
	else \
	  $(INSTALL) -m 755 bin/expipe "$(bindir)/expipe"; \
	fi
	$(Q)$(INSTALL) -m 644 expipe.plugin.zsh "$(sharedir)/expipe.plugin.zsh"
	$(Q)$(INSTALL) -m 644 LICENSE "$(sharedir)/LICENSE"
	@$(shell_prefix); \
	echo; \
	echo "Installed expipe in $(DESTDIR)$$prefix."; \
	if [ -h bin/expipe ]; then \
	  echo "Without the native client every call starts its own VM. To change that, run"; \
	  echo "'make build' with a C compiler and install again."; \
	fi; \
	echo "To enable the Zsh integration, add this line to your ~/.zshrc:"; \
	echo; \
	echo "  source $$(quote "$$prefix/share/expipe/expipe.plugin.zsh")"; \
	echo; \
	[ -z "$(DESTDIR)" ] || exit 0; \
	first=$$(command -v expipe); \
	found=; IFS=:; \
	for dir in $$PATH; do [ "$$dir" -ef "$(bindir)" ] && found=1; done; \
	if [ -z "$$found" ]; then \
	  echo "$$prefix/bin is not on PATH. The plugin works without it, but scripts do not"; \
	  echo "find expipe, and the history shows its full path instead of the word expipe."; \
	  echo; \
	fi; \
	if [ -n "$$first" ] && ! [ "$$first" -ef "$(bindir)/expipe" ]; then \
	  echo "Note: $$first comes first on PATH, so shells use that installation."; \
	  echo; \
	fi

# The directories of expipe itself that are there and empty.
define empty_dirs
for dir in "$(ebindir)" "$(libexecdir)" "$(libdir)" "$(sharedir)"; do \
  if [ -d "$$dir" ] && [ ! -h "$$dir" ] && [ -z "$$(ls -A "$$dir")" ]; then \
    echo "$$dir"; \
  fi; \
done
endef

# An installation is any file that `install` writes, or an empty directory of
# expipe; files of others do not count. Without one there is nothing that needs
# permission. `exit` ends only the shell of its own recipe line, so what follows
# the check is a target of its own, which is not made then.
uninstall:
	$(check_prefix)
	@$(shell_prefix); \
	found=$$($(empty_dirs)); \
	for file in "$(bindir)/expipe" "$(sharedir)/expipe.plugin.zsh" "$(ebindir)/expipe.app" \
	  "$(ebindir)"/Elixir.Expipe.beam "$(ebindir)"/Elixir.Expipe.*.beam \
	  "$(libexecdir)/expipe-oneshot" "$(libexecdir)/expipe-runtime" "$(sharedir)/LICENSE"; do \
	  if [ -e "$$file" ] || [ -h "$$file" ]; then found=1; fi; \
	done; \
	if [ -z "$$found" ]; then \
	  echo "No expipe installation in $(DESTDIR)$$prefix. Use the PREFIX of 'make install'."; \
	  exit 0; \
	fi; \
	$(check_permission); \
	$(MAKE) --no-print-directory uninstall-files

# Only for `uninstall`.
.PHONY: uninstall-files
uninstall-files:
	$(Q)rm -f "$(bindir)/expipe" "$(ebindir)/expipe.app"
	$(Q)rm -f "$(sharedir)/expipe.plugin.zsh" "$(sharedir)/LICENSE"
	$(Q)rm -f "$(ebindir)"/Elixir.Expipe.beam "$(ebindir)"/Elixir.Expipe.*.beam
	$(Q)rm -f "$(libexecdir)/expipe-oneshot" "$(libexecdir)/expipe-runtime"
	$(Q)rmdir "$(ebindir)" "$(libexecdir)" "$(libdir)" "$(sharedir)" 2>/dev/null || true
	@left=$$($(empty_dirs)); \
	[ -z "$$left" ] || { echo "expipe: cannot remove $$left" >&2; exit 1; }
	@echo "Done. Remove the 'source' line from ~/.zshrc if you added it."

bench: build
	sh scripts/bench.sh $(RUNS)

bench-interactive: build
	sh scripts/bench-interactive.sh

# Installs into a temporary prefix and types a short session into
# `zsh -f` in a pseudo-terminal; prints the rendered screen.
smoke: build
	$(RUN_ZSH) scripts/smoke.zsh

# Types a session into a real interactive zsh, writes demo.cast and renders it.
# AGG names the renderer, see CONTRIBUTING.md. The font is named, too, and there is no
# other to fall back to: the GIF is published, which the licenses of some system
# fonts do not allow. DEMO_FONT_DIR is the directory with its .ttf files.
AGG ?= agg
AGG_VERSION = 1.9.0
DEMO_FONT = JetBrains Mono NL
DEMO_FONT_VERSION = 2.304
DEMO_FONT_DIR ?= tmp/JetBrainsMono-$(DEMO_FONT_VERSION)/fonts/ttf
DEMO = docs/demo/demo

.PHONY: demo
demo:
	@command -v '$(AGG)' >/dev/null || { \
	  echo "demo: '$(AGG)' not found. Download agg $(AGG_VERSION) from"; \
	  echo "  https://github.com/asciinema/agg/releases/tag/v$(AGG_VERSION)"; \
	  echo "and run: make demo AGG=/path/to/agg"; exit 1; } >&2
	@test -f '$(DEMO_FONT_DIR)/JetBrainsMonoNL-Regular.ttf' && \
	  test -f '$(DEMO_FONT_DIR)/JetBrainsMonoNL-Bold.ttf' || { \
	  echo "demo: the font $(DEMO_FONT) is not in '$(DEMO_FONT_DIR)'. Download version $(DEMO_FONT_VERSION) from"; \
	  echo "  https://github.com/JetBrains/JetBrainsMono/releases/tag/v$(DEMO_FONT_VERSION)"; \
	  echo "and run: make demo DEMO_FONT_DIR=/path/to/fonts/ttf"; exit 1; } >&2
	$(MAKE) build
	python3 docs/demo/record.py $(DEMO).cast
	'$(AGG)' -q --theme github-dark --font-size 28 --last-frame-duration 4 \
	  --font-dir '$(DEMO_FONT_DIR)' --font-family '$(DEMO_FONT)' \
	  $(DEMO).cast $(DEMO).gif

test-container:
	CONTAINER_ENGINE="$(CONTAINER_ENGINE)" BASE_IMAGE="$(BASE_IMAGE)" sh scripts/container-test.sh

clean:
	rm -rf _build tmp bin

# Real frameworks, prompts and plugins together with expipe. The first target
# downloads pinned versions (test/compat/manifest) to _build/compat, the second
# uses no network and fails if they are not there. COMPAT_TESTS selects tests,
# e.g. K01 for the core cases only.
.PHONY: fetch-compat
fetch-compat:
	sh scripts/fetch-compat.sh

.PHONY: test-compat
test-compat: build
	sh scripts/fetch-compat.sh --check
	EXPIPE_TEST_SUITE=test/compat EXPIPE_TEST_REQUIRE_REAL=1 $(RUN_ZSH) test/zsh/run.zsh $(COMPAT_TESTS)

# About six minutes, for a change of the plugin: the core cases in every
# configuration with expipe loaded last; the K02 cases that exist for Oh My Zsh with
# both plugins (omz_full); the start of a shell (test/compat/start.test.zsh); and, because
# these do not include them, the instant prompt of Powerlevel10k and the screen after Enter
# with its transient prompt, a highlighter loaded late, Enter in vi command mode, a change
# of directory, Oh My Zsh's space key, expipe deferred by antidote, and Ctrl+R of fzf and
# Atuin. Only the complete suite has the other configurations and load orders.
COMPAT_QUICK = 'K01*__after' K03_first_start K03_start_that K03_other_starts 'K02*_omz_full' \
	K02_p10k_instant K02_display_p10k__ K02_highlighter \
	K02_vicmd_vi__after K02_real_cd_plain__after K02_magic_space \
	K03_real_core_antidote_all__after K04_fzf_history__after K05_atuin_search__after
.PHONY: test-compat-quick
test-compat-quick:
	$(MAKE) test-compat COMPAT_TESTS="$(COMPAT_QUICK)"
