# Using expipe

The reference for users: what happens to a line, the CLI, output and exit
statuses, history, settings and the resident runtime. For a first look, start
with the [README](../README.md); for ready-made lines, see the
[cookbook](COOKBOOK.md). The precise rules are in the
[behavior contract](SPEC.md).

- [The interaction](#the-interaction)
- [CLI](#cli), [helpers](#helpers), [output](#output) and
  [intermediate values](#look-at-intermediate-values)
- [Examples](#examples)
- [Resident runtime](#resident-runtime)
- [Your own modules and Hex packages](#your-own-modules-and-hex-packages)
- [Configuration](#configuration), [keys](#keys-and-load-order) and
  [another key](#another-key)
- [Failure semantics](#failure-semantics) and [checks in CI](#checks-in-scripts-and-ci)
- [What the screen shows](#what-the-screen-shows) and [History](#history)
- [Trust boundary](#trust-boundary)
- [Performance](#performance)

## The interaction

Type a normal command in Zsh. Press **§** to insert ` |> `, then keep typing Elixir;
§ also inserts the [further stages](#keys-and-load-order). Enter runs the command. Up
brings back the same editable line.

```text
printf 'web\ndb\nweb\n' |> lines() |> Enum.frequencies()
```

```elixir
%{"db" => 1, "web" => 2}
```

Map order is unspecified. The first top-level `|>` crosses from the shell into
Elixir. Everything after it belongs to Elixir: later pipes, captures, regexes,
quotes and interpolation are not touched by the shell.

```text
printf '["web","db"]' |> JSON.decode!() |> Enum.map(&String.upcase/1) |> Enum.join(",")
tail -n 500 app.log | grep -F 'ERROR' |> lines() |> Enum.count()
kubectl get pods -A -o json |> json() |> get_in(["items"]) |> Enum.frequencies_by(& &1["status"]["phase"])
```

The first line prints `WEB,DB`. The other two need your own log file or
cluster; [Examples](#examples) and the [cookbook](COOKBOOK.md) have similar ones with
synthetic data.
Only the local machine runs Elixir; a command such as
`ssh host 'cat /path/to/log'` can supply remote data over stdout.

What happens on Enter: the line is rewritten to an ordinary pipeline,

```text
printf 'web\ndb\nweb\n' | expipe '|>' 'lines() |> Enum.frequencies()'
```

and Zsh runs it. The history has this command, which is safe to replay in any shell that
has the same CLI. The screen shows this command, too, unless you
set it to keep the typed line; Up brings the line back as you typed it.
See [What the screen shows](#what-the-screen-shows) and [History](#history).

## CLI

```text
expipe [--] EXPRESSION
expipe --check [--] EXPRESSION
expipe --one-shot [--check] [--] EXPRESSION
expipe --help
expipe --version
expipe --runtime status|start|stop
```

The CLI reads all of stdin as one UTF-8 string and evaluates
`input |> EXPRESSION`. Use `--` when the expression could start with `-`.
`expipe '|>' EXPRESSION`, the form the plugin writes, means the same as `--`.
`--help` and `--version` do not read stdin.
Quote the expression for the shell, as with any argument:

```sh
printf 'a\nb\na\n' | expipe 'lines() |> Enum.uniq() |> Enum.join(",")'
```

```text
a,b
```

`--check` makes the exit status follow the result:
[Checks in scripts and CI](#checks-in-scripts-and-ci). `--one-shot` must be the first argument. It evaluates in a VM of its own,
whether or not a resident runtime is there. The `--runtime` commands belong to
the [resident runtime](#resident-runtime).

### Helpers

They are imported into every expression; the input is the implicit first
argument:

| Helper | Result |
| --- | --- |
| `lines()` | Split on LF or CRLF; keeps blank lines; drops only the empty piece after a final newline; `""` gives `[]` |
| `json()` | Decode one JSON document with `JSON.decode!/1`; keys stay strings |
| `to_json()` | Encode a value with `JSON.encode!/1` |

There is no implicit trimming, line splitting or JSON detection. All of Elixir
is available: `Enum`, `String`, `Regex`, `get_in/2`, `then/2` and so on.

### Output

A string result is printed as plain text, with a newline added only
if missing. Any other value is printed with `inspect/2` (pretty, width 80, no
truncation, no colors; integer lists stay lists, `[65, 66]` not `~c"AB"`). Use
`to_json()` when another program reads the output. `IO.puts/1` works and its
`:ok` result is printed too:

```sh
printf 'hi' | expipe 'IO.puts()'
```

```text
hi
:ok
```

Input is buffered in memory until EOF; expipe is meant for bounded data such as
a log excerpt or an API response, not for endless streams.

### Look at intermediate values

`dbg()` and `IO.inspect/2` print a value and pass it on, so they can stand between two stages.
`dbg()` shows every stage up to its place, `IO.inspect/2` only the one before it:

```text
printf 'a\nb\n' |> lines() |> dbg() |> length()
printf 'a\nb\n' |> lines() |> IO.inspect(label: "lines") |> length()
```

The first line prints this. `input` is the text that the command before the pipe printed; an
expression cannot use that name itself:

```text
[expipe:1: (file)]
input #=> "a\nb\n"
|> lines() #=> ["a", "b"]

2
```

The second one prints `lines: ["a", "b"]` and then `2`. Both write to standard output,
together with the result, so take them out before another program reads it.

`dbg()` uses colors only where Elixir has them switched on (`IO.ANSI.enabled?/0`): in a
one-shot call whose standard output is a terminal. A file or a pipe gets none, and neither
does a warm call, because the resident runtime does not know whether its caller has a
terminal. `dbg(syntax_colors: IO.ANSI.syntax_colors())` asks for them in any case. Color codes
that an expression writes itself are never removed. All this is about calls in the expression
itself, with or without parentheses: `Kernel.dbg()`, and `dbg()` in a module that the expression
defines or loads, are plain Elixir, which colors the heading everywhere. The
[contract](SPEC.md#4-helpers-and-output) has the other exceptions.

### Working directory

The expression runs in the current directory. If that directory has been
deleted, it runs in `/`; the system's `/bin/sh` may print a warning about the
missing directory first (bash: `shell-init: error retrieving current
directory: ...`, dash: `sh: 0: getcwd() failed: ...`). Such a call always runs
one-shot.

### Files and further shell commands

Everything after the first top-level `|>` is Elixir, up to the end of the line.
Redirections, `| grep`, `&` or `2>/dev/null` typed there reach the Elixir compiler
and give a [compiler message](TROUBLESHOOTING.md#troubleshooting), usually with a
hint. To write the
result to a file or to continue in the shell, use the CLI and quote the
expression:

```sh
cat app.log | expipe 'lines() |> length()' > count.txt
cat app.log | expipe 'lines() |> Enum.reverse() |> Enum.join("\n")' | grep ERROR
```

What belongs to the producer can stay in front of `|>`, for example
`COMMAND 2>/dev/null |> lines()`.

## Examples

All examples use synthetic files. [app.log](demo/app.log) is in the repository and is the
one of the README. Save `services-api.json` from below; it is not the `services.json` of the
README, which holds a plain list. The outputs shown are from running the CLI form. In the
interactive shell, type the producer, press §, and type the expression.

### Local logs

`app.log`:

```text
2026-12-01T10:00:01Z INFO web started
2026-12-01T10:00:02Z ERROR db timeout after 5000 ms
2026-12-01T10:00:03Z WARN web slow request /api/items 1200 ms
2026-12-01T10:00:04Z ERROR web upstream returned 502
2026-12-01T10:00:05Z INFO web request /api/items 35 ms
```

```sh
grep -F ERROR app.log | expipe 'lines() |> Enum.count()'
```

```text
2
```

```sh
expipe 'lines() |> Enum.frequencies_by(&Enum.at(String.split(&1), 1))' < app.log
```

```text
%{"ERROR" => 2, "INFO" => 2, "WARN" => 1}
```

```sh
cat app.log | expipe 'lines() |> Enum.flat_map(&Regex.scan(~r/(\d+) ms$/, &1, capture: :all_but_first)) |> List.flatten() |> Enum.map(&String.to_integer/1) |> Enum.max()'
```

```text
5000
```

```sh
grep -F ERROR app.log | expipe 'lines() |> Enum.map(&(String.split(&1, " ", parts: 3) |> List.last())) |> Enum.join("\n")'
```

```text
db timeout after 5000 ms
web upstream returned 502
```

Interactive form of the first one: `grep -F ERROR app.log |> lines() |> Enum.count()`.

### API JSON

`services-api.json` (stands in for `curl -s ...` output):

```json
{"items":[{"name":"web","status":"up","latency_ms":35},{"name":"db","status":"down","latency_ms":null},{"name":"cache","status":"up","latency_ms":3}]}
```

```sh
cat services-api.json | expipe 'json() |> get_in(["items"]) |> Enum.filter(&(&1["status"] == "down")) |> Enum.map(& &1["name"])'
```

```text
["db"]
```

```sh
cat services-api.json | expipe 'json() |> get_in(["items"]) |> Enum.map(&Map.take(&1, ["name", "status"])) |> to_json()'
```

```text
[{"name":"web","status":"up"},{"name":"db","status":"down"},{"name":"cache","status":"up"}]
```

```sh
cat services-api.json | expipe 'json() |> get_in(["items"]) |> Enum.reject(&is_nil(&1["latency_ms"])) |> Enum.max_by(& &1["latency_ms"]) |> Map.fetch!("name")'
```

```text
web
```

The list is inside an object here, as in many API responses. `get_in(["items"])`
gives `nil` if the key is missing; `Map.fetch!("items")` stops with an error that
names the key:

```sh
cat services-api.json | expipe 'json() |> Map.fetch!("items") |> Enum.map(& &1["name"])'
```

```text
["web", "db", "cache"]
```

`json() |> Map.keys()` shows what is in an unknown object. If the document is a list
itself, as in the README, leave this step out.

With a real endpoint the producer would be `curl -s "$URL"`.

## Resident runtime

Each interactive shell that loads the plugin gets its own Elixir VM, the
*resident runtime*. A call that it serves is a *warm call*: it starts one small
process, the native client, and no VM. When the runtime cannot take a call, the
client runs it one-shot instead, without a message.

**When it runs.** Loading the plugin starts nothing. Pressing § after a command starts the
runtime in the background, so that part or all of its start is over when you press Enter.
If you type ` |> ` by hand, the first call starts it. It ends

- at once with `expipe-zsh unload`, and when the shell exits or its terminal closes, if Zsh
  runs the exit hook of expipe;
- otherwise within about 5 seconds after the end of the shell: when it was killed or
  crashed, or in [one rare kind of
  `exit`](TROUBLESHOOTING.md#the-runtime-ends-some-seconds-after-its-shell). The
  runtime looks for its shell at this interval (`EXPIPE_SESSION_CHECK`);
- as the last resort, after 600 seconds without a call (`EXPIPE_IDLE_TIMEOUT`);
- when it has grown too large or an expression left something behind, such as
  a running process; the next call then starts a new one;
- when a directory with the code of its Elixir, Erlang or expipe was changed, usually by an
  [upgrade](INSTALL.md#shells-that-are-open).

`expipe-zsh unload` and the end of the shell also stop a runtime that is still starting:
it ends as soon as it has booted.

The output of a call that is over is not lost when its runtime ends, also if the reader,
such as a pager, pauses. The old VM can stay until the reader has everything or is gone.
`expipe --runtime stop` and `expipe-zsh unload` do not wait for that, and the next call
already gets a new VM. A call stopped with Ctrl+Z while it writes its output can keep its
old VM until you continue or end it.

Two shells never share a runtime. It evaluates one expression at a time; a
second call of the same shell at that moment runs one-shot. Scripts, subshells
such as `$(...)`, and programs that an expression starts also run one-shot.

An expression that waits for a file that never answers, such as a FIFO that nobody
writes to, runs until you press Ctrl+C or the shell ends. The runtime then ends too, as
after every [Ctrl+C during an evaluation](#after-ctrlc).

**See it.** `expipe-zsh status` shows it in the lines `runtime version:`, `session:` and, always
last, `runtime:`. If it would refuse the next call, because it belongs to another build than the
CLI or because its files were changed, a warning says so
([what happens then](TROUBLESHOOTING.md#another-build-is-selected-while-a-runtime-is-running)). The next
command prints everything that the VM says about itself, and exits with 1 if none is running:

```sh
expipe --runtime status
```

**End it now.** The next call starts a new one:

```sh
expipe --runtime stop
```

**Turn it off.** For one call, use the CLI form with `--one-shot`:

```sh
printf abc | expipe --one-shot 'String.upcase()'
```

For a shell, run `export EXPIPE_ONESHOT=1`; `unset EXPIPE_ONESHOT` turns the
runtime on again. Use `export`: the client sees only exported variables. To
turn it off for good, put the export before the `source` line in `~/.zshrc`.

**Where it is.** The socket is in a directory `expipe-UID`, below the first of
`XDG_RUNTIME_DIR`, `TMPDIR` and `/tmp` that is an absolute path of an existing,
writable directory. So a variable that names a missing directory is skipped, in the
end in favor of `/tmp/expipe-UID`. A directory that exists but makes the path of
the socket longer than 100 bytes is not skipped: the shell then has no runtime,
and `expipe-zsh status` says `session: off` with this reason.

### Memory

One idle runtime takes about 75 MB, and there is one per interactive shell in which
you have used expipe. Measured twice on 2026-12-28, 5 seconds after five small
calls: `footprint` showed 73 and 74 MB, with a peak of 79 and 80 MB. The resident
size of `ps -o rss=` was 82 and 83 MiB right after the first call and 47 and
54 MiB when idle (Apple M1 Pro, macOS 27.2, Elixir 1.20.5 / OTP 29). Linux was not
measured. A large input needs more while it is processed; a runtime that has more
than 512 MiB allocated after a call is replaced.

### What an expression sees

A warm call sees the same as a one-shot call: the current directory, the
exported variables with their current values, the input, and the same output,
diagnostics and exit status. Changes with `cd`, `export` and `unset` take effect
on the next call, and nothing of them stays in the VM. Modules that an
expression defines are removed after the call.

One-shot is the right choice when the expression

- needs a terminal: the output of a warm call never goes to one directly;
- ends the VM (`System.halt/1`, `System.stop/1`): warm, this ends the resident
  runtime, and the call usually exits 69;
- must start with a clean VM: application environment, `:persistent_term`,
  Logger settings, started applications, replaced modules and modules loaded from a
  compiled file of yours stay for later calls of the same shell;
- depends on variables that are read when a VM boots (`ERL_FLAGS`,
  `ELIXIR_ERL_OPTIONS`), or on a changed umask or resource limit;
- writes past Erlang's I/O system, such as `:erlang.display/1`: that output is
  lost in a warm call.

Both see the environment of your shell, including `PATH`. Names that start with `__EXPIPE_`
are reserved. The protocol description lists
[the few variables that differ](PROTOCOL.md#environment-of-an-expression) and
[everything that needs one-shot](PROTOCOL.md#what-needs-one-shot).

### Your own modules and Hex packages

An expression runs in plain Elixir. The Mix project of the current directory is not loaded.
An expression can load code itself. These forms were tested one-shot and with the resident
runtime:

```text
printf abc |> then(fn t -> Code.compile_file("mine.exs"); Mine.shout(t) end)
printf abc |> then(fn t -> Code.prepend_path("_build/dev/lib/app/ebin"); Mine.shout(t) end)
cat a.csv |> then(fn t -> Mix.install([{:nimble_csv, "~> 1.2"}]); NimbleCSV.RFC4180.parse_string(t) end)
```

- `Code.compile_file/1` compiles a source file on every call. Do not use `Code.require_file/1`
  with the resident runtime: it works once. The module is removed after the call, but Elixir
  remembers the file as loaded, so the next call says that the module is not available.
- `Code.prepend_path/1` finds the compiled modules in a directory, for example those of a Mix
  project after `mix compile`. The path and the loaded modules stay in the runtime for the
  later calls. After you compile again, run `expipe --runtime stop`.
- `Mix.install/1` downloads a package on first use and prints its progress on standard output,
  before the result; later calls take it from the cache. The resident runtime ends after such a
  call, so the call after it is a slow first one. The Hex package was tested one-shot, and a
  package from a local directory both ways.

For anything longer, an `.exs` script or `mix run` in your project is the better place.

## Configuration

| Setting | When read | Effect |
| --- | --- | --- |
| `EXPIPE_KEY` | when the plugin is sourced | Key that inserts ` \|> ` in bindkey notation. Default `§`. Empty or `off`: no key; typed ` \|> ` still works. |
| `EXPIPE_DISPLAY` | when the plugin is sourced | What the screen shows after Enter: `command` (default), the rewritten line, or `typed`, the line as you typed it. |
| `EXPIPE_BIN` | on every Enter | CLI to run, a path or a command name. |
| `expipe-zsh key` | now | Press a key to choose it, and get the line for `~/.zshrc`. Ctrl+C changes nothing. |
| `expipe-zsh key <KEY>` | now | Bind a different key, e.g. `'^Xp'`. `expipe-zsh key off` removes the binding. |
| `expipe-zsh display typed` | now | Change what the screen shows after Enter; the other value is `command`. Without a value it prints the one in use. |
| `expipe-zsh status` | now | Show the key, the CLI with its version and the `elixir` that Enter would use, the current `accept-line` widget, the display, and the state and version of the resident runtime. |
| `expipe-zsh unload` | now | Restore the previous widgets and bindings, remove the line editor hooks, stop the resident runtime. [Limits](COMPATIBILITY.md#limitations) |
| `EXPIPE_ONESHOT` | on every call, and when the plugin is sourced | Not empty and not `0`: no resident runtime. Must be exported. |
| `EXPIPE_IDLE_TIMEOUT` | when the runtime starts | Seconds without a call until it ends. Default 600. Must be exported. |
| `EXPIPE_SESSION_CHECK` | when the runtime starts | Seconds between two checks whether the shell still exists. Default 5. Must be exported. |
| `EXPIPE_START_TIMEOUT` | when a call starts the runtime | Seconds to wait for it before the call runs one-shot, 1 to 3600. Default 5. Must be exported. |
| `EXPIPE_MAX_REQUESTS`, `EXPIPE_MAX_MEMORY_MB`, `EXPIPE_MAX_ATOMS` | when the runtime starts | Limits after which the runtime is replaced. Defaults: 10000 calls, 512 MiB, half of the atoms that the VM allows. Must be exported. |
| `EXPIPE_KEEP_LOG` | when the runtime starts | `1`: write a log of starts and stops next to the socket. Must be exported. |
| `EXPIPE_DEBUG` | on every call | Not empty and not `0`: say on stderr [why a call runs one-shot](TROUBLESHOOTING.md#why-a-call-runs-one-shot). Must be exported. |

[The protocol description](PROTOCOL.md#starting-a-runtime) has the details of the limits and
two more variables, which are for development and tests. The plugin exports
`EXPIPE_SOCKET` and `EXPIPE_SESSION_PID`, by which the client finds the runtime
of this shell; do not change them.

Without `EXPIPE_BIN`, the CLI is looked up as `expipe` on `PATH`, then
`bin/expipe` next to the plugin (checkout), then `$PREFIX/bin/expipe` when the
plugin lives in `$PREFIX/share/expipe`; the path by which it was sourced counts
before its real path, if they differ. [Installing](INSTALL.md#which-cli-the-plugin-uses)
shows how to try a checkout while another version is installed. The rewritten line has
the bare word `expipe` when it comes from `PATH` and nothing shadows it, otherwise its
quoted path.

### Keys and load order

What a press of § does depends on the text left of the cursor:

| Where | Result |
| --- | --- |
| After a shell command, at top level | The first ` \|> `, the boundary to Elixir |
| In the Elixir part, after a complete term such as `String.trim()`, also inside brackets | A further ` \|> ` |
| In quotes, substitutions and comments; in Elixir strings, sigils and interpolations; after an operator, a comma or an opening bracket; on an empty line | A literal § |
| Directly after a press that inserted ` \|> ` | The operator is replaced by a literal §. With a key that is not a printable character it is only removed |

So `printf abc§String.trim()§String.upcase()` gives
`printf abc |> String.trim() |> String.upcase()`. `Ctrl+V §` always gives a literal §, and
a § in pasted text stays as it is (bracketed paste, with
[rare exceptions](COMPATIBILITY.md#limitations)). Typing ` |> ` always works.

The plugin reads the Elixir part with a small scanner, not with the Elixir parser. Where
it is not certain, the key stays literal, and it can offer an operator that makes no
sense there, for example after `fn x`. The
[behavior contract](SPEC.md#1-user-interaction) has the exact rule and all known cases.

The key is bound in the `emacs` and `viins` keymaps; Enter works in `vicmd` too.

#### Another key

On the British and some other Mac layouts § is a key of its own. On German layouts it is
Shift+3. With the US layout of a Mac it is Option+6, unless the terminal uses Option as Meta.

**Press the key that you want.** You need not know what it sends:

```sh
expipe-zsh key
```

After you press Alt+p, for example, it prints this:

```text
expipe: this key was bound to history-search-backward (emacs) before; 'expipe-zsh key off' restores that
expipe: '^[p' now inserts |> in this shell
To keep it, put this line into ~/.zshrc, above the line with source ... expipe.plugin.zsh:
EXPIPE_KEY='^[p'
```

- The first line appears only if the key was in use. It names the widget, or the text of a
  `bindkey -s` macro, and the keymap.
- Function keys, Alt and Ctrl combinations and characters such as `€` or `π` can be chosen.
  Ctrl+X begins a sequence, so expipe asks for the next key as well.
- Ctrl+C changes nothing and gives status 130. Some keys are refused, with status 1 and a
  reason, and also change nothing: ordinary ASCII characters, Enter, Tab, Backspace, Esc alone,
  the arrow keys, Home and End, Ctrl+D, Ctrl+Z, Ctrl+\\, Ctrl+S, Ctrl+Q, and more than one key at
  once, such as a paste. After more than one key, and after Esc, press Ctrl+C to go back to the
  prompt: until then everything that arrives is dropped, so that no pasted line runs
  ([limits](TROUBLESHOOTING.md#known-limitations)). To use an ASCII character all the same, name it: `expipe-zsh key '~'`.
- A key that the terminal program or the system keeps for itself never reaches the shell.
  Nothing happens then; press another one.
- If you have made a keymap of your own the one in use (`bindkey -A mine main`), expipe does not
  change it. The message says so, and gives the `bindkey` command for it.
- It needs a terminal. In a pipe, a subshell or a script it stops with a message and status 2.

**Name the key.** `EXPIPE_KEY` and `expipe-zsh key` use the notation of Zsh's
`bindkey`: `^X` is Ctrl+X. The name of a key, such as `F5`, is refused with a message:
`expipe-zsh key` then keeps the previous key, and with `EXPIPE_KEY` no key is bound.
To see what a key sends, press `Ctrl+V` and then the key at an empty prompt, or run `cat -v`,
press the key and Enter, and end it with Ctrl+C. If your keyboard has no §, Ctrl+X and then p is a
good choice, unless you use Ctrl+X for something else. expipe does not bind it by itself, because
it [changes what Ctrl+X does](DESIGN.md#why-there-is-no-second-default-key). These were tested:

| Key | Setting |
| --- | --- |
| Ctrl+X, then p | `expipe-zsh key '^Xp'` |
| F5, if it sends `^[[15~` | `expipe-zsh key '^[[15~'` |
| Alt+p | `expipe-zsh key '^[p'` |

- **Alt on a Mac.** The terminal must send Option as Meta (Esc), which is a setting of the
  terminal program. Otherwise Option+p types a character, `π` with the US layout.
- **The key may be in use.** `expipe-zsh key '^[p'` says in one line that the key was bound to
  `history-search-backward`. With `EXPIPE_KEY`, and in a startup file, the binding is replaced
  without a message, because loading prints nothing. `bindkey '^[p'` shows what a key does;
  `undefined-key` means that it is free. The old binding comes back when you choose another key.
- **For good.** Put `EXPIPE_KEY='^[p'` into `~/.zshrc`, before the `source` line. After it, the
  setting has no effect, and `expipe-zsh status` says so in a line `EXPIPE_KEY:`.

Where § would stay literal, a key that is not a printable character inserts nothing.
`expipe-zsh key off`, or `EXPIPE_KEY=off` before the plugin is loaded, binds no key.

To get § back, run `expipe-zsh key §`. Sourcing the plugin again does not do that,
because loading it twice has no effect. `EXPIPE_KEY` counts only when the plugin is
loaded, in a new shell or after `expipe-zsh unload`.

**Load order.** expipe wraps whatever `accept-line` widget exists when it is
sourced, and widgets loaded later that wrap `accept-line` call expipe in turn.
Both orders work with the [frameworks and plugins tested](COMPATIBILITY.md).
Recommended: framework and prompt, then expipe, then the syntax highlighter.

## Failure semantics

| Exit status | Meaning |
| --- | --- |
| 0 | Success |
| 1 | Input not valid UTF-8 or not readable, compile error, runtime error, the result's `Inspect` implementation raised, stdout closed or not writable |
| 2 | Usage error, empty expression, syntax error, more than one top-level expression |
| 3 | Only with `--check`: the expression was evaluated, and its result is `false` or `nil`. An expression that [ends the VM itself](#checks-in-scripts-and-ci) can give any status, also this one |
| 69 | The resident runtime was lost after it had accepted the call; see below |
| 127 | A launcher, `elixir` or the compiled code cannot be found; in a one-shot call also: Elixir is older than 1.18, or the compiled code is incomplete, belongs to another version of expipe or was built for a newer Erlang/OTP |
| 141 | The reader of stdout went away (`expipe ... \| head -c 1`); no message |
| 130 | Interrupted with Ctrl+C (reported by the shell) |
| 143 | Terminated with SIGTERM (`kill`); no message (reported by the shell). While the VM of a one-shot call boots, [the signal can have another effect](TROUBLESHOOTING.md#sigterm-while-a-one-shot-call-starts) |

Diagnostics go to stderr as `expipe: [LINE:COL: ][label: ]message`, with the
location relative to the expression. They never include a stacktrace. Each
line is capped at 300 characters and at most 20 lines are printed, so an
exception message can quote up to 300 characters of a value, which may come
from the input. An error of `json()` quotes nothing of it, also if the expression raises, throws
or exits with it again: it has the position or the number of digits, and at most the code of one byte. The value that
`JSON.decode/1` returns for wrong input is an ordinary value and can be quoted. Log output of processes the expression starts, such as crash
reports, follows the same bound: one line per event
(`expipe: [error] Task #PID<0.100.0> started from #PID<0.99.0> terminating: ** (ArgumentError) ...`),
at most 20 events. On failure nothing is printed on stdout.

```sh
printf 'x' | expipe 'Enum.map('; echo "status=$?"
```

```text
expipe: 1:9: syntax error: missing terminator: )
status=2
```

```sh
printf '[1,2' | expipe 'json()'; echo "status=$?"
```

```text
expipe: ** (JSON.DecodeError) unexpected end of JSON binary at position (byte offset) 4
status=1
```

```sh
printf x | expipe 'String.upcase()' >&-; echo "status=$?"
```

```text
expipe: cannot write to standard output
status=1
```

expipe never evaluates an expression twice and never runs your command again.
The one-shot fallback happens only before the runtime has accepted a call and
before any input was read. If the runtime dies later, the call exits 69 and says
which of these cases it is:

```text
expipe: resident runtime lost before the expression ran; no input was consumed, not retried
expipe: resident runtime lost before the expression ran; input was consumed, not retried
expipe: resident runtime lost; the expression may have run, not retried
```

After the last message, check for side effects before you repeat the line. The
next call starts a new runtime.

### Checks in scripts and CI

Without an option the exit status says whether the expression ran: a result of `false` or `nil`
is printed, and the status is 0. With `--check` the status follows the result:

```sh
printf '[1,2,3]' | expipe --check 'json() |> Enum.all?(&(&1 > 2))'; echo "status=$?"
```

```text
false
status=3
```

| Exit status with `--check` | Meaning |
| --- | --- |
| 0 | The result is anything but `false` and `nil`. `0`, `""`, `[]` and `%{}` count as true, as everywhere in Elixir |
| 3 | The result is `false` or `nil` |
| 1, 2 and others | The check itself did not work, for example because the input is not JSON; the [table above](#failure-semantics) has them |

The table holds for an expression that returns a value. `System.halt/1` ends a one-shot call with
the status it is given, 0 and 3 included, so do not use it in a check.

The result is printed as usual; add `> /dev/null` if only the status matters. So a job that
only has to stop needs no more than this, and a script can tell the two kinds of failure apart:

```sh
cat services.json | expipe --check 'json() |> Enum.all?(&(&1["status"] == "up"))' > /dev/null
case $? in
  0) echo "all services are up" ;;
  3) echo "a service is down" ;;
  *) echo "the check did not work" ;;
esac
```

There is no short form, because `-e` means "evaluate this code" for `elixir` and "set the exit
status" for `jq`. The `|>` notation of the prompt has no options; use the command there, too.

To fail with a message of your own, raise an error, with or without `--check`:

```sh
cat services.json | expipe 'json() |> Enum.all?(&(&1["status"] == "up")) || raise "a service is down"'
```

```text
expipe: ** (RuntimeError) a service is down
```

| In the expression | One-shot, as in every script | Resident runtime |
| --- | --- | --- |
| `raise "text"` | 1, with the message | the same |
| `exit(4)` | 1, `** (exit) 4` | the same |
| `System.halt(4)` | 4, no message | 69, and the runtime is lost |

`expipe` does not know whether the command before it failed. It evaluates what arrived, so
`false | expipe 'lines() |> length()'` prints 0 and exits with 0. After `set -o pipefail`, in
Bash or Zsh, the same line has status 1. It still prints 0.

### After Ctrl+C

Ctrl+C returns 130 and stops the call. Programs that the expression had started are not
signaled. If the expression was already running, its runtime ends as well, and a later call
starts a new one, which takes as long as the first call of a shell.

The prompt does not wait until the old runtime has gone. That normally takes some
milliseconds, and up to about 3 seconds if its cleanup is blocked. A call that arrives
in this time runs one-shot: it gives the same result, but starts no runtime, so the call
after it is the slow first one.

The rewritten line is an ordinary pipeline, so Zsh's rules apply unchanged:
`$?` is the status of `expipe`, `$pipestatus` holds every stage, and with
`setopt pipefail` a failing producer makes the whole line fail. A producer's
stderr goes to the terminal as usual. From the smoke-test session, where
`false |> String.length()` was typed (the screen shows the rewritten line):

```text
demo% false | expipe '|>' 'String.length()'
0
demo% print -r -- $pipestatus
1 0
```

## What the screen shows

After Enter you see the [rewritten line](#the-interaction), which is the command that Zsh runs.
It can be copied into a script or a shell without the plugin. To keep the line as you typed it
instead, also with a transient prompt, put this above the `source` line in `~/.zshrc`:

```sh
EXPIPE_DISPLAY=typed
```

The screen then looks like this:

```text
demo% printf abc |> String.upcase()
ABC
```

`expipe-zsh display typed` and `expipe-zsh display command` change it for the current shell,
and `expipe-zsh display` says what is in use. After the `source` line the variable has no
effect; `expipe-zsh status` says so.

What Zsh runs and stores is the same with both, and `fc -l` always shows the command that ran.
`typed` has two disadvantages, which is why you have to ask for it:

- A line that you copy from the screen has the ` |> ` in it. Paste it only into a shell with
  the plugin; for a script or somebody else's shell, copy it from `fc -ln -1`.
- While a line is being accepted, expipe has to do more in the line editor, where other plugins
  work, too. The combinations [tested](COMPATIBILITY.md#matrix) work, but a widget that changes
  the line after Enter can cause that
  [it is not run](TROUBLESHOOTING.md#troubleshooting) and comes back.

## History

Zsh stores the command that ran, `producer | expipe '|>' 'expression'`, and
nothing else. When you recall it, the line editor shows `producer |> expression`
again, exactly as typed, provided the entry names the CLI that this shell uses
now.

- All history options and other plugins' `zshaddhistory` hooks apply as to any
  command, so a filter that hides secrets also works for expipe lines.
- `r`, `fc`, `!!`, a shell without the plugin and a shell after
  `expipe-zsh unload` replay an ordinary pipeline. They do not create or
  truncate files.
- `fc -l`, `preexec` hooks, `Ctrl+R` while searching and prefix searches use the
  stored command. To search for the line as you typed it, see
  [below](#search-for-a-typed-line).
- An entry that names another program is shown and run as stored. That includes
  entries written with another CLI, for example after you changed `EXPIPE_BIN`
  or the install prefix, or by another session that shares the history file:
  they still run the CLI they name.
- `... | expipe '|>' 'x'` typed by hand is shown as `... |> x` when recalled, if
  the plugin would write the same command; `... | expipe 'x'` is left alone.

### Search for a typed line

`Ctrl+R` looks at the stored command: `lines` finds an entry, `|> lines` does not. The plugin
has two widgets that look at the line as you typed it. They are not bound to a key; put this
after the `source` line in `~/.zshrc`, with keys of your choice:

```sh
bindkey '^Xb' expipe-history-search-backward
bindkey '^Xf' expipe-history-search-forward
```

Type a part of the line, such as `|> lines`, and press Ctrl+X and then b. The newest line that
contains this text appears; press it again for an older one, and Ctrl+X f to go forward. The
widgets find ordinary commands, too. They do not search while you type, and they only find
exactly the text you typed. Nothing runs before Enter.

An entry that only looks like a line of expipe, such as `true && cat a | expipe '|>' 'f()'`, is
found as Up shows it, that is, as stored. If the search meets 100 different entries that look
like a match and are none, it stops with the message `not found yet, after 100 similar lines`.
Press the key again and it goes on from there.

With **zsh-autosuggestions**, this line in `~/.zshrc` makes the suggestions show ` |> ` lines as
you typed them, also while you type the Elixir part:

```sh
ZSH_AUTOSUGGEST_STRATEGY=(expipe history)
```

Without it the plugin suggests the stored command. A suggestion comes from the newest
20,000 entries of the history; the two widgets search all of it. Remove `expipe` from the
list if you stop loading expipe.

### Entries with a raw `|>`

A history file may hold such lines because they were typed in a shell without the
plugin, or from a development version from before the first public one.
They are not rewritten. **Do not replay them with `r` or `fc`, or in a shell
without the plugin**: Zsh then reads `cmd |> word` as a pipe into a
redirection and creates or truncates a file named `word`. Recall them with Up
and press Enter once; the new entry is safe. `!!` and similar events that
expand to such an entry are shown first and need a second Enter; on a
continuation line they are refused.

## Trust boundary

The expression is your code. It runs with your privileges, like any command
you type, and it can read files, start processes or use the network. expipe
does not sandbox it. The input is data: it is bound to a variable and never
placed into source code or a shell command, so text like `$(touch x)`,
`#{...}` or `raise("...")` arriving on stdin stays text. Your command,
including the expression, appears in history and in the process list like any
command. The CLI does not contact any network service. It does not load code
from the current directory, but `~/.erlang`, if you have one, runs as for any
Erlang program: once per call in one-shot, once per start of the resident
runtime.

The resident runtime listens on a Unix socket, not on the network. The socket
is in a directory that only you can enter (`expipe-UID`, mode 0700, below
`XDG_RUNTIME_DIR`, else `TMPDIR`, else `/tmp`), and a call runs one-shot if that
directory or the socket does not belong to you alone. Whoever can connect can
run code as you; that means your own processes, which can do so anyway. There is
no sandbox between the calls of one shell either: an expression can read what an
earlier one left in the VM. expipe writes no expression, input, output,
directory or environment value to a file, and a crashed VM leaves no crash
dump. A log of starts and stops exists only with `EXPIPE_KEEP_LOG=1`.

A `|>` that Zsh itself would execute pipes into a redirection and can
overwrite a file. The plugin refuses such lines, for example with `|>` inside
`$(...)`, but it cannot see text that is evaluated later (`eval '...'`,
aliases), lines another widget accepts directly, or
[old history entries](#entries-with-a-raw-) that are replayed.

## Performance

The first call in a shell takes about a quarter of a second. It starts an
Elixir VM that stays for this shell, and later calls take roughly as long as
any other short pipeline.

Time from Enter to the next prompt in a real interactive Zsh, median / p95 in
milliseconds, two runs of `make bench-interactive` on 2026-12-29 (Apple M1 Pro,
macOS 27.2, Zsh 5.9.3, Elixir 1.20.5 / OTP 29; 100 calls per row, 20 for the
first call). The machine was not idle.

| Line | Run 1 | Run 2 |
| --- | --- | --- |
| `printf 'abc\n' \| tr a-z A-Z`, plugin not loaded | 11.60 / 16.72 | 10.70 / 16.41 |
| the same, plugin loaded | 12.67 / 16.96 | 13.28 / 17.56 |
| `printf '' \|> lines()`, one-shot | 227.46 / 237.89 | 229.08 / 241.59 |
| the same, warm | 17.32 / 23.49 | 16.92 / 24.52 |
| `printf 'abc\n' \|> String.upcase()`, one-shot | 228.49 / 243.61 | 229.53 / 243.63 |
| the same, first call without § | 266.62 / 277.54 | 267.22 / 276.52 |
| the same, warm | 14.52 / 19.14 | 15.81 / 23.63 |
| `cat pods.json \|> json() \|> ...` ([A11](ACCEPTANCE.md#a11--api-response-without-credentials)), one-shot | 232.22 / 246.31 | 232.61 / 246.17 |
| the same, warm | 9.43 / 13.84 | 9.56 / 14.27 |

A warm call is 13 to 25 times faster than a one-shot call and is within a few
milliseconds of an ordinary pipeline. The target set during development was a
median of at most 10 ms and a p95 of at most 25 ms. The p95 was met in all three warm cases,
the median only in the A11 case; the other two take 15 to 17 ms. Most of the
remaining time is what an interactive shell needs to start a process, not the
runtime. The method, earlier figures and those for Linux are in
[docs/ACCEPTANCE.md](ACCEPTANCE.md#benchmark).

### Larger input

expipe is meant for input up to a few megabytes. Larger input works as long as it fits in
memory. Reading it takes little time, but an expression that divides it into lines and fields
takes longer than awk, and much more memory. Measured on 2026-12-30 with an invented log
(about 55 bytes per line), read from a file by `expipe --one-shot`, as in a script; median of
three runs:

| Input | Count matching lines: expipe | awk | Sum per group: expipe | awk |
| --- | --- | --- | --- | --- |
| 1 MB, 18,108 lines | 0.25 s, 92 MB | 0.03 s | 0.37 s, 113 MB | 0.03 s |
| 10 MB, 181,093 lines | 0.41 s, 184 MB | 0.28 s | 1.67 s, 408 MB | 0.24 s |
| 30 MB, 543,265 lines | 0.83 s, 370 MB | 0.84 s | 5.23 s, 995 MB | 0.70 s |

The second figure of expipe is its largest resident size; awk needed about 1 MB (Apple M1 Pro
with 16 GB, macOS 27.2, Elixir 1.20.5 / OTP 29, awk 20200816). The machine was not idle: the
load average was 5 to 9. These are few measurements on one machine, not a benchmark. A line of the log looks like `2026-12-01T10:00:00Z ERROR db 3915 ms request
finished`. The commands were:

```sh
expipe --one-shot 'lines() |> Enum.count(&String.contains?(&1, " ERROR "))' < FILE
awk '/ ERROR /{n++} END{print n}' < FILE

expipe --one-shot 'lines() |> Enum.map(&String.split/1) |> Enum.group_by(&Enum.at(&1, 2), &String.to_integer(Enum.at(&1, 3))) |> Map.new(fn {s, ms} -> {s, Enum.sum(ms)} end) |> Enum.sort() |> Enum.map_join("\n", fn {s, n} -> "#{s} #{n}" end)' < FILE
awk '{s[$3]+=$4} END{for(k in s) print k, s[k]}' < FILE
```

Reading alone, with the expression `byte_size()`, took 0.29 seconds for 21 MB and 0.54 seconds
for 100 MB in a one-shot call, the start of the VM included, and 0.10 and 0.49 seconds in a warm
call ([all sizes](ACCEPTANCE.md#time-to-read-the-input-of-a-one-shot-call-2026-12-30)).

To make large input smaller, filter it first, for example with `grep` or `jq`.
