# Changelog

All notable changes to this project are documented in this file. The format
follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), except that the headings
have no dates: the date of a release is the date of its tag, listed on the
[releases page](https://github.com/patsch1/expipe/releases). The project uses
[Semantic Versioning](https://semver.org/).

## [Unreleased]

### Added

- `EXPIPE_DISPLAY=typed`, above the line that loads the plugin, keeps the line on the screen after
  Enter as it was typed, with ` |> `, also with transient prompts; `expipe-zsh display typed`
  does it for the current shell ([details](docs/USAGE.md#what-the-screen-shows),
  [#6](https://github.com/patsch1/expipe/issues/6)). The default stays: the screen shows the
  generated command. The history and the command that runs are the same with both. With `typed`,
  other plugins' `zle-line-finish` hooks see the typed line
  ([details](docs/COMPATIBILITY.md#limitations)). `expipe-zsh display` and `expipe-zsh status`
  say which one is in use.
- Two widgets, `expipe-history-search-backward` and `expipe-history-search-forward`, search the
  history for a part of the line as it was typed, such as `|> lines`. They are not bound to a
  key; `Ctrl+R` is left alone ([how to use them](docs/USAGE.md#search-for-a-typed-line)).
- A strategy for zsh-autosuggestions, `ZSH_AUTOSUGGEST_STRATEGY=(expipe history)`, suggests
  ` |> ` lines as they were typed.
- `expipe-zsh key` without an argument lets you choose the key by pressing it. It works at
  once, and the command prints the line for `~/.zshrc`. Ctrl+C changes nothing, and no pasted
  line runs
  ([details](docs/USAGE.md#another-key), [#7](https://github.com/patsch1/expipe/issues/7)).
- `expipe-zsh status` says so when `EXPIPE_KEY` or `EXPIPE_DISPLAY` was set too late to have an
  effect.
- The compatibility tests now cover the plugin managers antidote and zinit with deferred
  loading, fzf, Atuin, zsh-history-substring-search and zsh-autocomplete. What to expect with
  them, and why expipe itself should not be deferred, is in
  [COMPATIBILITY.md](docs/COMPATIBILITY.md#plugin-managers-and-history-tools).
- `expipe --check EXPRESSION` for scripts and CI: the exit status is 3 if the result is `false`
  or `nil`. The result is printed as before, and errors keep their statuses
  ([#8](https://github.com/patsch1/expipe/issues/8),
  [details](docs/USAGE.md#checks-in-scripts-and-ci)).
- After an error of `json()`, a second line says what the input looks like where that is
  clear: empty, an HTML page, text, one JSON document per line, or several documents. It
  quotes nothing of the input
  ([#11](https://github.com/patsch1/expipe/issues/11),
  [details](docs/TROUBLESHOOTING.md#troubleshooting)).
- A hint for a misspelled helper: `line()` is followed by `did you mean lines()?`.
- `expipe-zsh status` shows the version of the CLI and of the resident runtime, and a warning
  with the command to run if the runtime would refuse the next call. The last two lines are still
  `session:` and `runtime:` ([#9](https://github.com/patsch1/expipe/issues/9)).
- [How to look at the plan](docs/INSTALL.md#look-at-the-plan-first) of an installation with
  Homebrew before it installs anything, and what its question about trust means.

### Changed

- `expipe-zsh unload` waits for the next prompt if a hook or a trap calls it while a line is
  being accepted.
- `expipe-zsh key KEY` names the widget or macro that the key was bound to. Loading the plugin
  still prints nothing.
- The hint that everything after `|>` is Elixir also comes after `&& COMMAND`, `|| COMMAND`,
  `; COMMAND`, `> out &` and `> README.md`. It names the path of the command if `expipe` is
  not on `PATH`, and after `| COMMAND` the compiler's long explanation no longer stands in
  front of it ([details](docs/TROUBLESHOOTING.md#troubleshooting)).
- `dbg()` shows the input as `input` instead of an internal name.
- One-shot calls, which scripts use, read large input much faster: a call with 21 MB took 0.29
  seconds instead of 4.2 (median, Apple M1 Pro, macOS, OTP 29). A call with small input takes
  a few milliseconds (1 to 2 %) longer, about 1 ms of it for the handling of SIGTERM below
  ([#10](https://github.com/patsch1/expipe/issues/10),
  [figures](docs/USAGE.md#larger-input)). While an expression runs, the standard input of
  the VM is now empty, as in the resident runtime.
- A launcher and compiled code of different versions, for example with an old `EXPIPE_EBIN`,
  are refused with status 127 if the code would not find the input.
- In a build without the native client, a one-shot call that needs input is refused if the
  caller has all of the descriptors 3 to 9 open. A named pipe in non-blocking mode on macOS is
  read slowly, and the call can fail if another program sets a socket or a named pipe to this
  mode while it is read ([details](docs/TROUBLESHOOTING.md#one-shot-calls-and-large-input)).
- The generator of the Homebrew tap also writes the workflow that installs and tests expipe
  from the tap. A file that was changed in the tap stays, and a workflow file that was deleted
  there stays away, unless `--update-texts` asks for the ones of this repository.

### Fixed

- A key that was bound to a widget whose name needs quotes, such as `custom widget`, gets that
  widget back when the key of expipe is changed, switched off or unloaded. Before, it was bound to
  a name with the quotes in it, which does not exist.
- Zsh could crash at the next prompt if a widget had been deleted (`zle -D`) that still had a key.
  This is an error in Zsh, which expipe set off by the way in which it searched the list of
  widgets.
- With zsh-history-substring-search, Up no longer stops at a ` |> ` line.
- An error of `json()` no longer shows a part of the input. For a wrong escape sequence or a
  number that is too large, 0.1.0-rc.1 quoted up to 300 characters of it, which could end up
  in the log of a CI job. The message is now `unexpected sequence at position (byte offset) N`.
  The same holds for a `JSON.DecodeError` inside an exit reason, a thrown value or another
  exception, where its field `data`, the decoded text, is not shown either
  ([#11](https://github.com/patsch1/expipe/issues/11)).
- `dbg()` no longer writes color codes into a file or a pipe
  ([details](docs/USAGE.md#look-at-intermediate-values)).
- On OTP 26 and 27, a one-shot call with a syntax error, or with an expression of Unicode
  whitespace only, no longer consumes the input that the next program was meant to read
  ([#1](https://github.com/patsch1/expipe/issues/1)).
- On OTP 26 and 27, a one-shot call whose stdin is open but not readable reports this
  instead of hanging. A pipe that is open only for writing is reported on every release.
- A one-shot call with an expression of Unicode whitespace only, or with a syntax error, ends
  with status 2 also if stdin is a directory.
- A one-shot call takes the messages of a datagram or seqpacket socket as its input completely.
  A message above 1,024 bytes was cut.
- `--one-shot` given twice is a usage error in every build. With the native client the second
  one was ignored, and the expression ran.
- SIGTERM shortly before a one-shot call evaluates its expression ends the call with status
  143 and without output, and no longer with status 0 and a message of the Erlang VM. This
  is a part of the start only: earlier, while the VM boots, it still ignores the signal, or,
  for a few milliseconds, ends with status 0
  ([#2](https://github.com/patsch1/expipe/issues/2),
  [details](docs/TROUBLESHOOTING.md#sigterm-while-a-one-shot-call-starts)).
- When `EXPIPE_BIN`, `PATH` or an upgrade that keeps the old files selects another build of
  expipe, the resident runtime of the old one no longer goes on answering, also if both have the
  same version number. The next call runs one-shot with the selected build, and the one after it
  starts a new runtime. A call that is running is not interrupted
  ([#9](https://github.com/patsch1/expipe/issues/9),
  [details](docs/TROUBLESHOOTING.md#another-build-is-selected-while-a-runtime-is-running)).
- `expipe --runtime start` no longer reports success for a runtime that does not answer or
  that would refuse the next call. It replaces an idle one of another build, or whose code on
  disk was changed, and otherwise exits 1 with the reason ([#9](https://github.com/patsch1/expipe/issues/9)).
- On macOS a call that the resident runtime serves no longer hangs when its input is a named
  pipe (`mkfifo`). It took all bytes and never saw the end, in 0.1.0-rc.1 with every named pipe;
  there `--one-shot` helps. Ordinary pipes and files were not affected, nor was Linux. A pipe
  that was opened in non-blocking mode and never had a writer
  [still makes it wait](docs/TROUBLESHOOTING.md#the-resident-runtime).

## [0.1.0-rc.1]

First release candidate. It is the first public version of expipe, and the public history
starts with it; [How expipe was built](docs/AI_DEVELOPMENT.md) explains why.

Claude Code designed and wrote expipe's code, tests and documentation, with independent code
reviews by OpenAI Codex, under the direction of its maintainer. No person wrote the code by
hand or has read all of it. The same document describes the process and its limits. expipe
itself runs locally and uses no AI.

### Added

**In an interactive Zsh**

- Zsh plugin `expipe.plugin.zsh`: § inserts ` |> ` after a command, and Enter runs
  `producer |> suffix` as the ordinary pipeline `producer | expipe '|>' 'suffix'`
  in the same shell. Streams, pipeline statuses and Ctrl+C are those of a pipeline.
- The key can be changed with `EXPIPE_KEY` or `expipe-zsh key KEY`, and switched off
  with `off`. The name of a key instead of what it sends, such as `F5`, is refused.
  ` |> ` can also be typed.
- The key also inserts the further stages: after the first ` |> `, § after a
  complete Elixir term adds the next one. Elsewhere, as in strings, it stays a
  literal § ([details](docs/USAGE.md#keys-and-load-order)).
- History holds the command that ran, recorded once by Zsh itself. It can be
  replayed with `r`, `fc` and `!!`, and in a shell without the plugin. Up shows
  the line as it was typed.
- Lines that expipe does not support are refused before anything runs, with a
  message: lists, jobs, heredocs and compound commands before `|>`, several
  lines, near-miss operators such as `||>`, and a `|>` that Zsh itself would execute
  as a redirection, also inside `$(...)`. Newlines at the end of a pasted line do
  not count as further lines.
- With `BANG_HIST`, a history event before `|>`, or one that expands to a raw `|>`
  line, is shown expanded first and needs a second Enter.
- A pasted § stays a literal §, also with `bracketed-paste-magic`, in the `emacs` and
  `viins` keymaps and if the paste widget was there at the last prompt
  ([limits](docs/COMPATIBILITY.md#limitations)). The styles of that function, such as
  `paste-init`, are not read or changed, and a paste hook may start another paste.
- `expipe-zsh status` shows the key, the CLI, `elixir` and the resident runtime.
  `expipe-zsh unload` restores the previous widgets, and the bindings in the `emacs` and
  `viins` keymaps. Pasted lines do not run by themselves afterwards either: for that, one
  small function stays if `bracketed-paste-magic` is defined.
- Loading the plugin leaves shell options and aliases as they were. It works
  with the frameworks, prompts and plugins listed in
  [docs/COMPATIBILITY.md](docs/COMPATIBILITY.md).

**CLI**

- `expipe [--] EXPRESSION` reads all of standard input as one UTF-8 string and
  evaluates `input |> EXPRESSION`. The input is data and never becomes code.
- Helpers `lines()`, `json()` and `to_json()`, imported into every expression.
- Strings are printed as plain text with a final newline, other values as Elixir
  shows them, not truncated and without colors. Lists of integers are never shown
  as text.
- Exit statuses 0, 1 (input, compile, runtime or output error), 2 (usage or syntax
  error), 69 (runtime lost during a call, see below), 127 (no suitable Elixir, or
  compiled code missing or unusable) and 141 (the reader of the output went away).
- Short messages on standard error: at most 300 characters each and 20 per run,
  without stack traces, with positions relative to the expression. Logger output
  and crash reports have the same bound. A message may quote a part of a value.
- Suggestions for misspelled functions, and hints when shell syntax follows
  the expression or when `Enum` gets a string that was not divided.
- `--help`, `--version` and wrong arguments leave standard input to the next program.

**Resident runtime**

- An Elixir VM that stays for one interactive shell, so that only the first call
  starts one. Measured on an Apple M1 Pro, the median time from Enter to the next
  prompt was 227 to 233 ms when every call starts its own VM and 9 to 17 ms with
  the resident runtime ([method and all figures](docs/ACCEPTANCE.md#benchmark)).
- It is private to the user and the shell, uses no network, starts when § is
  pressed or with the first call, and ends with the shell, also if that is killed,
  or after 10 minutes without a call. The end of the shell and `expipe-zsh unload` also
  stop a runtime that is still starting. Ctrl+C and the end of the shell also end a runtime
  whose expression waits for a file that never answers.
- When a directory with the code of its Elixir, Erlang or expipe is changed, usually by
  an upgrade, the next call runs in a VM of its own and the one after it starts a new
  runtime. A call during which this happens can end with status 69.
- An expression sees the environment of the caller, including `PATH`, with and without
  the runtime ([exceptions](docs/PROTOCOL.md#environment-of-an-expression)). Variables whose
  names start with `__EXPIPE_` are reserved.
- A call that the runtime cannot take runs in a VM of its own (*one-shot*). An
  expression is never evaluated twice: if the runtime is lost after it accepted
  a call, the exit status is 69 and the message says whether the expression may
  have run.
- The modules that an expression defines are removed after the call. A call that defines
  thousands of them keeps its result and its status, also on a slow machine.
- `expipe --one-shot`, `expipe --runtime status|start|stop`, and the variables
  `EXPIPE_ONESHOT`, `EXPIPE_IDLE_TIMEOUT`, `EXPIPE_SESSION_CHECK`,
  `EXPIPE_START_TIMEOUT`, `EXPIPE_DEBUG`, `EXPIPE_KEEP_LOG`, `EXPIPE_MAX_REQUESTS`,
  `EXPIPE_MAX_MEMORY_MB` and `EXPIPE_MAX_ATOMS`.

**Installation and documentation**

- `make build`, `make install` and `make uninstall`, without Hex packages and without
  network access. `make install` checks the prefix first and never edits startup
  files. `make uninstall` says so if there is nothing to remove. A C compiler is optional;
  without the native client every call is one-shot. Packages can name the Elixir to use
  with `ELIXIR_PATH`.
- `make install` also installs the license, as `share/expipe/LICENSE`.
- Installation [with Homebrew](docs/INSTALL.md#homebrew), from the tap
  `patsch1/homebrew-expipe`: `brew install patsch1/expipe/expipe`. A
  [generator](packaging/homebrew/README.md) in this repository writes the files of the tap.
- A [README](README.md) and a [cookbook](docs/COOKBOOK.md) whose examples run as tests,
  guides for [installation](docs/INSTALL.md), [use](docs/USAGE.md) and
  [troubleshooting](docs/TROUBLESHOOTING.md), and an [index](docs/README.md) of all
  documents.
- A [terminal recording](docs/demo/demo.gif) of a real session, rendered with an open font.
- A [policy](CONTRIBUTING.md#contributions-made-with-ai-tools) for contributions made with
  AI tools, which are welcome.
- [Upgrade instructions](docs/INSTALL.md#upgrade) for a release, a development checkout
  and a source archive.
- For contributors: `EXPIPE_ZSH` names the Zsh for `make test` and the other targets that
  run one; `ZSH` in the environment is ignored. A Zsh test fails if it asserts nothing or
  if its shell does not end.
- Supported: Elixir 1.18 or newer on Erlang/OTP 26, 27, 28 and 29. The complete
  CI run has all four on Linux x86_64, and OTP 29 on macOS arm64.

### Fixed

These defects were in development versions before this release candidate, which were never
published:

- The end of the output was lost, and the call exited with status 69, if the runtime ended
  while the reader of the output paused, for example a pager. A runtime that is stopped,
  replaced or idle now delivers the output of a finished call first.
- Two runtimes that started at the same moment, after an earlier one had crashed, could
  both take the socket for their own. One then stayed out of reach until its idle timeout.
- A call whose expression had left an output device suspended or busy for good never
  returned after its output. Its runtime served no further call, and it outlived Ctrl+C, a
  stop and the shell. The same happened to the next call if the device was blocked only after
  the first. The runtime now ends, usually after 3 seconds, and the call exits with status
  69. A reader that pauses still has no time limit.
- A runtime that got a signal while it was already stopping could remove the socket of the
  next one.
- The cleanup after a call could remove a module that a process in the runtime was just
  loading from disk, and end processes that used it.
- A module that an expression defined stayed in the runtime if the same call had removed as
  many other modules as it added.
- The `ERR` trap of the user ran for commands of the plugin: when it was loaded, in some
  cases on Enter, and on every key after `expipe-zsh unload`.
- After `expipe-zsh unload`, Zsh could crash if a key was still bound to a widget of
  expipe, for example in a keymap copied while expipe was loaded. Such bindings are now
  removed first.

### Known limitations

- Zsh 5.9 only for interactive use. One physical line. Input is read to its end
  before the expression runs; there is no streaming.
- After Enter the screen shows the command that runs, not the typed line. History
  searches and `fc -l` use that command, too.
- A history entry with a raw `|>`, typed without the plugin, keeps Zsh's own
  meaning when `r` or `fc` or a shell without the plugin replays it: a file named
  after the first Elixir word is created or overwritten.
- Some lines in which a nested `|>` is only text are refused. Text that is evaluated
  later (`eval`, aliases) is not checked, and neither are some lines that another
  widget accepts with `zle .accept-line`
  ([details](docs/TROUBLESHOOTING.md#known-limitations)).
- One call at a time uses the resident runtime of a shell; a simultaneous one is
  one-shot. So is a call that comes within milliseconds after a cancelled one, before
  the old runtime has ended; the call after it starts a new runtime.
- After an expression that looks up a host name the runtime is replaced, so the next call
  is as slow as the first one
  ([details](docs/TROUBLESHOOTING.md#a-host-name-lookup-ends-the-runtime)).
- Each shell in which expipe is used has a runtime of its own, which takes
  [about 75 MB](docs/USAGE.md#memory).
- A call in the background that begins within milliseconds before `expipe-zsh unload` can
  still start a runtime. It ends when the shell does, or after 10 minutes without a call.
- After `exit` inside a function, the runtime ends some seconds after the shell instead of
  at once if another exit hook was registered before expipe's
  ([details](docs/TROUBLESHOOTING.md#the-runtime-ends-some-seconds-after-its-shell)). The same happens if Zsh crashes
  when its terminal closes during a foreground pipeline, which it can do without expipe, too.
- A call that is stopped with Ctrl+Z while it writes its output can keep its old runtime
  until it is continued or ended.
- The runtime needs a file system that can hard-link a socket; on another one calls are
  one-shot. A start that is killed can leave a small file in the runtime directory.
- When `EXPIPE_BIN` or `PATH` selects another build of expipe, a runtime that is already
  running goes on answering with the old one until `expipe --runtime stop`
  ([details](docs/TROUBLESHOOTING.md#another-build-is-selected-while-a-runtime-is-running)).
- After an upgrade, shells that are already open keep the old plugin; open new ones.
- A pasted § can be lost in a widget function of your own that calls
  `bracketed-paste-magic`, and in a keymap copied while expipe is loaded. After
  `expipe-zsh unload`, a key in such a keymap does not get its earlier binding back
  ([details](docs/COMPATIBILITY.md#limitations)).
- Zsh can still crash if a widget of your own calls `expipe-zsh unload` directly after the
  key of expipe and then reads `$widgets`.
- On OTP 26 and 27, a one-shot call with a syntax error can consume input that was
  meant for the next program
  ([details](docs/TROUBLESHOOTING.md#a-syntax-error-uses-up-the-input-on-otp-26-and-27)), and one whose standard input
  is open but not readable (`0>file`) hangs until Ctrl+C.
- SIGTERM in the first moments of a one-shot call, while the VM starts, can be ignored
  or end the call with status 0
  ([details](docs/TROUBLESHOOTING.md#sigterm-while-a-one-shot-call-starts)).
- Expressions that need a terminal, a clean VM or the status of their own
  `System.halt/1` need `--one-shot`
  ([details](docs/PROTOCOL.md#what-needs-one-shot)).
- Not tested: Linux on hardware other than the CI runners (arm64 only in containers),
  musl, Intel Macs, Zsh versions other than 5.9.x, and plugin managers.
- The Homebrew formula was installed with a real Homebrew on Linux arm64 only. On
  macOS its build and test steps were run by hand, without `brew`
  ([details](packaging/homebrew/README.md#what-was-verified)).

[0.1.0-rc.1]: https://github.com/patsch1/expipe/releases/tag/v0.1.0-rc.1
