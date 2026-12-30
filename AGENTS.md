# expipe implementation brief

Read [README.md](README.md), [the behavior contract](docs/SPEC.md) and [the acceptance cases](docs/ACCEPTANCE.md) before changing files. Before changing the client, the runtime or the plugin's session handling, also read [the design notes](docs/DESIGN.md), [the runtime protocol](docs/PROTOCOL.md) and [the benchmark](docs/ACCEPTANCE.md#benchmark). v0.1 and the resident runtime are implemented; build and test commands are in [CONTRIBUTING.md](CONTRIBUTING.md). The product goal is a single keystroke from an interactive shell command into normal Elixir.

## Working in this repository

- Follow the [design constraints](#design-constraints) below and the [test rules](CONTRIBUTING.md#test-rules). For a defect, write the failing test first. Never weaken or skip a test to get a green run.
- While you work, run only the tests that cover the change. Before you hand over, run the [commands of the CI job](CONTRIBUTING.md#what-ci-runs) for it: `make ci` for code, `make ci-docs` for documents. Run one suite at a time, because the interactive tests depend on time.
- Change the documents together with the behavior: the rule in [SPEC.md](docs/SPEC.md), the case in [ACCEPTANCE.md](docs/ACCEPTANCE.md), and [CHANGELOG.md](CHANGELOG.md) if users notice it. Known limitations are described in [TROUBLESHOOTING.md](docs/TROUBLESHOOTING.md#known-limitations); other documents link there.
- Report what you ran, what it printed and what you did not test. Do not call something tested or measured that was not.
- Say in the pull request that AI tools were used, and for what ([policy](CONTRIBUTING.md#contributions-made-with-ai-tools)).
- expipe was first developed in a private repository, and the history here starts with one commit. Decisions and results from that time are in the documents. Explain a reason in words; do not refer to commits, issues or CI runs that are not in this repository.

## Original prompt for v0.1

The prompt and the work sequence below produced v0.1 and are kept for reference; they are not open tasks. The persistent VM that the prompt deferred now exists as the resident runtime.

> Implement expipe v0.1 in this repository. Start with a short plan and a failing interactive test for the one-key workflow. Work through the CLI, Zsh integration, tests and documentation until the acceptance cases pass. Use the smallest design that preserves shell behavior. Verify both the real BEAM and a real interactive Zsh. Report the exact commands run, results, limitations and any untested platforms. Leave Bash and a persistent VM for a later release.

## Work sequence

1. **Prove the shell boundary.** Use a disposable pseudo-terminal and a spy executable. Demonstrate B01, B03, B11 and C04 first. Verify the original history entry early. A raw string split has already failed the quoted-marker case in a preliminary experiment.
2. **Build the standalone CLI.** Keep ingestion, evaluation, helpers and rendering independently testable. Prefer standard Elixir and ExUnit. Avoid a dependency download on every invocation. Cover A01–A12, B12 and CLI errors.
3. **Connect the editor.** Chain existing widgets, handle the shortcut, recognize the boundary and pass the suffix as one quoted argument. Keep ordinary pipelines intact. Exercise all editor cases in an actual interactive Zsh. Include an end-to-end run with the real executable.
4. **Package and document.** Supply explicit install and uninstall steps, a clean-session demo, CLI usage, examples for local logs and API JSON, failure semantics and troubleshooting. Run available checks on Linux and macOS or name the missing coverage.
5. **Measure and hand off.** Record cold-start measurements and limitations. Keep the spec and tests synchronized. Mark only verified features as working.

## Design constraints

- Keep the producer in its original Zsh environment. Preserve its stdin, stdout, stderr and pipeline statuses. Never use a second shell to evaluate the mixed input.
- Treat the suffix as code and stdin as untrusted data. Do not send either to a remote service. Test with synthetic fixtures only.
- Run tests under a temporary home and a temporary runtime directory, and leave no VM running. Avoid writing to real shell configuration, history, global keybindings or network services.
- Prefer small, reviewable changes. Use the acceptance IDs in test names or a short coverage matrix. Document decisions where behavior is ambiguous.
- Do not rely on a stub for what only the real thing can show. The prototype before v0.1, which is not in this repository, verified quoting through a stub only and did not establish runtime correctness, history fidelity or plugin compatibility.
