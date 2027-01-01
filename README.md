# expipe

**Bring Elixir's pipe operator to your shell.**

expipe pipes the output of a shell command into an Elixir expression, right at the Zsh
prompt. Type a command, press **§** or type ` |> `, and continue in Elixir. If you know `Enum`,
`String` and pattern matching, you can use them on logs, JSON and the output of any command.
In scripts, the command `expipe` does the same. Everything runs on your machine.

[![CI](https://github.com/patsch1/expipe/actions/workflows/ci.yml/badge.svg?branch=main)](https://github.com/patsch1/expipe/actions/workflows/ci.yml)
[![Release](https://img.shields.io/github/v/release/patsch1/expipe?include_prereleases)](https://github.com/patsch1/expipe/releases)
[![License: MIT](https://img.shields.io/badge/license-MIT-blue)](LICENSE)

How many lines does [`app.log`](docs/demo/app.log) have at each level?

```text input app.log
2026-12-01T10:00:01Z INFO web started
2026-12-01T10:00:02Z ERROR db timeout after 5000 ms
2026-12-01T10:00:03Z WARN web slow request /api/items 1200 ms
2026-12-01T10:00:04Z ERROR web upstream returned 502
2026-12-01T10:00:05Z INFO web request /api/items 35 ms
```

```sh example
cut -d' ' -f2 app.log |> lines() |> Enum.frequencies()
```

```elixir output
%{"ERROR" => 2, "INFO" => 2, "WARN" => 1}
```

Up to the first `|>` this is your shell, with your aliases, globs and pipes. After it,
everything is Elixir, and nothing in it needs quoting or escaping for the shell.

<!-- AI notice: begin -->

> **Built with AI.** Claude Code designed and wrote expipe's code, tests and documentation,
> with independent code reviews by OpenAI Codex. Patrick Schiffler initiated the project,
> defines the requirements, directs development and maintains the software.
>
> expipe runs entirely locally and requires no AI service, API key or subscription.
>
> [How expipe was built — process, decisions, mistakes and lessons learned](docs/AI_DEVELOPMENT.md)

<!-- AI notice: end -->

<img src="docs/demo/demo.gif" width="790" alt="Terminal recording of three commands. First, cat services.json prints a JSON list of five services. Second, the same command is typed again, the § key adds the pipe operator, and an Elixir expression groups the service names by status. Third, the Up key recalls that line, and two more stages reduce it to the services that are down: db, search.">

<sub>A real session, recorded with 0.1.0-rc.1. After Enter the screen shows
[the command that Zsh runs](#at-the-prompt). The
bottom row, added by the recorder, shows the special keys pressed.</sub>

<details>
<summary>The recording as text</summary>

The lines are shown as typed. `§` inserted the first ` |> ` of the second line, and Up
brought that line back to be extended:

```text session
$ cat services.json
[
  {"name": "web",    "status": "up",   "latency_ms": 35},
  {"name": "db",     "status": "down", "latency_ms": null},
  {"name": "cache",  "status": "up",   "latency_ms": 3},
  {"name": "search", "status": "down", "latency_ms": null},
  {"name": "auth",   "status": "up",   "latency_ms": 12}
]
$ cat services.json |> json() |> Enum.group_by(& &1["status"], & &1["name"])
%{"down" => ["db", "search"], "up" => ["web", "cache", "auth"]}
$ cat services.json |> json() |> Enum.group_by(& &1["status"], & &1["name"]) |> Map.get("down") |> Enum.join(", ")
db, search
```

</details>

## Quick start

You need Zsh 5.9 or a later 5.9.x (`zsh --version`) on macOS or Linux, and
[Homebrew](https://brew.sh), which also installs Elixir. If your shell is Bash, start `zsh`
first. Without Homebrew, install [from source](#from-source). On Linux this is also the
lighter option: Homebrew's Erlang pulls in several gigabytes of dependencies.

1. Install expipe and load it into the current shell, which must be Zsh. Recent versions of
   Homebrew ask you to trust the formula, because it comes from a third-party tap:

   ```sh
   brew install patsch1/expipe/expipe
   source "$(brew --prefix)/share/expipe/expipe.plugin.zsh"
   ```

   You can [look at the plan first](docs/INSTALL.md#look-at-the-plan-first). If the
   installation fails, install [from source](#from-source) and please
   [open an issue](https://github.com/patsch1/expipe/issues/new/choose).

2. Type `printf 'web\ndb\nweb\n'`, press §, type `lines() |> Enum.frequencies()`
   and press Enter. No § on your keyboard? Type ` |> ` instead, or
   [choose another key](#keyboards-without-).

The result is `%{"db" => 1, "web" => 2}`. Press Up to get the line back, and change it.
Your startup files have not been changed. To keep expipe, add the `source` line to `~/.zshrc`.

**New to Elixir?** `x |> f(y)` means `f(x, y)`. `&String.upcase/1` names a function, and
`& &1["name"]` is a short function whose argument is `&1`. Your expression receives the
whole output as one string. Three helpers come with expipe: `lines()` splits the string
into lines, `json()` decodes it, and `to_json()` encodes a result. The
[cookbook](docs/COOKBOOK.md) starts with a short introduction for people who know Bash,
awk, jq or Python.

## Install

expipe needs Zsh 5.9 for the interactive part (tested with 5.9 and 5.9.3), a UTF-8 terminal
and locale, and Elixir 1.18 or newer on Erlang/OTP 26, 27, 28 or 29. Load the plugin after
your framework and prompt, and before a syntax highlighter. It was tested with common
frameworks, prompts and plugins ([versions, results and limits](docs/COMPATIBILITY.md)).

### From source

This also needs GNU make and, if possible, a C compiler. Without a compiler everything
works, but every call starts its own Elixir VM, which takes about a quarter of a second.

```sh
git clone --branch v0.1.0-rc.1 https://github.com/patsch1/expipe.git
cd expipe
make build
make install PREFIX="$HOME/.local"
```

Then add these lines to `~/.zshrc` and open a new shell. `make install` never edits that
file. Only the `source` line is required; the `PATH` line lets scripts find `expipe`.

```sh
export PATH="$HOME/.local/bin:$PATH"
source "$HOME/.local/share/expipe/expipe.plugin.zsh"
```

Then try step 2 of the [quick start](#quick-start).

[Installing expipe](docs/INSTALL.md) covers other prefixes,
[upgrades](docs/INSTALL.md#upgrade), [removal](docs/INSTALL.md#uninstall), and how to
[try a checkout without installing it](docs/INSTALL.md#try-it-in-a-clean-session).

## Examples

Type or paste these at the prompt; pasting runs nothing until you press Enter. The files
[`app.log`](docs/demo/app.log) and [`services.json`](docs/demo/services.json) are in
`docs/demo`: in a checkout, run `cd docs/demo` first, otherwise save them. The `kubectl`
example uses [made-up data](docs/COOKBOOK.md#the-data-and-how-the-examples-are-tested).

**JSON to text.** Quotes, `$` and `#` need no escaping for the shell. The `||` is there
because a JSON `null` would become empty text:

```sh example
cat services.json |> json() |> Enum.map_join("\n", &"#{&1["name"]}: #{&1["latency_ms"] || "no answer"}")
```

```text output
web: 35
db: no answer
cache: 3
search: no answer
auth: 12
```

**Group log lines.** Which errors did each service report?

```sh example
grep -F ERROR app.log |> lines() |> Enum.map(&String.split(&1, " ", parts: 4)) |> Enum.group_by(&Enum.at(&1, 2), &List.last/1)
```

```elixir output
%{"db" => ["timeout after 5000 ms"], "web" => ["upstream returned 502"]}
```

**Reuse the last line.** Press Up. The line comes back as you typed it, with `|>`. Add to
its end:

```sh recall
 |> Map.new(fn {service, errors} -> {service, length(errors)} end)
```

```elixir output
%{"db" => 1, "web" => 1}
```

**Kubernetes.** How many pods are in each phase?

```sh example
kubectl get pods -A -o json |> json() |> get_in(["items"]) |> Enum.frequencies_by(& &1["status"]["phase"])
```

```elixir output
%{"Pending" => 1, "Running" => 3}
```

The [cookbook](docs/COOKBOOK.md) has 42 more, from first steps to longer ones for Kubernetes
and API responses. Expressions run in plain Elixir, without the Mix project of the current
directory, but they can
[load modules of your own and Hex packages](docs/USAGE.md#your-own-modules-and-hex-packages).

## At the prompt and in scripts

There are two notations, and only one of them works everywhere:

| Where | Notation |
| --- | --- |
| At an interactive Zsh prompt with the plugin loaded | `COMMAND \|> ELIXIR`, typed, pasted or with § |
| Zsh and Bash scripts, CI jobs, a Bash or fish prompt | `COMMAND \| expipe 'ELIXIR'` |

### At the prompt

**§ inserts ` |> `** after a command and after each complete Elixir term. Elsewhere, as in
quotes, it stays a plain § ([details](docs/USAGE.md#keys-and-load-order)).

**Enter runs an ordinary pipeline.** The plugin rewrites the line and passes this form to Zsh.
It is what the screen shows then and what the history contains:

```text
printf 'web\ndb\nweb\n' | expipe '|>' 'lines() |> Enum.frequencies()'
```

To keep the line on the screen as you typed it, put `EXPIPE_DISPLAY=typed` above the line that
loads the plugin ([what the screen shows](docs/USAGE.md#what-the-screen-shows)).

**Up** brings back the line as you typed it. `Ctrl+R` and `history` show the rewritten form
([more about history](docs/USAGE.md#history)); expipe has
[a search for the typed line](docs/USAGE.md#search-for-a-typed-line).

**Results.** A string is printed as text, and any other value as `inspect/2` shows it. End
with `to_json()` or `Enum.join("\n")` when another program reads the output. To see the value
after every stage, end with [`dbg()`](docs/USAGE.md#look-at-intermediate-values).

### In scripts

Do not put the `|>` notation into a script, and do not paste it into a shell without the
plugin. There it is usually a syntax error, but Zsh and Bash can also read `|>` as a
redirection and create or overwrite a file. Use the command `expipe`, whose output you can
redirect or pipe as usual:

```sh script
down=$(cat services.json | expipe 'json() |> Enum.count(&(&1["status"] == "down"))') || exit 1
[ "$down" -eq 0 ] || echo "$down services are down"
```

```text output
2 services are down
```

`expipe` must be on `PATH`. If the expression or the input is wrong, it prints a message on
standard error and exits with a [status](docs/USAGE.md#failure-semantics) other than 0. If
`COMMAND` fails, `expipe` still evaluates what arrived; with `set -o pipefail`, in Bash and
Zsh, the whole pipeline then fails. A result of `false` does not count as a failure, unless
you ask for it: `expipe --check 'ELIXIR'` exits with 3 if the result is `false` or `nil`
([checks in scripts and CI](docs/USAGE.md#checks-in-scripts-and-ci)).

## Keyboards without §

On the British and some other Mac layouts § is a key of its own, on German layouts it is
Shift+3, and with the US layout of a Mac it is Option+6. Typing ` |> ` by hand always works;
put a space on both sides.

To choose another key, run this and press the key:

```sh
expipe-zsh key
```

It works at once, for this shell, and the command prints the line that keeps it, to be put into
`~/.zshrc` above the `source` line ([more about keys](docs/USAGE.md#another-key)). In
0.1.0-rc.1, name the key: `expipe-zsh key '^Xp'` is Ctrl+X, then p.

## When to use another tool

expipe does not replace the usual tools. Often they are the better choice:

| Tool | Better than expipe for | expipe is better for |
| --- | --- | --- |
| `grep`, `sed` | Finding lines, small replacements, files of any size, `tail -f` | Work on the matches: group, count, calculate |
| `awk` | One pass over columns, sums over huge files, scripts that must run anywhere | Nested data, values with types, several steps |
| `jq` | One field or a filter (`jq -r '.[].name'`), JSON with its key order kept, streams of documents | Joining JSON with other text, longer transformations, if you know Elixir better than jq |
| Python | CSV with quoted fields, machines that have Python but not Elixir, its libraries | Several steps in one line at the prompt |
| `elixir -e` | Work without piped input, and no extra tool to install | Piped input: it is read and the result printed for you, with helpers for lines and JSON. At the prompt also no quoting and no VM start per call |

They also combine: filter with `grep` first, and let Elixir work on what is left. For
anything longer than a line that you want to read again, write an `.exs` file.

## Known limitations

- **No streaming.** expipe reads all of its input into memory first, so
  `tail -f app.log |> lines()` never prints anything. It is meant for input up to a few
  megabytes; [larger input](docs/USAGE.md#larger-input) works but takes much more memory than awk.
- **Interactive use needs Zsh 5.9.** Elsewhere there is only the command `expipe`.
- **A `|>` line is one physical line.** Lists (`a && b`), compound commands and heredocs are
  not supported before `|>`; such a line is refused, and nothing runs.
- **Everything after the first `|>` is Elixir**, up to the end of the line. `> out.txt`,
  `| grep` or `&` does not work there; use `COMMAND | expipe 'ELIXIR' > out.txt`.
- **Each shell in which you use expipe keeps an Elixir VM running.** It takes
  [about 75 MB](docs/USAGE.md#memory) and ends with the shell, or after 10 minutes without a
  call. Only the call that starts it is [slow](docs/USAGE.md#performance); in scripts, every
  call starts its own. [How it works, and how to turn it off](docs/USAGE.md#resident-runtime)

The [longer list](docs/TROUBLESHOOTING.md#known-limitations) includes rare cases and
untested platforms. If a line does not do what you expect, run `expipe-zsh status` and look
at [Troubleshooting](docs/TROUBLESHOOTING.md).

## Security

The expression is your code. It runs with your privileges and without a sandbox, like any
command you type, so read an expression before you paste it. Standard input is data: it
never becomes code or part of a command, but error messages can quote short parts of a value,
which matters for secrets in CI logs. expipe itself sends nothing over the network.

AI agents wrote the code. No person has read all of it, and there was no security audit by a
person ([details](SECURITY.md#how-far-to-trust-the-code)).

The VM of a shell listens on a Unix socket in a directory that only your user can enter.
Other programs running as your user could connect to it, but they can already run code as
you. Read more about the [trust boundary](docs/USAGE.md#trust-boundary), and report
vulnerabilities as described in [SECURITY.md](SECURITY.md).

## Documentation

| Document | Content |
| --- | --- |
| [Cookbook](docs/COOKBOOK.md) | 42 tested examples, and Elixir for people who know Bash, awk, jq or Python |
| [Installing](docs/INSTALL.md) | Requirements, files, upgrade, removal |
| [Using expipe](docs/USAGE.md) | CLI, output, exit statuses, history, settings, resident runtime |
| [Troubleshooting](docs/TROUBLESHOOTING.md) | Messages, problems, known limitations |
| [Compatibility](docs/COMPATIBILITY.md) | Zsh frameworks, prompts and plugins |
| [Changelog](CHANGELOG.md) | What each version contains |

The [documentation index](docs/README.md) also lists the behavior contract, the design
notes, the runtime protocol and the test evidence.

## Contributing

Bug reports, questions and first impressions are welcome as
[issues](https://github.com/patsch1/expipe/issues/new/choose). It helps to know where you
got stuck, even if you found a workaround. To change something, start with
[CONTRIBUTING.md](CONTRIBUTING.md): it explains the build, the tests and the policy for
contributions made with AI assistance, which are welcome.

## Status and license

expipe 0.1.0-rc.1 is a release candidate: a pre-release that others have not yet used day to
day. It is very young: development began on 2026-12-27. It was
[tested](docs/ACCEPTANCE.md#platform-runs) on macOS (Apple silicon), on Linux x86_64 in CI,
and on Linux arm64 in containers. The examples with output on this page are part of the test
suite.

[MIT License](LICENSE). Third-party material is listed in
[THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).
