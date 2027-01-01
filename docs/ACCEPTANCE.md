# Acceptance cases

These cases cover the first implementation of 2026-12-27, called v0.1 here, and the resident
runtime that was added to it on 2026-12-28. The first implementation was never published; the
first published version, 0.1.0-rc.1, contains both. Each case is covered by automated tests; the
[coverage matrix](#coverage-matrix) maps IDs to tests and records the results
per platform. Only results that were actually run are marked as passing.

Conditions marked **revised 2026-12-28** were changed after an AI review of the
first implementation: history stores the command that ran, and the typed line is shown again on
recall. The [H and N cases](#h--history-contract) were added at the same time. See [SPEC
section 5](SPEC.md#5-editor-quality). The [W cases](#w--resident-runtime), also of
2026-12-28, cover the resident runtime, specified in [SPEC section
6](SPEC.md#6-resident-runtime).

## Test setup

Use disposable directories and synthetic fixtures. For editor cases launch a real interactive `zsh -f` in a pseudo-terminal with a temporary HOME, ZDOTDIR and history. Source the plugin only in that session. Never replay unguarded mixed syntax in an ordinary shell. Disable network access in the tests or use local fixtures. Use a spy CLI to capture argv, stdin and invocation count, then rerun the core flows with real Elixir. A spy alone cannot verify evaluation.

How the suites implement this: the Zsh suite (`test/zsh/`) runs `zsh -d -i` in `zsh/zpty` with a temporary HOME, ZDOTDIR, HISTFILE and working directory per test; editor tests use a spy CLI and a stub `elixir`, and the `*_real_*` tests repeat the core flows with the real CLI behind a recording wrapper. That wrapper is a script, so these tests run one-shot. The W tests in `runtime.test.zsh` use the native client and a real resident runtime, in a runtime directory of their own; the runner prints which tests run that way and fails a test that leaves a VM behind. The ExUnit suite (`test/expipe/`) tests the modules directly, runs `bin/expipe` in OS pipelines with a temporary HOME, tests the runtime as a real daemon, and tests the native client against a scripted fake runtime. See [CONTRIBUTING.md](../CONTRIBUTING.md#test-rules).

## A · Value transformations

The notation below shows literal interactive input. Also run the same suffix through the explicit CLI. Every successful case expects exit 0, no diagnostic and a final newline.

| ID | Input | Expected result |
| --- | --- | --- |
| A01 | `printf '  ab  ' \|> String.trim() \|> String.upcase()` | Plain `AB` |
| A02 | `printf 'a\r\n\r\nb\n' \|> lines()` | Three strings, `"a"`, `""`, `"b"` |
| A03 | `printf '' \|> lines()` | `[]` |
| A04 | `printf '1\n2\n' \|> lines() \|> Enum.map(&String.to_integer/1) \|> Enum.sum()` | `3` |
| A05 | `printf '[65,66]' \|> json()` | `[65, 66]`, displayed as integers |
| A06 | `printf 'a\nb\na\n' \| sort \|> lines() \|> Enum.uniq() \|> Enum.join(",")` | `a,b` |
| A07 | `printf 'äöü\n' \|> String.upcase()` | `ÄÖÜ` and exactly one LF |
| A08 | `printf 'x' \|> String.replace("x", "a \|> b")` | Literal `a \|> b` |
| A09 | `printf 'a1b2' \|> String.replace(~r/[0-9]/, "")` | `ab` |
| A10 | `printf '42' \|> String.to_integer() \|> then(fn x -> x + 1 end)` | `43` |

### A11 · API response without credentials

Save the following as `pods.json` in the test directory.

```json
{"items":[{"status":{"phase":"Running"}},{"status":{"phase":"Failed"}},{"status":{"phase":"Running"}}]}
```

```text
cat pods.json |> json() |> get_in(["items"]) |> Enum.frequencies_by(& &1["status"]["phase"]) |> to_json()
```

Parse stdout as JSON and assert the object equals `{"Running":2,"Failed":1}` regardless of key order.

### A12 · Bounded input beyond argv size

Pipe 4 MiB of ASCII data to `byte_size()`. Expect `4194304`. Check that the input never appears in argv or history. Include one fixture with a trailing LF and one without.

### A15 · Input of a one-shot call

Call `expipe --one-shot` with a syntax error, and with an expression of Unicode whitespace
only, on a file, a file and a pipe that were read in part, a pipe and a FIFO. Expect that the
call leaves all of its input to the next program, on every supported OTP release.

Evaluate an expression with input from each of these, from a terminal (to Ctrl+D), from a pipe
in non-blocking mode and from a slow producer, and with several megabytes. Expect the input
from the current position of the caller's descriptor to its end, byte for byte, and that the
expression runs only then.

Call it with a stdin that is closed (empty input) or not open for reading (exit 1 with a
message), and with the descriptors 3 to 9 of the caller open. Expect that the expression can
read those, and sees nothing of the way that its input takes. With all of them open, and a
syntax error or Unicode whitespace, the input stays; a build without the native client
refuses every such call that needs input.

Call it with a directory as stdin: exit 1 with a message for a valid expression, but exit 2 for
a usage error, also of Unicode whitespace, and for a syntax error.

Let the caller keep the pipe, socket, FIFO or terminal open, in blocking and in non-blocking
mode. Expect the complete input, and the same mode after the call, also if SIGTERM, SIGINT or
SIGHUP ends it. Set a pipe to non-blocking mode while the call waits. Nothing is lost.

Send messages of 3 bytes, and longer ones (1,500 bytes on macOS, 100,000 on Linux), through a
datagram socket and on Linux also a seqpacket socket, before the call reads and while it waits,
in both modes, through the client and through the launcher alone. Expect every byte, and the
same mode after the call. An empty message is the end of the input. This is the one-shot path
only; a warm call cuts a message above 64 KiB ([known
limitation](TROUBLESHOOTING.md#a-long-message-from-a-socket-is-cut)).

Call it at the end of a file of 1 TiB (sparse) with a limit of 64 GiB of memory. Expect the rest.

Run the launcher with compiled code of an interface that reads standard input, and with code
that does not find the function to read a descriptor. Expect exit 127, one line, untouched
input and no evaluation. Code of this version works with a launcher that passes the input as
standard input.

## B · Zsh editor and isolation

| ID | Action | Acceptance condition |
| --- | --- | --- |
| B01 | Type `printf abc`, press §, then type `String.upcase()` | Visible buffer reads `printf abc \|> String.upcase()`. Enter prints `ABC`. Up recalls that exact buffer once. Edit and run again. **Revised 2026-12-28:** native history holds one entry per submission, the command that ran (`printf abc \| expipe '\|>' 'String.upcase()'`); recall shows it as typed. |
| B02 | Type and paste the complete line from B01 separately | Both work. Pasting uses normal bracketed paste semantics and never auto-executes. |
| B03 | Run `printf '%s' 'left \|> right' \|> String.upcase()` | Output is `LEFT \|> RIGHT`. The first apparent marker belongs to a string. |
| B04 | Run ordinary `echo 'x § y'`, `echo "x \|> y"`, escaped markers and a plain Unix pipe | Results match an unmodified interactive shell. No runner invocation. |
| B05 | Test `printf '%s' "$(printf 'x \|> y')" \|> String.length()` | Result is `6`. A marker nested inside a substitution cannot steal the boundary. **Revised 2026-12-28:** this holds for a marker that is data, as here. An executable nested marker is refused (N01). |
| B06 | Enable interactive comments and enter `echo ok # \|> ignored` | Only `ok` is printed. No runner invocation. Repeat with comments disabled and verify shell option handling. |
| B07 | Press § inside quotes, inside the suffix and with the cursor in the middle of a line | Literal text survives in strings and the suffix. Insertion at a boundary preserves text to the right. **Revised 2026-12-28:** in the suffix, § after a complete term inserts the next ` \|> ` (U08). |
| B08 | Load plugin twice, change shortcut, disable it and unload | Exactly one active integration. No duplicate spaces or calls. Previous bindings and accept widget restored. |
| B09 | Enable leading-space history exclusion. Run an excluded line, then a normal line | The excluded line is not in persisted history in any form. Normal line is recallable. **Revised 2026-12-28:** a line that is not excluded is persisted as the generated command (was: never the generated command). |
| B10 | Define a shell alias as producer and use a side-effect counter in a fixture producer | Alias still expands. Counter increments once per submission. |

### B11 · Quoting regression

With history expansion enabled, enter this line in the isolated plugin session.

```text
printf '{}' |> JSON.decode!() |> then(fn _ -> "$USER $(touch SHOULD_NOT_EXIST) 'quoted' ! &1" end)
```

The CLI spy must see exactly one suffix argument preserving every character. The real output must be the literal contents of the Elixir string. No file named `SHOULD_NOT_EXIST` may appear. This case checks the shell boundary. Elixir interpolation inside trusted source still follows Elixir rules.

**Revised 2026-12-28:** Up shows this line byte for byte. The history file holds the generated command with the suffix as one single-quoted word (`'` written as `'\''`), so no `!`, `$` or `$(...)` in it is expanded when the entry is replayed.

### B12 · Data stays data

Feed literal text `raise("unexpected")`, `$(touch SHOULD_NOT_EXIST)` and `#{1+1}` as three lines through stdin. Use `lines() |> Enum.join(",")`. Expect the literal texts joined by commas, without evaluation or file creation.

## C · Failure cases

- **C01** · A missing producer or suffix in the editor preserves editable input. No command starts. A missing, extra or empty CLI argument exits 2.
- **C02** · Malformed Elixir such as `Enum.map(` returns 2 from the CLI with a useful location on stderr. A second top-level expression is rejected before evaluation.
- **C03** · Invalid JSON, invalid UTF-8 bytes and `raise/1` inside a stage return 1, with no synthetic output or input dump. Include an unknown function case.
- **C04** · In a temporary directory, pre-create a sentinel named `victim`. Enter an unsupported top-level list such as `printf x && printf y |> victim`. No producer runs. The sentinel remains byte-identical. Repeat with missing CLI and missing Elixir.
- **C05** · A producer fixture writes `abc` to stdout, a notice to stderr and exits 7. Pipe into `String.upcase()`. Expect `ABC`, separate notice, pipeline statuses 7 and 0, final status 0 by default or 7 with PIPE_FAIL enabled.
- **C06** · Interrupt a slow foreground pipeline. The next prompt works, its history still behaves normally and no runner remains.
- **C07** · In noninteractive Zsh, sourcing the plugin makes no changes. The explicit CLI still accepts a quoted suffix in a standard Unix pipeline.

## H · History contract

Added 2026-12-28, after a review of the first implementation had found three defects: a
history event on a continuation line could make Zsh overwrite a file, a line that the user's
history filter had rejected was stored anyway, and a replay with `r` or `fc` could create or
overwrite a file. Use a file named after the first Elixir word (`String.upcase`) with known
content as a sentinel; it must stay byte-identical.

| ID | Action | Acceptance condition |
| --- | --- | --- |
| H2 | On a continuation line (`true &&`), enter a history event that expands to an entry with a raw `\|>` | Refused, the line stays, nothing runs, Ctrl+C returns a prompt. An event that expands to an entry written by the plugin runs it. Other events behave as in a stock shell. |
| H4 | Run expipe lines under each history option and with a `zshaddhistory` hook that returns 1 or 2, registered before or after the plugin | In-memory list, history file and hook calls equal those of a stock shell in which the generated command is typed. A vetoed line is not persisted and no copy is kept, also not after a search for it that found nothing or was left in any way. |
| H6 | Replay an expipe entry with `r`, `fc -s`, `fc -e -`, `fc` with an editor and `!!`, after unload, and in a shell without the plugin | The CLI gets the same expression and input again. No file is created or changed. Recall in the plugin's shell shows every line byte for byte and runs nothing. |

H6, recall of other commands: enter `printf abc | 'printf' '|>' 'String.upcase()'`,
other programs called with the same arguments, and expipe entries written with
another CLI (other `EXPIPE_BIN`, prefix or session, shared history). Up shows
each one byte for byte as stored, and Enter runs the program it names with the
same arguments. An entry with the CLI that this shell would write now is shown as
the typed line.

## D · What the screen shows

Added 2026-12-30. The tests follow the cursor through the output of the session with a small
terminal emulator, `test/zsh/vt.zsh`, so that a line drawn twice or left over is seen. It is no
test in a real terminal program. Since 2026-12-31 the screen shows the generated command by default,
so every case but D09 asks for the typed line with `EXPIPE_DISPLAY=typed`.

| ID | Action | Acceptance condition |
| --- | --- | --- |
| D01 | Run ` \|> ` lines, also with quotes and special characters, after a recall in six ways, among them Enter in an incremental search, with a failing expression, and typed ahead | The typed line stays on the screen, once, directly above the output. The generated command is never drawn. Zsh runs and records the generated command, once. |
| D02 | Lines over several rows, with wide and combining characters, one at the edge, and one exactly as wide as the screen | The same |
| D03 | A prompt of two rows, `RPS1`, `TRANSIENT_RPROMPT` | The same, with the prompt that an ordinary line leaves |
| D04 | A theme that redraws the prompt in `zle-line-finish`: three ways to do it, as a hook and in place of the widget, loaded before and after expipe, and wrapped at the first prompt | The line stays once, with the short prompt |
| D05 | Enter below a message, after a refused line, Ctrl+L and Ctrl+C, in vi command mode, and after the terminal has changed its size | The same as D01 |
| D06 | A `zle-line-finish` hook that fails, is interrupted, changes the line, or is replaced, removed or wrapped between Enter and its call; unload in the last case | A file named like the first Elixir word is not written. The command runs once, or not at all after an interrupt or if the changed line is refused. The hook is given back. |
| D07 | An `accept-line` widget of the user that does not accept the line, also one that changes it, and without the redraw hook; undo and redo after that, also for a recalled line and in vi mode; an incremental search left without Enter, then an edited line, another line, Ctrl+C or unload | The line stays in the editor. The next Enter works, nothing is left behind after Ctrl+C, and undo and redo do what they do without expipe. |
| D08 | The same lines with `EXPIPE_DISPLAY=typed` and `command`, and ordinary lines also without the plugin | History file, `fc -l` and executed commands are the same. For ordinary lines the terminal gets the same bytes in all three. |
| D09 | `EXPIPE_DISPLAY`, also set too late, `expipe-zsh display`, `status`, `unload` | Without the variable, and with an empty one, the screen shows the generated command, and Enter prepares nothing: no key, no saved widget, no text on the screen. Both values work, `expipe-zsh display` prints the one in use, a wrong one is reported, `status` says that a late one has no effect, nothing is left after unload. |
| D10 | Choose a key with `expipe-zsh key`, be refused, cancel, paste, or send SIGINT at its question; then write a line with the chosen key and press Enter at once. End an incremental search with the chosen key | The question, the answer and the line are on the screen once. The same as D01 for the line. |
| D11 | Between Enter and the end of `zle-line-finish`: unload or reload expipe in a hook, in a wrapper of `accept-line` or in a signal trap; replace or delete the hooks; let a trap fail in each function of expipe that runs then; interrupt; edit, extend or empty the line; `recursive-edit`; read a key in a wrapper; `.accept-and-hold` in a wrapper; `zle undo` in a hook; a text that the user has pushed for the next prompt; bindings of the user on the sequence that expipe uses internally | Zsh runs the generated command once or not at all. No file is written, and no raw line is in the history. A line that was not run comes back. The next line works and looks right. A trap that fails twice, also during Enter, has the same result with both displays. |
| D12 | A DEBUG trap: a function, a list, with `DEBUG_BEFORE_CMD` off, and one like that of a `preexec` emulation; set before and after loading; also after Up, after an incremental search, and with a transient prompt | The line is on the screen once. The trap is still there. |
| D13 | A widget that was on `accept-line` before expipe draws the line itself, stores it, adds shell code, fails, or unloads expipe | The generated command is not drawn, not even for a moment. The widget sees the typed line. Zsh runs the generated command once or not at all, with the added code outside the expression. |
| D14 | A wrapper of `accept-line` that does one of 34 things after calling expipe's: change, clear or restore `BUFFER`, `PREDISPLAY` and `POSTDISPLAY`, `zle undo`, `push-line`, `accept-line` again, queue keys with `zle -U`, replace or delete the hooks, and combinations; with both displays | With `typed`: the checked command runs once, or nothing runs, the typed line comes back and a message says why. The file is never written, the queued keys arrive in order, and no widget, key or text of expipe is left. With `command`: the same as in 0.1.0-rc.1; four of the actions make Zsh run the typed line there, and one of them with `typed`, too, which is a [known limitation](SPEC.md#5-editor-quality). |
| D15 | After Enter, code of others makes Zsh run the typed line after all, also when expipe has refused it; with `preexec` and `zshaddhistory` hooks that fail; with expipe's `preexec` hook removed. Then press Enter again. A producer counts its runs. Let a wrapper accept another line first, and a trap end expipe's hook | It runs once. The message that the line was not run, and the line in the editor, come only if nothing ran. If expipe cannot tell, it says that and puts nothing into the editor. The message names the right reason, and the display stays `typed` unless a hook was replaced. |
| D16 | Code of others that writes the typed line into the buffer in a `zle-line-finish` hook after or before that of expipe, in a wrapper that also takes hooks away, around the `zle-line-finish` widget, or in a later redraw hook; unload before Enter reaches expipe; a trap function that takes the hooks away and fails; with both displays | Exactly what [SPEC section 5](SPEC.md#5-editor-quality) says, for each display: the generated command runs once, or Zsh runs the typed line. This is a record of the limit and not a wish. With the plugin of 0.1.0-rc.1 the results for the default are the same. |

## S · Search by the typed line

Added 2026-12-30.

| ID | Action | Acceptance condition |
| --- | --- | --- |
| S01 | Bind the search widgets. Search for parts of typed lines with and without `\|>`, with quotes and pattern characters, forward and backward, beyond the last match, in vi mode, under unusual options, on a continuation line, and for an entry of another CLI | The nearest line that contains the text as shown appears, byte for byte. Without a match the line stays and a message says so. Nothing runs before Enter, which runs a hit once, also an edited one. |
| S02 | Compare all key bindings with a shell without the plugin, the history list before and after a search, and press Ctrl+R; unload | No key is bound and the list is unchanged. Ctrl+R searches the stored command as before. Nothing is left after unload. |
| S03 | Ask the strategy for zsh-autosuggestions for the start of a typed line, of an ordinary line and of none, and with an ignore pattern | The newest line that begins so, as typed, or nothing |
| S04 | Choose a key, then search for a text that it completed, and add a stage to a hit with it; choose the key of a search widget | The search and the key do not disturb each other. `expipe-zsh key` names the search widget and `expipe-zsh key off` gives it the key back. |
| S05 | 3,000 and 20,200 entries from expipe; a text that every stored entry contains and no typed line does; the same line 300 times; a text that begins or ends inside ` \|> ` | The number of entries that are converted stays small (counted, not timed). A suggestion looks at the newest 20,000 entries, also if the texts at that distance come again later, and never suggests an ignored entry; a search looks at all. |
| S06 | 230 entries that look like a match and are none, before a real one; every kind of entry that recall shows as stored although it has the shape of one of expipe, with 34 search texts, compared with a look at each entry | The search stops after 100, says that it can go on, and does so at the next press. Search and suggestions find exactly what the comparison finds. |

## N · Nested markers

Added 2026-12-28, after the same review had found that Zsh could execute a `|>` inside a
command substitution as a redirection.

- **N01** · Enter lines whose `|>` Zsh would execute inside `$(...)`, backticks, `<(...)`, `>(...)`, `=(...)`, nested, in double quotes, in `${...}`, or to the left of a real boundary. Each is refused with the line intact; no producer runs and the sentinel stays byte-identical.
- **N02** · Enter lines whose nested `|>` is data. Files, executed commands, statuses and history equal those of a shell without the plugin.

## W · Resident runtime

Added 2026-12-28. Use the native client, a real VM and a temporary runtime directory. "Warm"
and "one-shot" are defined in [SPEC section 6](SPEC.md#6-resident-runtime).

| ID | Action | Acceptance condition |
| --- | --- | --- |
| W01 | Run the value, boundary and failure cases at the prompt with a runtime. Run a list of CLI calls with `--one-shot` and warm | Same results as in sections A to C; every call is counted by the VM. stdout, stderr and exit status are byte-identical in both modes (process identifiers aside). |
| W02 | Make 22 calls. After the first, put traps for `elixir`, `erl`, `beam.smp`, `mix`, `sh` and both launchers in front of `PATH` | One VM serves all calls. No trap is started. During a warm call the shell has one child, the client, and the client has none. |
| W03 | Type a line with § and one with a typed ` \|> ` | § starts the runtime, prints nothing and leaves `$?`, `$pipestatus`, `$!` and the jobs unchanged; Enter uses that VM. No second start within 10 seconds. Typing the operator starts nothing. |
| W04 | First call without §; one-shot calls; first calls at the same time | The first call starts the VM and is served by it. One-shot calls start none and write no file. Simultaneous first calls start one VM. |
| W05 | Use two shells with different directories, variables and state, also at the same moment; change them; leave one shell | Each expression sees only its own shell. The VMs differ, and each stays the same until its shell ends. |
| W06 | Press Ctrl+C while the expression runs and while the producer runs | Prompt within 1.5 seconds, status 130, the interrupted expression does not go on, the next call and the recall work, another shell's VM is untouched. |
| W07 | Pipe a large result into `head -n 1`, without and with `pipefail` | Statuses as with a stock filter that gets SIGPIPE (141). The next call works. |
| W08 | Kill the VM between two calls; kill it while it evaluates; lose it after it accepted, before and after input was read | The next call is served by a new VM. The call that was running exits 69 with the message of SPEC section 6 for its state; its side effect happened once. Input that the message calls not consumed is still there. |
| W09 | Make a call while another one runs in the background of the same shell | The second call runs one-shot and is correct. The VM serves the first and later calls. |
| W10 | Runtime directory open to others; a launcher that fails | The line gives the right result one-shot. After the failure no second attempt for 60 seconds; `expipe-zsh status` says so. `expipe --runtime start` after the repair makes calls warm again. |
| W11 | `bin/expipe` is the one-shot launcher | Same results, no exported session, no VM, no runtime directory. A native client installed later is used from the next ` \|> ` line on. |
| W12 | End the shell with `exit`, `expipe-zsh unload`, a hangup, several hangup signals, and while the VM boots. Kill it with SIGKILL, also while an expression runs. Stop it; put it into the background; kill one of two shells | VM, socket and lock file are gone; after `exit`, unload and hangups through the exit hook, after SIGKILL within the check interval (`EXPIPE_SESSION_CHECK`) and a small margin. `exit` does not wait. Unload leaves no function, parameter, widget or exported variable of expipe, except the function `_expipe_paste` if `bracketed-paste-magic` is defined; the hook dispatcher of Zsh stays, without a hook of expipe. A running expression is cancelled and not repeated. A stopped or background shell and the other shell keep their VM. |
| W19 | Read a FIFO that nobody writes to, so that Erlang's file server is blocked; then press Ctrl+C, end the client, send SIGTERM and SIGHUP, end the shell, run `expipe --runtime stop`. Let the expression give up and leave the file server blocked. Block every thread for file access. Read a FIFO whose writer comes after 5 seconds. Ask for the status of a runtime that does not answer | The VM ends at once, after `stop` with the client still there within about 4 seconds; socket and lock file are gone; the expression ran once and its call exits 130 or 69; once the old VM has left its socket, the next call has a new one. With every thread blocked the VM ends after 3 seconds and the next start replaces its socket. The late data arrives and the VM stays. The status is not "not running". |
| W20 | With a runtime started from a copy of Elixir, Erlang and expipe, remove the copy, only its Elixir or only its Erlang, replace it by another version under the same path, move it away, or install expipe again; do so between two calls and while a call waits for its input. Put another version first on `PATH` and leave the old files | Between two calls: the next call gives the right result without a message and evaluates once, the one after is served by a new VM. During a call: it succeeds if it needs only loaded code; otherwise it exits 69 after bounded messages without input, stack frames or arguments, was evaluated once, and the next call works. With the old files in place the VM stays. |
| W21 | Hold the boot of the runtime; meanwhile press the key and unload, interrupt the first call with Ctrl+C and unload, unload after the start timeout, unload before the client of the key has taken the lock, load and unload three times, end the shell with end of input and with a hangup, run `expipe --runtime stop`. Unload, load again and call at once | Unload does not wait. Lock file and marker are gone before the boot goes on; the VM then ends without having served, and no VM and no file is left. A call that waited for that start runs one-shot. The new session is served by its own VM, which stays, whichever of the two boots first. Without a stop, the VM of an interrupted or slow start serves the next call. |
| W22 | Pause the reader of a call until the call is over and the last of its output waits in the VM. Then let the VM end: the call left a process behind or the file server blocked, was the last one allowed, the idle timeout passes, the shell is killed, `expipe --runtime stop` runs. Wait 9 seconds and go on reading. Also end the client instead, send SIGTERM, keep a silent connection open | All output arrives, with status 0. `stop` returns at once, and the next call meanwhile has its own VM, whose files stay. The old VM ends as soon as the client has everything or is gone, and at once on SIGTERM. A silent connection does not keep it for longer than before |
| W23 | Let an expression finish and leave an output device suspended, replaced or in a request that does not end; let it kill its own evaluation as well. Keep the client, end it, run `expipe --runtime stop`, end the shell. Also let the cleanup wait for a reader that pauses for 6.5 seconds, a stopped client, output that comes now and then, a silent log and a VM that was stopped for 4 seconds. Block an output device, the process that keeps the arguments, the code server or the file server between two calls and make the second | Stuck: the VM ends about 3 seconds later, the call has its output and exits 69, no file stays, and the next call has a new VM. The second call does not run its expression and exits 69 without reading its input; with the file server blocked it runs one-shot. Waiting: all output arrives with status 0, and the VM stays unless it was told to end or a process was left behind. When the client leaves, the slot is free at once |
| W24 | Select another build while the runtime of the first is there: another prefix with the same version, with another version, there and back, a stable link that leads to a new directory; by `EXPIPE_BIN` and by `PATH`. Do so with a runtime that is idle, that evaluates an expression which waits for a FIFO for 4 seconds, with four calls at once, and with both builds in one pipeline. Let the clients of two builds be one file with two hard links. Reach one build through several links. Start the runtime with `--runtime start` of the other build. Give the runtime's directory and version control characters | No call is evaluated by the other build, each is evaluated once, and one that needs no input leaves it to the next program. The idle runtime is gone after the first call, the next one starts a new one. The waiting call ends normally. Through links the runtime stays. Another shell keeps its runtime. `expipe-zsh status` shows both versions and a warning only while the builds differ, and control characters as text. `--runtime start` replaces an idle runtime of another build, and exits 1 if that one is evaluating, also if the call began after `start` had looked; that call ends normally. The same holds after a file was added to the directory of the code. The warning also comes if the client was only touched, and for a directory with `=` or a line feed in its name. The last two lines of the status are those of 0.1.0-rc.1, and its plugin can read the answer of the new runtime. |
| W25 | The editor, the runtime and the CLI together, with `EXPIPE_DISPLAY=typed` and with the default: press Enter on a ` \|> ` line whose runtime belongs to another build; run `expipe --check` with a false result before the operator, and as the CLI of the line. Choose a key and a display, set `EXPIPE_KEY` and `EXPIPE_DISPLAY` too late, select another build, then ask for the status. Do all of this and unload, twice | The line is evaluated once, by the selected build. The screen shows it as the display says, the history has the generated command, and Up shows the typed line. Status 3 is in `$pipestatus`, and in `$?` as Zsh's rules say. The status has the lines of the key, the CLI, the display, the versions, the warning, the session and the runtime in this order, without control characters. After unload the shell is as before, and the VM and its files are gone |
| W18 | With a warm runtime, call `exit` in a subshell, a command or process substitution, a function's subshell, a background job, a coprocess, a forked part of a pipeline and a child `zsh`. Then end the shell itself: `exit` in a function, a trap or the last part of a pipeline, end of input, `logout` after `exec zsh` | After each subshell the same VM serves the next call. Each real exit stops the VM through the exit hook; VM, socket and lock file are gone. `exec zsh` keeps the VM. |
| W13 | Repeat the history, recall, replay, refusal and quoting cases with a live VM | As in sections B, H and N. |
| W14 | Load the plugin with an inherited session, without a usable session, with unusual base directories, and after `exec zsh` | The export rules and the off reasons of SPEC section 6. Loading writes no file. |
| W15 | Load, call and exit under unusual shell options, with another `zshexit` hook | The call is warm, nothing of the plugin is printed, the other hook runs, the VM ends. A user's `ERR` trap runs only for the user's own commands. |
| W16 | Use a client whose protocol version the runtime does not support, in both directions | The call runs one-shot with its input untouched and evaluates once, the outdated runtime ends, the next call starts a new one. |
| W17 | Call `--help`, `--version`, wrong arguments and a syntax error with a file, a pipe and a silent producer on stdin; let a terminal response arrive with or before the input; evaluate a complete input, also from a named pipe whose writers close before, during or after the start of the call, or without writing | Without a request of the runtime, no byte of stdin is consumed: the next program on the descriptor gets all of it, and a silent producer is not waited for. A waiting terminal response is handled before the next read, and nothing is read after it. An evaluation reads its input once, to the end. One-shot `--help`, `--version` and wrong arguments do not give stdin to the VM, and they work with a directory on stdin; every call with an expression gets its input. |

## K · Real frameworks, prompts and plugins

Pinned upstream code, run by `make test-compat` after `make fetch-compat`. The
configurations, versions, results and limits are in
[COMPATIBILITY.md](COMPATIBILITY.md).

| ID | Exercise | Acceptance |
| --- | --- | --- |
| K01 | In every configuration, with expipe loaded first and last, run B01, B03, B11, C04, H6, the statuses, Ctrl+C, `expipe-zsh status` and `unload`, load again and `exit`, with the real client and runtime | As in a plain shell. After unload the other plugins still work. The runtime is warm on the second call and gone after unload and after `exit`. |
| K02 | Line editor hooks, key, choosing a key, vi command mode, paste, continuation lines, history, search by the typed line, a chosen key together with the typed line in suggestions, search and on the screen, two shells, suggestions, reading the startup file again, instant prompt, the screen after Enter, colours, directories, the space key, each where the configuration makes it relevant | As described in COMPATIBILITY.md |
| K03 | antidote and zinit load the other plugins after the first prompt, and expipe either at once or in the same way. Run K01 and the K02 cases for hooks, keys, paste, history, suggestions, search, the screen and a chosen key; read the startup file again. The configurations of K04 to K06 run K01 and most of these K02 cases, too | As in K01 and K02 once the plugins are loaded. expipe prints nothing. Reading the startup file again leaves one call per Enter |
| K04 | fzf: Ctrl+R with a part of the entry and with the whole line as typed, Enter, Esc; Ctrl+T, `**` with Tab, Alt+C with an unfinished ` \|> ` line | The entry comes into the line as the stored command and runs once; Up then shows it as typed. Esc and Alt+C keep the typed line. A chosen file is the input of the expression |
| K05 | Atuin: Ctrl+R, Tab, Enter, Esc; Up in its default configuration; its suggestions, and those of expipe after it | The chosen entry is the stored command and runs once, with Enter at once. Esc keeps the typed line |
| K06 | zsh-history-substring-search and zsh-autocomplete on the arrow keys, and the Ctrl+R of the latter | The entry is the stored command and runs once |
| K07 | The first start of Powerlevel10k, without any file that it writes for later starts; then a Powerlevel10k that hangs in its first prompt, with further tests after it; then one that hangs in its second start, and a plain shell that hangs | The § key and Enter work at the first prompt, and the files for the next start are there. The shell that hangs fails its test within the limit for a first start; the next tests with the same configuration and load order fail at once and name that test, and others run. The second start and the plain shell have the usual limit. |

## U · First use

Added 2026-12-28. U01 to U07 come from a usability review by an AI agent in the role of a
first-time user. U08 replaces the earlier rule that § inserts the operator only directly
after the shell command. U13 was added after 0.1.0-rc.1
([#11](https://github.com/patsch1/expipe/issues/11)), and so was U14
([#8](https://github.com/patsch1/expipe/issues/8)) with U15 and U16.

| ID | Action | Acceptance condition |
| --- | --- | --- |
| U01 | Paste a `\|>` line that ends with one or more newlines (bracketed paste) and press Enter | Nothing runs before Enter. The line runs once; history and recall are those of the typed line. A newline anywhere else is refused as before. Ordinary lines behave as in a stock shell. |
| U02 | Call a misspelled function of an existing module, one-shot and warm | The error names similar functions with their arity. No argument and no stack trace. A behaviour whose code raises does not replace the error. A missing module and other exceptions are reported as before. |
| U03 | Put `> out.txt`, `> out`, `>> out`, `2>/dev/null`, `< in.txt`, `\| grep x`, `&`, `&& echo ok`, `\|\| echo failed`, `; echo done` or `> README.md` after the expression; also without `expipe` on `PATH` | The same error and exit status as before, then one hint, with a command that this shell finds. The explanation of `\|` is left out in front of it. A path that would not be shown unchanged is left out. No hint for ordinary Elixir errors, helpers behind `;`, exceptions that the expression makes itself, other runtime errors and valid expressions with `>`, `\|`, `&&` or `\|\|`. A failing expression of tens of kilobytes is reported without delay. |
| U04 | `printf 1 \|> Enum.count()` | The same error, then one hint to divide the input. No hint for other values or protocols. |
| U05 | Paste several lines whose continuation lines start with `\|>`, indented or not, or whose lines end with `\|>` | Refused with the single-line message. |
| U06 | `expipe-zsh key F5`, `EXPIPE_KEY=F5`, `EXPIPE_KEY=off` | Status 2 and a message with the `bindkey` notation, the previous key stays. At load time the message is printed once and no key is bound; `off` binds none without a message. Single characters, control and escape sequences and non-ASCII keys are accepted. |
| U07 | `printf 'a b\n' \|> grep app` | The warning about the ambiguous pipe ends with a complete sentence. |
| U08 | Press § after complete stages (`printf abc§String.trim()§String.upcase()`), also after a boundary typed by hand, with a custom key and with text to the right; in strings, charlists, sigils, comments, characters and interpolations; after an incomplete term; twice in a later stage; in a paste and after Ctrl+V | Each press after a complete term inserts one ` \|> ` without doubled spaces. Everywhere else, and in doubt, the key is literal. The CLI gets the whole chain as one argument, the producer runs once per Enter, Up shows the typed line and Enter runs it again. |
| U13 | `json()` with empty or blank input, an HTML page, text or log lines, one JSON document per line, several documents in another arrangement; also a document that was cut off or has a mistake, as the first or the second one, text other than the input, and a very large input | The same error and exit status 1 as before, then one hint for the first group and none for the second. The command in a hint works. The look at the input is bounded. Neither the error nor the hint quotes anything of the input, also for a wrong escape sequence, a number that is too large, the crash report of a process, and an expression that exits with the exception, throws it or puts it into another one. The same one-shot and warm. |
| U14 | `expipe --check` with results that are `false`, `nil`, `0`, `""`, `[]`, `%{}`; with errors, warnings and an output that cannot be written; before `--`, `'\|>'`, `--help`; after `--one-shot`; with the native client, the launcher alone and a resident runtime; behind a launcher that does not know the option; while the resident runtime of a build without the option is there, idle and evaluating | 3 for `false` and `nil`, 0 for every other result, which is printed as without the option. Errors keep their status and message. Calls without an expression and calls with a syntax error read no input, also if it is a directory (A15). Behind such a launcher a check is refused with 2 and not evaluated, also one that is true for empty input. That runtime does not answer a check, which runs one-shot with its own build and has its own status (W24). Without the option nothing changes. |
| U15 | Misspell a helper: `line()`, `jsn()`, `tojson()`, `json!()` | The same error, then one hint with the right name. No hint for other names, such as `join()`, and for another number of arguments. |
| U16 | `String.upcase() \|> dbg()` with standard output in a pipe and in a file, one-shot and warm; `dbg` without parentheses at the end and in the middle of a pipe; `dbg/2` with options, in captures, and with colors switched on and off; a module that the expression compiles | The input is shown as `input`. No color codes, unless `syntax_colors` asks for them. Color codes that the expression writes itself stay. The settings of the VM are the same after the call, and the module does not refer to expipe. |

U09 to U12 were added 2026-12-30 and extended 2026-12-31 for keyboards without § ([#7](https://github.com/patsch1/expipe/issues/7)).
All keys in these cases are synthetic: the bytes that a terminal sends for a key are written to
a pseudo-terminal, for a German and a British layout (§), for a US layout (no §, so control,
function and Alt keys), and in the different forms that terminals use for one key. Typing on a
real keyboard in a real terminal program was not tested.

| ID | Action | Acceptance condition |
| --- | --- | --- |
| U09 | `expipe-zsh key`, then press §, other characters of two to four bytes, control characters, function keys, Alt combinations, Ctrl+X and a second key; the bytes of a key one after the other; Ctrl+C in every encoding, alone and right after a key; SIGINT; SIGHUP while the terminal lives on; unsuitable keys, also in their other encodings; unfinished sequences; several keys; a paste, longer than the buffer of the terminal, with pauses, also in its markers, with Ctrl+C and SIGINT in it, and without markers; SIGINT at every byte of the markers and after several keys; a trap that returns; trap functions that fail, at every byte of the opening marker, in the paste and after two keys, with one signal and several; failing traps of both forms for eleven signals; a long pause after a signal; Ctrl+C in a marker; no terminal; `ttyctl -f`; a paste that contains the chosen key | The key inserts ` \|> ` at once. The last line of the output, sourced before the plugin, gives the same bindings. After Ctrl+C (130), a signal and a refused key (1) the bindings are unchanged, nothing pasted runs and the editor is empty. The settings of the terminal are always restored, and bracketed paste is off again. Without a terminal: a message and status 2, no waiting. The key in a paste stays text. |
| U10 | Choose a key that is bound to a widget or a macro, in `emacs`, `viins` or both, with and without an argument; choose it again; a widget whose name needs quotes; `expipe-zsh key off`; load, unload, load again; choose one in a startup file; choose one while a keymap of the user is in use | One line names the widget or macro and the keymap; none for a free key. Unload restores all bindings of `emacs`, `viins` and `vicmd` exactly. Loading and startup files print nothing. The message does not claim that the key works in a keymap that was not changed. |
| U11 | Load without `EXPIPE_KEY`; compare all keymaps; then choose `^Xp` by name | Only § is bound, in `emacs` and `viins`. `^X` and `^Xp` stay unbound until they are chosen. |
| U12 | Set `EXPIPE_KEY` after the plugin was loaded; to the key in use, also in another notation; to `off`; read the startup file again | One line of `expipe-zsh status` says that it has no effect and what to do; none if it names the key in use, or if it was set in time. |

## R · Test runner

- **R01** · Added 2026-12-28, because a run without a single end-to-end test had passed although its CLI was broken. A missing prerequisite (no `elixir`, no build) skips the end-to-end tests with a reason. A CLI that is present but fails, hangs or prints a wrong result, or a configured CLI that does not exist, fails the run. `EXPIPE_TEST_REQUIRE_REAL=1` turns every skip into a failure.
- **R02** · Added 2026-12-28, because a shell that did not end in time had been ignored without a message. A Zsh test fails if its shell does not end within the deadline, if its shell crashes or is killed and the test has not said so with `t_dies`, if it closes the terminal of a shell without a look at how that shell ended, if it made no assertion, if an assertion failed in a subshell (also when the test then skips itself), if it calls an unknown command, or if it left before its end. A skip counts only with `t_skip`. Every pattern given to the runner must select a test. An interrupted run ends its shells, removes its directories and has a non-zero status. The message for a shell that does not end shows the editor buffer, the processes and the transcript. No shell and no child process of a failed test stays. Tests, part of `make test` on every platform: runner: runner_shell_that_does_not_exit_fails, runner_session_left_open_must_be_able_to_end, runner_accidental_success_fails, runner_failed_test_leaves_no_process, runner_passes_tests_whose_shells_end, runner_foreground_program_left_running_fails, runner_interrupt_that_zsh_has_not_noticed, runner_shell_that_crashes_fails, runner_shell_that_crashes_before_c_exit_fails, runner_closed_terminal_hides_no_crash, runner_shell_that_is_killed_on_purpose_passes, runner_failure_is_no_skip, runner_unknown_command_fails, runner_every_pattern_must_select, runner_interrupted_run_leaves_nothing.
- **R03** · Added 2026-12-30, because the first start of Powerlevel10k can take longer on a CI runner than a wait may ([details](#the-first-start-of-powerlevel10k)). A test can give the start of a shell a limit of its own; the limit of all steps after it stays the same. A shell that never gets to its first prompt fails its test at that limit, and one that ends before it fails at once. The message says when `.zshrc` began and ended, when the first prompt hook ran, and which processes were alive. The runner prints the slowest start of the run, so that one that comes near its limit is seen before it fails. In the compatibility suite each configuration and load order can use up the limit only once in a run. Tests: runner: runner_start_that_hangs_fails, runner_limit_of_the_start_is_separate.
- **R04** · Added 2027-01-01, because a healthy test had been ended after its "180 seconds" when the clock of a virtual machine was set forward by hours. The limits of the Zsh suite count the time that the harness has watched. When somebody sets the clock forward, or the computer has slept, at most one second of that counts, or three in a wait that asks a runtime for its state, because the answer may take two; when the clock is set back, no limit gets longer by it. Zsh 5.9 offers scripts no clock that is free of such jumps. Still on the wall clock are the durations that three tests of the Zsh suites measure, the waits of the smoke test (`scripts/smoke.zsh`) and of the scripts that are run by hand (`scripts/bench-compat.zsh`, `scripts/hangup-loop.zsh`), and the ExUnit tests that time a shell script with `date`. The times in the message about a start of a shell can be wrong after such a jump, too, but no result depends on them. Tests: runner: runner_clock_step_forward_ends_no_test, runner_clock_step_backward_extends_no_limit, runner_sleep_of_the_computer_ends_no_test; runtime: R04_wait_for_a_runtime_that_does_not_answer.

## Platform runs

**About these records.** The runs in this section from
[Release preparation](#release-preparation-2026-12-30) on, and the checks and measurements under
[Release evidence](#release-evidence) up to the first public version, were made during the
private development of expipe, on the states of the tree at the dates given. The commits and
CI runs behind them are not public, so readers cannot inspect them; a state is identified by its
date and by what it contained. The results of the public repository's own CI are on its
[Actions page](https://github.com/patsch1/expipe/actions).

### The complete tree (2027-01-01)

All changes after 0.1.0-rc.1 in one tree, with the last corrections of 2026-12-31 that the next record
does not have. Runs in the night to 2027-01-01, before this record was written:

| Platform | Zsh | Elixir / OTP | ExUnit | Zsh suite |
| --- | --- | --- | --- | --- |
| macOS 27.2 arm64 (Apple M1 Pro), `make ci` | 5.9.3 | 1.20.5 / 29 | 716 passed | 391 passed, 0 failed, 0 skipped |
| the same, `make test-zsh EXPIPE_ZSH=/bin/zsh` | 5.9 | 1.20.5 / 29 | – | 391 passed, 0 failed, 0 skipped |
| the same, build without the native client (`EXPIPE_NATIVE=0 make test`) | 5.9.3 | 1.20.5 / 29 | 635 passed, 81 excluded | 350 passed, 0 failed, 0 skipped |
| Linux, Debian 13 aarch64, container, `make build && make test` | 5.9 | 1.18.4 / 26.2.5.21 | 719 passed, 2 skipped | 390 passed, **1 failed**, 0 skipped |
| the same | 5.9 | 1.18.4 / 27.3.4.16 | 719 passed, 2 skipped | 391 passed, 0 failed, 0 skipped |
| the same | 5.9 | 1.19.5 / 28.5.0.5 | 719 passed, 2 skipped | 391 passed, 0 failed, 0 skipped |
| the same | 5.9 | 1.20.4 / 29.1.1 | 719 passed, 2 skipped | 391 passed, 0 failed, 0 skipped |

On macOS the smoke test, which is part of `make ci`, passed, and so did `make test-client-sanitize`
with 52 tests and the complete compatibility suite with Zsh 5.9.3 (`make test-compat`): 517 passed,
0 failed, 0 skipped, in 46 minutes. The two tests that the containers skip need a git checkout and
`python3`.

The failure was D07_refused_and_the_editor_goes_on, and the mistake was in the test. It sent Ctrl+U
after Ctrl+C, and if that key arrived at the new prompt, it deleted the line that expipe had given back
there and that the test looked for. The test was corrected after this run; the other runs in
containers and the one without the native client had a first version of the correction. After all these
runs two more tests of the display and one of the history were changed so that they do not depend on
when a key arrives, and documents were changed. All 113 tests of these two files then passed on
macOS with each Zsh. The plugin and the other code stayed the same.

With this record in the tree, `make ci` passed again on the same Mac, with the same numbers. So did an
upgrade from 0.1.0-rc.1 while its runtime and a shell with its plugin were running, and the removal
afterwards, in a prefix with a space and in one with `=` (a script that is not in the repository).
`EXPIPE_NATIVE=0 make test` had one failure this time, D06_never_raw: 349 of the 350 tests of the Zsh suite
passed. Ten runs of that test alone passed. It gave the next prompt a fixed 0.3 seconds, which is too short when
the machine is busy: with 24 runs of it at once, 7 of 48 failed with Zsh 5.9 and 1 of 48 with 5.9.3. The test does
not use the command that `EXPIPE_NATIVE` changes. Now it waits for the prompt.

**The complete run on GitHub's runners,
[run 53074636896](https://github.com/patsch1/expipe/actions/runs/53074636896), failed.** In all four
Ubuntu jobs one of the 721 ExUnit tests failed, the same in each: the typed part of the install test of the
Homebrew tap. `make ci` stops there, so the Zsh suite and the smoke test did not run in these
jobs. The cause was not in expipe. That test starts a Zsh with
the startup files of the system. Ubuntu's call `compinit`, and on the runner others may write to a directory in which Zsh looks for functions; so
`compinit` asked whether to go on, and took the first typed key as the answer. The containers used here have
no `python3` and skip the test, and macOS has no such startup file. The same failure, with the
same output, came in the Debian container when it had Ubuntu's `/etc/os-release` (Debian's startup file has
the same lines and looks there), such a directory and a `python3`. Now the test sets `skip_global_compinit`,
the variable that this startup file provides for the purpose. In that container it then passed, and it
failed when the line that loads the plugin was taken away. The complete `make ci` passed
there, too: 720 ExUnit tests (1 skipped), the 391 tests of the Zsh suite, and the smoke test.

The job "Zsh plugins, ubuntu-24.04" of that run failed as well: 451 tests passed and 66 failed. Six first starts
of a shell reached their time limit, four with zinit (K03 chosen and typed) and two with
zsh-autocomplete (K03 real core zac); the other 60 tests need one of these starts and were not
started. It was the same question, this time from the `compinit` that zinit and zsh-autocomplete call
themselves. These shells do not read the startup files of the system. The suite now leaves the directories that
`compaudit` calls insecure out of `fpath`. In the container described above, where `compaudit` names one
for these shells, too, K03 and K06 then passed: 132 tests, 0 failed, 0 skipped, without the tests with Starship, fzf or Atuin, whose
programs for Linux were not there.

The two jobs on macOS passed: "Zsh plugins, macos-latest", which has the core cases, and "macOS, Homebrew
Elixir" with `make ci` and the sanitizers. The latter took 27 minutes 22 seconds, 25 minutes 45 seconds
of them for `make ci`, and had a limit of 30 minutes. With 0.1.0-rc.1 it took 11 minutes. The limit of this job,
of the four Ubuntu jobs and of the job `check` is now 45 minutes. The Ubuntu jobs had
stopped too early to show how long they take.

**After these corrections**, on macOS: all 241 tests of the display, the editor, the history and the search
passed with Zsh 5.9.3 and with 5.9, and `make test-compat-quick` passed its 65 tests with 5.9.3. The plugin and the
other code are still those of the first table.

**With these corrections the complete run was started again,
[run 53176335714](https://github.com/patsch1/expipe/actions/runs/53176335714).** The first attempt failed with
one test in each of two jobs:

| Job | First attempt | Repeated |
| --- | --- | --- |
| macOS arm64, `/bin/zsh` 5.9, Elixir 1.20.5 / OTP 29: `make ci` and the sanitizers | passed: ExUnit 715, Zsh suite 391, smoke test, sanitizers 52; 26 minutes | – |
| Ubuntu 24.04 x86_64, Zsh 5.9, Elixir 1.18 / OTP 26: `make ci` | passed: ExUnit 721, Zsh suite 391, smoke test; 12.5 minutes | – |
| the same, Elixir 1.18 / OTP 27 | **failed: 1 of 721 ExUnit tests**; Zsh suite and smoke test not reached | passed: ExUnit 721, Zsh suite 391, smoke test; 12.5 minutes |
| the same, Elixir 1.19 / OTP 28 | passed, with the numbers of OTP 26; 13.5 minutes | – |
| the same, Elixir 1.20 / OTP 29, and the sanitizers | passed, with the numbers of OTP 26, sanitizers 52; 14 minutes | – |
| Zsh plugins, macOS, core cases | passed: 29; 5.5 minutes | – |
| Zsh plugins, Ubuntu 24.04, complete compatibility suite | **failed: 516 passed, 1 failed**; 39 minutes | passed: 517; 43 minutes |

No test was skipped, and no test failed because of a question of `compinit` any more. The two failed jobs were
repeated once, on the same commit, and passed. Both failures were mistakes in tests that show only now and then:

- "wait/2 counts the time that the function takes" (`runtime_client_test.exs`) found 499 milliseconds where
  at least 500 were expected. The test measured in microseconds and cut off the rest, but the helper that it
  tests counts in milliseconds. So a wait that is right by the clock of the helper can seem to be one shorter.
- K04 fzf history, loaded last, waited until fzf shows the count `0/`. fzf draws that only in a first picture,
  and leaves the picture out if the result of its search is there in time.

Now the first test uses the clock and the unit of the helper, and the second waits for the entry that fzf
finds. **These two corrections have not run on GitHub.**

**Local runs of the same tree as in run 53176335714**, on the Mac of the first table with Zsh 5.9.3, and in containers
on it (Debian 13 aarch64, Zsh 5.9) that were prepared like the one described above:

| Command | ExUnit | Zsh suite | Time |
| --- | --- | --- | ---: |
| `make ci`, macOS | 716 passed | 391 passed, 0 failed, 0 skipped; smoke test passed | 17 min |
| `EXPIPE_NATIVE=0 make test`, macOS | 635 passed, 81 excluded | 350 passed, 0 failed, 0 skipped | 14 min |
| `make test-compat`, macOS, complete | – | 517 passed, 0 failed, 0 skipped | 47 min |
| `make ci`, container, Elixir 1.18.4 / OTP 26 | 720 passed, 1 skipped | 390 passed, **1 failed**, 0 skipped; smoke test not reached | 12 min |
| the same, repeated | 720 passed, 1 skipped | 391 passed, 0 failed, 0 skipped; smoke test passed | 13 min |
| compatibility suite, container, Elixir 1.20.4 / OTP 29, without the 85 tests with Starship, fzf or Atuin | – | 432 passed, 0 failed, 0 skipped | 35 min |

The failure in the container was "U09 trap that returns in a paste", ended because it "did not end within 180s".
It had not hung: the clock of the virtual machine in which the containers run was behind after the computer had slept,
and was set forward by eight hours during this test. The test alone then passed 200 of 200 times. The limits of the
Zsh suite no longer follow that clock ([R04](#r--test-runner)).

**After the corrections of the two tests and of the limits**, in one tree. Only tests and documents differ from
the tree of run 53176335714. The Zsh suite has four tests more, for its limits (R04).

| Command | Platform | ExUnit | Zsh suite | Time |
| --- | --- | --- | --- | ---: |
| the changed tests and their neighbours | macOS, Zsh 5.9.3 | 2 passed | 144 passed; compatibility suite 98 passed | 18 min |
| the same | macOS, Zsh 5.9 | – | 144 passed; compatibility suite 98 passed | 18 min |
| `make ci` | macOS, Zsh 5.9.3 | 716 passed | 395 passed, 0 failed, 0 skipped; smoke test passed | 20 min |
| `make test-zsh EXPIPE_ZSH=/bin/zsh` | macOS, Zsh 5.9 | – | 395 passed, 0 failed, 0 skipped | 16 min |
| `make test-compat-quick` | macOS, Zsh 5.9.3 | – | 65 passed, 0 failed, 0 skipped | 7 min |
| `make ci` | prepared container, Zsh 5.9, Elixir 1.18.4 / OTP 26 | 720 passed, 1 skipped | 395 passed, 0 failed, 0 skipped; smoke test passed | 14 min |
| `make test-compat EXPIPE_ZSH=/bin/zsh`, complete | macOS, Zsh 5.9 | – | 517 passed, 0 failed, 0 skipped | 48 min |

The last of these runs ended on 2027-01-02. It is the first complete one of the compatibility suite with
Zsh 5.9 of macOS since all changes are in one tree. After these runs only this record and two other documents
were changed.

Not run: this last tree on GitHub's runners or on x86_64, and without the native client; the 85
compatibility tests with Starship, fzf or Atuin in a Linux container with all changes in one tree (on Linux that
combination ran only on GitHub); a real terminal program.

### All changes together (2026-12-31)

The changes after 0.1.0-rc.1 in one tree, before the last corrections of that day (named pipes,
`--runtime start` beside a call, the messages of the typed display): those of the next section, the choice of a key, the
optional [display](#d--what-the-screen-shows) of the typed line, the
[search](#s--search-by-the-typed-line), and W25, which is about their combination. macOS 27.2 arm64
(Apple M1 Pro), Elixir 1.20.5 / OTP 29, before this record was written:

| Command | Zsh | Result |
| --- | --- | --- |
| `make ci` | 5.9.3 | ExUnit 703 passed; Zsh suite 380 passed, 0 failed, 0 skipped; smoke test passed |
| `make test-zsh EXPIPE_ZSH=/bin/zsh` | 5.9 | 380 passed, 0 failed, 0 skipped |
| `make test-client-sanitize` | | 51 passed |
| `make test-compat-quick` | 5.9.3 | 65 passed, 0 failed, 0 skipped |

Before these runs, the first complete Zsh run of the combined tree had two failures, both in D09: the
tests expected the line `session:` of the status directly after `display:`, and now the version of the CLI is
between them. The expected text was changed.

Not run on this tree: Linux, OTP 26 to 28, x86_64, the build without the native client, the complete
compatibility suite, a real terminal program and GitHub Actions.

### The changes together, without those of the line editor (2026-12-31)

Most changes after 0.1.0-rc.1 in one tree: the first use (`--check`, the hints of `json()`,
`dbg()`), the way a one-shot call reads its input, the build id in each request, the first
start of a framework in the compatibility suite, and the packaging. The choice of a key, the
display and the search were not in it. The next two records are
of trees with only one of these changes. Runs before this record and the links to it in the
[coverage matrix](#coverage-matrix) were written:

| Platform | Zsh | Elixir / OTP | ExUnit | Zsh suite |
| --- | --- | --- | --- | --- |
| macOS 27.2 arm64 (Apple M1 Pro), `make ci` | 5.9.3 | 1.20.5 / 29 | 703 passed | 274 passed, 0 failed, 0 skipped |
| the same, build without the native client (`EXPIPE_NATIVE=0 make test`) | 5.9.3 | 1.20.5 / 29 | 626 passed, 77 excluded | 237 passed, 0 failed, 0 skipped |
| Linux, Debian 13 aarch64, container, `make build && make test` | 5.9 | 1.18.4 / 26.2.5.21 | 701 passed, 2 skipped | 274 passed, 0 failed, 0 skipped |

On macOS the smoke test, which is part of `make ci`, passed, and so did
`make test-client-sanitize` with 51 tests and `make test-compat-quick` with 49 passed,
0 failed, 0 skipped. The two tests that the container skips need a git checkout and `python3`.

Not run on this tree: `/bin/zsh` 5.9 of macOS, Linux with OTP 27 to 29, any other Linux
distribution, x86_64, the complete compatibility suite, and GitHub Actions. The compatibility
suite has not run on Linux with these changes.

### Input of a one-shot call (2026-12-31)

The change of the way a one-shot call reads its input, and of its handling of SIGTERM during
the start. Complete local runs on a tree with this change alone, without the others of these days:

| Platform | Zsh | Elixir / OTP | ExUnit | Zsh suite |
| --- | --- | --- | --- | --- |
| macOS 27.2 arm64 (Apple M1 Pro), `make ci` | 5.9.3 | 1.20.5 / 29 | 630 passed | 266 passed, 0 failed, 0 skipped |
| macOS 27.2 arm64 (Apple M1 Pro), build without the native client (`EXPIPE_NATIVE=0 make test`) | 5.9.3 | 1.20.5 / 29 | 570 passed, 60 excluded | 233 passed, 0 failed, 0 skipped |
| Linux, Debian 13 aarch64, container, OTP 29 | 5.9 | 1.20.4 / 29.1.1 | 629 passed, 1 skipped | 266 passed, 0 failed, 0 skipped |
| Linux, Debian 13 aarch64, container, OTP 28 | 5.9 | 1.19.5 / 28.5.0.5 | 629 passed, 1 skipped | 266 passed, 0 failed, 0 skipped |
| Linux, Debian 13 aarch64, container, OTP 27 | 5.9 | 1.18.4 / 27.3.4.16 | 629 passed, 1 skipped | 266 passed, 0 failed, 0 skipped |
| Linux, Debian 13 aarch64, container, OTP 26 | 5.9 | 1.18.4 / 26.2.5.21 | 629 passed, 1 skipped | 266 passed, 0 failed, 0 skipped |

Each container ran `make build && make test`. `make ci` includes the smoke test. The client
under ASan and UBSan (`make test-client-sanitize`) passed its 48 tests on macOS and was not run
in the containers. The compatibility suite was not repeated, because the plugin is unchanged.

Afterwards the reading of sockets with messages, the modules that a call loads and the count of
`--one-shot` were changed. The runs on that tree:

| Platform | Zsh | Elixir / OTP | ExUnit | Zsh suite |
| --- | --- | --- | --- | --- |
| macOS 27.2 arm64 (Apple M1 Pro), `make ci` | 5.9.3 | 1.20.5 / 29 | 638 passed | 266 passed, 0 failed, 0 skipped |
| macOS 27.2 arm64 (Apple M1 Pro), build without the native client (`EXPIPE_NATIVE=0 make test`) | 5.9.3 | 1.20.5 / 29 | 578 passed, 60 excluded | 233 passed, 0 failed, 0 skipped |
| Linux, Debian 13 aarch64, container, OTP 29 | 5.9 | 1.20.4 / 29.1.1 | 642 passed, 1 skipped | 266 passed, 0 failed, 0 skipped |
| Linux, Debian 13 aarch64, container, OTP 26 | 5.9 | 1.18.4 / 26.2.5.21 | 642 passed, 1 skipped | 266 passed, 0 failed, 0 skipped |

The client under ASan and UBSan passed its 48 tests on macOS. With OTP 27 and 28 only three
files with tests of the input and the launcher ran in the containers, 121 tests, all passed.

### Another build is selected (2026-12-31)

Runs on a tree with the build id in each request (W24) and none of the other changes of these
days, after its review and before this record and the measurement
[below](#cost-of-the-build-id-w24-2026-12-31) were written:

- macOS 27.2 arm64 (Apple M1 Pro), Zsh 5.9.3, Elixir 1.20.5 / OTP 29: `make ci` with ExUnit
  605 passed, Zsh suite 266 passed, 0 failed, 0 skipped, smoke passed;
  `make test-client-sanitize` 51 passed; `make test-compat-quick` 45 passed, 0 failed,
  0 skipped.
- Linux, Debian 13 aarch64, Zsh 5.9, containers without network with 1.20.4 / 29.1.1,
  1.19.5 / 28.5.0.5, 1.18.4 / 27.3.4.16 and 1.18.4 / 26.2.5.21, a selection: the test files
  `client`, `client_runtime`, `runtime`, `runtime_build`, `runtime_toolchain`, `runtime_stop`
  and `install` with 206 passed, 1 skipped (it needs a git checkout) in each, and the W tests
  and `X_status*` of the Zsh suite with 38 passed, 0 failed, 0 skipped in each.

Later that day the end of the status, its warning, the status for the plugin of 0.1.0-rc.1 and
`--runtime start` after a change of the code were corrected. The runs on that tree, again before
this record:

- the same macOS: `make ci` with ExUnit 607 passed, Zsh suite 269 passed, 0 failed, 0 skipped,
  smoke passed; `make test-client-sanitize` 51 passed; `make test-compat-quick` 45 passed,
  0 failed, 0 skipped.
- Linux as above, only with 1.18.4 / 26.2.5.21: the test files `client`, `client_runtime`,
  `runtime*` and `install` with 299 passed, 1 skipped, and the W tests and `X_status*` with
  41 passed, 0 failed, 0 skipped.

The last change of that day: `--runtime start` ends a runtime only if the runtime itself finds
that nothing uses it, and on macOS the client sees the end of a named pipe (W17). The runs on
that tree, before this record:

- the same macOS: `make ci` with ExUnit 613 passed, Zsh suite 269 passed, 0 failed, 0 skipped,
  smoke passed; `make test-client-sanitize` 52 passed; `make test-compat-quick` 45 passed,
  0 failed, 0 skipped.
- Linux, the same selection with 1.18.4 / 26.2.5.21: 305 passed, 1 skipped, and 41 passed,
  0 failed, 0 skipped.
- Named pipes as input of warm calls, by a script outside the test suite: six orders of writing
  and closing, 20 calls each. macOS: all 120 right, while with 0.1.0-rc.1 all 120 hung. Linux:
  all 120 right with either.

Not run on any of these trees: the complete Linux suite, x86_64, the complete compatibility suite and
GitHub Actions. An upgrade by Homebrew and the hard links of Nix were imitated with
directories and links.

### True messages and the last word (2026-12-31)

The tree of the next section after corrections to the [typed display](#d--what-the-screen-shows); D15 and
D16 are new. All keys went through a pseudo-terminal; no real terminal program and no keyboard was used.

| Where | What | Result |
| --- | --- | --- |
| macOS 27.2 arm64 (Apple M1 Pro), Zsh 5.9.3 (Homebrew), Elixir 1.20 / OTP 29 | `make ci` | 589 ExUnit tests and 372 Zsh tests passed, 0 failed, 0 skipped; smoke test passed |
| the same, `/bin/zsh` 5.9 | `make test-zsh` | 372 passed, 0 failed, 0 skipped |
| the same, Zsh 5.9.3 | `make test-compat-quick` | 61 passed, 0 failed, 0 skipped |

Not run on this tree: the complete compatibility suite, Linux, OTP 26 to 28. The time that Enter takes was not measured again.

### Display off by default, and wrappers that change the line (2026-12-31)

The tree of the next section after more corrections to the [display](#d--what-the-screen-shows), the
[search](#s--search-by-the-typed-line) and pasting. The generated command is the default again; D14, S06
and a paste widget that is changed in place are new. All keys went through a pseudo-terminal; no real
terminal program and no keyboard was used.

| Where | What | Result |
| --- | --- | --- |
| macOS 27.2 arm64 (Apple M1 Pro), Zsh 5.9.3 (Homebrew), Elixir 1.20 / OTP 29 | `make ci` | 589 ExUnit tests and 365 Zsh tests passed, 0 failed, 0 skipped |
| the same, `/bin/zsh` 5.9 | `make test-zsh` | 365 passed, 0 failed, 0 skipped |
| the same, Zsh 5.9.3 | `make test-compat`, complete | 513 passed, 0 failed, 0 skipped |
| Linux arm64 container (Debian 13, Zsh 5.9, OTP 29), no network | the Zsh suite | 365 passed, 0 failed, 0 skipped |

Not run on this tree: OTP 26 to 28, Linux x86_64, the compatibility suite on Linux and with `/bin/zsh`.

An earlier `make ci` had one failure, W15: the hook before each prompt printed warnings under
`WARN_NESTED_VAR`. It was corrected before the runs above. An earlier complete compatibility run had 20
failures, one case in 20 configurations: it checked the typed line on the screen but relied on the
former default. It now asks for `typed`; the plugin did not change between that run and the one above.

### Plugin managers and history tools (2026-12-31)

The tree of the next section with the cases K03 to K06 and the correction for
zsh-history-substring-search. The keys and the terminal's answer to fzf were simulated.

| Where | What | Result |
| --- | --- | --- |
| macOS 27.2 arm64 (Apple M1 Pro), Zsh 5.9.3 (Homebrew), Elixir 1.20 / OTP 29 | `make ci` | 589 ExUnit tests and 341 Zsh tests passed, 0 failed, 0 skipped; smoke test passed |
| the same, `/bin/zsh` 5.9 | `make test-zsh` | 341 passed, 0 failed, 0 skipped |
| the same, Zsh 5.9.3 | `make test-compat`, complete | 513 passed, 0 failed, 0 skipped |
| the same, `/bin/zsh` 5.9 | `make test-compat`, complete | 513 passed, 0 failed, 0 skipped |
| the same, Zsh 5.9.3 | `make test-compat-quick` | 61 passed, 0 failed, 0 skipped; 5 minutes 37 seconds |
| Linux arm64 container (Debian 13, Zsh 5.9, OTP 29), no network | the Zsh suite; `make test-compat`, K03 to K06 | 341 and 178 passed, 0 failed, 0 skipped |

Before the changes to the display, the search and the key, `make test-compat-quick` had 45 tests and took
3 minutes 42 seconds on the same Mac (one run each). Not run: OTP 26 to 28, Linux x86_64, and K01
and K02 on Linux.

While the new cases were written, two of them failed because of the defect with
zsh-history-substring-search. Those with expipe loaded last and deferred showed that the generated
command was drawn for a moment; it no longer is, and they fail with the plugin as it was then.

### Other code that runs after Enter (2026-12-31)

The tree after the corrections to the [display](#d--what-the-screen-shows) and the
[search](#s--search-by-the-typed-line): D11 to D13, S05 and the display with expipe loaded at a
prompt are new. All keys went through a pseudo-terminal; no real terminal program and no
keyboard was used.

| Where | What | Result |
| --- | --- | --- |
| macOS 27.2 arm64 (Apple M1 Pro), Zsh 5.9.3 (Homebrew), Elixir 1.20 / OTP 29 | `make ci` | 589 ExUnit tests and 340 Zsh tests passed, 0 failed, 0 skipped; smoke test passed |
| the same, `/bin/zsh` 5.9 | `make test-zsh` | 340 passed, 0 failed, 0 skipped |
| the same, Zsh 5.9.3 | `make test-compat-quick` | 58 passed, 0 failed, 0 skipped |
| the same, Zsh 5.9.3 | `make test-compat`, complete | 335 passed, 0 failed, 0 skipped |
| Linux arm64 container (Debian 13, Zsh 5.9, OTP 29) | `make build`, the Zsh suite | 340 passed, 0 failed, 0 skipped |

Not run: OTP 26 to 28, Linux x86_64, the compatibility suite on Linux and with `/bin/zsh`.

An earlier run of the same day had three failures with Zsh 5.9, on macOS and on Linux: a copy of
the last line stayed in a parameter of the shell (H4), and `${#widgets}` made Zsh crash after a
widget that has a key was deleted. Both were corrected before the runs above.

### Display, search and choosing a key together (2026-12-31)

The tree with the [display](#d--what-the-screen-shows), the
[search](#s--search-by-the-typed-line) and the [choice of a key](#u--first-use), after 0.1.0-rc.1;
the cases D10, S04 and the comparison before loading and after unloading (B08) are new in it. All keys went
through a pseudo-terminal; no real terminal program and no keyboard was used.

| Where | What | Result |
| --- | --- | --- |
| macOS 27.2 arm64 (Apple M1 Pro), Zsh 5.9.3 (Homebrew), Elixir 1.20 / OTP 29 | `make ci` | 589 ExUnit tests and 320 Zsh tests passed, 0 failed, 0 skipped; smoke test passed |
| the same, `/bin/zsh` 5.9 | `make test-zsh` | 320 passed, 0 failed, 0 skipped |
| the same, Zsh 5.9.3 | `make test-compat`, complete | 330 passed, 0 failed, 0 skipped |
| Linux arm64 container (Debian 13, Zsh 5.9, OTP 29) | `make build`, the Zsh suite | 320 passed, 0 failed, 0 skipped |

Not run: OTP 26 to 28, Linux x86_64, the compatibility suite on Linux and with `/bin/zsh`.

In the same tree, compared with the plugin of 0.1.0-rc.1, the samples alternating: the median time to source the
plugin in a fresh shell was 11.2 instead of 10.5 ms with Zsh 5.9, and 12.1 instead of 11.4 ms with 5.9.3
(100 shells each). From Enter to the next prompt (60 samples each, Zsh 5.9.3), median / p95 in milliseconds:

| Setup, line | 0.1.0-rc.1 | this tree |
| --- | ---: | ---: |
| plain, `:` | 4.35 / 7.11 | 3.77 / 6.49 |
| plain, a pipeline | 11.69 / 18.67 | 11.10 / 16.74 |
| plain, a ` \|> ` line, warm | 18.99 / 23.67 | 19.04 / 21.87 |
| Oh My Zsh, Powerlevel10k, both plugins, `:` | 44.63 / 52.53 | 43.56 / 52.22 |
| the same, a pipeline | 41.39 / 47.32 | 41.65 / 45.83 |
| the same, a ` \|> ` line, warm | 44.90 / 52.23 | 42.71 / 51.56 |

The differences on Enter are inside the spread.

### Display and search (2026-12-31)

The first part of the work above, before the choice of a key was added. The tree with the [display](#d--what-the-screen-shows) and the
[search](#s--search-by-the-typed-line), after 0.1.0-rc.1. All keys went through a
pseudo-terminal; no real terminal program and no keyboard was used.

| Where | What | Result |
| --- | --- | --- |
| macOS 27.2 arm64 (Apple M1 Pro), Zsh 5.9.3 (Homebrew), Elixir 1.20 / OTP 29 | `make ci` | 589 ExUnit tests and 288 Zsh tests passed, 0 failed, 0 skipped; smoke test passed |
| the same, `/bin/zsh` 5.9 | `make test-zsh` | 288 passed, 0 failed, 0 skipped |
| Linux arm64 container (Debian, Zsh 5.9, OTP 29) | `make build`, the Zsh suite | 288 passed, 0 failed, 0 skipped |
| macOS, Zsh 5.9.3 | `make test-compat` | 290 passed, 0 failed, 0 skipped |
| macOS, `/bin/zsh` 5.9 | the cases for display, history, hooks, suggestions, search, instant prompt, vi command mode, colours and two shells | 167 passed. The run itself ended with an error, because the selection held no end-to-end case, which the suite demands |

A first `make ci` had five failures: a new line in `expipe-zsh status` stood after the lines of
the runtime. It was moved. Not run: OTP 26 to 28, Linux x86_64, the compatibility suite on
Linux.

### Public runs of 0.1.0-rc.1 (2026-12-30)

These are the first results that readers can inspect. All of them are of the tagged commit.

**The [complete matrix](https://github.com/patsch1/expipe/actions/runs/52807904708)**, started
by hand before the tag. All seven jobs passed at the first attempt:

| Job | Elixir / OTP | Zsh | ExUnit | Zsh suite | Smoke | Client under ASan and UBSan |
| --- | --- | --- | --- | --- | --- | --- |
| Ubuntu 24.04 x86_64 | 1.20.5 / 29 | 5.9 | 589 passed | 263 passed, 0 failed, 0 skipped | passed | 48 passed |
| Ubuntu 24.04 x86_64 | 1.19.7 / 28 | 5.9 | 589 passed | 263 passed, 0 failed, 0 skipped | passed | – |
| Ubuntu 24.04 x86_64 | 1.18.6 / 27 | 5.9 | 589 passed | 263 passed, 0 failed, 0 skipped | passed | – |
| Ubuntu 24.04 x86_64 | 1.18.6 / 26 | 5.9 | 589 passed | 263 passed, 0 failed, 0 skipped | passed | – |
| macOS 26 arm64, Homebrew Elixir | 1.20.5 / 29 | 5.9 (`/bin/zsh`) | 588 passed | 263 passed, 0 failed, 0 skipped | passed | 48 passed |

The compatibility suite: on Ubuntu (complete) 220 passed, 0 failed, 0 skipped; on macOS (core
cases) 29 passed, 0 failed, 0 skipped.

**The [check](https://github.com/patsch1/expipe/actions/runs/52807858396) that the first push
to `main` started** failed at its first attempt, in the test `K01 real core p10k after`:
`timeout waiting for editor ready`. The same job passed when it was run again. What is known
about the cause is [below](#the-first-start-of-powerlevel10k).

**Homebrew.** After the first push of the tap, its workflow
[installed and tested expipe](https://github.com/patsch1/homebrew-expipe/actions/runs/52822376436)
with `brew install patsch1/expipe/expipe` from the public tap: on macOS 26.7 arm64 (Homebrew
7.0.21) and on Ubuntu 24.04 x86_64 (Homebrew 7.0.17), 22 checks passed and 0 failed on each.
What the checks are, and an installation by hand on macOS, is recorded in
[packaging/homebrew](../packaging/homebrew/README.md#what-was-verified).

**The release archive** of the tag had the content of the tag; see
[RELEASING.md](RELEASING.md#verify-a-release-archive).

### Release preparation (2026-12-30)

The preparation of the release changed documents, tests, packaging files, and in the
`Makefile` the installation of the license and the font of the demo recording. The CLI, the
plugin, the resident runtime and the client are those of the complete CI run of 2026-12-29,
recorded below in this section. Complete local runs on the prepared tree, with the method of
the [runs of the day before](#release-candidate-tree-2026-12-29):

| Platform | Zsh | Elixir / OTP | ExUnit | Zsh suite | Compatibility suite | Smoke | Client under ASan and UBSan |
| --- | --- | --- | --- | --- | --- | --- | --- |
| macOS 27.2 arm64 (Apple M1 Pro), Homebrew Zsh | 5.9.3 | 1.20.5 / 29 | 542 passed | 263 passed, 0 failed, 0 skipped | 220 passed, 0 failed, 0 skipped | passed | 48 passed |
| the same, system Zsh (`/bin/zsh`) | 5.9 | 1.20.5 / 29 | – | 263 passed, 0 failed, 0 skipped | 220 passed, 0 failed, 0 skipped | – | – |
| Linux, Debian 13 aarch64, container, OTP 29 | 5.9 | 1.20.4 / 29.1.1 | 541 passed, 1 skipped | 263 passed, 0 failed, 0 skipped | – | passed | 48 passed |
| Linux, Debian 13 aarch64, container, OTP 28 | 5.9 | 1.19.5 / 28.5.0.5 | 541 passed, 1 skipped | 263 passed, 0 failed, 0 skipped | – | passed | 48 passed |
| Linux, Debian 13 aarch64, container, OTP 27 | 5.9 | 1.18.4 / 27.3.4.16 | 541 passed, 1 skipped | 263 passed, 0 failed, 0 skipped | – | passed | 48 passed |
| Linux, Debian 13 aarch64, container, OTP 26 | 5.9 | 1.18.4 / 26.2.5.21 | 541 passed, 1 skipped | 263 passed, 0 failed, 0 skipped | – | passed | 48 passed |

"–" means not run. Every run passed at the first attempt. On macOS the first row is
`make ci`, the target of the CI job, followed by `make test-client-sanitize`; the second row is
`make test-zsh` and `make test-compat` with `EXPIPE_ZSH=/bin/zsh`. Each container ran
`make check && make test && make test-client-sanitize && zsh scripts/smoke.zsh` without
network. The test that the containers skip needs a git checkout, and the compatibility suite
needs its downloaded archives; the containers have neither. Other work was going on on the
machine during these runs.

Then documents and the tests that read documents were corrected, and the public repository
was prepared: more changes of documents, stricter checks in the script that makes the Homebrew
tap, and tests for them. The complete local runs were repeated on the tree after these
changes, on the same day and with the same commands, in a clone of a repository with a single
commit, as the public repository has:

| Platform | Zsh | Elixir / OTP | ExUnit | Zsh suite | Compatibility suite | Smoke | Client under ASan and UBSan |
| --- | --- | --- | --- | --- | --- | --- | --- |
| macOS 27.2 arm64 (Apple M1 Pro), Homebrew Zsh | 5.9.3 | 1.20.5 / 29 | 589 passed | 263 passed, 0 failed, 0 skipped | 220 passed, 0 failed, 0 skipped | passed | 48 passed |
| the same, system Zsh (`/bin/zsh`) | 5.9 | 1.20.5 / 29 | – | 263 passed, 0 failed, 0 skipped | 220 passed, 0 failed, 0 skipped | – | – |
| Linux, Debian 13 aarch64, container, OTP 29 | 5.9 | 1.20.4 / 29.1.1 | 588 passed, 1 skipped | 263 passed, 0 failed, 0 skipped | – | passed | 48 passed |
| Linux, Debian 13 aarch64, container, OTP 28 | 5.9 | 1.19.5 / 28.5.0.5 | 588 passed, 1 skipped | 263 passed, 0 failed, 0 skipped | – | passed | 48 passed |
| Linux, Debian 13 aarch64, container, OTP 27 | 5.9 | 1.18.4 / 27.3.4.16 | 588 passed, 1 skipped | 263 passed, 0 failed, 0 skipped | – | passed | 48 passed |
| Linux, Debian 13 aarch64, container, OTP 26 | 5.9 | 1.18.4 / 26.2.5.21 | 588 passed, 1 skipped | 263 passed, 0 failed, 0 skipped | – | passed | 48 passed |

Again every run passed at the first attempt, the working tree was unchanged after the runs,
and no runtime was left. The only changes after these runs are this record of them and the
wording of the statements about AI-assisted development, both in documents.

**GitHub Actions, before the preparation.** The [complete
matrix](../CONTRIBUTING.md#what-ci-runs) was started by hand on 2026-12-29, on the tree with
all changes of the program and the last corrections of timing-dependent tests. Two complete
runs earlier that day, after the one on the
[release candidate tree](#release-candidate-tree-2026-12-29), had failed, only in macOS jobs:
the first in two attempts, each at a different test (W23, W16), the second at K01 in the
compatibility suite. The likely cause in each case is a test that depended on the speed of the
machine. It was reproduced locally, under load or with a delay added on purpose, but not proven
for the runner. The tests were corrected, and then all seven jobs passed at the first attempt:

| Job | Elixir / OTP | Zsh | ExUnit | Zsh suite | Smoke | Client under ASan and UBSan |
| --- | --- | --- | --- | --- | --- | --- |
| Ubuntu 24.04 x86_64 | 1.20.5 / 29.2.1 | 5.9 | 516 passed | 260 passed, 0 failed, 0 skipped | passed | 48 passed |
| Ubuntu 24.04 x86_64 | 1.19.7 / 28.5.0.11 | 5.9 | 516 passed | 260 passed, 0 failed, 0 skipped | passed | – |
| Ubuntu 24.04 x86_64 | 1.18.6 / 27.3.4.21 | 5.9 | 516 passed | 260 passed, 0 failed, 0 skipped | passed | – |
| Ubuntu 24.04 x86_64 | 1.18.6 / 26.2.5.21 | 5.9 | 516 passed | 260 passed, 0 failed, 0 skipped | passed | – |
| macOS arm64, Homebrew | 1.20.5 / 29 | 5.9 (`/bin/zsh`) | 515 passed | 260 passed, 0 failed, 0 skipped | passed | 48 passed |

The compatibility suite: on Ubuntu (complete) 220 passed, 0 failed, 0 skipped; on macOS (core
cases) 29 passed, 0 failed, 0 skipped. Why macOS has one ExUnit test less is explained in
[CONTRIBUTING.md](../CONTRIBUTING.md#build-and-test). The run on the commit that is tagged
comes after this text and cannot be recorded in it. The release page links that run; see
[RELEASING.md](RELEASING.md).

**Homebrew.** An installation from a local copy of the tap was tested on 2026-12-30 in a Linux
arm64 container with Homebrew 7.0.24. The steps, the results and what is still open are in
[packaging/homebrew](../packaging/homebrew/README.md#what-was-verified).

### Release candidate tree (2026-12-29)

Complete runs on the tree in which all 18 changes prepared for the release candidate had
been merged into the version with the first resident runtime. The last two of them were the
deadlines for the cleanup after a call (W23) and a smaller CI run per push. The CLI, the
plugin, the runtime and the client did not change afterwards; tests, documents and the CI
workflow did. The Linux rows ran in containers without network; otherwise the method is that
of the [runs below](#with-the-resident-runtime-2026-12-28). The compatibility suite is
described in [COMPATIBILITY.md](COMPATIBILITY.md).

| Platform | Zsh | Elixir / OTP | ExUnit | Zsh suite | Compatibility suite | Smoke | Client under ASan and UBSan |
| --- | --- | --- | --- | --- | --- | --- | --- |
| macOS 27.2 arm64 (Apple M1 Pro) | 5.9.3 (Homebrew) | 1.20.5 / 29 | 515 passed | 260 passed, 0 failed, 0 skipped | 220 passed, 0 failed, 0 skipped | passed | 48 passed, no report |
| the same, system Zsh | 5.9 (`/bin/zsh`) | 1.20.5 / 29 | – | 260 passed, 0 failed, 0 skipped | 220 passed, 0 failed, 0 skipped in the second of two runs | passed | – |
| Linux, Debian 13 aarch64, container | 5.9 | 1.20.4 / 29.1.1 | 514 passed, 1 skipped | 260 passed, 0 failed, 0 skipped | – | passed | 48 passed, no report |
| Linux, Debian 13 aarch64, container | 5.9 | 1.19.5 / 28.5.0.5 | 514 passed, 1 skipped | 260 passed, 0 failed, 0 skipped | – | – | – |
| Linux, Debian 13 aarch64, container | 5.9 | 1.18.4 / 27.3.4.16 | 514 passed, 1 skipped | 260 passed, 0 failed, 0 skipped | – | – | – |
| Linux, Debian 13 aarch64, container | 5.9 | 1.18.4 / 26.2.5.21 | 514 passed, 1 skipped | 260 passed, 0 failed, 0 skipped | – | – | – |

"–" means not run. `make check` was clean on macOS and in all four containers. The test
that the containers skip needs a git checkout, which they do not contain. The
compatibility suite needs its downloaded archives, which they do not contain either. In
each container the runtime test files (`runtime*_test.exs`) ran three more times: 187
passed each time. `make test-editor` on macOS, with either Zsh: 201 passed, 0 failed; the
other 59 tests need the real CLI and are not run by that target. On macOS and in the
container with OTP 29 the tests ran through `make ci`, the target of the CI job; there
`make ci-docs` passed as well (ExUnit 68, Zsh suite 4), and on macOS
`make test-compat-quick` (45 passed, 0 failed, 0 skipped).
The compatibility suite with the system Zsh ran twice. In the first run 219 tests passed
and one failed: `K02 reload omz`, with expipe loaded first, got no prompt after Ctrl+C at
the end of the test. That test then passed 10 of 10 times alone, and the second complete
run passed. The plugin, the suite and its harness are the same as on the tree of that
morning, before the last two changes; the cause is not known.

**One-shot-only build** (`EXPIPE_NATIVE=0`), where `bin/expipe` is the one-shot launcher:

| Platform | Zsh | Elixir / OTP | ExUnit | Zsh suite | Smoke |
| --- | --- | --- | --- | --- | --- |
| macOS 27.2 arm64 (Apple M1 Pro) | 5.9.3 (Homebrew) | 1.20.5 / 29 | 456 passed, 59 excluded | 228 passed, 0 failed, 0 skipped, 32 not applicable | passed |
| the same, system Zsh | 5.9 (`/bin/zsh`) | 1.20.5 / 29 | – | 228 passed, 0 failed, 0 skipped, 32 not applicable | passed |
| Linux, Debian 13 aarch64, container | 5.9 | 1.20.4 / 29.1.1 | 455 passed, 1 skipped, 59 excluded | 228 passed, 0 failed, 0 skipped, 32 not applicable | passed |

The excluded and not applicable tests need the native client or the runtime.

**Installation by hand** on macOS, in a temporary prefix and home, in addition to the
automatic tests, on the tree before the last two changes and not repeated on the final one;
these changes left the install targets, the launchers, the client and the plugin as they
were. The version with the first resident runtime was installed, used, and replaced by the
release candidate under the same prefix, which then had the same files with the same
contents as a new installation. `make uninstall` left only the empty directories `bin`,
`lib` and `share`; a second one said that there is no installation and exited 0. Staging
with `DESTDIR` and the removal from there worked, and so did loading, `expipe-zsh status`
and `expipe-zsh unload` of the installed plugin in an interactive `zsh -f`. No process and
no socket was left. A runtime of the old version that was running during the replacement
went on with the old code; see [shells that are open](INSTALL.md#shells-that-are-open).

**GitHub Actions.** The [complete matrix](../CONTRIBUTING.md#what-ci-runs) was started by
hand on the same day, on a tree that differs from the one of the local runs only in this
file:

| Job | Elixir / OTP | Zsh | ExUnit | Zsh suite | Smoke | Client under ASan and UBSan |
| --- | --- | --- | --- | --- | --- | --- |
| Ubuntu 24.04 x86_64 | 1.20.5 / 29 | 5.9 | 515 passed | 260 passed, 0 failed, 0 skipped | passed | 48 passed |
| Ubuntu 24.04 x86_64 | 1.19.7 / 28 | 5.9 | 515 passed | 260 passed, 0 failed, 0 skipped | passed | – |
| Ubuntu 24.04 x86_64 | 1.18.6 / 27 | 5.9 | 515 passed | 260 passed, 0 failed, 0 skipped | passed | – |
| Ubuntu 24.04 x86_64 | 1.18.6 / 26 | 5.9 | 515 passed | 260 passed, 0 failed, 0 skipped | passed | – |
| macOS arm64, Homebrew | 1.20.5 / 29 | 5.9 (`/bin/zsh`) | 514 passed | 260 passed, 0 failed, 0 skipped | passed | 48 passed |

The compatibility suite on macOS (core cases): 29 passed, 0 failed, 0 skipped. On Ubuntu
(complete) the first attempt had 218 passed and 2 failed: `K01 real core p10k`, in both load
orders, got no prompt within 10 seconds of the start of its shell. The other tests with
Powerlevel10k passed, and the same test had passed minutes before in the automatic check of
the change that made CI smaller. That job alone was run again and passed: 220 passed, 0
failed, 0 skipped. The cause is not known; the plugin, the suite and its harness are the
same as in the earlier runs of this job, which all passed. The automatic job `check` passed
for the smaller CI run (all three steps) and for the cleanup deadlines (`make ci`).

Not verified at all: Intel Macs, Linux distributions other than Debian and Ubuntu, musl,
Zsh versions other than 5.9.x, plugin managers, and real terminal emulators. An installation
from a Homebrew tap had not been tested on this tree; it was tested
later, on [Linux arm64](#release-preparation-2026-12-30) and on
[macOS arm64 and Linux x86_64](#public-runs-of-010-rc1-2026-12-30).

**Earlier trees (2026-12-28).** The ten changes that existed on that day had passed the
same kinds of runs together. On one of those trees, not on the final one, the shell was
also ended 40 times with two or three hangup signals and 40 times with SIGKILL in the
OTP 29 container (`scripts/hangup-loop.zsh --runs 40 --load 2`): 40 runtimes were stopped by
the exit hook, 40 by the session watch, none was left.

### With the resident runtime (2026-12-28)

Complete runs on the tree with the finished first version of the resident runtime, before
the changes for the release candidate: ExUnit suite, then the Zsh pty suite with
`EXPIPE_TEST_REQUIRE_REAL=1`, so any skipped test fails the run. The Linux rows ran in
containers built from `test/container/Containerfile` (podman machine on the same Mac) as an
unprivileged user with `--network none`, from the same base images as
[below](#before-the-resident-runtime-2026-12-28).

| Platform | Zsh | Elixir / OTP | C compiler | ExUnit | Zsh suite | Smoke | Client under ASan and UBSan |
| --- | --- | --- | --- | --- | --- | --- | --- |
| macOS 27.2 arm64 (Apple M1 Pro) | 5.9.3 (Homebrew) | 1.20.5 / 29 | Apple clang 21 | 282 passed | 165 passed, 0 failed, 0 skipped | passed | 47 passed, no report |
| the same, `EXPIPE_NATIVE=0` | 5.9.3 (Homebrew) | 1.20.5 / 29 | not used | 271 passed, 11 excluded | 151 passed, 0 failed, 0 skipped, 14 not applicable | – | – |
| the same, system Zsh | 5.9 (`/bin/zsh`) | 1.20.5 / 29 | Apple clang 21 | – | 165 passed, 0 failed, 0 skipped | – | – |
| Linux, Debian 13 aarch64, container | 5.9 | 1.20.4 / 29.1.1 | gcc 14.2.0 | 282 passed | 165 passed, 0 failed, 0 skipped | passed | 47 passed, no report |
| Linux, Debian 13 aarch64, container | 5.9 | 1.18.4 / 27.3.4.16 | gcc 14.2.0 | 282 passed | 165 passed, 0 failed, 0 skipped | passed | 47 passed, no report |
| Linux, Debian 13 aarch64, container | 5.9 | 1.18.4 / 26.2.5.21 | gcc 14.2.0 | 282 passed | 165 passed, 0 failed, 0 skipped | passed | 47 passed, no report |

`make check` was clean on macOS. "–" means not run. In the build without the
native client, the 14 tests that need a runtime do not apply; W11 covers that
build. `make test-editor` on macOS: 126 passed, 0 failed; the 39 end-to-end tests
are not run by that target.

An earlier container run with OTP 29, on a tree of the same morning, failed one test
because an asynchronous test changed the working directory of the test VM. That was
fixed, and the runs above are after the fix.

The GitHub Actions workflow of that time passed on the same tree in all three jobs: Ubuntu
x86_64 with Elixir 1.18 / OTP 27 and with Elixir 1.20 / OTP 29, and macOS with Homebrew
Elixir (format, compile, build, full test suite with the real CLI required, sanitizer
tests). Linux on x86_64 is verified by these jobs only.

The [complete matrix](../CONTRIBUTING.md#what-ci-runs), which is started by hand, has one
Linux job per supported OTP release, so that OTP 26 and 28 are tested in CI as well; the
automatic job is one Linux job with OTP 29. Later on 2026-12-28, with the same program code
and when the workflow had five jobs, all of them passed, each with ExUnit 282 passed, the
Zsh suite 165 passed, 0 failed, 0 skipped, the client under ASan and UBSan 47 passed, and
the smoke test:

| Job | Elixir | Erlang/OTP | Zsh |
| --- | --- | --- | --- |
| Ubuntu 24.04 x86_64 | 1.18.6 | 26 (erts 14.2.5.15) | 5.9 |
| Ubuntu 24.04 x86_64 | 1.18.6 | 27 (erts 15.2.7.16) | 5.9 |
| Ubuntu 24.04 x86_64 | 1.19.7 | 28 (erts 16.4.0.10) | 5.9 |
| Ubuntu 24.04 x86_64 | 1.20.5 | 29 (erts 17.1.4) | 5.9 |
| macOS arm64, Homebrew | 1.20.5 | 29 (erts 17.1.3) | 5.9 |

OTP 28 also passed in a local Linux container on the same tree (Debian 13
aarch64, Elixir 1.19.5 / OTP 28.5.0.5: ExUnit 282, Zsh suite 165 / 0 / 0, smoke
test, sanitizer 47). It has not run on macOS.

**Oldest versions that work,** checked in Linux containers on the same tree:

- Elixir 1.17.3 (with OTP 27) does not build: Mix stops with `You're trying to
  run :expipe on Elixir v1.17.3 but it has declared in its mix.exs file it
  supports only Elixir ~> 1.18`. expipe uses the `JSON` module that Elixir 1.18
  added.
- Erlang/OTP 25.3.2.21, the oldest release that Elixir 1.18 runs on, is **not
  supported**: 4 of 282 ExUnit tests fail. A closed reader of standard output
  ends the call with status 0 instead of 141, a read-only standard output is not
  reported as the tests expect, and `:io.put_chars/1` with bytes that are not
  UTF-8 raises instead of passing them through (one-shot and warm). The Zsh suite
  was not run there.
- Erlang/OTP 26 is the oldest supported release.

**Input left to the next program.** Checked on the same tree, on macOS and in the
three containers, with `{ expipe --one-shot ARG; cat; } < file` and with a pipe
instead of the file:

| `ARG` | OTP 29 (macOS) and 29.1.1 (Linux) | OTP 27.3.4.16 and 26.2.5.21 (Linux) |
| --- | --- | --- |
| `--help`, `--version`, `-x` (usage error) | untouched | untouched |
| `Enum.map(` (syntax error) | untouched on 29.1.1 and on macOS (OTP 29) | consumed ([known limitation](TROUBLESHOOTING.md#a-syntax-error-uses-up-the-input-on-otp-26-and-27)) |

Not verified with this code: Linux on hardware other than the CI runners, musl,
Intel Macs, Zsh versions other than 5.9.x, third-party Zsh plugins, real
terminal emulators (all runs used pseudo-terminals), and a socket that belongs to
another user. The tests cover the mode of the runtime directory, a symbolic link
in its place and other file types; the only directory of another user in them is
the root directory.

### Before the resident runtime (2026-12-28)

Each row is one complete run of `make check && make test` (format check and
compile with warnings as errors; prod build; ExUnit suite, then the Zsh pty
suite with `EXPIPE_TEST_REQUIRE_REAL=1`, so any skipped test fails the run),
followed by the smoke script. The Linux rows ran with
`scripts/container-test.sh 'make check && make test && zsh scripts/smoke.zsh'`
in containers built from `test/container/Containerfile`, with
`--network none`, as an unprivileged user. The images were already present
locally, the image build step was served from the local layer cache
(`podman build --pull=never --network=none`), and nothing was pulled. All
rows ran on the same code and tests on 2026-12-28, before the resident runtime
was added.

| Platform | Image / install | Arch | Zsh | Elixir / OTP | `make check` | ExUnit | Zsh suite | Smoke |
| --- | --- | --- | --- | --- | --- | --- | --- | --- |
| macOS 27.2 (Apple M1 Pro) | Homebrew | arm64 | 5.9.3 (Homebrew) | 1.20.5 / 29 | clean | 146 passed, 0 failed | 140 passed, 0 failed, 0 skipped | passed |
| macOS 27.2 (Apple M1 Pro) | Homebrew Elixir, system Zsh | arm64 | 5.9 (`/bin/zsh`) | 1.20.5 / 29 | – | – | 140 passed, 0 failed, 0 skipped | – |
| Linux, Debian 13 | `hexpm/elixir:1.18.4-erlang-27.3.4.16-debian-trixie-20260824-slim` | aarch64 | 5.9 | 1.18.4 / 27 | clean | 146 passed, 0 failed | 140 passed, 0 failed, 0 skipped | passed |
| Linux, Debian 13 | `hexpm/elixir:1.20.4-erlang-29.1.1-debian-trixie-20261005-slim` | aarch64 | 5.9 | 1.20.4 / 29 | clean | 146 passed, 0 failed | 140 passed, 0 failed, 0 skipped | passed |
| Linux, Debian 13 | `hexpm/elixir:1.18.4-erlang-26.2.5.21-debian-trixie-20260824-slim` | aarch64 | 5.9 | 1.18.4 / 26 | clean | 146 passed, 0 failed | 140 passed, 0 failed, 0 skipped | passed |

The ten H6_recall_only_own_cli tests, and the change of the recall check they
cover, were added after these runs. With them the Zsh suite was run on macOS
only, on 2026-12-28: 150 passed, 0 failed, 0 skipped, with Zsh 5.9.3 and with
`/bin/zsh` 5.9 (`make check`, ExUnit with 146 passed and `make smoke` passed as
well). On Linux they ran later, with the resident runtime (table above).

The second row is the Zsh suite alone (`EXPIPE_TEST_ZSH=/bin/zsh
EXPIPE_TEST_REQUIRE_REAL=1 zsh test/zsh/run.zsh`). No test failed in any of
these runs. The Linux containers ran in a podman machine (libkrun virtual
machine) on the same Apple M1 Pro host.

A broken CLI fails the run (R01), checked on the macOS host (path of `zsh` shortened):

```text
$ EXPIPE_TEST_REAL_BIN=/usr/bin/false zsh test/zsh/run.zsh A01; echo "exit=$?"
# zsh under test: zsh (zsh 5.9.3 (aarch64-apple-darwin27.2.0)), locale C.UTF-8
# real CLI: FAIL
not ok 1 - real CLI probe
  # printf abc | /usr/bin/false -- 'String.upcase()': expected ABC and exit status 0, got exit status 1, output: (none)
  # end-to-end tests not run: 1
1..1
# pass 0, fail 1, skip 0
exit=1
```

Not run locally: Linux on x86_64, Linux on real hardware, Intel Macs, other
distributions, and Zsh versions other than 5.9 and 5.9.3.

The GitHub Actions workflow of that time (two jobs on Ubuntu x86_64, one on macOS)
ran on the first implementation as it was on 2026-12-27, before the review; all three
jobs passed, with 141 ExUnit and 81 Zsh tests per job at that time.

### Found and fixed during verification of the first implementation (2026-12-27)

- **Stack frames in exit diagnostics.** An exception in a process linked to the expression, or a failed `Task.await` with exits
  trapped, was reported with that process's stacktrace, because
  `Exception.format_exit/1` appends it. The top frame can hold the
  arguments of the failed call: `printf SECRETINPUT |> then(fn s ->
  spawn_link(fn -> String.to_integer(s, :bad) end); Process.sleep(500) end)`
  printed `:erlang.binary_to_integer("SECRETINPUT", :bad)`. The same frames
  appeared in Logger crash reports whose exit reason nests an exception. Fix:
  `Expipe.Eval.banner/3` formats exit reasons without stacktraces and is used
  for the evaluation error and the crash-report line. The new tests (eval:
  C03 an exception carried in an exit reason shows no stack frames or
  arguments; log: a crash report whose exit reason carries an exception
  shows no stack frames or arguments) failed before the fix and pass on every
  platform above.
- **Piped UTF-8 rejected on OTP 27.** The first Linux run (Elixir 1.18.4, OTP
  27) failed `A07 real unicode`: `printf 'äöü\n' |> String.upcase()` reported
  "input is not valid UTF-8 (first invalid byte at offset 0)". Under a UTF-8
  locale, OTP 27's terminal driver decodes piped stdin as UTF-8 and the CLI's
  byte-mode read then re-encoded the characters as latin1. OTP 29 passes the
  bytes through. The ExUnit test for A07 had not caught it because it asked
  for `en_US.UTF-8`, which the Debian image does not have, so the test
  silently ran under the C locale. Fix: the launcher starts the VM with
  `-kernel standard_io_encoding latin1`, so stdin bytes pass through
  unchanged on OTP 26, 27 and 29. The CLI still switches the output to
  Unicode; since a later fix it does so only after the end of the input. The
  ExUnit tests now pick a UTF-8 locale that exists
  (`C.UTF-8` or `en_US.UTF-8`) and fail if there is none. Output to a
  terminal and input typed at a terminal were checked by hand on OTP 27 and
  29 in both locales when the fix was made; that manual check was not
  repeated later.

Other defects found during this verification are not listed here. The matrix below names the
tests that cover the behavior today.

## Coverage matrix

Test files: `ci`, `cli`, `dbg`, `doc_commands`, `doc_links`, `eval`, `helpers`, `input`, `log`,
`make_tap`, `one_shot_input`, `process`, `process_case`, `render` and `install` are `test/expipe/<name>_test.exs`, and so are `client`,
`client_runtime`, `makefile`, `runtime`, `runtime_blocked`, `runtime_build`, `runtime_cleanup`, `runtime_client`,
`runtime_context`, `runtime_endpoint`, `runtime_parity`, `runtime_session`,
`runtime_slow_reader`, `runtime_stop`, `runtime_toolchain`, `runtime_unload`,
`runtime_warm_up`, `upgrade` and `version`; `editor`, `history`, `e2e`, `key`, `scan`, `runner`,
`cookbook`, `display`, `search`, `together`, `readme`, `runtime.zsh` and `install.zsh` are `test/zsh/<name>.test.zsh`
(`runtime.zsh` is `test/zsh/runtime.test.zsh`, `install.zsh` is
`test/zsh/install.test.zsh`). The compatibility suite, `test/compat/core.test.zsh`,
`test/compat/editor.test.zsh`, `test/compat/start.test.zsh` and `test/compat/tools.test.zsh`, is separate and run by `make test-compat`. Zsh
test functions are named `test_<ID>_...`.

Status columns: the runs on the
[release candidate tree](#release-candidate-tree-2026-12-29). **macOS** = Elixir 1.20.5 /
OTP 29 with Homebrew Zsh 5.9.3; the Zsh tests also ran with `/bin/zsh` 5.9. **Linux** = all
four containers, with OTP 26, 27, 28 and 29. "pass" means that every listed test passed in
each of these runs. A row with a link lists tests that were added or changed after them. Its
results are those of the [linked runs](#the-complete-tree-2027-01-01): every listed test
passed there, on macOS with both Zsh versions and in all four containers, except for the failures that the
record explains. The record also has the run on GitHub's runners, on macOS and on Ubuntu x86_64.

| ID | Tests | macOS | Linux |
| --- | --- | --- | --- |
| A01 | eval: A01 trims and upcases · process: A01 trim and upcase · render: A01 strings print as plain text · e2e: A01_real_trim_upcase | pass | pass |
| A02 | eval, helpers, process, render: A02 ... · e2e: A02_real_lines_crlf | pass | pass |
| A03 | eval, helpers, process: A03 ... · e2e: A03_real_empty_lines | pass | pass |
| A04 | eval, process: A04 map and sum · e2e: A04_real_sum | pass | pass |
| A05 | eval, helpers, process, render: A05 ... · e2e: A05_real_json_ints | pass | pass |
| A06 | eval: A06 uniq and join · process: A06 behind an ordinary Unix pipeline · e2e: A06_real_unix_pipe | pass | pass |
| A07 | eval, render: A07 ... · process: A07 UTF-8 in and out with exactly one LF (C and UTF-8 locales), A07 multi-byte characters arrive unchanged (input during VM boot) · e2e: A07_real_unicode | pass | pass |
| A08 | eval, process: A08 ... · e2e: A08_real_marker_in_elixir_string | pass | pass |
| A09 | eval: A09 regex sigil · process: A09 regex · e2e: A09_real_regex | pass | pass |
| A10 | eval, process: A10 then/2 ... · e2e: A10_real_then | pass | pass |
| A11 | eval: A11 frequencies over decoded JSON · process: A11 API response to JSON · e2e: A11_real_api_json | pass | pass |
| A12 | process: A12 4 MiB of input with and without trailing LF; data never in argv · editor: A12_input_never_in_argv_or_history · e2e: A12_real_large_input | pass | pass |
| A15 | one_shot_input: every test (47, on Linux 52) · process: input that arrives while the VM boots (2 tests), W17 the launcher withholds the input exactly from calls without an expression · e2e: A15_real_terminal_input, A15_real_terminal_nonblocking, C06_real_ctrl_c_terminal_input | pass, [run of 2027-01-01](#the-complete-tree-2027-01-01) | pass, [run of 2027-01-01](#the-complete-tree-2027-01-01) |
| B01 | editor: B01_one_key_workflow · e2e: B01_real_one_key_workflow, B01_real_bundled_cli_resolution | pass | pass |
| B02 | editor: B02_typed_and_pasted_line | pass | pass |
| B03 | editor: B03_marker_inside_string · e2e: B03_real_marker_in_string | pass | pass |
| B04 | editor: B04_ordinary_lines_unchanged (compared with a session without the plugin) | pass | pass |
| B05 | editor: B05_marker_in_substitution, B05_nested_data_like_stock · e2e: B05_real_marker_in_substitution | pass | pass |
| B06 | editor: B06_interactive_comments · scan: SCAN_boundary_table, SCAN_lexer_follows_user_options | pass | pass |
| B07 | editor: B07_key_contexts, B07_key_after_nested_data, X_multibyte_typing, X_multibyte_split_bytes | pass | pass |
| B08 | editor: B08_load_twice_change_key_unload, B08_user_accept_line_restored, B08_key_restored_user_bindings, B08_key_restored_default_bindings, X_unload_when_wrapped_by_another_widget · display: B08_nothing_left_after_both_features | pass | pass |
| B09 | editor: B09_hist_ignore_space · history: H4_hist_ignore_space | pass | pass |
| B10 | editor: B10_alias_producer_runs_once | pass | pass |
| B11 | editor: B11_quoting_regression, B11_suffix_bytes_rcquotes_off, B11_suffix_bytes_rcquotes_on, B11_history_expansion_in_producer, B11_history_event_expands_to_boundary, B11_history_expansion_without_boundary_like_stock, B11_history_expansion_hist_verify, B11_history_expansion_options · e2e: B11_real_quoting_regression | pass | pass |
| B12 | eval: B12 input text that looks like code stays data · process: B12 code-like input lines are joined literally · e2e: B12_real_data_stays_data | pass | pass |
| C01 | cli: C01 missing / extra / empty expression (3 tests), C01 '\|>' without exactly one non-empty expression exits 2 without reading stdin · process: C01 missing, extra and empty arguments · editor: C01_missing_side_keeps_input | pass | pass |
| C02 | cli: C02 (2 tests) · eval: C02 syntax errors (5 tests) · process: C02 (2 tests) · e2e: C02_real_syntax_error_status | pass | pass |
| C03 | cli: C03 (3 tests), a result whose Inspect implementation raises exits 1 with a bounded message · eval: C03 compile and runtime errors (10 tests, including C03 an exception carried in an exit reason shows no stack frames or arguments) · helpers: C03 invalid JSON · input: C03 rejects invalid UTF-8, read errors name the POSIX reason in words · log: a crash report whose exit reason carries an exception shows no stack frames or arguments · render: a raising Inspect implementation raises instead of printing #Inspect.Error · process: C03 invalid JSON, invalid UTF-8 bytes, raise/1, unknown local function, unknown remote function, undefined variable; C03 diagnostics are one line per problem; C03 stdin that cannot be read exits 1 with one short line; C03 the offset of an invalid byte counts the bytes of the input; C03 a result whose Inspect implementation raises exits 1 with nothing on stdout | pass | pass |
| C04 | editor: C04_unsupported_producer_refused, C04_multiline_refused, C04_continuation_refusal_names_ctrl_c, C04_missing_cli_refused, C04_missing_elixir_refused, C04_near_miss_operator_refused, C04_executable_nested_marker_refused, C04_nested_marker_in_continuation_refused, C04_direct_accept_line_refused | pass | pass |
| C05 | editor: C05_pipeline_statuses · e2e: C05_real_pipeline_statuses · process: C07 ... pipestatus of a failing producer | pass | pass |
| C06 | editor: C06_ctrl_c_slow_producer · e2e: C06_real_ctrl_c_slow_producer, C06_real_ctrl_c_slow_elixir, C06_real_ctrl_c_terminal_input · process: SIGINT terminates the VM promptly without a break menu or leftovers, SIGTERM kills the VM quietly with status 143, SIGTERM before the VM starts, SIGTERM before Elixir starts | pass, [run of 2027-01-01](#the-complete-tree-2027-01-01) | pass, [run of 2027-01-01](#the-complete-tree-2027-01-01) |
| C07 | editor: C07_noninteractive_source_is_noop · process: C07 explicit CLI in a zsh -f pipeline | pass | pass |
| H2 | history: H2_event_after_expipe_line, H2_legacy_entry_plain_format, H2_legacy_entry_extended_format, H2_legacy_event_after_comment, H2_legacy_event_no_bang_hist, H2_continuations_like_stock · editor: C04_continuation_refusal_names_ctrl_c | pass | pass |
| H4 | history: H4_policy_defaults, H4_foreign_hook_before_returns_1, H4_foreign_hook_after_returns_1, H4_foreign_hook_before_returns_2, H4_foreign_hook_after_returns_2, H4_hist_ignore_space, H4_search_text_is_cleared, H4_hist_ignore_dups, H4_hist_ignore_all_dups, H4_hist_save_no_dups, H4_hist_reduce_blanks, H4_hist_no_store, H4_no_persistence, H4_inc_append_history, H4_share_history, H4_no_copy_of_the_line | pass, [run of 2027-01-01](#the-complete-tree-2027-01-01) | pass, [run of 2027-01-01](#the-complete-tree-2027-01-01) |
| H6, replay | history: H6_replay_r, H6_replay_fc_s, H6_replay_fc_e_dash, H6_replay_fc_editor, H6_replay_bang_bang, H6_replay_after_unload, H6_replay_in_plain_shell, H6_replay_without_cli, H6_replay_widgets, H6_direct_accept_of_legacy_entry · e2e: X_real_replay_with_r | pass | pass |
| H6, recall | history: H6_recall_fidelity, H6_recall_fidelity_options, H6_recall_fidelity_bare_word, H6_recall_edit_run, H6_recall_undo, H6_recall_leaves_other_lines_alone, H6_recall_every_path, H6_recall_vi_and_next_line, H6_recall_lingering_entry, H6_recall_cursor_beyond_shown_line, H6_recall_on_continuation_line, H6_recall_off_with_sh_glob, H6_hooks_of_others_kept · editor: H6_recall_history_substring_search · compatibility suite: K06_history_hss | pass | pass |
| H6, own CLI only | history: H6_recall_only_own_cli_quoted_builtin, H6_recall_only_own_cli_unrelated_programs, H6_recall_only_own_cli_unrelated_every_path, H6_recall_only_own_cli_bare_word, H6_recall_only_own_cli_configured, H6_recall_only_own_cli_exact_text, H6_recall_only_own_cli_across_sessions, H6_recall_only_own_cli_after_reinstall, H6_recall_only_own_cli_share_history, H6_recall_only_own_cli_inc_append_history | pass | pass |
| D01 to D16 | display: D01_... to D16_... · editor: X_display_after_enter, X_display_with_line_finish_reset_prompt | pass, [run of 2027-01-01](#the-complete-tree-2027-01-01) | pass, [run of 2027-01-01](#the-complete-tree-2027-01-01); D07_refused_and_the_editor_goes_on failed once, with OTP 26, by a mistake in the test |
| S01 to S06 | search: S01_..., S02_..., S03_suggestion_strategy, S04_..., S05_..., S06_... | pass, [run of 2027-01-01](#the-complete-tree-2027-01-01) | pass, [run of 2027-01-01](#the-complete-tree-2027-01-01) |
| N01 | editor: C04_executable_nested_marker_refused, C04_nested_marker_in_continuation_refused · scan: SCAN_boundary_table | pass | pass |
| N02 | editor: B05_nested_data_like_stock, B07_key_after_nested_data · scan: SCAN_boundary_table | pass | pass |
| W01 | runtime.zsh: W01_real_warm_acceptance_cases · client_runtime: W01 --one-shot and warm calls give the same stdout, stderr and status · runtime_parity: Expipe.CLI.run/2 and the runtime agree, the one-shot launcher and the runtime agree, stdout and stderr arrive in the order they were written | pass | pass |
| W02 | runtime.zsh: W02_real_same_vm_no_new_processes · runtime: two requests are answered by the same VM, which counts them | pass | pass |
| W03 | runtime.zsh: W03_real_key_prewarms | pass | pass |
| W04 | runtime.zsh: W04_real_first_use_and_one_shot · client_runtime: W04 the first call starts the runtime and uses it · client: concurrent first calls start one runtime · runtime: simultaneous launches leave one VM, also over a stale socket; VMs that open a stale socket at the same instant: one takes it for its own · runtime_endpoint: simultaneous starts | pass | pass |
| W05 | runtime.zsh: W05_real_two_shells · runtime_context: two sessions at the same time see only their own context, nothing of a request is left for the next one | pass | pass |
| W06 | runtime.zsh: W06_real_ctrl_c · client: SIGINT and SIGTERM end the client; the runtime sees the disconnect · runtime: a disconnect stops a running expression and recycles, a disconnect before the end of the input runs nothing | pass | pass |
| W07 | runtime.zsh: W07_real_reader_closes_early · client: a closed reader of stdout: status 141, and the runtime sees the disconnect | pass | pass |
| W08 | runtime.zsh: W08_real_crash_recovery · client: before the end of input: status 69, no second try; before it asked for input: status 69, stdin untouched and the message says so; after it took a part of the input: status 69, and the message says so; after an observed side effect: status 69, no second try; replaces a stale socket | pass | pass |
| W09 | runtime.zsh: W09_real_busy · runtime: a second request is refused as busy and served after the first | pass | pass |
| W10 | runtime.zsh: W10_real_unavailable · client: mode, symlink, other owner, other file types; a failing or missing runtime launcher: one-shot at once; after a failed start, calls do not try again for 60 seconds; a successful start, --runtime start and --runtime stop end the cooldown | pass | pass |
| W11 | runtime.zsh: W11_real_no_client · install: without a C compiler: one-shot bin/expipe, installed without Mix and compiler · process: --runtime on the one-shot launcher is a usage error | pass | pass |
| W12 | runtime.zsh: W12_real_stops_with_the_shell · client: stop waits until the socket is gone and removes the lock file · runtime: T ends the process and removes socket and lock file, idle expiry ends the process; requests postpone it | pass | pass |
| W12, the shell is gone without the hook | runtime.zsh: W12_real_shell_is_killed, W12_real_shell_is_killed_during_a_call, W12_real_stopped_shell_keeps_its_runtime, W12_real_two_shells_one_is_killed · runtime: W12 the end of the shell (9 tests) · runtime_session: W12 (4 tests) | pass | pass |
| W19 | runtime.zsh: W19_real_blocked_file_server, W19_real_shell_ends_while_the_file_server_is_blocked, W19_real_status_of_a_silent_runtime · runtime_blocked: W19 (13 tests) · client: W19 stop succeeds if the runtime has ended without removing its socket | pass | pass |
| W20 | runtime.zsh: W20_real_upgrade_in_an_open_shell · runtime_toolchain: W20 (23 tests) · runtime_warm_up: the warm-up ends after the reports of all processes that it started, the first call directly after the start has an empty stderr · log: W20 crash reports that Logger has not translated show no arguments | pass | pass |
| W21 | runtime.zsh: W21_real_unload_during_a_start, W21_real_unload_before_the_start_has_begun, W21_real_reload_during_a_start, W21_real_load_and_unload_cycles, W21_real_shell_ends_during_a_start · runtime_stop: W21 (12 tests) | pass | pass |
| W22 | runtime_slow_reader: W22 (6 tests) | pass | pass |
| W23 | runtime_cleanup: W23 (30 tests) | pass | pass |
| W24 | runtime_build: W24 (18 tests) · runtime: W24 U ends an idle runtime only, in any version · client: W24 (2 tests) · install: W24 make build leaves an unchanged native client alone · editor: X_status_shows_control_characters, X_status_ends_as_in_rc1 · runtime.zsh: W24_real_another_build_is_selected, W24_real_status_compares_as_a_call_does, W24_real_plugin_of_rc1_reads_the_status, W24_real_other_shells_keep_their_runtime | pass, [run of 2027-01-01](#the-complete-tree-2027-01-01) | pass, [run of 2027-01-01](#the-complete-tree-2027-01-01) |
| W25 | together: W25_real_another_build, W25_real_failed_check, W25_real_status_with_everything, W25_real_nothing_left | pass, [run of 2027-01-01](#the-complete-tree-2027-01-01) | pass, [run of 2027-01-01](#the-complete-tree-2027-01-01) |
| W18 | runtime.zsh: W18_real_exit_in_a_subshell_keeps_the_runtime, W18_real_every_real_exit_stops_the_runtime | pass | pass |
| W13 | runtime.zsh: W13_real_history_and_editor | pass | pass |
| W14 | runtime.zsh: W14_real_session_export · client: the conditions that rule the runtime out | pass | pass |
| W15 | runtime.zsh: W15_real_unusual_options | pass | pass |
| W15, `ERR` trap | runtime.zsh: W15_real_err_trap | pass | pass |
| W16 | client_runtime: W16 client of version 2, runtime of version 3 and W16 client of version 3, runtime of version 2: one-shot, and the runtime is replaced · client: N code 1: one-shot, and the outdated runtime is told to stop; N code 1: a runtime that is evaluating or already replaced is not told to stop · runtime: Q of another version is refused, S and T are answered | pass, [run of 2027-01-01](#the-complete-tree-2027-01-01) | pass, [run of 2027-01-01](#the-complete-tree-2027-01-01) |
| W17 | client_runtime: W17 (8 tests) · client: W17 (7 tests) · runtime: W17 the runtime asks for input once, and only for a valid expression · process: W17 (6 tests) | pass, [run of 2027-01-01](#the-complete-tree-2027-01-01) | pass, [run of 2027-01-01](#the-complete-tree-2027-01-01) |
| R01 | runner: runner_probe_success, runner_probe_no_built_cli_skips, runner_probe_no_elixir_skips, runner_probe_configured_missing_binary_fails, runner_probe_wrong_output_fails, runner_probe_nonzero_exit_fails, runner_probe_timeout_fails_and_reaps, runner_switch_off_skips, runner_failed_probe_fails_the_run, runner_require_makes_a_skip_fail | pass | pass |
| R02 | runner: the tests named under [R02](#r--test-runner) | pass | pass |
| R03 | runner: the tests named under [R03](#r--test-runner) · test/compat: K07_start_that_hangs_fails, K07_other_starts_keep_the_usual_limit | pass, [run of 2027-01-01](#the-complete-tree-2027-01-01) | pass, [run of 2027-01-01](#the-complete-tree-2027-01-01) |
| R04 | runner, runtime: the tests named under [R04](#r--test-runner) | pass, [run of 2027-01-01](#the-complete-tree-2027-01-01) | pass, [run of 2027-01-01](#the-complete-tree-2027-01-01), in the container with OTP 26 only; not run on GitHub |
| U01 | editor: U01_pasted_trailing_newline_runs, U01_other_newlines_stay_refused, U01_ordinary_paste_like_stock · scan: SCAN_boundary_table · e2e: U01_real_pasted_trailing_newline | pass | pass |
| U02 | cli: U02 (4 tests) · runtime_parity: U02 suggestions show no argument and no stack trace, one-shot and warm; the one-shot launcher and the runtime agree | pass | pass |
| U03 | cli: U03 (6 tests) · eval: U03 a hint that cannot be made is left out · process: U03 (2 tests) · runtime_parity: the one-shot launcher and the runtime agree | pass, [run of 2027-01-01](#the-complete-tree-2027-01-01) | pass, [run of 2027-01-01](#the-complete-tree-2027-01-01) |
| U04 | cli: U04 (2 tests) · runtime_parity: the one-shot launcher and the runtime agree | pass | pass |
| U05 | editor: U05_multiline_paste_names_the_single_line_rule · scan: SCAN_boundary_table | pass | pass |
| U06 | editor: U06_key_name_refused, U06_invalid_expipe_key_binds_nothing, U06_expipe_key_off | pass | pass |
| U07 | cli: U07 · runtime_parity: the one-shot launcher and the runtime agree | pass | pass |
| U08 | editor: U08_key_inserts_further_stages, U08_custom_key, U08_spacing, U08_literal_contexts, U08_key_twice_in_a_later_stage, U08_without_multibyte, B07_key_contexts · scan: U08_complete_term_table · e2e: U08_real_three_stages · runtime.zsh: W13_real_key_in_stages, W03_real_key_prewarms | pass | pass |
| U13 | cli: U13 (7 tests) · eval: U13 (4 tests) · doc_commands: U13 the documented look at the byte offset of an error starts at that byte · runtime_parity: U13 no error of json() shows what it has read, one-shot and warm; Expipe.CLI.run/2 and the runtime agree, the one-shot launcher and the runtime agree | pass, [run of 2027-01-01](#the-complete-tree-2027-01-01) | pass, [run of 2027-01-01](#the-complete-tree-2027-01-01) |
| U14 | cli: U14 (5 tests) · one_shot_input: U14 (3 tests) · process: U14 --check with the client, with --one-shot and with the launcher alone, U14 a check does not run behind a launcher that does not know --check; W17 the launcher withholds the input exactly from calls without an expression · runtime_toolchain: U14 a failed check keeps its status although the code directory was changed · install: U14 the launchers are installed after the compiled code · runtime_build: W24 U14 --check is not answered by a build that does not know it · runtime_parity: Expipe.CLI.run/2 and the runtime agree, the one-shot launcher and the runtime agree | pass, [run of 2027-01-01](#the-complete-tree-2027-01-01) | pass, [run of 2027-01-01](#the-complete-tree-2027-01-01) |
| U15 | cli: U15 · runtime_parity: the one-shot launcher and the runtime agree | pass, [run of 2027-01-01](#the-complete-tree-2027-01-01) | pass, [run of 2027-01-01](#the-complete-tree-2027-01-01) |
| U16 | dbg: U16 (7 tests) · process: U16 dbg() writes no color codes into a pipe or a file · runtime_parity: the one-shot launcher and the runtime agree | pass, [run of 2027-01-01](#the-complete-tree-2027-01-01) | pass, [run of 2027-01-01](#the-complete-tree-2027-01-01) |

U09 to U12 came later than the runs of the matrix. "Pass" means that the complete Zsh
suite, 320 tests with these among them, passed on 2026-12-31: on macOS 27.2 (arm64) with Zsh 5.9.3
and with 5.9, and in a Linux arm64 container (Debian 13, OTP 29) with Zsh 5.9. The cases of the
compatibility suite ran on macOS only.

| Case | Tests | macOS | Linux |
| --- | --- | --- | --- |
| U09 | key: U09_key_press_is_bound, U09_printed_line_reproduces_the_key, U09_sequence_of_two_keys, U09_cancel_changes_nothing, U09_interrupt_signal_restores_the_terminal, U09_unsuitable_keys_are_refused, U09_key_in_several_parts, U09_no_terminal_no_hang, U09_frozen_terminal, U09_unusual_session, U09_paste_is_consumed_to_its_end, U09_paste_with_a_split_marker, U09_unframed_burst_is_dropped, U09_ctrl_c_in_every_form, U09_interrupt_signal_in_a_paste, U09_signal_in_a_split_opening_marker, U09_signals_in_a_row, U09_signal_in_a_split_closing_marker, U09_signal_after_several_keys, U09_ctrl_c_in_a_split_marker, U09_trap_that_returns_in_a_paste, U09_trap_function_that_fails_USR1, U09_trap_function_that_fails_INT, U09_failing_traps_of_all_signals, U09_signal_and_a_long_pause, U09_hangup_restores_the_terminal, U09_traps_of_the_user_stay, U09_paste_with_a_chosen_key · compatibility suite: K02_choose_* | pass | pass |
| U10 | key: U10_replaced_binding_is_named, U10_startup_is_silent, U10_emacs_and_vi, U10_quoted_widget_name_comes_back, U10_keymap_of_the_user_in_use · compatibility suite: K02_choose_* | pass | pass |
| U11 | key: U11_loading_binds_only_the_key | pass | pass |
| U12 | key: U12_expipe_key_set_too_late, U12_status_shows_a_raw_key | pass | pass |

### Further tests beyond the listed cases

All of these passed in the runs on the
[release candidate tree](#release-candidate-tree-2026-12-29), on macOS and Linux, except those
that were added after them: `readme`, `doc_links`, `doc_commands`, `make_tap` and the test of
`make-tap.sh` in `install`, all on 2026-12-30, and the test of `sh/3` in `process_case`, later
on 2026-12-29. Tests that came with the changes after 0.1.0-rc.1, in the rows "CLI lookup and
generated line", "Launcher", "Install" and "Homebrew tap generator", passed in the
[run of 2026-12-31](#the-changes-together-without-those-of-the-line-editor-2026-12-31), on macOS and in one Linux container.
One test of the row "Install", for `local-formula.sh`, needs a git checkout and
ran on macOS only.

| Area | Tests |
| --- | --- |
| README examples | e2e: A14_real_readme_frequencies · cookbook: A14_readme_shows_the_tested_example (the README has the line that the first one runs) · readme: A14_readme_format, A14_readme_format_errors, W_readme_real_examples (every example of the README, typed at the prompt with a warm runtime) |
| Links in the documents | doc_links: every link into the repository, with its `#anchor`, in the Markdown files of the root, `docs/`, `packaging/` and `.github/` |
| Commands in the documents | doc_commands: no block of commands has a comment, and such comments are found in blocks of commands only |
| Cookbook | cookbook: K01_cookbook_format, K02_cookbook_format_errors, W_cookbook_real_examples (every example of [COOKBOOK.md](COOKBOOK.md), typed at the prompt with a warm runtime) |
| History expansion | editor: B11_history_event_expands_to_boundary (raw entries from a history file: `!!`, `!-3`, `^old^new`, Ctrl+O; sentinel byte-identical), B11_history_expansion_without_boundary_like_stock (same files, commands, statuses and history as a shell without the plugin), B11_history_expansion_hist_verify, B11_history_expansion_options (`NO_BANG_HIST`, custom `histchars`), C04_continuation_refusal_names_ctrl_c (`!-2` in continuation lines) |
| Other accept widgets | editor: X_ctrl_o_and_accept_and_hold_guarded, X_accept_and_infer_next_history_guarded |
| Next to other plugins, without their code | editor: X_all_widgets_wrapped_by_a_highlighter, X_line_finish_replaced_by_a_framework, X_hooks_saved_by_two_repairs, X_hook_dispatcher_wrapped, X_paste_magic_keeps_the_key, X_paste_magic_twice_without_finish, X_paste_widget_changed_in_place, X_paste_magic_pattern_style, X_paste_magic_and_first_use_rules, X_paste_magic_without_a_key, X_paste_style_* (10 tests), X_paste_interrupted, X_paste_url_quote_magic, X_paste_widget_replaced_or_wrapped, X_paste_name_kept_by_a_user_widget, X_paste_in_a_paste_hook, X_key_twice_around_an_async_widget |
| A user's `ERR` trap, `ERR_RETURN` and `ERR_EXIT` | editor: X_err_trap_not_run, X_err_function_not_run, X_err_trap_hook_repaired, X_err_return_set, X_err_exit_set |
| Another version of the plugin already loaded | editor: X_new_file_over_old_version, X_new_version_after_unloading_the_old |
| Keymaps | editor: X_vi_keymaps (viins key, Enter in vicmd, recall in vicmd), X_vared_untouched, X_unload_copied_keymaps, X_unload_other_keys, X_unload_key_in_copied_keymap, X_deleted_widget_with_a_key |
| History options and hooks | editor: X_history_options_and_parameters, X_history_inc_append, X_history_share |
| Display after Enter | editor: X_display_after_enter, X_display_with_line_finish_reset_prompt |
| CLI lookup and generated line | editor: X_cli_resolution_and_empty_key, X_cli_resolution_order, X_cli_installed_layout, X_generated_line_bare_word, X_generated_line_shadowed_word, X_global_alias_double_dash, X_status_and_usage, X_status_shows_control_characters, X_status_ends_as_in_rc1 · install.zsh: X_install_* |
| Robust loading | editor: X_user_aliases_do_not_break_loading, X_user_options_each_do_not_break_loading, X_user_options_all_do_not_break_loading, X_rc_quotes_in_producer |
| CLI arguments and streams | cli: --help, --version, unknown options, `--`, `'\|>'` as an equivalent of `--`, blanks around the expression, --help names the plugin's form, a plain expression without `--`, warnings to stderr, IO.puts once; process: `'\|>' EXPRESSION` evaluates padded expressions, `--` ends options, --help/--version work with stdin closed and never read stdin, warnings to stderr, IO.puts once, multi-megabyte output flushed (2 tests), closed downstream pipe (exactly 141, empty stderr), a closed or read-only stdout exits 1 with a message, stdout not double-encoded |
| Evaluation semantics | eval: semantics of input \|> SUFFIX (5 tests), warnings (1 test) |
| Helpers, input, rendering | helpers: 6 further tests of lines/1, json/1 and to_json/1; input: 6 further tests of validate/1, read/1 and format_error/1; render: 6 further tests (trailing newline, empty string, other terms, non-UTF-8 binaries, no truncation, width 80) |
| Installation and upgrade as documented | upgrade: the documented upgrade of a release checkout, of a development checkout; each starts with the documented installation |
| Version | version: mix.exs, the application file and the CLI have the same version, the documents of a release name its version |
| Shell of the make targets | makefile: `EXPIPE_ZSH`, `EXPIPE_TEST_ZSH` and `ZSH` for the targets that run a Zsh (5 tests, and one for each Zsh installed in a usual place); `make ci` and `make ci-docs` fail if the native client was not built |
| Choice of the CI checks | ci: the checks for a list of paths (45 tests) and for two commits (7 tests); the tests that read a document (4 tests) |
| Test harness | runner: runner_second_session_waits_for_its_own_shell |
| Lifecycle log | runtime_endpoint: simultaneous starts keep every line, the log starts again once it is large, a log that is not a regular file is replaced (4 tests) |
| Bounded diagnostics | cli: bounded diagnostics (5 tests); process: bounded diagnostics for errors over a large input |
| Log output | process: log output and crash reports of processes the expression starts go to stderr, crash reports over a large input are short single lines without stacktraces, Logger.warning in an expression reaches stderr, never stdout, the number of log lines per run is capped; runtime_parity: a crash report still on its way to the log is not lost, a crash report is there as soon as the process has ended; log: all 7 tests |
| Launcher | process: no implicit code from the current directory, runs in the caller's directory with its PWD, a PATH that is not UTF-8 reaches child processes unchanged, a deleted working directory: the expression runs in /, missing compiled code exits 127, missing elixir exits 127, installed and checkout layouts through a chain of symlinks, one leading --one-shot is dropped by the client or the launcher |
| Modules after a call | runtime_unload: a module that is just being loaded from disk stays; the next call finds no module from a file that is gone (except of the installation), that was compiled into a directory which is removed again, that took the place of another one, or that it would report as redefined; modules are compared by name, whatever their number (7 exchanges in one test) |
| Test helpers | process_case: the paths of the helpers do not depend on the working directory, `sh/3` gives a start of the runtime more time, and a test can change it; runtime_client: wait/2 counts the time that the function takes, returns the first truthy value, and asks at least once |
| Install | install: install, run from elsewhere and through a symlink, uninstall; DESTDIR stages exactly the expected files; uninstall leaves unrelated files alone; upgrade over v0.1; without and with a C compiler; Homebrew layout: runs through the links, also after an upgrade; ELIXIR_PATH, also: one-shot and warm calls see the caller's PATH; with and without ELIXIR_PATH, one-shot and warm calls see the caller's environment; a prefix that is not absolute; a prefix without write permission, also with DESTDIR and ELIXIR_PATH; directories that are there keep their mode; the closing message; quiet recipes and a quote in the prefix; nothing to remove; uninstall without an installation, twice, of a partial installation, and one that fails (4 tests), each with PREFIX and DESTDIR; without Elixir; an old checkout with a tracked bin/expipe; damaged and moved installations, for every module; an Elixir without JSON, one-shot and warm; the Homebrew template and `local-formula.sh` (2 tests) |
| Homebrew tap generator | make_tap: targets with files of others, symbolic links, bad arguments, the source checkout, a new and an existing release tap, a failure half-way, a local test tap, the published tap of 0.1.0-rc.1, the workflow files, the usage text, a repository that is not new, two runs at the same time, the locale, the modes of the files, signals and read-only directories · install: make-tap.sh release: the complete tap, only for an https address; install-test.sh of the tap: the typed lines with the installed plugin (needs `python3`, so it ran on macOS only) |
| Native client | client: arguments, environment, streams and statuses of a warm call; several MiB in both directions; slow and unread producers; closed descriptors, too large requests; a runtime that closes, answers nonsense or not at all; descriptors of the started VM; lock and start timeout; `--runtime` status, start and stop |
| Runtime, protocol and lifecycle | runtime: malformed, partial and oversized first frames; the slot is free as soon as X was read; SIGTERM; files of a newer VM are left alone; a VM whose socket file disappeared ends; private directory and socket; no distribution; recycling after requests, memory, atoms and leaked processes or ports; leaks with unchanged counts (8 tests): processes and ports left in place of ended ones, a restarted process, connections that open and close, ended processes of the VM, ordinary requests, after a cancelled request |
| Runtime, context and privacy | client_runtime: one-shot and warm calls see the caller's environment, call by call; variables with the names that the launchers use reach the expression; OLDPWD; a working directory whose name ends in a line feed; an exported SHELLOPTS, also with allexport; runtime_context: directory, environment, protected names, invalid UTF-8, modules, no code from the request's directory; runtime: nothing of a request is written, a crash leaves no dump, no log without EXPIPE_KEEP_LOG |

## Release evidence

### Clean-session smoke test

`make smoke` (`scripts/smoke.zsh`) installs expipe into a temporary prefix,
starts `zsh -f -i` in a pseudo-terminal with a temporary HOME and no startup
files, types the session below and renders the terminal output (escape
sequences applied, temporary directory shown as `$SMOKE`, the `elixir`
directory as `<elixir-dir>`). The first expipe line was typed as
`printf 'web\ndb\nweb\n'`, §, `lines() |> Enum.frequencies()`; after Enter the
terminal shows the generated command. The second was recalled with Up and
extended; `r printf` then replays it. At the end the script
checks that one resident runtime served all five calls and that it is gone
after `exit`. The transcript below is from macOS with the native client; the
user id and the process ids are shown as `UID` and `PID`. In the Linux container
with OTP 29 the transcript of the release candidate, which had no lines `display:` and
`cli version:`, was identical except for the first line
(`# zsh 5.9, Linux aarch64, locale C.UTF-8`) and these numbers.

```text
# zsh 5.9.3, Darwin arm64, locale C.UTF-8
# install: make install PREFIX=$SMOKE/prefix
# session: env -i PS1='demo%% ' SMOKE=$SMOKE XDG_RUNTIME_DIR=$RUN HOME=$SMOKE/home PATH=$SMOKE/prefix/bin:<elixir>:/usr/bin:/bin zsh -f -i
demo% source $SMOKE/prefix/share/expipe/expipe.plugin.zsh
demo% expipe-zsh status
key: §
cli: $SMOKE/prefix/bin/expipe
elixir: <elixir-dir>/elixir
accept-line: user:_expipe_accept
display: command
cli version: 0.1.0-rc.2.dev
session: $RUN/expipe-UID/PID-88c5c783.sock
runtime: not running
demo% printf 'web\ndb\nweb\n' | expipe '|>' 'lines() |> Enum.frequencies()'
%{"db" => 1, "web" => 2}
demo% printf 'web\ndb\nweb\n' | expipe '|>' 'lines() |> Enum.frequencies() |> map_size()'
2
demo% fc -ln -2
printf 'web\ndb\nweb\n' | expipe '|>' 'lines() |> Enum.frequencies()'
printf 'web\ndb\nweb\n' | expipe '|>' 'lines() |> Enum.frequencies() |> map_size()'
demo% r printf
printf 'web\ndb\nweb\n' | expipe '|>' 'lines() |> Enum.frequencies() |> map_size()'
2
demo% ls -A
demo% false | expipe '|>' 'String.length()'
0
demo% print -r -- $pipestatus
1 0
demo% printf '{"a":1}' | expipe '|>' 'json() |> Map.keys()'
["a"]
demo% expipe-zsh status | tail -n 2
session: $RUN/expipe-UID/PID-88c5c783.sock
runtime: running, process PID, 5 calls
demo% exit
# screen while the refused line was still in the editor (last 2 lines):
demo% printf x && printf y |> String.upcase()
expipe: lists, jobs, heredocs and compound commands are not supported before |>; use: ... | expipe '...'
# line recalled with Up:
demo% printf 'web\ndb\nweb\n' |> lines() |> Enum.frequencies()
# after exit: the resident runtime has stopped
# smoke: all checks passed
```

`fc -ln -2` shows that history holds the commands that ran. The recalled line
shows the first of them as Up displayed it. `ls -A` prints nothing:
the replay created no file.

### Limitations checked by hand

Run on macOS (Homebrew Zsh 5.9.3) on 2026-12-28 with the session helpers of
`test/zsh/lib.zsh`: a real interactive `zsh -d -i` in a pseudo-terminal,
temporary HOME, HISTFILE and working directory, spy CLI, and a file
`String.upcase` with the content `precious`.

A raw entry, `printf abc |> String.upcase`, was written to the history file
before the session started:

| Action | CLI calls | `String.upcase` afterwards |
| --- | --- | --- |
| `r`, `fc -s`, `fc -e -`, `fc -e true` (one session each) with the plugin loaded | none | `abc`: overwritten |
| Up, Enter in a shell without the plugin | none | `abc`: overwritten |
| Up, Enter with the plugin loaded, then `r` | 2 | `precious` |
| `!printf`, Enter, Enter with the plugin loaded | none after the first Enter, 1 after the second | `precious` |
| `!!` and Esc a (`accept-and-hold`) with the plugin loaded | none, expanded in the buffer | `precious` |

Lines typed in a session with the plugin loaded:

| Case | Observed |
| --- | --- |
| `Ctrl+R`, search text `printf a` | The stored command is shown during the search, the typed line after the match is accepted |
| Prefix search (`history-beginning-search-backward`) for `printf abc \|>` | No match; `printf abc \|` matches |
| `zle -N zle-line-pre-redraw` with another function after loading | Up shows the stored command; running it calls the CLI |
| `expipe-zsh unload` | The dispatcher widgets `zle-history-line-set`, `zle-isearch-update`, `zle-line-finish` and `zle-line-pre-redraw` remain, with no expipe hook in them; `_expipe_paste` remains if `bracketed-paste-magic` is defined |
| Global alias named `'\|>'`, with the quotes | Expanded in the generated command |
| A widget that calls `zle .accept-line` directly, at the primary prompt | `printf abc \|> String.upcase` calls the CLI; `true && printf abc \|> String.upcase` is not run and is back in the editor at the next prompt |
| The same widget on the continuation line after `true &&` | Both lines overwrite the file with `abc` |
| The same widget at the primary prompt with `SH_GLOB` set at load time | Both lines overwrite the file |
| The same widget, `zle -N zle-line-finish` with another function after loading | `true && printf abc \|> String.upcase` overwrites the file |
| `eval 'printf abc \|> String.upcase'`; an alias with that text | The file is overwritten, as in stock Zsh |
| `echo abc \\|> String.upcase` (escaped bar) | The file receives `abc \|`, as in stock Zsh |
| `x \|> y` as a line of a heredoc body at the continuation prompt | Refused with the continuation message |

### Comparison of the scanner with stock Zsh

During development, a throwaway program generated about 520,000 command
lines with nested markers and ran those that the final scanner passed as data
in stock Zsh, on macOS with Zsh 5.9 and 5.9.3 and with `INTERACTIVE_COMMENTS`
on and off. It found no line in which Zsh executed a marker that the scanner
had called data. Lexer options such as `SH_GLOB` and `CSH_JUNKIE_QUOTES` were
not part of it, it did not run on Linux, and it is random testing, not a
proof. The program is not in the repository and the run was not repeated for
the platform table above; cases it found earlier are rows of
SCAN_boundary_table.

### Install and documentation examples

- Until 2026-12-29, `make install` and `make uninstall` were verified only with
  temporary prefixes: by the install tests (a prefix path with a space, a `DESTDIR`
  staging tree) and by `make smoke`.
- On 2026-12-30 the commands under "Install" and "An Elixir from a version manager" in
  [INSTALL.md](INSTALL.md#install), and those of a removal, ran from a new clone in a
  Debian 13 container (arm64), as an ordinary user and with the Elixir package of Debian.
  A local clone stood in for the one on GitHub.
- Not tested: a clone from GitHub, and an installation into `/usr/local`.
- Every CLI command in the sections CLI, Examples and Failure semantics of
  [USAGE.md](USAGE.md), at that time part of the README, and the CLI form of
  `printf '["web","db"]' |> JSON.decode!() |> Enum.map(&String.upcase/1) |> Enum.join(",")`,
  was run on macOS (Elixir 1.20.5 / OTP 29) with the synthetic files shown
  there; the outputs, messages and statuses matched the text, including the
  crash-report line `expipe: [error] Task #PID<0.100.0> started from
  #PID<0.99.0> terminating: ** (ArgumentError) ...`. The `kubectl`, `tail`
  and `curl` producers are illustrations and were not run. On 2026-12-28 the
  commands whose output is shown in the CLI and Examples sections and in the
  first block of Failure semantics (12 commands), and the `JSON.decode!()`
  line in the form `expipe '|>' ...`, were run again with the same results. After
  the resident runtime was added, the 12 commands were run once more, one-shot
  and warm, with the results shown there.
- The transcript under
  ["Try it in a clean session"](INSTALL.md#try-it-in-a-clean-session) was recorded on
  macOS on 2026-12-28: `zsh -f -i` started in the checkout in a
  pseudo-terminal, with a temporary HOME and a `PATH` without `expipe`, typing
  `source ./expipe.plugin.zsh`, `expipe-zsh status`, the § workflow and an
  Up recall; the checkout path is shown as `/path/to/expipe`. It was recorded
  again with the resident runtime.

### Shells that end without the exit hook

`scripts/hangup-loop.zsh` starts interactive shells, makes a warm call in each, sends
each 2 or 3 signals with random gaps, and looks for the VM, the socket and the lock
file for the check interval plus 3 seconds. Run on 2026-12-28 on macOS 27.2 arm64
(Apple M1 Pro, Zsh 5.9.3, OTP 29) with `EXPIPE_SESSION_CHECK=1`; other programs kept
the machine busy.

| Runtime | Signal | Busy loops | Shells | Stopped by the hook | Stopped by the watch | Left behind |
| --- | --- | --- | --- | --- | --- | --- |
| before the watch | SIGHUP | 0 | 349 | 349 | – | 0 |
| before the watch | SIGHUP | 8 or 12 | 211 | 211 | – | 0 |
| before the watch | SIGKILL | 0 | 20 | 0 | – | 20 |
| with the watch | SIGHUP | 0 | 200 | 200 | 0 | 0 |
| with the watch | SIGHUP | 4 | 200 | 200 | 0 | 0 |
| with the watch | SIGKILL | 0 | 200 | 0 | 200 | 0 |

The rare failure with SIGHUP, seen before in 2 of 150 runs under load in a Linux
container, did not occur on this machine, so these runs do not show it fixed. SIGKILL
shows the same state, a shell gone without its hook, every time. In the series
before the watch, 7 further shells were not counted: their first call did not
return within 10 seconds while the machine was overloaded. The loop was not run on
Linux with this code.

The commands, in this order: the build, 200 shells that get SIGHUP, the same with 4 busy
loops, and shells that run no hook because they get SIGKILL:

```sh
make build
zsh scripts/hangup-loop.zsh
zsh scripts/hangup-loop.zsh --load 4
zsh scripts/hangup-loop.zsh --signal KILL
```

### The first start of Powerlevel10k

The test `K01 real core p10k` failed twice on GitHub's Ubuntu runners because the first prompt
did not come within 10 seconds: on 2026-12-29 in [both load
orders](#release-candidate-tree-2026-12-29), and on 2026-12-30 in the first
[public check](https://github.com/patsch1/expipe/actions/runs/52807858396). What the logs and
later measurements show:

- **It happens once per machine.** The first test with Powerlevel10k took 14.5 seconds in the
  [complete matrix](https://github.com/patsch1/expipe/actions/runs/52807904708) on Ubuntu, and
  the next one, which differs only in the load order, 8.1. On macOS they took 8.3 and 8.2.
  Every test has a new home directory and a new copy of Powerlevel10k, so its own caches
  cannot make the difference.
- **It is in the first prompt hook.** In the failed test the screen had only the mark `%` that
  Zsh prints before it runs these hooks: `.zshrc` was done. There Powerlevel10k initializes
  itself. A Powerlevel10k that is made to hang at this place leaves the same screen.
- **Load alone does not explain it.** Seconds from the start of the shell to the first prompt,
  on macOS 27.2 arm64 (Apple M1 Pro, Zsh 5.9.3) on 2026-12-30, 10 starts each, alone and with
  16 busy loops on 10 cores. The second start uses the files that the first one wrote:

  | | first start, median | maximum | second start, median | maximum |
  | --- | ---: | ---: | ---: | ---: |
  | p10k | 0.35 | 0.74 | 0.17 | 0.22 |
  | p10k, busy | 0.45 | 0.48 | 0.21 | 0.25 |
  | p10k_full | 0.72 | 0.81 | 0.24 | 0.30 |
  | p10k_full, busy | 0.96 | 1.05 | 0.34 | 0.39 |

- **Neither do files that are read for the first time.** In a Linux container (Debian 13
  aarch64, Zsh 5.9, 3 cores), on 2026-12-31, the file cache was emptied and then several
  frameworks were started, twice. The first start of Powerlevel10k read 2 MB from the disk in
  48 reads and took 0.5 seconds, with a trace switched on; later ones took 0.4. Oh My Zsh,
  whose first start is not slow on the runners, read 10 MB in 1,100 reads.

What exactly takes the time on such a runner is not known: the long start has not been
reproduced elsewhere. In the trace, that hook also started `uname`, `nproc` and `git`, and a
background process of Powerlevel10k; whether one of them waits for something on the runner was
not tested. So the suite gives the first start of Oh My Zsh and Powerlevel10k in a
test 30 seconds. This is a decision and not a measurement: the longest start that is known to
have ended took less than 10 seconds, and how long the failed ones would have taken is not
known. All other waits still have 10 seconds, also for the second start and for every key
after the first prompt. Nothing is repeated, and there is no warm-up before the tests, which
would hide the first start. If it happens again, the message names the phase and the
processes ([R03](#r--test-runner)), and every run prints its slowest start.

**If every start hangs**, the CI job still ends before its own time limit. When a first start
has reached its limit, the later tests with the same configuration and load order are not
started. They fail, and name the test that waited. Other configurations run, so a hang in one
framework hides nothing about the others. A start that hangs costs about 32 seconds in the
twelve combinations with Oh My Zsh or Powerlevel10k, and 12 in the other seventeen:

| Run | Every start hangs | Without this rule | Before it in the job | Limit of the job |
| --- | ---: | ---: | ---: | ---: |
| quick, 49 tests | 8.3 min, measured | about 21 min, calculated | about 10.5 min | then 30 min, now 45 |
| complete, 224 tests | about 12 min, calculated | about 80 min, calculated | about 1 min | then 45 min, now 75 |

The quick run was measured on 2026-12-31 on macOS 27.2 arm64, with a plugin that never returns
in the place of expipe: 49 tests failed, none passed. The time before it is that of the public
check on 2026-12-30. If only the frameworks hang and all other tests take their usual time, the
complete run needs at most the 18 minutes of the public run and 6.5 more. Neither case has been
run on a GitHub runner.

These numbers are of the suite before the cases K03 to K06 and the tests of the display, the search and
the choice of a key. It now has 517 tests, 65 of them in the quick run, and more configurations. The
quick run takes about two minutes longer on the same Mac, and so does one in which every start hangs, by
calculation; with about 16 minutes before it, the job would still end inside its limit. A complete
run took 44 minutes there. A runner of GitHub needed about nine tenths of the Mac's time for the earlier quick
run, so a complete run can be expected to take about 40 minutes. That was close to the limit of its job, which
is now 75 minutes and also leaves time for frameworks that hang. On 2027-01-01 the job took 39 and 43 minutes on
GitHub's Ubuntu runner ([details](#the-complete-tree-2027-01-01)); its slowest start of a shell was 5.5 and 6.9
seconds, both with Powerlevel10k.

### Supported keymaps

| Keymap | § key | Enter | Up recall | Tested by |
| --- | --- | --- | --- | --- |
| `emacs` | yes | yes | yes | B01, B07, most editor tests |
| `viins` | yes | yes | not tested separately | X_vi_keymaps |
| `vicmd` | not bound | yes | yes (`k`) | X_vi_keymaps |

Other keymaps are not bound. `vared` is unaffected (X_vared_untouched).

### Known limitations

The limitations that a user can meet are described in
[TROUBLESHOOTING.md](TROUBLESHOOTING.md#known-limitations), the exact rules in
[SPEC.md](SPEC.md). These points concern only what the evidence on this page covers:

- Third-party frameworks, prompts and plugins: only the versions and combinations in
  [COMPATIBILITY.md](COMPATIBILITY.md) are tested.
- Installation: see [above](#install-and-documentation-examples) for what was run and what
  was not.
- Linux on x86_64 is covered by the GitHub Actions workflow only. Not run: Intel Macs.

### Benchmark

`make bench-interactive` (`scripts/bench-interactive.sh`, driver
`bench/ptybench.c`) measures what a user waits for: the time after Enter in a
real interactive Zsh.

**Method.**

- Every variant gets a new `zsh -d -i` in a pseudo-terminal, with a temporary
  HOME and no history file. The driver types the line without Enter, waits until
  its echo is complete and the terminal is quiet, reads the monotonic clock and
  sends Enter. In the timed window it only waits for data and reads the clock
  after each read.
- *first* is the time to the first byte of the command's result, *prompt* the
  time to the complete next prompt. Echo and redrawn line are not taken for the
  result.
- The output and the exit status of every call must be exactly as expected; a
  wrong one ends the run without a report. A slow call is never an error.
- In the warm variants the script checks after each case that the VM is still
  the same process and has counted every call, so a silent one-shot fallback
  fails the run. In *first use* every call must have started a new VM.
- `--selftest` checks the measurement itself: commands with a known delay before
  or after the result, a result that also occurs in the typed or rewritten line,
  and wrong output, wrong status, a missing prompt and a dead shell, which must be
  rejected. All ten checks passed on 2026-12-28 on the Mac below.
- 10 untimed calls (*first use*: 1), then 100 timed ones (*first use*: 20). The
  median is the middle of the sorted times, p95 the nearest rank.

| Case | Line |
| --- | --- |
| ordinary | `printf 'abc\n' \| tr a-z A-Z` |
| empty | `printf '' \|> lines()` |
| upcase | `printf 'abc\n' \|> String.upcase()` |
| a11 | the A11 line on `pods.json` |
| direct | `printf 'abc\n' \| expipe '\|>' 'String.upcase()'`, plugin not loaded, warm |

**Machine.** Apple M1 Pro, 10 CPUs, macOS 27.2, Zsh 5.9.3, Elixir 1.20.5 / OTP
29, prod build, client built by Apple clang 21 with `-O2`, 2026-12-28. The
machine was not idle in any run (load average 5 to 8, background services).
"Before" is the last state without a resident runtime; "–" means that the variant does
not exist there. "Final" and the other figures up to and including the Linux run were
measured on the first complete state with one, of the same morning; for later changes see
[below](#cost-of-the-later-changes-2026-12-28).

**Enter to next prompt**, median / p95 in milliseconds:

| Variant | Case | Before, run 1 | Before, run 2 | Final, run 1 | Final, run 2 |
| --- | --- | --- | --- | --- | --- |
| plugin not loaded | ordinary | 11.80 / 15.87 | 11.86 / 15.11 | 11.78 / 18.47 | 11.90 / 22.12 |
| plugin loaded | ordinary | 13.11 / 16.08 | 13.38 / 17.18 | 12.70 / 18.14 | 13.16 / 22.43 |
| one-shot | empty | 225.84 / 245.72 | 225.35 / 239.39 | 226.95 / 243.37 | 228.14 / 247.67 |
| one-shot | upcase | 225.88 / 243.44 | 225.84 / 238.74 | 226.96 / 239.02 | 227.90 / 246.67 |
| one-shot | a11 | 235.95 / 260.62 | 229.14 / 245.64 | 231.84 / 250.44 | 231.56 / 241.52 |
| first use, without § | upcase | – | – | 255.53 / 268.46 | 257.42 / 315.16 |
| warm | empty | – | – | 16.68 / 19.44 | 15.48 / 21.37 |
| warm | upcase | – | – | 14.58 / 20.15 | 14.07 / 20.23 |
| warm | a11 | – | – | 8.97 / 11.70 | 8.84 / 13.13 |
| generated line typed directly | direct | – | – | 15.96 / 22.19 | 15.94 / 21.29 |

**Enter to first result**, median / p95 in milliseconds:

| Variant | Case | Before, run 1 | Before, run 2 | Final, run 1 | Final, run 2 |
| --- | --- | --- | --- | --- | --- |
| plugin not loaded | ordinary | 11.12 / 15.44 | 11.15 / 14.30 | 11.14 / 17.69 | 11.29 / 21.48 |
| plugin loaded | ordinary | 12.48 / 15.45 | 12.71 / 16.56 | 12.14 / 17.64 | 12.49 / 21.73 |
| one-shot | empty | 222.73 / 237.12 | 221.82 / 235.35 | 222.74 / 237.02 | 224.18 / 244.40 |
| one-shot | upcase | 222.40 / 239.11 | 222.16 / 234.64 | 223.81 / 235.67 | 224.73 / 242.78 |
| one-shot | a11 | 231.91 / 257.84 | 225.80 / 241.83 | 228.34 / 244.20 | 228.19 / 236.62 |
| first use, without § | upcase | – | – | 254.43 / 267.35 | 256.14 / 314.05 |
| warm | empty | – | – | 15.21 / 17.94 | 14.03 / 19.51 |
| warm | upcase | – | – | 13.07 / 18.55 | 12.59 / 18.34 |
| warm | a11 | – | – | 7.93 / 10.13 | 7.82 / 11.78 |
| generated line typed directly | direct | – | – | 14.43 / 20.77 | 14.36 / 19.56 |

**Against the proposed target** (set before the resident runtime was built: median at most
10 ms and p95 at most 25 ms from Enter to the next prompt, small warm cases, on the
reference Mac):

| Warm case | Median, run 1 / run 2 | Target 10 ms | p95, run 1 / run 2 | Target 25 ms |
| --- | --- | --- | --- | --- |
| empty | 16.68 / 15.48 | missed by 5.5 to 6.7 ms | 19.44 / 21.37 | met |
| upcase | 14.58 / 14.07 | missed by 4.1 to 4.6 ms | 20.15 / 20.23 | met |
| a11 | 8.97 / 8.84 | met | 11.70 / 13.13 | met |

Warm calls are 14 to 26 times faster than one-shot calls of the same run. Warm
`upcase` takes 2.2 to 2.8 ms longer than the ordinary command without the plugin
and 0.9 to 1.9 ms longer than the ordinary command with it.

**What takes the time.** Starting a process from an interactive shell, not the
runtime:

- The runtime answers a small request in about 0.5 ms, connection included
  (medians of 200 requests with the Elixir test client: `lines()` 466 to 502 µs,
  `String.upcase()` 482 to 553 µs, A11 545 to 609 µs).
- In a tight loop in a non-interactive shell,
  `printf 'abc\n' | expipe '|>' 'String.upcase()'` takes 4.45 ms per warm call.
  `/usr/bin/true` alone takes 1.7 ms, the client without a socket 2.5 ms.
- In the interactive shell a builtin (`print ok`) takes 0.7 ms to the prompt, a
  subshell (`(print ok)`) about 4.4 ms, and an ordinary pipeline with one external
  command 9.5 to 11.9 ms. That includes job control, handing over the terminal
  and a processor that went idle between two keystrokes.
- On the Mac, typing the generated line directly is not faster than the ` |> `
  line, so the rewrite on Enter is not the bottleneck. On an ordinary command the
  plugin adds 0.9 to 1.3 ms.

Not isolated: why a11, which does more work, is faster than the two short lines.
The producer is not the reason. In a side measurement with the plugin and a warm
runtime `cat abc.txt |> String.upcase()` took 15.87 ms (p95 20.75) and
`printf 'abc\n' |> String.upcase()` 15.10 ms (p95 19.81). Likely, but not
established, is the state of the processor: the long line keeps the shell busy
with its echo until just before Enter.

To close the gap, a warm call would have to start no process at all, with a
client inside the shell. That is not implemented; see
[DESIGN.md](DESIGN.md#open-ends).

**Other figures of the same day and machine.** The runtime launcher returns after
about 60 ms, and the socket answers 210 to 250 ms after the start. A request
right after that takes about 30 ms, because it waits for the warm-up. A first
call without § costs about 30 ms more than a one-shot call. Passing 48 MiB to
`byte_size()` took 0.15 to 0.25 s warm. With the atom limit set 500 above the
level of a warmed VM, the VM was replaced after 251 different expressions.

**Linux, one run.** In a *virtualized guest on the same Mac* (container, Debian 13
aarch64, 5 CPUs, Zsh 5.9, Elixir 1.20.4 / OTP 29, gcc 14.2.0 `-O2`), so not
comparable with Linux on real hardware. It was taken before the last change to
the plugin, which affects only the exit hook, not Enter. Median / p95 in
milliseconds:

| Variant | Case | Enter to first result | Enter to next prompt |
| --- | --- | --- | --- |
| plugin not loaded | ordinary | 5.80 / 14.24 | 6.19 / 14.65 |
| plugin loaded | ordinary | 7.38 / 16.27 | 7.99 / 17.97 |
| one-shot | empty | 181.15 / 192.86 | 185.04 / 197.97 |
| one-shot | upcase | 180.01 / 187.48 | 183.69 / 191.58 |
| one-shot | a11 | 183.30 / 193.57 | 187.02 / 197.92 |
| first use, without § | upcase | 221.84 / 232.99 | 222.59 / 233.80 |
| warm | empty | 11.52 / 20.65 | 13.89 / 23.18 |
| warm | upcase | 12.21 / 19.09 | 14.36 / 26.87 |
| warm | a11 | 10.96 / 22.05 | 13.04 / 23.67 |
| generated line typed directly | direct | 9.26 / 19.46 | 11.93 / 21.70 |

There the generated line typed directly was 2.4 ms faster than the ` |> ` line,
unlike on the Mac. The reason was not examined.

#### Cost of the later changes (2026-12-28)

After the figures above, the client began to read input only when the runtime asks
for it, the runtime to identify leaked processes and ports, and both modes to wait
for outstanding log events. Two measurements on macOS compare the builds.

**Paired, client process only.** Native client and a warm runtime of each build,
`byte_size()` with empty input and with 1 KiB, wall time of the client process.
The calls alternate between the builds, so that drift affects all alike; 3 rounds
of 1,500 calls per build and case. Medians; every row includes the changes of the
rows above it:

| Build | Median |
| --- | --- |
| before the changes | 2.52 to 2.53 ms |
| the same, second copy as noise control | 0.01 to 0.02 ms lower |
| request for input (protocol version 2) | +0.025 to +0.043 ms |
| leak check by identity | +0.021 to +0.037 ms |
| complete log flush | +0.123 to +0.150 ms |
| all changes | +0.125 to +0.138 ms |

The client process of a warm call takes about 5 % longer than before; p95 moved
by +0.1 to +0.2 ms. About 0.10 ms of this is the log flush, one message through
the emulator's own queue (52 µs in isolation). The leak check has no measurable
cost of its own.

**Interactive.** `make bench-interactive`, run alternately on a build from before these
changes and on one with all of them, three runs each within the same half hour. Unlike the
paired baseline, the "before" build also lacks a change to history recall in the plugin,
which does not run on Enter; 100 calls per row (*first use*: 20). Enter to next prompt in
milliseconds, run 1 / run 2 / run 3:

| Variant | Case | Median, before | Median, after | p95, before | p95, after |
| --- | --- | --- | --- | --- | --- |
| plugin not loaded | ordinary | 10.98 / 11.66 / 10.96 | 11.78 / 11.86 / 10.64 | 15.54 / 13.34 / 16.78 | 16.99 / 15.01 / 14.06 |
| plugin loaded | ordinary | 12.88 / 12.69 / 13.06 | 12.57 / 12.98 / 11.29 | 16.37 / 16.21 / 16.48 | 19.12 / 15.25 / 14.04 |
| one-shot | empty | 226.98 / 226.61 / 226.40 | 226.69 / 229.64 / 225.76 | 238.87 / 238.24 / 236.00 | 241.49 / 243.69 / 234.58 |
| one-shot | upcase | 229.72 / 228.78 / 228.31 | 230.32 / 228.88 / 225.61 | 254.22 / 254.78 / 265.72 | 258.02 / 238.25 / 240.38 |
| one-shot | a11 | 230.88 / 231.63 / 231.29 | 231.38 / 231.47 / 227.62 | 242.77 / 243.97 / 249.76 | 241.66 / 253.72 / 237.26 |
| first use, without § | upcase | 267.24 / 258.91 / 255.67 | 259.11 / 255.50 / 251.43 | 290.27 / 267.45 / 306.15 | 267.67 / 270.13 / 260.63 |
| warm | empty | 16.88 / 16.65 / 14.39 | 16.98 / 9.66 / 14.81 | 20.04 / 19.84 / 17.79 | 20.62 / 13.62 / 19.09 |
| warm | upcase | 15.56 / 15.43 / 13.00 | 14.54 / 15.36 / 12.82 | 20.88 / 19.02 / 17.53 | 18.11 / 19.02 / 16.92 |
| warm | a11 | 9.34 / 9.10 / 8.10 | 8.96 / 9.18 / 8.04 | 17.37 / 11.20 / 9.72 | 11.41 / 10.86 / 9.52 |
| generated line typed directly | direct | 8.78 / 15.50 / 13.25 | 15.93 / 16.07 / 14.02 | 15.07 / 18.26 / 15.83 | 19.71 / 20.92 / 17.52 |

Runs of one build differ by more than the builds differ from each other: typed
directly, the generated line took 8.78 ms in one run and 15.50 ms in another on the
same build. This benchmark therefore does not resolve the cost of these changes;
the paired measurement does. No improvement is claimed.

**Ending with blocked files (W19), paired as above.** The same Mac, busy (load average 37 to
88). `byte_size()` with 1 KiB, client process, 3 rounds of 1,500 calls per build,
alternating; the base is the tree of that afternoon without the change. Difference of the
medians to the base in the three rounds: -0.062, +0.007 and -0.013 ms with the change,
-0.036, -0.001 and -0.017 ms for a second copy of the base. From `expipe --runtime start` to
the answering socket, median of 25 starts each: 252.7 ms with the change, 253.4 and 252.4 ms
for the two copies of the base. No difference beyond the noise.

#### Cost of the look at the code on disk (W20, 2026-12-28)

Paired as above, on macOS with the same machine: the builds without W20 (before) and with it
side by side, the first one twice as noise control, `byte_size()` with empty input and with
1 KiB. 1,200 to 2,000 calls per build and case, 30 first calls. The machine was busy (load
average 15 to 48 on 10 cores), so all times are higher than in the tables above; only the
differences count. Medians:

| Case | Before | Second copy | W20 |
| --- | --- | --- | --- |
| warm call, client process | 4.86 to 4.99 ms | -0.03 to +0.02 ms | +0.03 to +0.05 ms |
| first call, including the start of the VM | 290.9 ms | -3.2 ms | +7.3 ms |

A warm call takes about 1 % longer, little more than the noise. The first call takes
about 3 % longer, because the warm-up also exercises crash reports. The VM reported
about 1 MB more memory. Not measured on Linux, and not with the interactive benchmark,
which does not resolve such differences.

#### Cost of the stop during a start (W21, 2026-12-29)

macOS, the same machine, busy (load average 20 to 44): the builds without W21 (before)
and with it in random order, the first one twice as noise control, 18 rounds. Medians:

| Case | Before | Second copy | W21 |
| --- | --- | --- | --- |
| `expipe-zsh unload`, no runtime | 2.60 ms | 2.59 ms | 2.52 ms |
| `expipe-zsh unload`, runtime starting | 4.52 ms | 4.58 ms | 4.50 ms |
| `expipe-zsh unload`, runtime running | 5.61 ms | 5.66 ms | 5.58 ms |
| `expipe --runtime start` until the socket answers | 234.5 ms | 237.1 ms | 234.5 ms |
| first call, including the start of the VM | 271.7 ms | 270.0 ms | 276.5 ms |
| warm call, client process, 1 KiB, 1,080 calls | 4.44 ms | 4.39 ms | 4.49 ms |

No clear difference. Only the first call is outside the range of the two copies, by 5 ms
in 18 samples, while the start alone shows nothing. Not measured on Linux. A later change
made `expipe-zsh unload` slower: without a runtime it now takes about 4 ms, see
[below](#cost-of-the-release-candidate-2026-12-29).

#### Cost of the build id (W24, 2026-12-31)

Paired, client process only: two copies of the build without the build id ("before") and two of
the one with it ("after"), all in directories with paths of the same length, each with a warm
runtime, called in turn in changing order; `String.length()` with empty input, 3 rounds of
1,500 calls per copy. macOS 27.2, Apple M1 Pro, Elixir 1.20.5 / OTP 29, load average about 7.

| Copy | Median (3 rounds) | p95 (3 rounds) |
| --- | --- | --- |
| before, first | 3.179, 3.317, 3.371 ms | 4.251, 4.425, 4.134 ms |
| before, second | 3.169, 3.318, 3.377 ms | 4.439, 4.557, 4.132 ms |
| after, first | 3.196, 3.321, 3.404 ms | 4.368, 4.402, 4.155 ms |
| after, second | 3.212, 3.343, 3.408 ms | 4.221, 4.360, 4.151 ms |

The median of the paired differences, after minus before with the mean of both copies, is
+0.025 ms, about 0.8 % of a warm call. For single pairs of copies and rounds it is +0.006 to
+0.049 ms; two copies of the same build differ by -0.009 to +0.022 ms. The cost is therefore
small but not zero, and p95 shows none. Not measured on Linux.

#### Cost of the release candidate (2026-12-29)

The release candidate tree of that morning, still without the cleanup deadlines ("after"),
against the tree with the ten changes of 2026-12-28 ("before"), that is, without the later
fixes. macOS, the same machine, not idle (load average about 4.5 to 7.5 on 10 cores).

**Interactive.** `make bench-interactive` in the order before, after, before, after; 100
calls per row (*first use*: 20). Enter to next prompt in milliseconds, run 1 / run 2:

| Variant | Case | Median, before | Median, after | p95, before | p95, after |
| --- | --- | --- | --- | --- | --- |
| one-shot | empty | 231.41 / 227.61 | 227.46 / 229.08 | 260.53 / 244.58 | 237.89 / 241.59 |
| one-shot | upcase | 232.21 / 230.41 | 228.49 / 229.53 | 245.88 / 254.03 | 243.61 / 243.63 |
| one-shot | a11 | 230.82 / 232.11 | 232.22 / 232.61 | 252.36 / 244.44 | 246.31 / 246.17 |
| first use, without § | upcase | 254.77 / 254.87 | 266.62 / 267.22 | 269.52 / 264.03 | 277.54 / 276.52 |
| warm | empty | 17.36 / 16.97 | 17.32 / 16.92 | 23.11 / 21.99 | 23.49 / 24.52 |
| warm | upcase | 14.33 / 15.30 | 14.52 / 15.81 | 18.84 / 22.05 | 19.14 / 23.63 |
| warm | a11 | 9.95 / 8.98 | 9.43 / 9.56 | 13.25 / 11.83 | 13.84 / 14.27 |

The rows without `|>` and the generated line typed directly are left out: two runs of one
tree differed by more than the trees.

**Editor and lifecycle.** Two runs per tree with each Zsh (5.9.3 and 5.9), alternating.
The first call through the client alone: 20 alternating rounds. Medians:

| Case | Before | After |
| --- | --- | --- |
| first call, client process, including the start of the VM | 245.9 ms | 254.5 ms |
| `expipe-zsh unload`, no runtime | 2.14 to 2.19 ms | 4.01 to 4.14 ms |
| `expipe --runtime stop` | 5.97 to 6.68 ms | 4.88 to 5.16 ms |
| loading the plugin | 4.07 to 4.12 ms | 4.19 to 4.33 ms |

- The first call in a shell takes about 9 to 12 ms longer. The runtime now loads at its
  start what it needs to report errors and to end after its files are gone
  ([W20](#cost-of-the-look-at-the-code-on-disk-w20-2026-12-28)).
- `expipe-zsh unload` takes about 2 ms longer, because it first removes every binding to its
  widgets from every keymap.
- `expipe --runtime stop` is about 1.3 ms faster.
- Loading the plugin takes about 0.15 ms longer, in all four pairs.
- Warm and one-shot calls, the start of a shell, the key and `expipe --runtime start` show no
  difference beyond the noise.
- Measured separately, after the figures above: the deadline for every step of the cleanup
  after a call (W23) costs a warm call 0.03 to 0.07 ms. The final tree against the one
  without that deadline, the real client, six kinds of call, 500 alternating pairs each: the
  medians of the paired differences are +0.027 to +0.069 ms (+0.4 % to +1.3 %) for calls of
  4 to 10 ms and -0.130 ms (-0.2 %) for 1 MB of output in 67 ms. The same build against
  itself gave -0.072 to +0.010 ms. The interactive figures above were not measured again.

**Memory and idle load,** after the changes only: a shell with a runtime started by the key
has 69.2 MiB of private memory (`footprint`), and five such shells 72.0 MiB each; after a
small call it is 68.5 and 68.9 MiB. A plain Zsh has 2.1 MiB, and the plugin adds 0.4 MiB.
The check for the shell every 5 seconds is most of the idle load: with one runtime 118 ms
of CPU time per minute, 0.2 % of one core.

Not measured: Linux, and more than five shells.

#### Time to read the input of a one-shot call (2026-12-30)

macOS, the same machine (Apple M1 Pro, macOS 27.2, Elixir 1.20.5 / OTP 29), not idle. Before is
0.1.0-rc.1, after is the build that reads the input from a descriptor of its own
([design](DESIGN.md#input-and-output)) and restores the default action of SIGTERM earlier. The two were
called in turn, `expipe --one-shot 'byte_size()'` with synthetic text, from a file or from `cat`
through a pipe. Each cell is median / p95 in milliseconds over n calls, the first pair of calls
left out; with few calls the p95 is the slowest one. Memory is the median of the largest
resident size of the VM. 200 MB was not measured, to spare the memory (16 GB)
of the machine.

With the native client:

| Input | From | n | Before | After | Difference | Memory before / after |
| --- | --- | ---: | ---: | ---: | ---: | ---: |
| empty | file | 30 | 217.5 / 228.3 | 218.2 / 256.8 | +0.6 (+0.3 %) | 80 / 80 MB |
| empty | pipe | 30 | 220.0 / 231.4 | 222.3 / 233.3 | +2.3 (+1.1 %) | 80 / 80 MB |
| 100 bytes | file | 30 | 223.3 / 271.9 | 227.3 / 245.8 | +4.0 (+1.8 %) | 79 / 80 MB |
| 100 bytes | pipe | 30 | 223.7 / 238.0 | 224.7 / 242.2 | +1.0 (+0.4 %) | 80 / 80 MB |
| 4 KiB | file | 30 | 225.6 / 240.2 | 222.6 / 240.8 | -3.0 (-1.3 %) | 79 / 80 MB |
| 4 KiB | pipe | 30 | 225.3 / 240.3 | 223.9 / 238.4 | -1.4 (-0.6 %) | 80 / 80 MB |
| 64 KiB | file | 30 | 227.3 / 237.5 | 225.1 / 246.1 | -2.2 (-1.0 %) | 80 / 80 MB |
| 64 KiB | pipe | 30 | 225.9 / 260.5 | 225.6 / 251.8 | -0.3 (-0.1 %) | 80 / 80 MB |
| 1 MiB | file | 30 | 292.2 / 312.8 | 225.5 / 239.8 | -66.7 (-22.8 %) | 92 / 81 MB |
| 1 MiB | pipe | 30 | 298.7 / 326.7 | 228.9 / 250.5 | -69.7 (-23.4 %) | 93 / 81 MB |
| 21 MB | file | 10 | 4155.3 / 4301.6 | 288.0 / 299.8 | -3867.3 (-93.1 %) | 157 / 100 MB |
| 21 MB | pipe | 10 | 4194.7 / 4314.6 | 292.4 / 307.9 | -3902.4 (-93.0 %) | 162 / 119 MB |
| 100 MB | file | 3 | 67597.9 / 69490.6 | 537.0 / 548.9 | -67060.9 (-99.2 %) | 255 / 174 MB |
| 100 MB | pipe | 3 | 66150.5 / 67827.2 | 584.9 / 613.4 | -65565.7 (-99.1 %) | 243 / 269 MB |

In a build without it, where `expipe` is the launcher:

| Input | From | n | Before | After | Difference | Memory before / after |
| --- | --- | ---: | ---: | ---: | ---: | ---: |
| empty | file | 20 | 220.7 / 240.0 | 224.7 / 231.3 | +4.1 (+1.8 %) | 79 / 80 MB |
| empty | pipe | 20 | 223.3 / 232.0 | 227.8 / 274.2 | +4.5 (+2.0 %) | 80 / 80 MB |
| 100 bytes | file | 20 | 221.1 / 234.2 | 224.8 / 234.1 | +3.7 (+1.7 %) | 80 / 80 MB |
| 100 bytes | pipe | 20 | 232.7 / 260.6 | 233.0 / 263.1 | +0.3 (+0.1 %) | 79 / 80 MB |
| 4 KiB | file | 20 | 229.2 / 248.0 | 233.2 / 262.7 | +4.0 (+1.7 %) | 79 / 80 MB |
| 4 KiB | pipe | 20 | 225.9 / 233.1 | 223.4 / 233.0 | -2.5 (-1.1 %) | 80 / 80 MB |
| 64 KiB | file | 20 | 229.2 / 243.4 | 230.5 / 254.1 | +1.3 (+0.6 %) | 80 / 80 MB |
| 64 KiB | pipe | 20 | 232.8 / 248.7 | 232.4 / 257.9 | -0.4 (-0.2 %) | 80 / 80 MB |
| 1 MiB | file | 20 | 291.8 / 303.5 | 224.2 / 236.0 | -67.6 (-23.2 %) | 92 / 81 MB |
| 1 MiB | pipe | 20 | 294.7 / 304.2 | 228.7 / 246.7 | -66.0 (-22.4 %) | 93 / 81 MB |
| 21 MB | file | 5 | 4128.4 / 4276.7 | 274.0 / 291.1 | -3854.4 (-93.4 %) | 160 / 100 MB |
| 21 MB | pipe | 5 | 4161.5 / 4220.9 | 292.7 / 318.5 | -3868.9 (-93.0 %) | 159 / 119 MB |

Warm calls, one resident runtime for each build. This path has not changed:

| Input | From | n | Before | After | Difference |
| --- | --- | ---: | ---: | ---: | ---: |
| 100 bytes | file | 30 | 4.5 / 11.9 | 4.7 / 6.6 | +0.2 (+3.5 %) |
| 100 bytes | pipe | 30 | 6.2 / 9.8 | 6.1 / 12.0 | -0.1 (-1.2 %) |
| 4 KiB | file | 30 | 4.2 / 6.2 | 4.3 / 7.8 | +0.1 (+1.2 %) |
| 4 KiB | pipe | 30 | 5.8 / 7.7 | 5.9 / 6.7 | +0.1 (+1.3 %) |
| 64 KiB | file | 30 | 4.6 / 5.2 | 4.5 / 5.1 | -0.1 (-1.9 %) |
| 64 KiB | pipe | 30 | 6.1 / 6.9 | 6.0 / 6.8 | -0.0 (-0.7 %) |
| 1 MiB | file | 30 | 9.5 / 10.7 | 9.6 / 12.7 | +0.1 (+0.6 %) |
| 1 MiB | pipe | 30 | 10.9 / 11.3 | 10.8 / 11.6 | -0.1 (-0.9 %) |
| 21 MB | file | 10 | 104.0 / 117.4 | 103.0 / 105.3 | -1.0 (-1.0 %) |
| 21 MB | pipe | 10 | 107.0 / 112.3 | 108.0 / 112.4 | +1.0 (+1.0 %) |
| 100 MB | file | 5 | 491.3 / 503.4 | 486.2 / 496.5 | -5.1 (-1.0 %) |
| 100 MB | pipe | 5 | 488.5 / 491.0 | 494.8 / 500.5 | +6.3 (+1.3 %) |

Up to 64 KiB, 20 or 30 calls are too few to tell a difference of a few milliseconds from the
spread. With more calls there is one: [cost for small input](#cost-for-small-input-2026-12-31).

The way to read was changed again after these measurements, so that it does not touch the mode
of a shared input. Repeated on 2026-12-31 with that build, on the same machine with the native
client (load average 5 to 23):

| Input | From | n | Before | After | Difference | Memory before / after |
| --- | --- | ---: | ---: | ---: | ---: | ---: |
| empty | file | 30 | 226.9 / 246.7 | 228.4 / 246.1 | +1.5 (+0.7 %) | 83 / 84 MB |
| empty | pipe | 30 | 224.2 / 262.8 | 228.4 / 304.8 | +4.2 (+1.9 %) | 83 / 84 MB |
| 100 bytes | file | 30 | 221.6 / 262.6 | 221.1 / 239.0 | -0.5 (-0.2 %) | 83 / 84 MB |
| 100 bytes | pipe | 30 | 220.8 / 239.4 | 224.2 / 250.3 | +3.3 (+1.5 %) | 84 / 84 MB |
| 64 KiB | file | 30 | 222.9 / 234.5 | 224.0 / 246.0 | +1.1 (+0.5 %) | 84 / 84 MB |
| 64 KiB | pipe | 30 | 224.8 / 248.6 | 222.8 / 254.6 | -2.0 (-0.9 %) | 84 / 84 MB |
| 21 MB | file | 8 | 4143.4 / 4573.1 | 281.5 / 286.9 | -3861.9 (-93.2 %) | 169 / 105 MB |
| 21 MB | pipe | 8 | 4141.2 / 4375.7 | 290.8 / 304.9 | -3850.3 (-93.0 %) | 166 / 125 MB |
| 100 MB | file | 1 | 66852.8 / 66852.8 | 531.3 / 531.3 | -66321.4 (-99.2 %) | 245 / 184 MB |
| 100 MB | pipe | 1 | 65325.6 / 65325.6 | 596.7 / 596.7 | -64728.9 (-99.1 %) | 232 / 284 MB |

The tables for the build without the client, for warm calls and for Linux were not repeated.

Linux, Debian 13 aarch64 in a container with 3 CPUs on the same machine, the same two builds
called in turn. Medians of 12 calls, for 21 MB of 4. Memory is the peak that the VM reports
about itself (`VmHWM`):

| Input | From | OTP 26 before | OTP 26 after | OTP 29 before | OTP 29 after |
| --- | --- | ---: | ---: | ---: | ---: |
| empty | file | 209 ms, 72 MB | 212 ms, 71 MB | 196 ms, 79 MB | 197 ms, 80 MB |
| empty | pipe | 196 ms, 71 MB | 195 ms, 71 MB | 201 ms, 79 MB | 199 ms, 80 MB |
| 100 bytes | file | 199 ms, 71 MB | 199 ms, 71 MB | 196 ms, 79 MB | 198 ms, 80 MB |
| 100 bytes | pipe | 200 ms, 72 MB | 200 ms, 72 MB | 197 ms, 79 MB | 199 ms, 80 MB |
| 64 KiB | file | 205 ms, 72 MB | 202 ms, 71 MB | 219 ms, 81 MB | 208 ms, 80 MB |
| 64 KiB | pipe | 205 ms, 72 MB | 204 ms, 71 MB | 206 ms, 81 MB | 200 ms, 80 MB |
| 21 MB | file | 3279 ms, 137 MB | 275 ms, 92 MB | 4683 ms, 133 MB | 267 ms, 101 MB |
| 21 MB | pipe | 3169 ms, 133 MB | 284 ms, 110 MB | 4564 ms, 136 MB | 388 ms, 120 MB |

Not measured on Linux: 1 MiB, 100 MB, warm calls, and OTP 27 and 28.

##### Cost for small input (2026-12-31)

**With this change alone** a one-shot call with small input takes about 1.4 ms (0.6 %) longer than
with 0.1.0-rc.1. With all changes of these days it is more. An earlier state of them together,
before the correction for the module `Integer` below, took 3.0 ms (1.5 to 4.8) longer in one run and
4.5 ms (3.6 to 5.2) in another, each with 180 pairs of calls. It loads two modules more than this change does,
`Enumerable` and `Enumerable.Function`, to look for `import` and `use` in the expression, because
of `dbg()`; what these cost was not measured. The present state was not measured again.

For the change alone: the
same machine with macOS and OTP 29, not idle (load average 5 to 7), `String.upcase()` with 3
bytes from a pipe. In each round every build was called once, in changing order; two runs with
240 rounds each through the native client, and two with `libexec/expipe-oneshot` called
directly ("launcher"). The difference is the median of the differences within a round, with a
95 % interval from resampling. 0.1.0-rc.1 was there twice, to see what two equal builds differ
by; the others are compared with the mean of the two.

| Build | Client, median / p95 | Launcher, median / p95 | Difference, client | Difference, launcher | All 960 rounds |
| --- | ---: | ---: | ---: | ---: | ---: |
| 0.1.0-rc.1 | 222.9 / 241.7 | 221.4 / 239.2 | | | |
| a copy of it, compared with it | 223.0 / 242.8 | 221.5 / 244.3 | +0.1 (-0.8 to +0.8) | +0.8 (-0.1 to +1.6) | +0.4 (-0.1 to +1.0) |
| the change as first written | 225.3 / 247.2 | 224.3 / 240.7 | +2.0 (+1.1 to +3.1) | +2.3 (+1.7 to +3.4) | +2.2 (+1.6 to +2.9) |
| the change now | 225.1 / 243.3 | 223.7 / 244.5 | +1.4 (+0.7 to +2.3) | +1.4 (+0.7 to +2.3) | +1.4 (+0.9 to +2.1) |
| now, without the early SIGTERM switch | 223.9 / 247.6 | 223.1 / 243.8 | +0.4 (-0.4 to +1.4) | +0.4 (-0.2 to +1.7) | +0.4 (-0.1 to +1.2) |

All in milliseconds. Between the runs of one kind the client and the reading of sockets
changed; neither is part of what a call with a pipe does in the VM.

- The first version loaded the module `Integer` to parse the number of the descriptor. Without
  it a call is 1.3 ms (0.5 to 2.0) faster. A test now compares the loaded modules.
- 1.1 ms (0.4 to 1.5) is the price for SIGTERM: the switch `-eval` that restores its default
  action before Elixir starts ([design](DESIGN.md#sigterm-during-the-start)).
- The rest is no larger than what two equal builds differ by. The launcher takes 0.14 to
  0.19 ms more until it starts `elixir`, measured with a stand-in, 400 pairs; it starts no
  further program. For the check that the code takes the input no cost could be measured: 0.4
  (-2.0 to +1.8) ms, 180 pairs.

On Linux, in a container with 3 CPUs, 180 rounds through the client gave no clear difference:
with OTP 26 +1.6 ms (-0.3 to +2.8), where the copy gave -0.2 ms (-1.4 to +1.3), and with OTP 29
+0.3 ms (-0.9 to +2.6), where the copy gave -2.1 ms (-4.0 to +0.7).

#### Cost of the search (2026-12-31)

A history in which every seventh entry is from expipe. Milliseconds, median / p95; n is 30 for
each search, and 30 to 55 for each suggestion. The strategy for zsh-autosuggestions was called
directly, without that plugin, once for every one to four letters of a line that is being
typed or 30 times with the same text. For comparison, the pattern of that plugin's own
strategy, `history`, in the same shell. Apple M1 Pro, macOS, Zsh 5.9.3.

| What | 20,000 entries | 100,000 entries |
| --- | ---: | ---: |
| suggestion, a ` \|> ` line that is near the end of the history | 1.1 / 1.1 | 4.9 / 5.1 |
| suggestion, an ordinary line that is near the end | 0.9 / 1.1 | 4.8 / 5.2 |
| suggestion, no match (six texts) | 4.3 to 4.5 / 4.4 to 4.8 | 8.7 to 8.9 / 8.9 to 9.7 |
| `history`, the same ` \|> ` line, which it does not find | 3.4 / 3.5 | 17.1 / 18.0 |
| `history`, the same ordinary line | 0.8 / 0.8 | 4.2 / 4.3 |
| `history`, no match (six texts) | 3.2 to 3.3 / 3.3 to 3.5 | 16.4 to 16.6 / 16.6 to 17.0 |
| search widget, a text that is not in the history | 21.7 / 22.7 | 109.2 / 117.3 |
| search widget, `\|> lines` | 33.0 / 34.2 | 163.9 / 170.4 |
| search widget, `e`, which is in every entry from expipe | 46.4 / 47.3 | 225.2 / 229.1 |

One suggestion with the first version of this search, which was never released, took 747 ms at
20,000 entries and 17.9 s at 100,000 for the text `e` (single measurements).

#### Cost of the display (2026-12-31)

These are the figures of the current version, median / p95 in milliseconds, otherwise measured as those of
the earlier version below: 60 samples each, and for the two rows marked with * 150 samples each in a
second run, in which the order of the three shells changed with every sample.

| Setup, line | 0.1.0-rc.1 | `typed` | `command` (default) |
| --- | ---: | ---: | ---: |
| plain, `:` * | 4.92 / 7.60 | 4.97 / 8.49 | 4.69 / 7.82 |
| plain, a pipeline | 15.60 / 23.19 | 14.53 / 19.05 | 14.64 / 17.37 |
| plain, a ` \|> ` line, warm * | 19.32 / 26.03 | 22.51 / 29.24 | 18.68 / 25.41 |
| Oh My Zsh, Powerlevel10k, both plugins, `:` | 44.77 / 58.08 | 44.93 / 55.09 | 45.98 / 58.75 |
| the same, a pipeline | 42.06 / 49.95 | 43.60 / 49.67 | 43.57 / 51.26 |
| the same, a ` \|> ` line, warm | 46.64 / 55.69 | 46.17 / 54.79 | 46.80 / 54.20 |

In plain Zsh a ` |> ` line takes about 3 ms longer with `typed`. The first run, with 60 samples, showed
13.04 / 26.34, 18.32 / 29.67 and 15.30 / 22.00 for that row (same columns), so the difference is probably real. With the
default no difference was seen in the second run. With the frameworks all differences are inside the spread.

The earlier version, before it was made safe against other code that runs after Enter:

Enter to the next prompt, in milliseconds, median / p95 of 60 samples after 5 discarded ones.
Three shells ran side by side, 0.1.0-rc.1's plugin and the new one with either setting, and
took turns with every sample. Apple M1 Pro, macOS, Zsh 5.9.3; the method is that of
`scripts/bench-compat.zsh`, the variant with three shells is not in the repository.

| Setup, line | 0.1.0-rc.1 | `typed` | `command` |
| --- | ---: | ---: | ---: |
| plain, `:` | 4.66 / 8.15 | 4.54 / 6.98 | 4.54 / 12.65 |
| plain, a pipeline | 14.72 / 19.06 | 14.72 / 24.36 | 15.05 / 21.57 |
| plain, a ` \|> ` line, warm | 19.63 / 23.13 | 19.28 / 24.33 | 19.66 / 23.34 |
| Oh My Zsh, Powerlevel10k, both plugins, `:` | 46.47 / 56.19 | 47.71 / 56.82 | 47.54 / 60.75 |
| the same, a pipeline | 41.99 / 46.03 | 42.25 / 49.34 | 42.34 / 54.56 |
| the same, a ` \|> ` line, warm | 44.87 / 50.85 | 43.09 / 48.89 | 45.25 / 51.93 |

The medians differ by at most 2.2 ms, in both directions, which is inside the spread. No cost
of the display can be seen.

### Cold start of the first implementation (2026-12-27)

These are the figures of the first CLI, before the native client and the
resident runtime. They were not measured again. A one-shot call today also runs
the native client first; the one-shot rows above include it.

`make bench` (`scripts/bench.sh`) ran each case as real CLI invocations, each
a new BEAM: one first call, then 30 timed calls. Median and p95 (nearest rank)
are over the 30 timed calls; wall clock in milliseconds, measured with Zsh's
`EPOCHREALTIME`. Cases: **empty** = `expipe -- 'lines()'` with an empty
file on stdin; **A11** = the A11 expression on `pods.json`; **elixir** =
`elixir -e ':ok'`, the VM boot alone, for reference. Prod build, run from the
checkout. Measured on 2026-12-27, before the changes of 2026-12-28, on the same
machine and images as the platform runs [before the resident
runtime](#before-the-resident-runtime-2026-12-28).

| Machine | Elixir / OTP | Case | First call | Median | p95 |
| --- | --- | --- | --- | --- | --- |
| Apple M1 Pro, 10 CPUs, macOS 27.2 | 1.20.5 / 29 | empty | 230.9 | 233.8 | 258.3 |
| | | A11 | 243.2 | 241.8 | 266.9 |
| | | elixir | 199.0 | 206.1 | 257.6 |
| Linux container, 5 vCPUs on the same host, Debian 13 | 1.18.4 / 27 | empty | 179.7 | 180.3 | 205.3 |
| | | A11 | 185.2 | 182.4 | 191.0 |
| | | elixir | 172.2 | 152.6 | 161.9 |
| Linux container, 5 vCPUs on the same host, Debian 13 | 1.20.4 / 29 | empty | 182.1 | 187.4 | 199.2 |
| | | A11 | 207.7 | 194.4 | 217.0 |
| | | elixir | 164.3 | 167.9 | 180.0 |
| Linux container, 5 vCPUs on the same host, Debian 13 | 1.18.4 / 26 | empty | 187.2 | 188.1 | 207.6 |
| | | A11 | 190.4 | 191.4 | 205.0 |
| | | elixir | 162.4 | 161.8 | 180.4 |

The "first call" is the first invocation of the run, not a cold start after a
reboot: the operating system's file cache was warm from the preceding test
runs. A truly cold first call was not measured.

### Resident BEAM decision

**First implementation, 2026-12-27.** An expipe call cost 180.3 to 241.8 ms (median) on the
machines measured. Booting the VM alone (`elixir -e ':ok'`) cost 152.6 to 206.1
ms, so expipe added 19.5 to 35.7 ms; 84 to 90 percent of every call was `elixir`
boot, which no change inside expipe can remove. This implementation, which was
never published, had no resident VM, because that needs owner-only local IPC, cancellation, isolation, a scoped
environment and working directory, resource limits and restart behavior first.

**Superseded 2026-12-28.** The resident runtime supplies these; see
[SPEC section 6](SPEC.md#6-resident-runtime). It brings the median of a warm call
to 9 to 17 ms on the reference Mac.
