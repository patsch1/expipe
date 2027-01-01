# Troubleshooting and limitations

What to do when a line does not run as expected, and what expipe does not do.
`expipe-zsh status` is the first thing to look at: it shows the key, the CLI,
`elixir` and the state of the resident runtime.

- [Troubleshooting](#troubleshooting): what you see, and what to do
- [Why a call runs one-shot](#why-a-call-runs-one-shot): the messages of `EXPIPE_DEBUG`
- [Other messages](#other-messages): the rest, in a table
- [Known limitations](#known-limitations)

## Troubleshooting

**The key does nothing, or inserts §.** § becomes ` |> ` after a command and, in the
Elixir part, after a complete term; [elsewhere it is literal](USAGE.md#keys-and-load-order).
Check `expipe-zsh status`. If your
keyboard has no § or your terminal sends something else, run `expipe-zsh key` and press the key that you want. An Alt
binding such as
`'^[p'` needs a terminal that sends Option as Meta on a Mac
([more about keys](USAGE.md#another-key)). Typing ` |> ` always works.

**The setting of `EXPIPE_KEY` is ignored.** `expipe-zsh status` still shows `key: §`, and a
line `EXPIPE_KEY: '^Xj' has no effect: it was set after the plugin was loaded.` The
plugin reads the variable only when it is loaded. Put the setting before the `source` line in
`~/.zshrc` and open a new shell. In a shell that is open, use `expipe-zsh key '^Xp'`.

**"expipe: 'F5' is not a key in bindkey notation, such as '^Xp' or '\e[15~'; ..."**
Give what the key sends, not its name; `Ctrl+V` and then the key shows it. After this
message at startup, `EXPIPE_KEY` is ignored and no key is bound, not even §.
`EXPIPE_KEY=off` or an empty value binds no key on purpose.

**"expipe: ...; nothing was changed. To try another key, such as Alt+p or F5: expipe-zsh key"**
The key that you pressed after `expipe-zsh key` cannot be used, for the reason that the message
gives. If nothing happens when you press a key, the terminal program or the system keeps it for
itself: press another one, or Ctrl+C.

**"expipe: ... What still comes is dropped; press Ctrl+C to go back to the prompt"** After
`expipe-zsh key` more than one key arrived, or only the beginning of one, such as Esc. It could be
a paste, whose lines would run at the prompt. Press Ctrl+C, then try again. Nothing was changed.

**"expipe: ... now inserts |> in the keymaps emacs and viins, but not in the one in use"** You use a
keymap of your own. expipe leaves it alone; the next line of the message is the command that binds
the key there, too.

**"expipe: reading a key press needs a terminal and no subshell; ..."** Run `expipe-zsh key`
directly at the prompt, not in a pipe, in `$(...)` or in a widget.

**"expipe: CLI not found or not executable: /path/to/bin/expipe (set EXPIPE_BIN)".**
The plugin found no CLI; the path is the last location it tried (it is
omitted when `EXPIPE_BIN` names a command that is not on `PATH`). Install it
(`make install`), run `make build` in the checkout you source the plugin from,
or set `EXPIPE_BIN=/path/to/bin/expipe`.

**A call exits with 127.** The installation or its Elixir is not usable. The
expression did not run:

| Message | What to do |
| --- | --- |
| `compiled code not found in ...; run 'make build' in the expipe checkout` | The launcher of a checkout found no compiled modules. Run `make build` there |
| `compiled code not found in ...; install expipe again` | The same in an installation. Run `make install` again |
| `Elixir ... is too old; install Elixir 1.18 or newer and make sure it comes first on PATH` | Often a version manager that selects another Elixir in this directory. Only a one-shot call says this. A warm call works until the expression uses JSON, and then fails with `module JSON is not available` |
| `the compiled code in ... is incomplete or was built for a newer Erlang/OTP than N; build and install expipe again` | A file is missing, or `PATH` now has an older Erlang than the one that built expipe. Select the newer one, or run `make build` and `make install` again |
| `cannot find the launcher expipe-oneshot; run 'make build' or install expipe again` | `bin/expipe` was copied or moved without the files that belong to it, or these are missing. Use it where `make build` or `make install` put it, or install again |
| `elixir not found on PATH; install Elixir 1.18 or newer and make sure 'elixir' is on PATH` | See "elixir not found on PATH" below |
| `cannot run .../expipe-oneshot: ...` | The launcher is there but the system does not start it; the end of the message says why, for example a missing execute permission. Install again |
| `cannot locate ...`, `cannot resolve symlink ...`, `cannot access ...`, `cannot enter ...` | The launcher does not reach its own files. Look at the links and permissions of the path in the message, or install again |

**"expipe: no permission to write to ...; nothing was changed."** `make install` or
`make uninstall` may not write to the prefix. Use a directory of your own,
`make install PREFIX="$HOME/.local"`, or run the `sudo` command that the message
shows.

**"zsh: command not found: expipe".** The plugin finds the installed CLI by itself, but
`expipe` typed as a command needs `$PREFIX/bin` on `PATH`. In a checkout that is not
installed, write `./bin/expipe`, or run `export PATH="$PWD/bin:$PATH"` there.

**"expipe: ** (Protocol.UndefinedError) protocol Enumerable not implemented for
BitString".** The input is one string, and the functions of `Enum` need a list or
a map. Start with `lines()` or `json()`. The next line says the same: `expipe: a string
is not a list; divide it first, for example with lines() or json()`.

**"expipe: ** (JSON.DecodeError) invalid byte N at position (byte offset) M", or "unexpected end
of JSON binary at ...".** The input of `json()` is not one JSON document. N is the code of the
first byte that does not fit, and M its place, counted from 0. To see the input, run the
command without the Elixir part, for example `COMMAND | head -c 300`.

| Message | Usual cause |
| --- | --- |
| `invalid byte 60` (`<`) at position 0 | An HTML page, often an error page. With `curl`, `-f` makes an HTTP error a failure |
| Another byte near the start, such as 45 (`-`) in a date | Plain text, or a log line before the JSON. For text use `lines()` |
| `invalid byte 10`, a line end, after the first object | One JSON object per line. Use `lines() \|> Enum.map(&json/1)` ([example](COOKBOOK.md#26-json-logs-one-object-per-line)) |
| `unexpected end of JSON binary` at position 0 | Empty input: the command printed nothing, or only an error on standard error |
| `unexpected end of JSON binary` further on | The document was cut off |

The messages are the same with Elixir 1.18, 1.19 and 1.20.

**"function ... is undefined or private. Did you mean: ..."** The name or the number
of arguments is wrong. The message lists similar functions of the module, for example
`* frequencies/1` for `Enum.frequences()`. The number after `/` counts the input too.

**A compiler message after `> file`, `| grep`, `&` or `2>/dev/null`.** Everything
after `|>` is Elixir. Use the CLI instead: `COMMAND | expipe 'ELIXIR' > FILE`.

| Typed after the Elixir part | Message |
| --- | --- |
| `> out.txt` | `error: undefined variable "out"` |
| `\| grep ERROR` | `error: misplaced operator \|/2` |
| `&` | `syntax error before: '&'` |
| `2>/dev/null` | `syntax error before: "2"` |
| `; echo done` | `syntax error: expected exactly one expression, found another one` |

After most such mistakes a second line follows: `expipe: everything after |> is
Elixir; to continue in the shell use: COMMAND | expipe 'ELIXIR' > FILE`. No hint does
not mean that the rest of the line is Elixir: it is missing, for example, after
`&& echo ok`, `; echo done`, `> out &` and `> README.md`.

**"expipe: ** (FunctionClauseError) no function clause matching in Access.get/3".**
The JSON document is an object, and the expression treats it as a list:
`json() |> Enum.map(& &1["name"])` then receives pairs of key and value. Take the
list out first: `json() |> Map.fetch!("items") |> Enum.map(& &1["name"])`.
`json() |> Map.keys()` shows the keys. The opposite mistake, a key looked up in a
list, gives `the Access module supports only keyword lists (with atom keys)`.

**`expipe lines() < app.log` prints nothing.** Without quotes this is Zsh syntax
that defines functions, here one named `expipe` and one named `lines`. Afterwards
`expipe` calls the function. Remove both with `unset -f expipe lines`, and quote the
expression: `expipe 'lines()' < app.log`.

**"elixir not found on PATH".** The plugin and the launchers run `elixir` from
`PATH`. With a version manager, make sure its shims or paths are set up in
interactive shells.

**A line is refused.** Nothing ran; the line stays editable. Messages:

| Message | What to do |
| --- | --- |
| `lists, jobs, heredocs and compound commands are not supported before \|>` | Put a list into a group: `(printf x && printf y) \|> String.upcase()`. In `a && b \|> f()` the pipe would belong to `b` only. For loops, jobs and heredocs use the CLI: `for i in 1 2; do echo $i; done \| expipe 'lines()'` |
| `\|> must stand after the closing ) of the group` | Close the group before `\|>`; inside a group, use the CLI |
| `the shell command before \|> must be on a single line` | Join the lines up to the first `\|>`, or use the CLI |
| `these lines are not clearly one Elixir expression` | End a line with `\|>` or begin the next one with it, and close all brackets and quotes. Comments are not accepted. Two commands must be pasted one by one |
| `\|> works on a single line only; press Ctrl+C to cancel the continuation lines` | There is a `\|>` in a multi-line command, typed (also in a heredoc body) or from a history event; press Ctrl+C and enter it on one line |
| `put a space on both sides of \|>` | Write ` \|> ` with spaces |
| `missing shell command before \|>`, `missing Elixir expression after \|>`, `missing command before \|>`, `missing command in the pipeline before \|>`, `missing redirection target before \|>` | Complete the line |
| `\|> inside a command substitution is not supported` | Zsh would execute this `\|>`. Use the CLI inside: `x=$(printf abc \| expipe 'String.upcase()')` |
| `ambiguous \|> inside a longer word` | expipe cannot tell whether this `\|>` is text. Put it in plain quotes, or use the CLI |
| `ambiguous operator before >` | `a \|\|> b` and similar are refused; separate the tokens |
| `press Enter to run a \|> line` | Ctrl+O, `accept-and-hold` and `accept-and-infer-next-history` do not run expipe lines; a history event is shown expanded first. Press Enter |
| `history expanded; press Enter to run` | An event in the command before `\|>` was expanded, or an event produced a [raw `\|>` entry](USAGE.md#entries-with-a-raw-). Check the line and press Enter again |

**You want Zsh's `|>` (pipe into a redirection).** While the plugin is loaded,
a top-level `|>` is the expipe boundary. Write `| >file` with a space instead.

**A file named after the Elixir code appeared, or a file was truncated.** A
`|>` was executed by Zsh itself, for example by `r` on an entry with a raw
`|>`, in `eval '...'`, or in a shell that has not sourced the plugin; see
[History](USAGE.md#history) and [Trust boundary](USAGE.md#trust-boundary).

**Up shows `... | expipe '|>' '...'` instead of the typed line.** The entry names
another CLI than the one in `expipe-zsh status` (the word before `'|>'` differs
from what Enter would write now), the CLI file is missing, the plugin is not
loaded or was unloaded, `SH_GLOB` was set when it was loaded, or another plugin
or theme replaced a line editor hook with a plain `zle -N`. The command is safe
to run as shown.

**The screen shows `... | expipe '|>' '...'` after Enter.** That is the command that Zsh runs,
and the default. To keep the line as you typed it, see
[What the screen shows](USAGE.md#what-the-screen-shows). With
`display: typed` in `expipe-zsh status` it still happens if a widget of another plugin accepts the line without calling
`accept-line`, if a `zle-line-finish` hook changes the line, if the line was a history event
such as `!!`, after `accept-and-hold` in an incremental search, if `SH_GLOB` was set when the
plugin was loaded, or if another plugin has wrapped `zle-line-finish` at an unlucky moment; then
open a new shell. What the screen shows then is the command that has run. [The complete list](SPEC.md#5-editor-quality)

**`expipe: this line was not run, because something replaced zle-line-finish`.** Another
plugin or a trap took away the hooks of expipe while the line was being accepted. The line is
in the editor again; press Enter. This shell shows generated commands from now on. Only with
`EXPIPE_DISPLAY=typed`.

**`expipe: this line was not run: another widget changed it after Enter`.** A widget that wraps
`accept-line` changes the line after it was accepted. Only with `EXPIPE_DISPLAY=typed`;
`expipe-zsh display command` goes back to the default.

**`expipe: this line was not run: Enter was interrupted`.** A signal arrived while the line was
being accepted, and a trap function of yours returned a failure, which ends expipe's hook. The line is in the
editor again; press Enter. Only with `EXPIPE_DISPLAY=typed`.

**`expipe: cannot tell whether this line ran: ...`.** Another plugin or a trap interfered with Enter
and also with the hook by which expipe sees that a command runs; or you have a function named `preexec`,
with which expipe cannot be sure (one in `preexec_functions` is no problem). Look whether the command had its effect before you enter it again; Up shows it
if it is in the history. Only with `EXPIPE_DISPLAY=typed`.

**The typed line is there twice, or the prompt looks wrong after Enter.** With
`EXPIPE_DISPLAY=typed` this is known only for a signal whose trap runs in the instant after the
last drawing. `expipe-zsh display command` goes back to the default. Please
[report it](https://github.com/patsch1/expipe/issues/new/choose) with the name of your prompt
theme.

**With a framework or another plugin:**

| What you see | Why, and what to do |
| --- | --- |
| zsh-autosuggestions suggests `... \| expipe '\|>' '...'`, and nothing for a line with a typed `\|>` | Suggestions come from the history, which holds the generated command. Accepted, it runs as it is. For suggestions as typed, set [`ZSH_AUTOSUGGEST_STRATEGY`](USAGE.md#search-for-a-typed-line). [Details](COMPATIBILITY.md#limitations) |
| `!!` and a space inside the expression become the previous command | Oh My Zsh binds the space key to `magic-space`. The result is visible before Enter. To switch it off: `bindkey ' ' self-insert`. [Details](COMPATIBILITY.md#limitations) |
| The colors of a recalled line do not fit until the next key | The syntax highlighter was loaded before expipe. Load it after expipe. What is entered and run is the same. [Details](COMPATIBILITY.md#limitations) |

**A call waits about 5 seconds, and the next ones do not.** The resident runtime could
not start, for example because it cannot load its compiled code. The call waits for
`EXPIPE_START_TIMEOUT` and then runs one-shot; the calls of the next 60 seconds do so
at once. `expipe-zsh status` then shows `not running (a start failed less than a
minute ago)`. Run `make build` and `make install` again.

**Every call takes about a quarter of a second.** The calls run one-shot. `expipe-zsh
status` says why if this shell has no session, in the line `session: off (...)`:

| Reason | What to do |
| --- | --- |
| `EXPIPE_ONESHOT is set` | `unset EXPIPE_ONESHOT` |
| `no CLI` | Install or build the CLI, or set `EXPIPE_BIN` |
| `the CLI is a script, not the native client` | Run `make build` with a C compiler and look at its line about `bin/expipe`; or `EXPIPE_BIN` names a wrapper script |
| `EXPIPE_SOCKET or EXPIPE_SESSION_PID was changed in this shell` | Open a new shell |
| `the socket path would have N bytes, more than 100: PATH` | Set `XDG_RUNTIME_DIR` to an existing private directory with a short path before the plugin is sourced. If the directory does not exist, the [next one](USAGE.md#resident-runtime) is used, in the end `/tmp` |

If there is a session, run `export EXPIPE_DEBUG=1` and repeat the call. The client then
prints [the reason](#why-a-call-runs-one-shot).

**After Ctrl+C the next calls are slow.** Ctrl+C during an evaluation ends the runtime. A
call that comes while the old one is still ending runs one-shot, and the call after it
starts the new runtime. This is normal;
[more about it](USAGE.md#after-ctrlc).

**The runtime is replaced after every call of one kind.** `expipe-zsh status` shows another
process number after each call. The expression leaves a process or a port in the VM, for
example with `spawn/1`, or [a host name lookup](#a-host-name-lookup-ends-the-runtime). The
result is right; only the call after it is slow.

**A call behaves as if something old were still there.** State in the VM lasts
until the runtime ends. `expipe --runtime stop` gives the next call a new one.
The same helps if another version still answers after `EXPIPE_BIN` or `PATH` was changed
([why](INSTALL.md#which-cli-the-plugin-uses)), or after an upgrade that
[left the old version in place](INSTALL.md#shells-that-are-open).
After a crash the socket file can remain; the next call replaces it.

**"expipe: the resident runtime has not stopped yet", or `runtime: not answering` in
`expipe-zsh status`.** Something still listens on the socket of the runtime but does not
react, for example because the process is suspended. Run `expipe --runtime stop` again. If
that does not help, find the process in the same shell and end it with `kill -9` and the
number that this prints:

```sh
pgrep -f "${EXPIPE_SOCKET:?}"
```

It is the runtime of this shell only; those of other shells have another socket. The next
call starts a new one.

**"expipe: no runtime session: EXPIPE_SOCKET is not set".** `expipe --runtime ...` was
called in a shell without a resident runtime: the plugin is not loaded there, for example
after `expipe-zsh unload`, or `expipe-zsh status` shows `session: off (...)` with the
reason. Calls of `expipe` still work, one-shot.

**"expipe: resident runtime lost ..." (exit 69).** The VM ended during the call:
the expression stopped it, it was killed, or it ran out of memory. See
[Failure semantics](USAGE.md#failure-semantics); use `--one-shot` for an expression that
ends the VM on purpose. If the line `expipe: a directory with the code of the running
Elixir, Erlang or expipe was changed during the call; ...` comes before it, usually an
upgrade or `make build` ran at the same time. Any other change in these directories, such as a
new file, counts as well. The next call works again.

## Why a call runs one-shot

With `export EXPIPE_DEBUG=1` the client prints one line on stderr when a call does not use
the resident runtime. The result of the call is the same. `unset EXPIPE_DEBUG` ends this.

```text
expipe: one-shot: the runtime directory is open to other users
```

| Reason after `expipe: one-shot:` | Meaning, and what to do |
| --- | --- |
| `EXPIPE_ONESHOT is set`, `--one-shot was given` | As you asked. `unset EXPIPE_ONESHOT` turns the runtime on again |
| `EXPIPE_SOCKET is not set` | No session in this shell; `expipe-zsh status` says why. Normal in a script |
| `EXPIPE_SOCKET is not an absolute path`, `EXPIPE_SOCKET is too long for a socket address` | The variable was changed. Open a new shell |
| `not started by the interactive shell of the session` | Normal in scripts, in subshells such as `$(...)` and in programs that an expression starts |
| `descriptor N is closed`, `standard input is a directory` | The call has an unusual redirection. If that is a mistake, the one-shot call says what is wrong |
| `the working directory has no path` | The current directory was removed or cannot be read. Change to another one |
| `the arguments and the environment do not fit into one frame` | The expression and the exported variables are too large together. Read large data from stdin |
| `the runtime directory belongs to another user`, `... is open to other users`, `... is not a directory` | expipe does not use a directory that others could change. Correct the owner, set its mode with `chmod 700`, or [choose another place](USAGE.md#resident-runtime) |
| `cannot create the runtime directory: ...`, `cannot write the lock file: ...` | The place for the socket is not writable or full. [Choose another one](USAGE.md#resident-runtime) |
| `the runtime socket is not a socket of this user`, `the runtime belongs to another user` | Something else is at the path of the socket. Look at it before you remove it |
| `cannot find the launcher expipe-runtime`, `the runtime launcher failed` | The installation is incomplete, or `elixir` is not on `PATH`. `printf x \| expipe --one-shot 'String.length()'` often shows the message. Run `make build` and `make install` again |
| `the runtime did not start in time` | It needed more than `EXPIPE_START_TIMEOUT` seconds. On a slow machine, export a larger value; otherwise see "A call waits about 5 seconds" above |
| `a start of the runtime failed less than 60 seconds ago` | Calls do not try again for 60 seconds, so that not every call waits. `expipe --runtime start` tries at once and prints the reason if it fails |
| `another call is still starting the runtime`, `the runtime was stopped meanwhile` | Normal when calls or `expipe --runtime stop` run at the same time |
| `the runtime did not answer in time` | It is suspended or blocked. See "has not stopped yet" above |
| `the runtime closed the connection`, `the runtime refused the request (code 4): ...` | The runtime was just ending, for example after Ctrl+C. A later call starts a new one |
| `the runtime refused the request (code 2): ...` | It evaluates another call, or cleans up after one that was stopped with Ctrl+C |
| `the runtime refused the request (code 1): ...` | Client and runtime are from versions that do not fit together. If it comes again, run `expipe --runtime stop` |
| `the runtime refused the request (code 3): ...` | The text says what the runtime could not take over, for example a directory that it cannot enter or an exported variable that is not valid UTF-8. Such a variable makes every call of the shell run one-shot |

Other reasons name a system call and its error, such as `connect: ...` or `fork: ...`.
A code 5 or 6, or `the runtime sent ...`, should not occur; please report it.

## Other messages

Exit statuses are explained under [Failure semantics](USAGE.md#failure-semantics).

| Message after `expipe:` | Exit | Meaning, and what to do |
| --- | --- | --- |
| `missing EXPRESSION`, `empty EXPRESSION` | 2 | Give the Elixir part as one argument |
| `expected exactly one EXPRESSION argument` | 2 | The expression is not quoted, so the shell divided it. Put it in single quotes |
| `unknown option ...` | 2 | Write `--` before an expression that begins with `-` |
| `usage: expipe --runtime status\|start\|stop` | 2 | `--runtime` takes one of these three words |
| `the resident runtime needs the native client; this is the one-shot launcher` | 2 | expipe was built without a C compiler. Run `make build` with one, and `make install` |
| `cannot start the resident runtime: REASON` | 1 | REASON is one of the [reasons above](#why-a-call-runs-one-shot) |
| `cannot stop the resident runtime: REASON` | 1 | The same; for a runtime that does not react see "has not stopped yet" |
| `input is not valid UTF-8 (first invalid byte at offset N)` | 1 | The input is binary or has another encoding. Convert it first, for example `iconv -f ISO-8859-1 -t UTF-8 FILE \|> ...` |
| `cannot read standard input: ...` | 1 | stdin is a directory or not open for reading. Check the redirection |
| `cannot write to standard output` | 1 | stdout is closed, not writable or full |
| `cannot render result: ...` | 1 | The `Inspect` implementation of the result raised an error. Return a plain value |
| `** (exit) killed`, `the evaluation was killed` | 1 | The expression, or a process linked to it, killed the evaluation |
| `the expression failed, and the error cannot be shown`, `the call failed, and the error cannot be shown` | 1, or 69 | Code that is needed to show the error is missing, for example during an upgrade. Repeat the call if it has no side effects |
| `N more diagnostics not shown`, `further log messages not shown` | – | Only the first 20 are printed. Correct those first |
| `[LEVEL] log event could not be formatted`, `log event could not be processed` | – | A log message of the expression was faulty. The result is not affected |
| `another widget wraps accept-line; expipe stays loaded as a pass-through` | – | After `expipe-zsh unload`: another plugin still calls the widget of expipe, which now does nothing of its own. Open a new shell to be rid of it |

## Known limitations

These are the known limitations that a user can meet. Rare internal cases are described where
they belong: in the [behavior contract](SPEC.md), the [design notes](DESIGN.md#resident-runtime)
and the [protocol](PROTOCOL.md). A limitation that needs more than a few lines has a heading of
its own; the others are in the lists.

- [The line](#the-line)
- [The resident runtime](#the-resident-runtime)
  - [Another build is selected while a runtime is running](#another-build-is-selected-while-a-runtime-is-running)
  - [The runtime ends some seconds after its shell](#the-runtime-ends-some-seconds-after-its-shell)
  - [A host name lookup ends the runtime](#a-host-name-lookup-ends-the-runtime)
  - [Short lines take more than 10 ms](#short-lines-take-more-than-10-ms)
- [One-shot calls and large input](#one-shot-calls-and-large-input)
  - [SIGTERM while a one-shot call starts](#sigterm-while-a-one-shot-call-starts)
  - [A syntax error uses up the input on OTP 26 and 27](#a-syntax-error-uses-up-the-input-on-otp-26-and-27)
  - [Large input is slow](#large-input-is-slow)
- [Other plugins and platforms](#other-plugins-and-platforms)

### The line

- Zsh only; Bash is not supported. Before `|>` only commands, pipelines and groups of them, on
  one line; no lists outside of a group, loops, jobs or heredocs.
- The expression can go on over several lines only if it is clearly one; a few valid ones
  are [refused](SPEC.md#1-user-interaction). Enter does not start a new line; Alt+Enter does,
  or in vi mode Ctrl+V Ctrl+J.
- Input is buffered until EOF; no streaming mode.
- Text that is evaluated later, in `eval`, an alias or `zsh -c`, is not checked for `|>`; see
  [Trust boundary](USAGE.md#trust-boundary).
- A history event before `|>`, such as `!!`, is shown expanded first and needs a second
  Enter.
- `fc -l`, `preexec` hooks and window titles that they set show the generated command, not
  the typed line. Zsh's history searches, such as `Ctrl+R`, match the generated command. For a
  search by the typed line, [bind a widget of expipe](USAGE.md#search-for-a-typed-line).
- Entries with a raw `|>` from other sources keep stock Zsh semantics with `r`,
  `fc` or without the plugin; see [History](USAGE.md#history).
- `expipe-zsh key` protects against pasted lines, also if a signal interrupts it. Three cases
  remain, in which the rest of a paste arrives at the prompt or in another program:
  - a terminal without bracketed paste, and a paste that pauses right after its first character
    or after a Ctrl+C in it;
  - a paste whose text contains the bytes that mark the end of a paste (`Esc [201~`), and that
    pauses after them. Whether a terminal program removes them from pasted text was not tested;
  - a signal that ends the shell during the paste: SIGKILL, or one without a trap, such as
    SIGUSR1 or SIGHUP.

  Your traps run only after the question, once for each signal. So a trap for HUP or TERM that
  ends the shell waits until a paste that has begun is over.
- Choosing a key was tested with the bytes that terminals send, in a pseudo-terminal, not with
  real keyboards, layouts and terminal programs.
- In a few places § stays literal although an operator would fit, or offers one that makes
  no sense; see [the key](USAGE.md#keys-and-load-order). Typing ` |> ` always works.
- A few lines in which `|>` is only text are refused, such as `|>` in
  arithmetic, after a heredoc operator, or in a heredoc body typed at the
  prompt. The [behavior contract](SPEC.md#2-boundary-recognition) lists
  them.
- A widget that calls `zle .accept-line` directly is covered at the primary
  prompt: a line that Enter would refuse is not run and comes back at the next
  prompt. Not covered are continuation lines accepted that way, and any line if
  `SH_GLOB` was set at load time or another plugin replaced the
  `zle-line-finish` hook. There Zsh runs `|>` itself and can overwrite a file.
- A trap function of yours that returns a failure, such as `TRAPUSR1() { ...; return 1 }`, ends
  whatever function is running, also expipe's. If one signal arrives while Enter is handled and
  another one right after it, Zsh can run the line as typed: the expression is not run, and
  `|> word` creates or overwrites a file `word`. This was seen only with signals sent on
  purpose, with both values of `EXPIPE_DISPLAY`, and in 0.1.0-rc.1, too. One signal is enough if the
  function also replaces the line editor hooks. Let such a function
  return 0, or use `trap 'COMMANDS' USR1` without `return`.
- Another plugin that writes the typed line back into the buffer after Enter can make Zsh run it as
  typed, with the same consequence. By default, and in 0.1.0-rc.1, a `zle-line-finish` hook that runs
  after that of expipe is enough for that. With `EXPIPE_DISPLAY=typed` such a hook is harmless, but
  not code that does it later still or takes both hooks of expipe away. Unloading expipe in a
  wrapper of `accept-line`, before Enter reaches expipe, has this effect with both. No plugin that does any
  of this is known ([the exact conditions](SPEC.md#5-editor-quality)).
- With `EXPIPE_DISPLAY=typed`, a `zle-line-finish` hook of another plugin sees the typed line,
  and saves a raw `|>` if it saves the line; see [Hooks that read or change the accepted line](COMPATIBILITY.md#limitations).

### The resident runtime

- The first call of a shell, one-shot calls and calls outside the interactive
  shell start a VM and take about a quarter of a second.
- The resident runtime needs the native client, so a C compiler at build time.
  If `expipe` is a wrapper script, the plugin does not use the runtime.
- One warm call at a time per shell; a simultaneous one runs one-shot. So does a call that
  comes [right after Ctrl+C](USAGE.md#after-ctrlc), while the old runtime is ending.
- Some expressions need `--one-shot`: those that need a terminal or a clean VM, or that end
  the VM with a status of their own. [The list](USAGE.md#what-an-expression-sees).
- A call stopped with Ctrl+Z while it writes its output can keep its old VM until you
  continue or end it.
- A first call in the background that has not begun its start yet when `expipe-zsh unload`
  runs, within milliseconds, can still start a runtime. It ends with the shell or at its idle
  timeout.
- Shells that are open during an upgrade
  [keep the old plugin](INSTALL.md#shells-that-are-open), and a running runtime that keeps its
  old files goes on with the old version.
- A running runtime does not notice code files of Elixir, Erlang or expipe that were
  overwritten in place, for example with `cp`, nor a second change within the same second as
  the last one before it started. Run `expipe --runtime stop` after such a change;
  `make build`, `make install` and ordinary upgrades [are noticed](INSTALL.md#shells-that-are-open).
- If a shell ended without expipe's exit hook and its process number is given to a new process
  within the next seconds, the runtime stays until that process ends, or until its idle timeout
  (10 minutes by default). There is nothing to do; it ends by itself.
- Programs that an expression started are not signaled when you stop the call with Ctrl+C, in a
  one-shot call neither. End them yourself, for example with `kill`.
- The runtime needs a file system that can hard-link a socket. On another one, calls
  run one-shot; [choose another directory](USAGE.md#resident-runtime) with
  `XDG_RUNTIME_DIR`.
- A start that is killed can leave a small file, a dot and six characters, in the runtime
  directory.
- Each interactive shell that uses the resident runtime has a VM of
  [about 75 MB](USAGE.md#memory).

#### Another build is selected while a runtime is running

If `EXPIPE_BIN` or `PATH` selects another build of expipe while the resident runtime of the
shell is running, that runtime goes on answering with the build it was started from. There is
no message, because the client and the runtime compare only the version of their protocol.

- **How to recognize it:** `expipe --version` prints the version of the running build, and
  `expipe --one-shot --version` that of the selected one. The line `version=` of
  `expipe --runtime status` shows the running one, too. Two builds with the same version
  number cannot be told apart this way. `expipe-zsh status` names the selected CLI and says
  nothing about the difference.
- **What to do:** run `expipe --runtime stop` after the switch. The next call starts the
  selected build. If `expipe` is not on `PATH`, use the path in the line `cli:` of
  `expipe-zsh status`.

A new build in the same place, by `make build` or `make install`, is noticed. More about both
cases: [which CLI the plugin uses](INSTALL.md#which-cli-the-plugin-uses) and
[shells that are open](INSTALL.md#shells-that-are-open).

#### The runtime ends some seconds after its shell

Normally the exit hook of expipe stops the runtime at once when the shell ends. In two cases
Zsh ends without running this hook:

- After `exit` inside a function, Zsh runs only the first of its exit hooks, which can be one
  that was registered before expipe's. `exit` typed at the prompt and Ctrl+D are not affected.
- Zsh can crash when its terminal closes while a pipeline runs in the foreground. This is a
  defect of Zsh, also without expipe; it was seen with 5.9 and 5.9.3.

The runtime then ends when it notices that the shell is gone: within about 5 seconds, or at
its idle timeout if `EXPIPE_SESSION_CHECK` is set very high. The same holds for a shell that
was killed.

- **How to recognize it:** a process `beam.smp` is still there for some seconds after the
  shell has ended.
- **What to do:** nothing; it ends by itself. To end it earlier, run `expipe --runtime stop`
  before the function calls `exit`.

#### A host name lookup ends the runtime

An expression that looks up a host name, for example with `:inet.gethostbyname/1`, makes the
runtime end after the call. Erlang starts a helper process for the lookup and keeps it, and
the runtime replaces itself when an expression leaves a process behind. The result is right.

- **How to recognize it:** the call after it is as slow as the first one of a shell, and
  `expipe-zsh status` shows another process number.
- **What to do:** nothing, if a quarter of a second does not matter. Otherwise let a shell
  command in front of `|>` do the lookup.

#### Short lines take more than 10 ms

A warm call takes roughly as long as any other short pipeline. The development aimed at a
median of 10 ms from Enter to the next prompt. The shortest lines do not reach it: they took
15 to 17 ms on the machine of the [measurements](USAGE.md#performance). Most of that is the
time in which an interactive shell starts a process, so no setting changes it.

### One-shot calls and large input

- On OTP 26 and 27, a stdin that is open but not readable (`expipe ... 0>file`)
  makes a one-shot VM hang until Ctrl+C; OTP 29 reports it. A directory on stdin is
  reported on every version.

#### SIGTERM while a one-shot call starts

SIGTERM (`kill`) should end a call at once, without output and with status 143. While the VM
of a one-shot call boots, about the first quarter of a second, it can have another effect: the
signal is ignored and the expression runs to its end, or the call ends with status 0 and
messages of the VM. This was measured on macOS with OTP 29; other systems and versions were
not measured. Warm calls are not affected, because the client is a small program of its own.

- **How to recognize it:** the call goes on after `kill`, or prints
  `[notice] SIGTERM received - shutting down`. A status of 0 does not show then that the
  expression ran.
- **What to do:** send the signal again. Ctrl+C (SIGINT) works at any time.

#### A syntax error uses up the input on OTP 26 and 27

On these versions the VM reads stdin from boot on, before expipe has parsed the expression. So
a one-shot call with a syntax error, which evaluates nothing, can consume input that the next
program on the same stdin was meant to read, as in `{ expipe 'Enum.map('; cat; } < file`.
Calls that run one-shot because the runtime cannot be used are affected as well. `--help`,
`--version` and wrong arguments are not, except an expression that consists only of Unicode
whitespace.

- **How to recognize it:** expipe reports a syntax error (status 2), and the next program finds
  its input empty or incomplete.
- **What to do:** correct the expression and run the whole command again. Where that is not
  possible, give each program its own redirection, or use OTP 29, on which the input was
  untouched.

#### Large input is slow

expipe reads all of its input into memory before it evaluates the expression. It is meant for
input up to a few megabytes. In one-shot calls on one machine, 10 MB took 1.8 to 3.4 seconds and
30 MB 8 to 12 seconds and up to 900 MB of memory; `awk` needed less than a second
([figures](USAGE.md#larger-input)). The resident runtime was not measured with such input.

- **How to recognize it:** the time and the memory grow with the size of the input, and
  nothing is printed before the end.
- **What to do:** make the input smaller in front of `|>`, for example with `grep` or `jq`, or
  use a tool that works line by line.

### Other plugins and platforms

- Do not call `expipe-zsh unload` from a line editor widget of your own: if the key of
  expipe was the last one before it and the widget then reads `$widgets`, Zsh can crash.
- Of the plugin managers only antidote and zinit were tested. The limits with them, with fzf
  and Atuin and with the plugins and frameworks that were tested, and those of pasting, copied keymaps and `expipe-zsh
  unload`, are listed under [compatibility](COMPATIBILITY.md#limitations).
- Tested on macOS (Apple silicon) and Linux arm64 in containers; Linux on x86_64
  is tested by the GitHub Actions workflow only. Not tested: Linux on other
  hardware, musl, Intel Macs, Zsh versions other than 5.9.x. OTP 25 is not supported.
- The Homebrew formula was installed with a real Homebrew on Linux arm64 only. On
  macOS its build and test steps were run by hand, without `brew`
  ([details](../packaging/homebrew/README.md#what-was-verified)).
