# expipe documentation

expipe lets you continue a shell command in Elixir: type the command, press §, and write
the rest of the line in Elixir. The [README](../README.md) shows how that looks. This page
lists the other documents and says where to start.

## Where to start

- **You want to see whether expipe is for you.** Read the [README](../README.md), then
  [when to use something else](COOKBOOK.md#when-to-use-something-else) and the
  [known limitations](TROUBLESHOOTING.md#known-limitations).
- **You are new and want to use it.** [Install it](INSTALL.md), then type the first examples
  of the [cookbook](COOKBOOK.md). It explains the Elixir that you need. If a line does not do
  what you expect, look at [troubleshooting](TROUBLESHOOTING.md).
- **You use it every day.** [Using expipe](USAGE.md) has the settings, exit statuses,
  history and the resident runtime.
  [Compatibility](COMPATIBILITY.md) covers Oh My Zsh, Powerlevel10k and other plugins.
- **You know Zsh or Elixir and want to know how it works.** Start with the
  [design notes](DESIGN.md). The [behavior contract](SPEC.md) has the exact rules, and the
  [protocol](PROTOCOL.md) describes the VM that stays with a shell.
- **You want to change something.** [CONTRIBUTING.md](../CONTRIBUTING.md) explains the build
  and the tests; then read the [contract](SPEC.md), the [design notes](DESIGN.md) and the
  [acceptance cases](ACCEPTANCE.md). Maintainers find the release steps in
  [RELEASING.md](RELEASING.md).
- **You are interested in how it was developed with AI agents.** Read
  [how expipe was built](AI_DEVELOPMENT.md). [AGENTS.md](../AGENTS.md) is the brief that the
  agents work with, and the [acceptance cases](ACCEPTANCE.md) show what was checked.

## All documents

### For users

| Document | Content |
| --- | --- |
| [README](../README.md) | What expipe does, a short installation, first examples, the main limits |
| [Installing](INSTALL.md) | Requirements, installation from source and with Homebrew, upgrade, removal |
| [Cookbook](COOKBOOK.md) | 42 tested examples, and Elixir for people who know Bash, awk, jq or Python |
| [Using expipe](USAGE.md) | The reference: CLI, helpers, output, settings, exit statuses, history, trust boundary |
| [Troubleshooting](TROUBLESHOOTING.md) | Messages and what to do about them; the known limitations |
| [Compatibility](COMPATIBILITY.md) | Which Zsh frameworks, prompts and plugins were tested, and what was found |
| [Security policy](../SECURITY.md) | How to report a vulnerability |
| [Changelog](../CHANGELOG.md) | What each version contains |
| [Release notes](releases) | The text of each release, one file per version |

### For developers

| Document | Content |
| --- | --- |
| [Behavior contract](SPEC.md) | What expipe must do, with the decisions and their dates |
| [Design notes](DESIGN.md) | How the plugin, the client and the runtime work, and why |
| [Runtime protocol](PROTOCOL.md) | Start, frames, limits and end of the resident runtime |
| [Acceptance cases](ACCEPTANCE.md) | The cases, the tests that cover them, platform runs and benchmarks |
| [Contributing](../CONTRIBUTING.md) | Build, tests, CI, and the rules for changes |
| [Releasing](RELEASING.md) | The steps of a release, for maintainers |
| [Homebrew packaging](../packaging/homebrew/README.md) | How the formula and the tap are made and tested |
| [How expipe was built](AI_DEVELOPMENT.md) | The development with AI coding agents |
| [AGENTS.md](../AGENTS.md) | The brief for coding agents that work in this repository |
| [Third-party notices](../THIRD_PARTY_NOTICES.md) | Material from others, test downloads and their licenses |
