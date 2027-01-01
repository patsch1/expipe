# Contributing to expipe

Thank you for helping. expipe is small on purpose: a CLI, a Zsh plugin, and a
resident runtime with its client. Read [the behavior contract](docs/SPEC.md),
[the acceptance cases](docs/ACCEPTANCE.md) and
[the design notes](docs/DESIGN.md) before changing behavior, and
[the runtime protocol](docs/PROTOCOL.md) before changing the client or the
runtime.

expipe was itself written by AI coding agents under the direction of its maintainer:
[How expipe was built](docs/AI_DEVELOPMENT.md). Contributions
[made with AI tools](#contributions-made-with-ai-tools) and without them are welcome.

Keep issues and reviews respectful and concrete: talk about the behavior and the code, not
about the person. One person maintains expipe in private time, so an answer can take a while.

## Requirements

- Elixir 1.18 or newer on Erlang/OTP 26, 27, 28 or 29
  ([how to install it](https://elixir-lang.org/install.html)), no Hex packages. The
  [complete CI run](#what-ci-runs), started by hand and mandatory before a release, runs
  all four; the automatic job runs OTP 29. OTP 25 fails tests and is not supported.
- Zsh 5.9 with the `zsh/zpty` module (standard builds include it)
- GNU make 3.81 or newer, a POSIX `sh`
- macOS or Linux, a UTF-8 locale
- A C99 compiler for the native client, its tests and the interactive benchmark
  (`cc`, or set `CC`). Without one the build and the other tests still work, but `make ci`
  and `make ci-docs` stop. Run `make check test smoke` instead, or `make check test-docs` if
  you changed only documents, and say so in the pull request.
- Git, also for the tests of the cookbook, the upgrade instructions and the Homebrew tap
  generator, which build small repositories
- For the Linux check: podman or docker

## Layout

| Path | Content |
| --- | --- |
| `expipe.plugin.zsh` | the Zsh plugin |
| `lib/expipe/` | the CLI; `lib/expipe/runtime/` the resident runtime |
| `client/expipe.c` | the native client, one file |
| `libexec/` | `expipe-oneshot` and `expipe-runtime`, the launchers |
| `bin/expipe` | build product, ignored by git: the native client, or a symlink to `libexec/expipe-oneshot` |
| `bench/ptybench.c` | driver of the interactive benchmark |
| `scripts/` | build of the client, benchmarks, smoke test, container run, choice of the CI checks |
| `test/compat/` | the harness of `test/zsh/` with real frameworks, prompts and plugins; `manifest` pins them |
| `test/expipe/`, `test/support/` | ExUnit tests and their helpers (runtime client, parity cases, diagnostics) |
| `test/zsh/` | Zsh pseudo-terminal suite |
| `docs/COOKBOOK.md`, `test/fixtures/cookbook/` | examples and their synthetic data; `test/zsh/cookbook.test.zsh` runs them |
| `README.md`, `docs/demo/` | examples and their data; `test/zsh/readme.test.zsh` runs them |
| `packaging/homebrew/` | the Homebrew formula and `make-tap.sh`, which writes the files of the tap ([details](packaging/homebrew/README.md)) |

## Build and test

```sh
git clone https://github.com/patsch1/expipe.git
cd expipe
```

To open a pull request later, clone your own fork instead. Build first, use the fast checks
while you work. Before you open a pull request, run the
[commands of the CI job](#what-ci-runs) for your change: `make ci-docs` if you changed only
documents, `make ci` for code.

| Command | What it does |
| --- | --- |
| `make build` | `bin/expipe` and the prod build; offline, no dependencies |
| `make check` | `mix format --check-formatted`, `mix compile --warnings-as-errors`; seconds |
| `mix test test/expipe/eval_test.exs:20` | One ExUnit file, or the test at a line; seconds |
| `zsh test/zsh/run.zsh B01 'C0*'` | Some Zsh tests, by ID or pattern; seconds |
| `make test-docs` | After a change of a document; about a minute |
| `make test` | Build, ExUnit, then the complete Zsh pty suite, no skips; several minutes |

`make ci`, which adds the format check and the smoke test, took 8 minutes on an Apple M1 Pro
and a good 6 minutes in a Linux container on 2026-12-29.

The interactive tests depend on time. If one fails while the machine is busy, run it
again alone before you look for a defect, and run only one suite at a time.

Further targets:

| Command | What it does |
| --- | --- |
| `make test-editor` | Zsh pty suite without the end-to-end tests |
| `make smoke` | Clean-session demo in a real interactive `zsh -f` |
| `make bench` | Cold-start benchmark, 30 runs per case (`RUNS=N` to change) |
| `make bench-interactive` | From Enter to result and prompt, one-shot and warm |
| `make test-client-sanitize` | Client tests under ASan and UBSan |

`EXPIPE_NATIVE=0 make build` makes `bin/expipe` the one-shot launcher, as on a
machine without a C compiler. Run `make test` with this setting as well when you
change the build, the plugin or a launcher: tests that need the native client are
then left out as not applicable. `CC`, `CPPFLAGS`, `CFLAGS` and `LDFLAGS` apply to
the client.

`make test-cli` runs `mix test`. Process-level tests point `bin/expipe` at the
test build through `EXPIPE_EBIN`, so they do not need `make build`. To run one
part: `mix test test/expipe/client_test.exs` (the client against a scripted fake
runtime; it compiles the client itself, with `-Werror` and, where available,
`_FORTIFY_SOURCE=3`), or
`mix test test/expipe/runtime_test.exs test/expipe/runtime_context_test.exs
test/expipe/runtime_parity_test.exs test/expipe/client_runtime_test.exs` (real
runtimes). `make test-client-sanitize` says `SKIP` if the compiler lacks the
sanitizers. The
install test (`test/expipe/install_test.exs`) runs `make install` into a
temporary prefix and builds the prod code when needed. It compares the complete list of
installed files, which includes the license as `share/expipe/LICENSE`. If you add a file
to the installation, change `install` and `uninstall` in the `Makefile`, this test and
[docs/INSTALL.md](docs/INSTALL.md) together.

The number of ExUnit tests depends on the machine: `test/expipe/makefile_test.exs` has
one test for each of `/bin/zsh`, `/usr/bin/zsh`, `/opt/homebrew/bin/zsh` and
`/usr/local/bin/zsh` that exists. A Mac with the Zsh of Homebrew therefore runs one
more than a Mac without it, such as the macOS runner of CI. A Linux system on which
`/bin` is a link to `/usr/bin` has two of these paths as well.

ExUnit runs two test cases per core at the same time, and most tests of the runtime
start one or more BEAMs of their own. If that is too much for the machine, set
`EXPIPE_TEST_MAX_CASES` to a smaller number; it also applies to `make test` and
`make ci`. Anything but a positive integer is ignored.

Some failures depend on time and do not happen again on another machine. So the ExUnit
run says what it can about them, without environment variables, expressions, or their
input and output:

- The last line of every run tells how late the timers of the test VM were, for example
  `# timer latency of the test VM: max 41 ms, over 250 ms: 0, over 1 s: 0; schedulers:
  10, max_cases: 20`. Seconds there mean that the machine was too busy for the limits
  that the tests rely on.
- For a failed test with `Expipe.RuntimeCase`, a block `# diagnostics of "TEST"` lists the
  files that were in its runtime directory, the last 20 lines of each lifecycle log, the
  process ids of the VMs that were still alive, the largest timer latency during the
  test, and what the test noted with `Expipe.Diagnostics.note/1`, such as measured times.

`make test-zsh` runs `zsh test/zsh/run.zsh`. To run some tests only, pass IDs
or patterns: `zsh test/zsh/run.zsh B01 'C0*'`. The W tests
(`zsh test/zsh/run.zsh W`, file `test/zsh/runtime.test.zsh`) run with the native
client and a live resident runtime; all other tests use fake CLIs or run
one-shot. The runner prints which is which. `zsh scripts/hangup-loop.zsh` repeats
the end of a shell by hangup signals 200 times, which is too long for the suite;
see [its results](docs/ACCEPTANCE.md#shells-that-end-without-the-exit-hook). Useful
variables:

| Variable | Effect |
| --- | --- |
| `EXPIPE_TEST_ZSH` | zsh binary for the child shells |
| `EXPIPE_TEST_REAL_BIN` | real CLI for the end-to-end tests (default `bin/expipe`) |
| `EXPIPE_TEST_REAL=0` | skip the end-to-end tests on purpose |
| `EXPIPE_TEST_REQUIRE_REAL=1` | fail if the end-to-end tests do not run or any test is skipped |
| `EXPIPE_TEST_PROBE_TIMEOUT` | seconds for the check of the real CLI (default 60) |
| `EXPIPE_TEST_TIMEOUT` | seconds per wait (default 10) |
| `EXPIPE_TEST_START_TIMEOUT` | compatibility suite: seconds for the first start of Oh My Zsh or Powerlevel10k in a test (default 30) |
| `EXPIPE_TEST_LIMIT` | seconds per Zsh test (default 180) |
| `EXPIPE_TEST_KEEP=1` | keep the temporary directories |

For another Zsh, set `EXPIPE_ZSH` to its path or command name:
`EXPIPE_ZSH=/bin/zsh make test`, or `make test EXPIPE_ZSH=/bin/zsh`. It applies to
`test`, `test-zsh`, `test-editor`, `test-compat`, `smoke` and the targets made of these,
such as `ci`.

- `EXPIPE_ZSH` (default `zsh`) runs the scripts and is also the shell under test.
- `EXPIPE_TEST_ZSH` names only the shell under test and goes first for that. Without
  `make` it is the only one of the two that counts; its default is the first `zsh` on
  `PATH`.
- `ZSH` in the environment is ignored, because Oh My Zsh exports it as its directory.
  On the command line, `make test ZSH=/bin/zsh` still means `EXPIPE_ZSH`.

The end-to-end tests (`*_real_*`) need `elixir` and a built CLI. The runner
checks the CLI once before it starts; `zsh test/zsh/run.zsh --probe` runs only
this check.

- No `elixir` on `PATH`, or no build yet: the tests are skipped with a reason,
  and the summary line says that the run is incomplete.
- A CLI that is there but gives a wrong result, fails or hangs, or an
  `EXPIPE_TEST_REAL_BIN` that is not an executable file: the run fails.
- With `EXPIPE_TEST_REQUIRE_REAL=1`, every skip is a failure, and so is a
  selection without end-to-end tests. `make test`, the container run and CI
  use this setting.

The examples in [docs/COOKBOOK.md](docs/COOKBOOK.md) are tests, too:
`zsh test/zsh/run.zsh cookbook` types each one at a real prompt and compares the
output. The format of the blocks is described
[in the cookbook](docs/COOKBOOK.md#the-data-and-how-the-examples-are-tested). When
you add an example, continue the numbering and change `K_COUNT` in
`test/zsh/cookbook.test.zsh`.

The examples in the README are tests as well: `zsh test/zsh/run.zsh readme` types and pastes
them and runs the script example with `sh`. The second word after the opening backticks, such
as `example` or `output`, tells the test what a block is; the top of
`test/zsh/readme.test.zsh` lists these words. When you add or remove an example, change
`R_COUNT` there.

Do not put a comment into a block of commands (```` ```sh ````) in a document. An interactive
Zsh has comments off by default and would pass `#` and the words after it to the command.
`test/expipe/doc_commands_test.exs` finds them; explain the command outside the block.

To work on the editor integration without Elixir, run `make test-editor`. It
skips the end-to-end tests even when a CLI exists.

## Tests with real Zsh frameworks and plugins

| Command | What it does |
| --- | --- |
| `make fetch-compat` | Downloads the pinned archives, checks them, and puts them into `_build/compat` |
| `make test-compat` | The complete suite; no network, fails if something is missing |
| `make test-compat COMPAT_TESTS=K01` | The core cases only |
| `make test-compat COMPAT_TESTS='K03 K04 K05 K06'` | Plugin managers, fzf, Atuin and other history tools only |
| `make test-compat-quick` | A part of the suite, for a change of the plugin |
| `zsh scripts/bench-compat.zsh` | Enter to next prompt, with and without expipe |
| `zsh scripts/bench-compat.zsh 50 omz` | 50 samples, one setup: `plain`, `omz` or `p10k_full` |

The first start of a framework in a test has a limit of its own, because it writes caches
and can be slow on a machine that has just started. All other waits have the usual one. If a
shell does not get to its first prompt, the message lists the phases of its start with their
times, and the processes that were alive then. The later tests with the same configuration
and load order then fail at once, with `not started` and the name of that test: look there.
The line `# slowest start of a shell` at the end of a run shows how near the limit it came.

fzf and Atuin run as real programs, which are 19 MB of the download on macOS and up to 26 MB on
Linux. fzf asks the terminal for the cursor position, and `c_tool` in
`test/compat/lib.zsh` answers; use it, and `c_tool_end`, in a new test with such a program.
Say in [docs/COMPATIBILITY.md](docs/COMPATIBILITY.md#what-the-results-mean) what of a new test
is real and what is simulated.

`c_session` takes directories that `compaudit` calls insecure out of `fpath`, and the run names
them at its start. Otherwise `compinit`, which zinit and zsh-autocomplete call, would ask a question
and wait for a key, as it did on GitHub's Ubuntu runner.

`make test` needs neither the network nor this cache. A defect found here also
gets a regression test in `test/zsh/` that reproduces it without the plugin.
To update a version, change `test/compat/manifest` and the versions in
[docs/COMPATIBILITY.md](docs/COMPATIBILITY.md), and run the complete suite.
With `EXPIPE_TEST_SUITE=DIR`, the runner takes the tests from another directory.

## Linux check in a container

```sh
make test-container
make test-container BASE_IMAGE=docker.io/hexpm/elixir:1.18.4-erlang-27.3.4.16-debian-trixie-20260824-slim
make test-container CONTAINER_ENGINE=docker
```

This builds `test/container/Containerfile` (a `hexpm/elixir` Debian image
plus zsh, make, gcc and git), copies the checkout into the container without `_build`,
`bin`, `tmp` and `.git`, and runs `make build && make test` as an unprivileged user
with `--network none`. A skipped test of the Zsh suite fails this run, too. ExUnit does
not fail on a skip; it skips two tests here: the archive of `local-formula.sh`, which
needs a git checkout, and the typed part of the tap's install test, which needs
`python3`. The network is used only while building the image.
`scripts/container-test.sh` also accepts a different command, for example
`scripts/container-test.sh 'make build && make bench'`. To run the sanitizer
tests there, use `scripts/container-test.sh 'make test-client-sanitize'`.

Where containers run in a virtual machine, as on macOS, its clock can be wrong after the
computer has slept, and be corrected in the middle of a run. Compare `date -u` in a container
with that of the computer before a run, and restart the machine if they differ.

The platforms with recorded local runs are listed in
[docs/ACCEPTANCE.md](docs/ACCEPTANCE.md#platform-runs).

## What CI runs

To keep the wait short and the use of runners small, `.github/workflows/ci.yml` runs one
Linux job (Ubuntu 24.04, Elixir 1.20 / OTP 29) for a push to `main` or to a pull request, and
everything else only by hand. The job `check` chooses its steps for a pull request from all
paths that differ from its base, not only from those of the last push. So a branch that
touches the test harness, the `Makefile` or anything under `.github/` gets all three steps on
every push, also if the last one only changes prose.

| Event | What runs | Runner minutes |
| --- | --- | ---: |
| Draft pull request | nothing | 0 |
| Only documents changed, also examples of the cookbook, but not their data in `test/fixtures/` | `make ci-docs` | about 2 |
| Code, tests, launchers, packaging, anything unknown | `make ci` | about 16 |
| Native client | the same and `make test-client-sanitize` | about 17 |
| Zsh plugin, compatibility suite | `make ci` and `make test-compat-quick` | about 22 |
| Anything under `.github/`, `Makefile`, `mix.exs`, test harness | all three | about 22 |
| Draft becomes ready for review | as above, by the changed paths | 2 to 22 |
| Push to `main` | all three | about 22 |
| By hand, scope `check` | all three | about 22 |
| By hand, scope `full` | the complete matrix: Linux with OTP 26, 27, 28 and 29, macOS, the compatibility suite | about 130 |

The numbers come from the private development record, which readers cannot inspect: expipe was
first developed [in a private
repository](docs/AI_DEVELOPMENT.md#why-the-public-history-starts-with-the-first-release-candidate).
Every job is counted up to the next full minute. Measured on 2026-12-29: `make ci` alone
took 10 minutes 6 seconds as a job, the sanitizer step 28 seconds, the quick compatibility
run 3 minutes 20 seconds, and the seven jobs of the complete matrix 69 minutes 45 seconds
together, 16 of the 74 counted minutes on macOS. The other numbers are estimates from
these. The suites have grown since: on one Mac `make ci` went from 9 to 15 minutes and the quick
compatibility run from 4 to about 6 minutes, and the complete compatibility suite now takes 44. The table allows for that, but
only the complete matrix was measured on GitHub's runners, on 2027-01-01: its seven jobs took 127 minutes
together, or 131 counted ones, 33 of them on macOS, without the two attempts that failed. Also since then the macOS job runs one ExUnit case per core
(`EXPIPE_TEST_MAX_CASES`) instead of two, which is expected to take longer and was not
measured for this table; the Linux jobs keep ExUnit's default.

The job with the complete compatibility suite is stopped after 75 minutes, not after 45 as before:
the suite has grown to 517 tests. Without the four of the first start of a framework it took
44 minutes on a Mac (M1 Pro). The limit of
each test is the same as before.

The job `check`, and the macOS job and the four Ubuntu jobs of the complete matrix, are stopped after 45
minutes, not after 30 as before: there are 716 ExUnit and 395 Zsh tests now, and were 589 and 263. On 2027-01-01 the macOS job took
26 and 27 minutes; with 0.1.0-rc.1 it took 11. The Ubuntu jobs took 12.5 to 14 minutes, and the one with the
complete compatibility suite 39 and 43
([details](docs/ACCEPTANCE.md#the-complete-tree-2027-01-01)).

`scripts/ci-changes.sh` holds the rules. Ask it what a branch would get:

```sh
scripts/ci-changes.sh "$(git merge-base main HEAD)" HEAD
```

**The same on your machine.** These are the commands of the job, so run them before you
push:

| Command | When |
| --- | --- |
| `make ci` | After a change of code: check, build with the native client, test, smoke |
| `make ci-docs` | After a change of documents only; about a minute |
| `make test-client-sanitize` | After a change of the client |
| `make fetch-compat test-compat-quick` | After a change of the plugin; the first target downloads |

`make test-docs`, a part of `make ci-docs`, runs the tests that read a document.
`scripts/doc-tests.sh` finds them: a test file counts if its code names a document
(`*.md`, `docs`, `LICENSE`). Name the document in the test file itself, not in a helper. Do
not put its path together from pieces, or the script cannot see it.

**Drafts.** Open a pull request as a draft while you work on it. It starts no runner until
you mark it as ready for review, and then its changes are checked.

**A first contribution.** GitHub can hold back the checks of somebody who is new to the
repository until a maintainer approves them. If your pull request shows no result, that is a
likely reason; the [commands above](#what-ci-runs) work on your machine meanwhile.

**Another base.** Changing the base of a pull request starts no run and keeps the result of
the comparison with the old base. Push, or close and reopen the pull request, to check it
against the new one.

**The complete matrix** runs only when somebody with write access starts it, on any branch
of this repository:

```sh
gh workflow run ci.yml --ref BRANCH -f scope=full
```

Do this for a change that can behave differently on macOS or with an older OTP
release, because the automatic job sees neither. If you have no write access, say in the
pull request that the change needs it. The run is mandatory before every release candidate
and release: see [docs/RELEASING.md](docs/RELEASING.md).

**On `main`** every push runs all steps of the one Linux job, whatever it changed. A newer
push cancels the run of an older one, and its own run covers the whole tree, so nothing is
left unchecked. `[skip ci]` in the
message of the last commit of a push skips the run altogether. Use it only to merge pull
requests whose combined tree has passed the complete matrix. In a pull request a check that
is skipped this way stays pending: if `check` is ever made a required check, a pull request
whose last commit says `[skip ci]` cannot be merged until another commit is pushed.

## Propose a change

1. For a change of behavior open an issue first and describe the problem. What expipe
   cannot do today is listed under
   [known limitations](docs/TROUBLESHOOTING.md#known-limitations). A fix or a better sentence needs
   no issue.
2. Work on a branch, in a fork if you have no write access. For a defect write the test that
   fails first, then the fix. Never weaken or skip a test to get a green run.
3. Follow the [test rules](#test-rules) and the [style](#style): acceptance IDs in test
   names, synthetic data, no network, nothing that holds on your machine only (paths,
   user names, installed locales, speed).
4. Change the documents together with the behavior: the rule in
   [SPEC.md](docs/SPEC.md), the case and the coverage matrix in
   [ACCEPTANCE.md](docs/ACCEPTANCE.md), and an entry under `[Unreleased]` in
   [CHANGELOG.md](CHANGELOG.md) if users notice the change. Add that section if it is
   not there.
5. Run the [commands of the CI job](#what-ci-runs) for your change.
6. Open a pull request against `main`. Say what changes and why, what you ran, on which
   system, what you did not test, and whether you used AI tools. [CI](#what-ci-runs) runs
   the suite on Linux only; say so if the change needs macOS or an older OTP release.

By contributing you agree that your contribution is licensed under the [MIT license](LICENSE),
and you confirm that you have the right to submit it. If you copied or adapted a part of it,
say from where, name its license, and add it to
[THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md). There is no agreement to sign.

Report vulnerabilities [privately](SECURITY.md), not in an issue or a pull request.
Maintainers find the release procedure in [docs/RELEASING.md](docs/RELEASING.md).

## Contributions made with AI tools

They are welcome, under a few rules. No person has read all of expipe's existing code
([how it was built](docs/AI_DEVELOPMENT.md#limits)). For contributions the rule is stricter,
because a change has to be explained by the person who submits it.

- **You are responsible for every line you submit.** Understand it, test it, and be able to
  explain it in the review. Do not submit bulk output that you have not read.
- **Say that you used AI tools, and for what.** One line in the pull request is enough.
  `Co-Authored-By` lines in the commits are welcome but not required.
- **The same [test rules](#test-rules) apply.** "The assistant says it works" is not a test
  result. Give the commands that you ran and what they printed.
- **Check a report before you send it.** Reproduce the problem with the real expipe, and
  describe what you saw yourself.
- **Keep private data and other people's code out,** also when a tool puts them there.

## Interactive benchmark

| Command | What it does |
| --- | --- |
| `sh scripts/bench-interactive.sh --selftest` | Checks the measurement itself |
| `make bench-interactive` | 100 timed calls per case |
| `sh scripts/bench-interactive.sh --runs 200 --out DIR` | More calls; keeps samples and report |

The script itself does not build expipe; run `make build` first. The method and recorded
results are in [docs/ACCEPTANCE.md](docs/ACCEPTANCE.md#benchmark). The script fails if a call
gives a wrong result or if a call that should be warm was not served by the
runtime; it never fails because of a time. Run the self-test after a change to
`bench/ptybench.c`. When you publish figures, run the benchmark twice, keep the
header of the report, and say what else the machine was doing.

## Terminal demonstration

`docs/demo/demo.gif` in the README is a recording of a real session.
`docs/demo/record.py` (Python 3, standard library only) types it into an
interactive Zsh with a temporary home and writes `docs/demo/demo.cast`;
[agg](https://github.com/asciinema/agg) renders the GIF. Only maintainers need
these tools. Nothing else in the project uses them.

Two downloads are needed. `tmp/` in the checkout is ignored by git and a good place for
both, but `make clean` empties it:

- agg 1.9.0, the plain binary from its
  [release page](https://github.com/asciinema/agg/releases/tag/v1.9.0), as `tmp/agg`;
- the font JetBrains Mono 2.304, `JetBrainsMono-2.304.zip` from its
  [release page](https://github.com/JetBrains/JetBrainsMono/releases/tag/v2.304). It is
  licensed under the SIL Open Font License 1.1 (`OFL.txt` in the archive). Do not
  install it, and do not commit it.

```sh
chmod +x tmp/agg
unzip JetBrainsMono-2.304.zip -d tmp/JetBrainsMono-2.304
make demo AGG=tmp/agg
```

If the `.ttf` files are elsewhere, add `DEMO_FONT_DIR=DIR`.

The GIF is published, so render it only with a font whose license allows that. The
licenses of some system fonts do not; that of Apple's SF Mono is one. By default agg takes
the first font of a list that the machine has, so `make demo` names one family, JetBrains
Mono NL (the variant without ligatures), and stops if it is not there.

To render the existing recording again, without a new one:

```sh
tmp/agg -q --theme github-dark --font-size 28 --last-frame-duration 4 \
  --font-dir tmp/JetBrainsMono-2.304/fonts/ttf --font-family 'JetBrains Mono NL' \
  docs/demo/demo.cast docs/demo/demo.gif
```

The committed GIF was made with this command. The recording stops with
an error if an expected result does not appear, or if the output contains the
temporary paths, your home directory or the host name. Look at the GIF before you
commit it, and update the text version in the README if the session changed. The
bottom row, which shows the special keys, is written by the script and is not part
of the shell. Pauses between Enter and a result are real, so record on a quiet
machine.

## Test rules

**A new Zsh test.** The helpers `t_*` are in `test/zsh/lib.zsh`, whose first lines explain the
harness. Copy a similar test: `editor.test.zsh` uses a fake CLI, `e2e.test.zsh` the real one.
Name it `test_ID_what_it_shows`, and run it alone with `zsh test/zsh/run.zsh ID_what_it_shows`.

- Every test runs under a temporary `HOME` (and `ZDOTDIR` and `HISTFILE` for
  Zsh sessions). Never read or write the real shell configuration, history or
  key bindings.
- A test that can start a resident runtime uses a runtime directory of its own,
  never the one of your shell. Create it directly below `/tmp` with a short name,
  because the path of a Unix socket is limited to about 100 bytes and a
  temporary directory inside `TMPDIR` can be too long. An interrupted `mix test` cannot
  clean up. Its VMs then end by themselves after some seconds, because they watch the
  VM of the tests; directories `/tmp/xp-*` may stay.
- No test may leave a VM behind, also when it fails. `Expipe.RuntimeCase` and the
  Zsh runner end the VMs of a test; the runner fails a passing test that left one.
- `t_exit` in the Zsh suite types Ctrl+D and fails the test if the shell does not
  end, so clear the editor first (`t_cancel` for text with several lines; it types
  Ctrl+C so that Zsh notices it also right after a prompt). The runner
  ends a session that a test left open and fails the test if that is not possible.
  A shell that crashes or is killed fails the test, too, unless it crashes only
  after its last exit hook. If a test does that on purpose, it calls `t_dies` first, and
  so does a test whose shell ends with `exec` of another program, by an `exit` in a
  function, or with an EXIT trap of its own: these look the same. A test that
  deletes a pty itself calls `_t_ended` before, unless it has called `t_dies`. The
  runner also fails a test that calls an unknown command, and one that asserted
  nothing. Only the helpers, such as `t_eq` and `t_visible`, are counted, so
  `[[ ... ]] || t_fail` alone is not enough.
- A limit in seconds that belongs to the product is real time, also on a busy machine.
  Do not let many short sleeps race it, because their delays add up; use one timer
  that starts at a known state. `Expipe.ProcessCase.sh/3` gives the real client more
  time to start a runtime than the 5 seconds of the product; a test about that limit
  passes its own `EXPIPE_START_TIMEOUT`.
- A wait in the Zsh suite takes its limit from `t_clock()`, not from `EPOCHREALTIME` or
  `SECONDS`, which jump when the clock is set or the computer has slept. `t_clock()` leaves
  such a jump out, but it is right only in a loop that looks often: a longer pause between
  two looks counts as one second. A poll that can block for longer says so right after it,
  as `_w_info` does with `t_clock(3)`.
- No network access in tests. Use synthetic fixtures only; never real logs,
  credentials or API responses.
- Interactive behavior is tested in a real `zsh -d -i` inside a pseudo-terminal
  (`zsh/zpty`), with a spy CLI that records argv, stdin and invocation count,
  and again with the real CLI. A spy alone does not prove evaluation.
- Put the acceptance ID in the test name (`A07`, `B11`, `H6`, `W08`). Update the
  coverage matrix in [docs/ACCEPTANCE.md](docs/ACCEPTANCE.md) when you add or
  rename a test. A row that ends in `...` stands for further tests with the same ID.
- Mark a feature as working only after a test or a recorded run shows it.

## Style

- Elixir: `mix format`; no compiler warnings (`make check`).
- Shell: POSIX `sh` for the launchers in `libexec/` and scripts named `*.sh`; the
  plugin and the pty harness are Zsh. Keep the plugin free of external commands
  on the Enter path.
- C: C99 and POSIX, libc only, no warnings with `-Wall -Wextra -Wpedantic`. Keep
  the rules at the top of `client/expipe.c`.
- Protocol: a change to the frames that an older client or runtime cannot read
  needs a new version number. `S` and `T` never change.
- Small, reviewable changes. When behavior is ambiguous, write the decision
  next to the rule in [docs/SPEC.md](docs/SPEC.md).
