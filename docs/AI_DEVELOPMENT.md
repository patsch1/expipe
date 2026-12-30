# How expipe was built

expipe is a tool for people who want to use Elixir in their daily work in the shell. This
page is about how it was made: AI coding agents designed it and wrote the code, the tests
and the documents, a second AI system reviewed the code, and one person, Patrick Schiffler,
directed the work.

**What no person has done.** The maintainer did not write code or documents by hand, and he
has not reviewed the code line by line. There was no security audit by a person.

The page describes the working method, what it achieved, five episodes from the project in
which something went wrong, and the limits.

| Role | Who | What |
| --- | --- | --- |
| Maintainer | Patrick Schiffler | The idea, the requirements, limits and priorities; uses expipe in his own terminal; judges results and reports; decides what is merged and released |
| Orchestrating agent | Claude Code; its commits name the model Claude Fable 5.2 | Architecture, planning, written briefs, verification, measurements, Git and GitHub; the commits of the first version and of the resident runtime name this model, one of them together with Claude Opus 5.6 |
| Implementing agents | Claude Code; most of their commits name the model Claude Opus 5.6 | Changes to code, tests and documents, usually from a written brief in a Git worktree and branch of their own |
| Second AI system | OpenAI Codex | Independent reviews of code that Claude had written (statement of the maintainer) |
| Reviewing agents | AI agents that had not written the change | Reviews of changes before a merge, and usability reviews in the role of a first-time user |

expipe itself contains no AI and [needs none to run](#expipe-needs-no-ai-to-run).

## Why the public history starts with the first release candidate

expipe was first developed in a private repository. That repository holds the original
commits, development branches, reviews, issues and CI runs. For publication a separate,
cleaned state was prepared, and the public Git history begins with it, as the first release
candidate.

The private development history is not publicly visible. Personal data and internal
development artifacts were deliberately kept out of the public repository.

## Where the statements on this page come from

There are three sources, and they are not equally easy to check:

- **This repository.** Code, tests and documents. Where the page links to a file or names a
  test, you can look for yourself.
- **The private development record.** The commits, issues, pull requests and CI runs of the
  private repository. Counts of commits, the course of the reviews and most of what the
  examples tell come from there. Readers cannot inspect it.
- **The maintainer.** Only he can know where the idea came from, how he uses expipe, and what
  he did and did not do himself. That OpenAI Codex did independent reviews is his statement,
  too.

One rule holds for all reviews: the private record does not name the system of a reviewer, so
this page attributes no single review or finding to a system.

"Reviewer" and "first-time user" on this page always mean an AI system. No person had one of
these roles. This page was written by an AI agent, too.

## How the work was organized

### From an idea to a specification

According to the maintainer, the idea came from a need of his own. He wanted to process the
output of shell commands with Elixir instead of `jq` and `awk`, directly at the prompt and
with one key. His keyboard has a § key.

The work began on 2026-12-27 with documents, not with code: a README that described the
intended experience, a [behavior contract](SPEC.md), [acceptance cases](ACCEPTANCE.md) with
identifiers such as `B03`, and a prompt for the agent that was to implement them. That
prompt is still in [AGENTS.md](../AGENTS.md). The maintainer says that he wrote none of
these documents by hand. Which AI assistant drafted these first ones is not recorded.

### Steps

The larger steps usually began with a written brief: goals, acceptance criteria, and explicit
limits, for example that nothing is merged, tagged or published without approval. In this
order:

1. The first version: CLI, Zsh plugin, tests, documents.
2. Fixes for the first review, and the resident runtime with its native client.
3. Everything around the core: the cookbook, the first use, installation, Zsh frameworks, all
   supported OTP releases.
4. A feature freeze, to repair defects in the runtime, the plugin and the test harness.
5. A limit for every step around an evaluation, and a much smaller CI run per push.
6. Tests that depended on the speed of the machine.
7. The preparation of the release: README, documentation, packaging, licensing, this page.

The first six steps took from 2026-12-27 to 2026-12-29. expipe is a very young project.

The division of labor changed over time. According to the private development record, the
commits of the first version name only Claude Fable 5.2 as their co-author, and so do all but
one of those that built the resident runtime. From the third step on, most changes were
delegated to agents running Claude Opus 5.6. Several of them could work at the same time,
because they usually had separate worktrees and branches. Of the 346 commits up to the evening
of 2026-12-29, 184 name Claude Opus 5.6 and 78 name Claude Fable 5.2; one of them names both.
Of the 85 without such a line, 83 are merges, and two hold the original specification. These
are counts of commits. They say nothing about shares of the code.

The model names on this page are those of the `Co-Authored-By` lines of these commits. Such a
line is written by the agent that makes the commit; nobody checked it against a record of
the provider. Planning documents and the names given to agents do not always agree with it:
the brief for the first corrections and the resident runtime, for example, is headed as a
brief for Opus, and the commits of that work name Claude Fable 5.2. Where the two differ,
this page follows the commits and does not claim more than they show.

### Reviews

The first version was reviewed before it was merged. That review found two ways in which the
plugin could make Zsh overwrite a file, and one in which a command that the user's history
filter had rejected was stored in the history anyway. The regression tests are still there,
for example `test_C04_executable_nested_marker_refused` in
[editor.test.zsh](../test/zsh/editor.test.zsh) and the `test_H4_foreign_hook_*` tests in
[history.test.zsh](../test/zsh/history.test.zsh). The same review asked for much faster calls.
That led to the resident runtime, which the original specification had deliberately put off.

Later rounds followed the same pattern. A finding gets a priority and, if it is not fixed at
once, an issue. The rule for a fix is a regression test that was seen to fail without it.
Reviewers were asked to check this by taking fixes out again. For the
[cleanup deadlines](#cleaning-up-without-waiting-forever), for example, two reviews reverted
every part of the change and looked for the test that noticed.

Another agent played a user who sees expipe for the first time and has only the introductory
documents. It completed all seven of its tasks, but reported what would make a newcomer give
up: a pasted line that was refused because of its final newline, or a compiler message where
the real mistake was `> out.txt` after the Elixir part. The fixes became the
[acceptance cases for the first use](ACCEPTANCE.md#u--first-use), and the README was
rewritten.

During the release preparation six more agents tried expipe from its documents alone, each in
a different role. Their reports led to corrections in the README and the guides. Two more
agents then reviewed the release preparation as a whole.

Before publication, seven AI agents with fresh contexts reviewed the tree that was to become
public: the README, the technical documents, this page, privacy and the separation from the
private history, packaging, licensing, and whether a fresh clone builds and passes its checks.
Most of their findings were corrected; others are listed as known limitations or were left
as they are by the maintainer's decision. This paragraph was written before the last of those
corrections was verified.

### Tests against the real thing

Reports by agents were not taken as proof; claims had to rest on a test run. The Zsh suite
types into an interactive Zsh in a pseudo-terminal, reads the screen and the history, and runs
its end-to-end cases against a real Erlang VM. The tests of the runtime start real VMs and
stop, block and kill them. The examples in the [cookbook](COOKBOOK.md) and the README are
typed at a prompt by the test suite, and their output is compared with the document. Test
names carry the identifiers of the [acceptance cases](ACCEPTANCE.md#coverage-matrix).

The complete CI matrix covers Erlang/OTP 26 to 29 on Linux, macOS, and a suite with [real
Zsh frameworks and plugins](COMPATIBILITY.md). [ACCEPTANCE.md](ACCEPTANCE.md#platform-runs)
records what ran where, including failures whose cause was not found and platforms that
nobody has tried.

## What this achieved

On the evening of 2026-12-29, two days after the first commit and before the preparation of
the release, there was

- a Zsh plugin, a CLI, a resident runtime with its own protocol, and a native client in C;
- a warm call with a median of 9 to 17 ms from Enter to the next prompt on an Apple M1 Pro,
  where a call that starts its own VM takes 227 to 233 ms, measured before the last runtime
  change, which cost less than 0.1 ms per call ([method and figures](ACCEPTANCE.md#benchmark));
- a test suite with 516 ExUnit tests and 260 tests in an interactive Zsh, and a complete CI
  matrix in which all jobs passed, after two complete runs on the same day had failed in macOS
  jobs (the [platform runs](ACCEPTANCE.md#platform-runs) have the figures of each platform;
  the CI runs themselves belong to the private development record);
- tests with seven Zsh frameworks, prompts and plugins, which exposed defects in expipe that
  its own tests had not;
- a cookbook of 42 examples that run as tests.

Three things mattered most. The requirements were written down as cases that a test can
check. Most larger changes were reviewed by agents that had not written them, and according to
the maintainer one of the reviewers was a different AI system. And the direction came from a
person who used the result: the first example below began at his prompt. In this sense the
project also shows what AI-assisted development with several models, mutual reviews, automated
tests and human product direction can do today, and the examples show where it fell short.

## Five examples

The course of these episodes comes from the private development record. The tests and
documents that they left behind are in this repository.

### A key that worked only once

The § key first inserted ` |> ` only directly after the shell command. That was no accident:
the specification said so, and a test checked it. According to the maintainer, he noticed
in his own terminal that he pressed the key again to add another Elixir stage, and got a
literal §.

The specification was wrong, not the code, so no test could complain. The observation was
turned into acceptance criteria, and the key now also works after a complete Elixir term, with
a few documented exceptions ([behavior contract](SPEC.md#1-user-interaction), tests `U08` in
[editor.test.zsh](../test/zsh/editor.test.zsh) and
[scan.test.zsh](../test/zsh/scan.test.zsh)). A reviewing agent then compared the new scanner
with Elixir's own tokenizer on 420,000 random token sequences. It found no operator inserted
inside a string or a comment, but it did find that one press could take up to 1.4 seconds on
very long lines. That was fixed, too: in an Elixir part of more than 2,000 characters the key
is literal.

### Whose socket is it?

Each interactive shell has its own Elixir VM, which listens on a socket file. If several VMs
started at the same moment while the file of a dead one was still there, two of them could
believe that the new file was theirs. One stayed behind, unreachable, for up to ten minutes.
When it ended, it removed the files of the VM that served the shell.

No review had found this. A macOS CI job for an unrelated change failed, and its log showed
two VMs that had both started. A test in which four processes of one VM open the same socket
at the same moment got two owners in 987 of 1,000 rounds; four real VMs that opened it at
agreed instants did so in 24 of 400. Now a VM first listens under a name that only it uses,
and so knows for certain which file is its own. After that, neither test found two owners.

A test of the first kind, with 100 rounds, is in this repository: "each knows whether the
socket is its own" in
[runtime_endpoint_test.exs](../test/expipe/runtime_endpoint_test.exs). The
[design notes](DESIGN.md#resident-runtime) explain the solution and the rejected
alternatives. The review of that fix found a relative of the defect: a signal at the wrong
moment could still make a VM delete the files of its successor.

### Cleaning up without waiting forever

What happens when an expression reads from a pipe that nobody writes to? At first the VM did
not end by any ordinary means. It survived Ctrl+C, a stop command and the end of its shell.
The opposite mistake existed as well: a VM that was ending waited only 1.5 seconds, so a slow
reader such as a pager could lose the last part of a result.

This took several rounds. The first fix set a deadline that was too strict for a call that
had defined thousands of modules. A review found that. The correction then had no limit once
the client had left, and a second review found that. A final review found further steps that
could wait forever, for example for an output device that the expression had left blocked. Two
of the defects in this story were introduced by a fix, and a review found each of them before
the merge.

The cases are now in [runtime_blocked_test.exs](../test/expipe/runtime_blocked_test.exs),
[runtime_slow_reader_test.exs](../test/expipe/runtime_slow_reader_test.exs) and
[runtime_cleanup_test.exs](../test/expipe/runtime_cleanup_test.exs).

### Tests that passed until the machine was slow

Several tests waited for a fixed time and then looked at the result. They passed locally and
failed now and then on a slower CI runner. The first repair only waited longer. Later the
pause was replaced with an event that shows that the second VM has given up. The macOS CI job
now runs one ExUnit case per processor core instead of two, because most tests of the runtime
start VMs of their own.

One test is the clearest case. It made a hundred short sleeps that had to finish within a
limit of 3 seconds in the product. On a busy machine the delays added up, and the test failed
although the product did what its documents say. The new version, "also if a device was
computing when the whole VM was stopped" in
[runtime_cleanup_test.exs](../test/expipe/runtime_cleanup_test.exs), waits for explicit
signals and uses a single timer. To show that it still catches the original defect, the agent
broke the runtime on purpose, and the test failed 10 out of 10 times. A similar race was
removed from the Zsh suites: a call right after a cancelled one could come too early for the
next VM.

An agent had already noticed that an earlier version, with two hundred sleeps, was too slow on
a busy machine, and had halved their number. That made the failure rarer but left the race in
place. The change that the test belonged to had been reviewed twice. For the failures on the
CI runner the record names a likely cause, not a proven one. The lesson is now one of the
[test rules](../CONTRIBUTING.md#test-rules).

### CI that costs less

CI minutes were limited in the private repository, and agents push often. The workflow had
grown to seven jobs and about 63 runner minutes per push on the integrated branch. Now a push
starts one Linux job, whose steps depend on the changed files, and a change of code takes
about 11 minutes. The complete matrix is started by hand and is required before a release.

The price is that a problem on macOS or with an older Erlang/OTP release shows up later. The
[contributing guide](../CONTRIBUTING.md#what-ci-runs) says what runs when.

## Limits

- **No human has read all of the code.** The maintainer judges behavior, results and
  reports. He has not checked the code line by line, and as far as the record shows, nobody
  else has.
- **Reviews by AI systems can share blind spots.** A second model from another company
  reduces that risk only in part.
- **The tests come from the same kind of system as the code.** A wrong idea of what expipe
  should do can be in both. The § key above is an example.
- **AI-written reports can sound more certain than they are.** The documents therefore tie
  claims to recorded runs and list what was not verified.
- **Defects that depend on timing were found late,** some of them only because a CI runner
  was slow. There may be more.
- **There was no security audit by a person.** Reviews found security-relevant defects, such
  as the overwritten files above, but they were not an audit.
- **Tests cannot prove the absence of defects.**

For a user this means: treat expipe like any young open-source tool. Read
[SECURITY.md](../SECURITY.md) and the
[known limitations](TROUBLESHOOTING.md#known-limitations), and
[report](https://github.com/patsch1/expipe/issues/new/choose) what goes wrong.

## expipe needs no AI to run

AI was used to make expipe and is not part of it: there is no model, no API key, no
subscription and no service behind it, and expipe itself sends nothing over a network.

This was checked on 2026-12-30 by a search of `lib/`, `client/`, `libexec/` and
`expipe.plugin.zsh` for network modules and functions, URLs, download programs and API keys.
The only sockets found are Unix sockets, which connect the client with the VM on the same
machine. The runtime uses Erlang's `:gen_tcp` module for them, but always with a local file
as the address, and its launcher removes the settings with which Erlang could open a network
port. [mix.exs](../mix.exs) lists no dependencies. The macOS build of the client links only
the system library.

An expression that you type is ordinary Elixir and can open any connection you tell it to.

## Licensing and provenance

expipe is published under the [MIT license](../LICENSE), with the line "Copyright (c) 2026
Patrick Schiffler and expipe contributors".

Whether, and how far, code generated by AI is protected by copyright is not settled and
differs between countries. Whatever rights the maintainer and the contributors hold are
licensed under MIT.

The repository contains no third-party libraries. What it does contain from others, and what
the tests download, is listed in [THIRD_PARTY_NOTICES.md](../THIRD_PARTY_NOTICES.md). At the
start of the release preparation an AI agent checked the source for copied material:

- It read the code of the plugin, the client, the launchers and most of the CLI and runtime,
  and searched all files for notes about their origin.
- A program compared the text files with the Zsh projects used in the tests, Zsh's own
  functions, Homebrew's developer commands, and nine selected source files of Elixir and
  Erlang/OTP.
- One copied passage turned up: three lines of setup code from the documentation of
  Powerlevel10k (MIT license), in `test/compat/lib.zsh`. One pattern in the test harness,
  `test/zsh/lib.zsh`, is in part the same as one in the source of Powerlevel10k; its origin
  is not established. Both places have a comment that says so.
- Not compared were the rest of Elixir and Erlang/OTP, other C, Elixir and Zsh projects,
  books and blogs. The ExUnit tests and the long documents were not read line by line. Files
  changed later in the release preparation were not all compared again.

Such a check finds literal copies, not rewritten ones, and it cannot prove that no passage
resembles code published elsewhere. If you recognize something, please open an issue. It
will be credited, replaced or removed. None of this is legal advice.

## Contributing with AI tools

Contributions made with AI tools are welcome, and so are contributions made without them.
You are responsible for what you submit, and you should understand it and be able to explain
it. The short policy is in
[CONTRIBUTING.md](../CONTRIBUTING.md#contributions-made-with-ai-tools).
