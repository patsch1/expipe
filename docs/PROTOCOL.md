# expipe runtime protocol and contract

This document describes the resident runtime: a BEAM that stays alive for one
shell session, and the protocol a client uses to have it evaluate an
expression. The protocol version is **3**. The runtime side is implemented in
`lib/expipe/runtime.ex` and `lib/expipe/runtime/`, the launcher is
`libexec/expipe-runtime`.

Without the runtime every call boots a fresh VM (the *one-shot* path). The
runtime is an optimization: whenever it does not accept a call, the client
uses one-shot instead.

## Guarantees

1. A warm call starts one new process, the client.
2. An expression is evaluated at most once per call. The producer is never
   rerun and standard input is never read twice.
3. A client falls back to one-shot only before the runtime has accepted the
   request and before it has read any standard input. It reads standard input
   only when the runtime asks for it.
4. A VM evaluates at most one request at a time. A second one is refused as
   busy, not queued, so two expipe stages of one pipeline cannot wait for each
   other.
5. Only the request that holds this slot changes the working directory and
   environment of the VM. Both are restored before the slot is released.
6. A VM serves one shell session of one user.
7. No expression, input, output, working directory or environment value is
   written to a log, and the VM writes no crash dump.
8. There is no sandbox. An expression can affect or stop the VM. That costs a
   restart, never a second evaluation.

## Starting a runtime

```text
expipe-runtime start SOCKET
```

SOCKET is an absolute path. The script starts a detached VM and returns before
the VM is ready. The caller retries `connect` until the socket answers.

| Status | Meaning |
| --- | --- |
| 0 | the VM was launched |
| 2 | wrong arguments |
| 127 | `elixir` or the compiled code was not found |

A VM that finds an unsafe directory, or another VM on the socket, ends without
a message, because it has no terminal or caller to report to.

The compiled code is searched in `$EXPIPE_EBIN`, `<libexec>/../ebin`
(installed) and `<libexec>/../_build/prod/lib/expipe/ebin` (checkout).

The VM does not keep the caller's descriptors. It runs in `/` between requests,
has no distribution, no epmd and no TCP listener, and never loads code from a
relative directory. `ERL_FLAGS`, `ERL_AFLAGS`, `ERL_ZFLAGS` and
`ELIXIR_ERL_OPTIONS` are ignored.

These variables are read once, from the environment of the process that starts
the runtime. A value that is not a positive integer is ignored.

| Variable | Default | Meaning |
| --- | --- | --- |
| `EXPIPE_IDLE_TIMEOUT` | 600 | seconds without a request until the VM ends |
| `EXPIPE_MAX_REQUESTS` | 10000 | completed requests |
| `EXPIPE_MAX_MEMORY_MB` | 512 | memory allocated by the VM after a request, in MiB |
| `EXPIPE_MAX_ATOMS` | half of the VM's limit | size of the atom table |
| `EXPIPE_SESSION_PID` | unset | process id of the shell; the VM ends when it is gone. Unset: no process is watched |
| `EXPIPE_SESSION_CHECK` | 5 | seconds between two looks for that process |
| `EXPIPE_KEEP_LOG` | unset | `1` writes the lifecycle log |
| `EXPIPE_FIRST_FRAME_TIMEOUT_MS` | 5000 | for tests: time for the first frame |

### How the client starts it

The client connects first. If there is no socket, or nobody listens on it, the
client takes the lock `SOCKET.lock`, tries once more, removes a stale socket
and runs the launcher in a session of its own, with `/dev/null` as standard
descriptors. It then retries `connect` for at most `EXPIPE_START_TIMEOUT`
seconds (1 to 3600, default 5). Calls that come at the same time wait for the
lock and use the same VM.

The first start that uses a lock file writes an id into it. The client passes the id
to the launcher in `EXPIPE_START_ID`. A VM with an id serves the session only if the
lock file has the same id directly before and directly after it begins to listen;
otherwise it ends (`not_started`, reason `session_stopped`). So removing the lock file
takes back every start that is in progress. Clients that wait for the VM or for the lock
then give up at once: a call runs one-shot, `expipe --runtime start` exits 1, and no
marker is left. A VM launched without the variable, by calling the launcher directly,
does not look at the lock file. The variable is internal and not visible to expressions.

In the same way the client passes the id of its build in `EXPIPE_START_BUILD`. The VM serves
only requests with that id; see [builds](#builds). It compares the end of the id with the device
and inode of the directory that its own code comes from, as far as Erlang knows them (32 bits
each). If they differ, for example because a link was changed after the client had looked, it
serves no request: it answers the first one with code 7 and ends. A VM launched without the variable takes
requests of any build.

A failed attempt leaves the marker `SOCKET.nostart`. While it is less than 60
seconds old, calls go one-shot without another attempt. `expipe --runtime
start`, which the plugin runs when its key is pressed, ignores the marker. A
successful start and `expipe --runtime stop` remove it.

## Files

| Path | Created by | Content |
| --- | --- | --- |
| `SOCKET` | runtime | Unix domain socket, mode 0600 |
| `.XXXXXX` in the same directory | runtime | the socket for the moment before it gets its name `SOCKET`; six letters and digits |
| `SOCKET.lock` | client | the id of the start, mode 0600; locked while a client starts a runtime |
| `SOCKET.nostart` | client, after a failed start | empty, mode 0600; its time is the time of the failure |
| `SOCKET.log` | runtime, only with `EXPIPE_KEEP_LOG=1` | lifecycle log, mode 0600 |

The directory of the socket must be a real directory, not a symbolic link,
that belongs to the effective user and gives no permission to group or others.
The client creates it with mode 0700 when it starts a runtime, and so does the
runtime if it is still missing, but neither creates its parents or repairs an
existing directory: the client uses one-shot, the runtime refuses to start.

The path must fit into a socket address (104 bytes on macOS, 108 on Linux,
including the final zero byte). The plugin exports at most 100 bytes. The temporary
name has 7 characters. If it does not fit, because the name of the socket is shorter
than that in a directory whose path is almost too long, the runtime does not start and
calls run one-shot. The names of the plugin are longer.

A socket file that refuses connections is stale and is replaced. If it accepts
them, another VM serves the session and the new one ends. The runtime binds and
listens under the temporary name, sets the mode, notes device and inode of the file,
gives it the name `SOCKET` with a hard link, which fails if there is a file, and
removes the temporary name. So `SOCKET` never names a socket of a living VM that does
not listen yet, and each VM knows for certain which file is its own.

The client's lock lets one client at a time start a runtime, but VMs can still come up
at the same moment, for example that of an interrupted call and that of the next one.
Without a stale socket exactly one of them gets the name. With one, a VM can remove the
file of another that was linked in the instant between its last look at the stale file
and the removal. The other VM then finds that its file is gone or not its own, finishes
a running request, refuses new ones and ends without removing anything: one second
after its start, or, if a request was running then, at a later look (every 30 seconds).

A VM that is killed in the moment before the temporary name is removed leaves that file
behind. Nobody connects to it, no VM takes it for a stale `SOCKET` or uses its name, and
nothing in expipe removes it. It can be deleted when no runtime is starting. A file that is not a
socket of this user is left alone, and the runtime refuses to start.

A lifecycle log line has a time, the OS process id, an event (`started`,
`not_started`, `stopped`) and a reason from a fixed list. Each line is appended
in one write, so VMs that start for one socket at the same moment do not
overwrite each other's lines. The file is started again when it exceeds 64 KiB. The log is
kept when the VM ends, and no other part of expipe removes it.

## Transport and framing

The transport is a Unix domain stream socket. Every frame is a 4-byte
big-endian length N, followed by N bytes: one type byte and N − 1 bytes of
payload. N is at least 1 and at most 1 048 577 (1 MiB of payload). The
receiver closes the connection when N is outside this range.

All integers are big-endian. `bytes32` is a 4-byte length followed by that many
bytes.

## First frame

The client sends the first frame. Its payload starts with the magic `XP` and a
16-bit protocol version.

| Type | Payload after magic and version | Meaning |
| --- | --- | --- |
| `Q` | build: bytes32, cwd: bytes32, argc: u32, argc × bytes32, envc: u32, envc × bytes32 | Evaluate. The arguments are those of the one-shot CLI, the environment entries have the form `NAME=value`. |
| `S` | none | Status. |
| `T` | none | Terminate: accept nothing new, let a running request finish, exit. |
| `U` | none | Terminate unless in use. If a request holds the slot or waits for the warm-up, the answer is `N` with code 2, and nothing changes. Otherwise as `T`. |

The runtime closes the connection without a reply if the first frame lacks the
magic, has another type or is not complete within 5 seconds. A connection that
sends nothing is not an error. It counts neither as a request nor as activity.
More than 64 simultaneous connections are closed without a reply as well.

Replies:

| Type | Payload | Meaning |
| --- | --- | --- |
| `A` | empty | Accepted. The slot is held and the context is applied. |
| `N` | code: u8, UTF-8 message | Not started. Nothing was evaluated. |
| `I` | UTF-8 lines `key=value` | Reply to `S`, `T` and `U`. |

The runtime closes the connection after `N` and `I`.

| Code | Meaning |
| --- | --- |
| 1 | unsupported protocol version; the message names the supported one |
| 2 | busy with another request |
| 3 | the context cannot be applied, see below |
| 4 | the runtime is stopping, also because its files on disk have changed |
| 5 | malformed request |
| 6 | limit exceeded; reserved, not sent by this version |
| 7 | the client belongs to another build of expipe |

`I` contains `protocol`, `version`, `os_pid`, `started_at` (Unix seconds),
`uptime_ms`, `requests` (completed), `busy` (0 or 1), `idle_timeout_s`,
`memory_bytes`, `atom_count`, `atom_limit`, `max_requests`, `max_memory_mb`,
`max_atoms`, `session_pid` if a shell is watched, `build` (the id that the VM was started
with, missing if it takes requests of any [build](#builds)), `ebin` (the directory of the compiled
code), `code_changed=1` if a directory with the code was changed, so that the next `Q` would get
code 4 ([lifecycle](#lifecycle)), and `stopping=1` once the VM is ending. Readers must ignore unknown keys and split a line at its first `=`. But the plugin of
0.1.0-rc.1 divides lines at every `=` and fails if a part is missing, and a shell that was open
during an upgrade still has it. So `build` and `ebin` are left out if they are empty or contain
`=` or a line feed. Nothing depends on `ebin`: it only tells people where the code is. `S` and `T`
are answered while an expression runs.

### Versions

`S`, `T` and, from version 3 on, `U` keep their meaning in every version. A runtime answers them
for any version number and ignores additional payload. Only `Q` is checked. A client
that gets `N` with code 1 uses one-shot for this call and makes room for a matching
runtime, which the next call starts: it asks for the status on a new connection, and
unless that says `busy=1` or the client's own `protocol`, it ends the runtime
[if it is idle](#ending-an-idle-runtime). A busy runtime is left alone because `T` can end a
request that has blocked the file server ([lifecycle](#lifecycle)); a later call finds it idle. A client of version 2 sends `T`
without asking. No version is
translated into another: a runtime that never sent `R` would leave a client of
version 2 waiting, and a client of version 1 does not know the frame.

| Version | Difference |
| --- | --- |
| 1 | The client sent standard input as soon as it had `A`, whether or not the runtime needed it. Never released. |
| 2 | The runtime asks for standard input with `R`. Used by 0.1.0-rc.1. |
| 3 | `Q` begins with the id of the client's build, and there is the code 7. |

### Builds

Two builds of expipe can speak the same protocol and have the same version number. So `Q`
names the build of the client, and the runtime compares it with the one that it was started
with. The id has two parts, in hexadecimal digits with hyphens between all numbers. The runtime
only compares the bytes.

- The client's own file: device, inode, and the seconds and nanoseconds of its last status change
  (`ctime`). The time is needed because a file system can give the inode of a deleted file to a
  new one.
- The directory with the compiled code that the client's launchers would run: device and inode.
  Each launcher needs its module, `Elixir.Expipe.Runtime.beam` or `Elixir.Expipe.CLI.beam`. If
  `EXPIPE_EBIN` is set, that directory counts and must have both. Otherwise each launcher takes
  `<libexec>/../ebin` or `<libexec>/../_build/prod/lib/expipe/ebin`, the first that has its
  module, and the client looks for the same files. A directory without them says nothing about the
  build. In all these paths a link before `..` is followed first.

If a module is missing, or the two launchers would take different directories, the client has no
id. Then it does not connect and runs one-shot; `--runtime start` exits 1, and `--runtime status`
says `refuses=incomplete`.

If the ids differ, the runtime answers `N` with code 7 instead of giving the slot to the
request. Nothing was read or evaluated, so the client runs one-shot, with its own build.

- If no request holds the slot or waits for the warm-up, the runtime stops, and its socket is
  gone before the client has the answer. The next call starts a runtime of its own build. The
  client sends no `T`, which could reach that new runtime.
- Otherwise the runtime stays as it is, and the request finishes, however long it takes. The
  next call of another build that finds it idle ends it.

`expipe --runtime status` prints the block and adds a line of its own, `refuses=WORD`: whether
the runtime would refuse a call of this client even if it had nothing else to do. The word is
`protocol`, `stopping`, `build` or `code` (codes 1, 4, 7 and 4), `incomplete` if the client has no
id and would not ask, or `no`. The client compares
`protocol` and `build` with its own, as the runtime would. Without `build`, the build counts as
the same. This is one `S`, which disturbs no running request.

`expipe --runtime start` asks in the same way. With `no` it leaves the runtime as it is, busy or
not. Otherwise the client ends the runtime [if it is idle](#ending-an-idle-runtime) and starts its
own. If it is
busy, or does not answer within `EXPIPE_START_TIMEOUT`, the command exits 1 with the reason.

`make install` writes a new client, so it changes the id as well, also if the content is the
same. `make build` replaces the client only if its content has changed. New
compiled code in the same directory does not change the id; the runtime notices that by itself, see
[lifecycle](#lifecycle). Another directory with the code does, for example after a link that leads to it was changed. A client that is reached through symbolic links keeps its id. A change
of its status without new content, by `touch`, `chmod` or a new hard link, gives it another id,
which costs one start of the runtime.

### Ending an idle runtime

A request can begin after a status without `busy=1`. A `T` that comes then could cut it off. So
the client sends `U`, and the runtime decides in the step in which it also gives away the slot:
either the request has it, and the client gets code 2, or the runtime is stopping, and the
request gets code 4 and runs one-shot.

A runtime of version 2 does not know `U`. There the client first takes the slot itself, with a
`Q` of version 2 for the expression `byte_size()`. With the slot it sends `T` on a second
connection, and then closes the first one without having sent the input that the runtime asks
for, so nothing is evaluated. If the slot is taken, the answer is code 2 as well.

Otherwise only `expipe --runtime stop` and the plugin, when its shell ends or on `expipe-zsh unload`, send
`T` whatever the runtime is doing.

## After acceptance

| Direction | Type | Payload | Meaning |
| --- | --- | --- | --- |
| runtime to client | `R` | empty | standard input is wanted, sent at most once |
| client to runtime | `D` | 1 to 65 536 bytes | part of standard input, only after `R` |
| client to runtime | `Z` | empty | end of standard input, sent once, only after `R` |
| runtime to client | `O` | bytes | output for stdout |
| runtime to client | `E` | bytes | output for stderr |
| runtime to client | `X` | status: u8 | exit status, the last frame |

**The execution boundary is `Z`.** Before the runtime has received it, the
expression has not run. Afterwards it may have.

- The runtime sends `R` when the arguments and the syntax of the expression are
  valid. Usage errors, syntax errors, `--help` and `--version` are answered
  without `R`, so none of their input is read; see
  [below](#what-is-read-from-standard-input).
- `O`, `E` and `X` may arrive at any time after `A`.
- A client may still be writing `D` when `X` arrives. It must then read what
  is left up to `X`, also after a failed write, and must not read more of its
  standard input. The runtime discards unread
  input for up to one second after `X`, then closes.
- There is no time limit for the input, because a producer may be slow.
- `O` and `E` are sent in the order in which the expression wrote them. A slow
  reader slows the expression down.
- The slot is free before `X` is sent. When the VM is being replaced, its
  socket is already gone at that point.
- The client cancels by closing the connection. It must not shut down only its
  sending direction, because the runtime cannot tell that from a cancel.
- Any other frame, or a frame after `Z`, is a protocol error. The runtime
  treats it like a cancel. It does not check whether a `D` came before `R`.

### What is read from standard input

Standard input can be shared with programs that run after the call, as in
`{ expipe --help; cat; } < file`, so what a call reads matters.

- Without `R` the client does not read or poll standard input at all. This does
  not depend on timing.
- After `R` it reads up to the end of the input, at most 64 KiB at a time, and
  the next piece only when the socket has taken the one before. It reads only
  when nothing from the runtime is waiting, neither in its own buffer nor, when
  it last looked, in the socket. A frame that ends the call is therefore handled
  before the next read, and nothing is read after it.
- What was read cannot be put back. If the call ends while its input is being
  sent, because the runtime is lost or an `X` arrives early, the pieces sent so
  far are gone, and so is the one that the client holds or reads at that moment.
  How many these are depends on timing. The runtime itself sends no `X`
  between `R` and `Z`, unless the process of the request is killed.

### What a client does when the connection ends early

| State | Could the expression have run? | Action |
| --- | --- | --- |
| no `A` yet (no connection, `N`, end of file, no reply within 2 seconds) | no | run one-shot |
| `A` received, `Z` not sent, nothing read from standard input | no | exit 69, no retry; the message says that no input was consumed |
| `A` received, `Z` not sent, part of standard input read | no | exit 69, no retry; the message says that input was consumed |
| `Z` sent, no `X` | yes | exit 69, no retry |

The second state is not a reason for one-shot, although the input is still there:
the runtime may already have sent output, which the client has passed on. What
counts is whether the client has read a byte, not whether `R` has arrived.

A frame that has no place here counts as an early end. Otherwise the client
passes on the status in `X`, which is that of the one-shot CLI. It ends by
itself only for errors on its own descriptors: 141 when the reader of stdout
has gone away, 1 when stdout cannot be written or stdin cannot be read. Closing
the connection then cancels the request.

## Context of a request

Before it sends `A`, the runtime enters the request's working directory and
makes the environment of the VM equal to the request's. Variables missing from
the request are unset. Afterwards it returns to `/` and to the environment it
had at boot.

`ROOTDIR`, `BINDIR`, `EMU` and `PROGNAME` belong to the running emulator and
keep its values. So does `ERL_CRASH_DUMP_BYTES`, which is `0`: the VM reads it
at the moment it crashes, and a request must not be able to turn crash dumps
back on.

The request is refused with code 3, so that the client uses one-shot, when

- the working directory is not absolute or cannot be entered;
- an environment entry is not valid UTF-8 or cannot be set: the VM can only
  set text, while a fresh VM inherits the bytes;
- an argument is not valid UTF-8.

Entries without a name or without `=` are ignored. If a name occurs twice, the
first entry counts.

Everything else is the code of the one-shot CLI, with the same output,
diagnostics and exit statuses. `IO.puts/1` and similar functions write to the
request's stdout; `:stderr`, `:standard_error`, `:user` and log events go to
the request that holds the slot. Reading from standard input inside an
expression gives end of file. The limit of 20 log events applies per request.
Modules that an expression defines are removed after the request, and so are those that
it loaded from a file that is gone by then, unless the file belonged to the running
Erlang, Elixir or expipe. A module from a file that is still there stays loaded, also if the
file is deleted later.

### Environment of an expression

`System.get_env/0` and the programs that an expression starts see the variables
of the caller, in a warm and in a one-shot call. The exceptions:

| Variable | Warm | One-shot |
| --- | --- | --- |
| `ROOTDIR`, `BINDIR`, `EMU`, `PROGNAME` | of the VM | of the VM |
| `ERL_CRASH_DUMP_BYTES` | `0` | the caller's |
| `ERL_CRASH_DUMP_SECONDS` | the caller's | the caller's, or `0` if that is unset |
| `PWD` | the caller's | the caller's, or the physical directory if that is unset or wrong |
| `OLDPWD` | the caller's | the caller's, or missing if `/bin/sh` is bash, which drops it |
| `_`, `SHLVL` | the caller's | as left by `/bin/sh` |
| `SHELLOPTS` | the caller's | the caller's; if `/bin/sh` is bash, with `posix` and bash's default options added |
| other variables that `/bin/sh` manages itself, see below | the caller's | missing, or the value of `/bin/sh` |
| `PATH` that is not valid UTF-8 | such a request runs one-shot | the caller's behind the directories that serve to start the VM |
| `__EXPIPE_CWD`, `__EXPIPE_PWD`, `__EXPIPE_NAME`, `__EXPIPE_SAVED_*` | the caller's | reserved for the launcher and never visible; do not set them (a `__EXPIPE_SAVED_X` of the caller can set `X`) |

The variables that `/bin/sh` manages itself are different only if the caller has
exported them. They have lost the caller's value before the first line of the
launcher runs, so it cannot save them. Found by exporting about 60 such names and
comparing both modes on macOS:

- bash 3.2 as `/bin/sh` (macOS): `PS1`, `PS2`, `PPID`, `RANDOM`, `LINENO`, `HISTCMD`,
  `COMP_WORDBREAKS`, `BASH_COMMAND`, `BASH_SUBSHELL` and `BASH_VERSINFO` are missing;
  `IFS` is space, tab and newline; `OPTIND` and `OPTERR` are `1`; `BASH` and
  `BASH_VERSION` are those of `/bin/sh`; `POSIXLY_CORRECT` is `y`.
- dash (the launcher, `elixir` and `erl` run by the `/bin/dash` of macOS): `IFS` is
  space, tab and newline; `OPTIND` is `1`; `PPID` is that of the launcher; variables
  whose names are not shell identifiers are missing, such as `a.b` and the functions
  that bash exports (`BASH_FUNC_name%%`).

Other shells and newer versions of bash were not compared.

An exported `SHELLOPTS` also applies to the launcher and to the script `elixir` if
`/bin/sh` is bash. With `xtrace` or `verbose` a one-shot call prints their lines to
stderr, and with `allexport` bash 3.2 prints `SHELLOPTS: readonly variable`. With
`noexec` or `keyword` no such script works: a one-shot call evaluates nothing.

macOS adds `__CF_USER_TEXT_ENCODING` to the environment of some programs.
Other variables of a one-shot call that are not valid UTF-8 are inherited as
they are, unless they have a name that the launcher or the script `elixir` uses.

## Lifecycle

The VM listens first and then evaluates a few fixed expressions, so that the
first request does not have to load code. A request that arrives during this
warm-up waits for its end; status requests do not.

The VM stops accepting and ends

- after `T`, after `U` if it is idle, and after SIGTERM or SIGHUP; the signals do not wait for a running request. SIGTERM
  is certain to work only once the VM listens: early in the boot Erlang may ignore it,
  and the VM then serves normally and ends for any other reason listed here or after
  another signal;
- when no request arrived for the idle timeout; `S` does not count;
- when the shell it serves no longer exists (checked every `EXPIPE_SESSION_CHECK`
  seconds); a running request finishes first, unless its client has gone as well;
- when a client of [another build](#builds) asks for an evaluation and no request is running;
- when a directory with the code of its Elixir, Erlang or expipe was changed. It looks when
  a request arrives, which it then refuses with code 4, and after a call that
  failed. Such a call gets no `X`: the runtime sends an explanation as `E` and
  closes, so that the client reports a lost runtime (exit 69). It looks only at the
  directories, so a new time, attribute or unrelated file there counts as well;
- when its socket file is gone or belongs to another VM (checked one second
  after the start and then every 30 seconds, between requests);
- when one of these conditions holds after a request (*recycling*):
  - the configured number of requests is reached;
  - the VM uses more memory or more atoms than configured;
  - a process or port that the request created is still there about 20 ms
    after the evaluation;
  - the request was cancelled while its expression was running;
- when a process of the runtime itself has failed.

An expression can block Erlang's file server, for example with `File.read/1` on a
FIFO that nobody writes to. The VM ends all the same:

| Event | The VM ends |
| --- | --- |
| the client goes away, SIGTERM, SIGHUP | at once |
| the shell and its client are gone | at once, because the client is |
| `T`, or the shell is gone but the client is not | files at once; the VM when the file server has not answered for 3 seconds. The request ends without `X`, and the client reports 69 |
| the request ends, but leaves the file server blocked | after the answer, which this delays by one second |

No running request is ended for being slow while its client is there and the VM is
not stopping. The idle timeout does not apply to it. If a step of the cleanup after a request
or the removal of the files takes longer than 3 seconds, the VM ends without it and
leaves files behind that it cannot remove. That happens when the expression has blocked
every thread for file access as well, the process of Erlang that loads and removes code, or
one of the output devices, for example with `:sys.suspend(:user)` or an I/O request whose
function does not return. The call then has its output but gets no `X`, and the client
reports 69. The time does not run while output waits for a client that is there, however
long its reader pauses, or while some is still being sent. The wait for the last log
events has a limit of its own, 15 seconds at most, while the client is there, and comes
before the 3 seconds for the devices.
Removing the modules that an expression defined counts as one step for each module, so
a call with many of them keeps its result on a slow machine. When the client has gone,
the rest of the cleanup has 3 seconds, also when the client leaves after the result.

The preparation of a request, from taking the slot until its arguments and expression are
parsed, has 3 seconds as well: an earlier expression can block what it needs after its own
call was over. The VM then ends without having sent `R`, and without `A` if the file server
is blocked. Parsing, the messages about it, the input and the evaluation have no limit.

A request that reaches a limit or leaves something behind is answered normally. The VM
leaves its socket before it sends `X`, so the next call starts a new VM. Nothing is
replayed.

After a cancelled evaluation there is nobody to answer, and the client does not wait. The
slot stays taken until the cleanup is over; then the VM leaves its socket. A request that
arrives before that gets `N` with code 2 or 4, or its connection is closed. Its client runs
one-shot and starts no VM. The first call that finds no listener starts a new one. This
takes some milliseconds as a rule; the 3 seconds above are the limit. If the client goes
before the end of its input, nothing was evaluated: the slot becomes free after the same
cleanup, and the VM stays.

A call that is over can still have output on its way, because the reader of the
pipeline is slow or pauses, like a pager. The VM has left its socket then, but it ends
only when the client has taken everything up to `X`, or has gone. There is no limit for
that. Until then it keeps its memory and accepts nothing, and a new VM can serve the
session. This holds for every reason to end except a signal, a VM that fails or is shut
down from inside, and the deadlines above. Other connections, for example one that sends
nothing or does not read a refusal, get 1.5 seconds.

On every orderly exit the runtime removes the lock file and the socket file and
then stops listening, in this order, so that it never removes files of its
successor. It removes nothing if the socket file is no longer its own. After a
crash, a kill or `System.halt/1` in an expression, the stale socket file remains
until the next start or `expipe --runtime stop`.

`expipe --runtime stop` removes the lock file, which takes back a start in progress
(see [above](#how-the-client-starts-it)); a VM that is still booting ends as soon as
it has booted, and `stop` does not wait for that. If there is a socket, it sends `T`,
waits up to 5 seconds until the socket file is gone, and removes a stale socket. If
the file is still there, it connects once more: a socket that nobody listens on counts
as stopped, and a runtime that is there gets a second `T`. A running request finishes
after that, unless it has blocked the file server, and its output is delivered; `stop`
does not wait for either. The plugin runs this command when
the shell exits and on `expipe-zsh unload`. A shell that ends without it, for example
killed, is noticed by the VM itself, see above.

## Trust

The protection is the private directory: whoever can connect can run code as
the user. This is the same trust as in a shell of that user. The runtime checks
the directory before it listens. The client checks the directory and the socket
before it connects, and then the user id of the process at the other end. The
protocol has no authentication, and there is no sandbox: an expression has the
rights of the user, can read the VM's memory, and can stop or damage the VM for
the calls that follow in the same session.

## What needs one-shot

Use the one-shot path for expressions that depend on one of these:

- a terminal: stdout and stderr of an expression are never a terminal, and
  there is no controlling terminal;
- output that bypasses Erlang's I/O system, such as `:erlang.display/1` or a
  NIF that writes to descriptor 1; the VM's own descriptors are `/dev/null`;
- variables that are read when a VM boots (`ERL_*`, `ELIXIR_ERL_OPTIONS`,
  `ERL_LIBS` other than at the start of the runtime, the locale of the VM);
- the umask, resource limits and priority of the calling shell: the VM keeps
  those of the process that started it;
- stopping the VM: `System.halt/1`, `System.stop/1` and `:init.stop/0` end the
  resident VM, and the call usually exits 69 instead of the given status;
- a clean VM: application environment, `:persistent_term`, Logger settings,
  started applications, replaced modules and modules loaded from a file that still exists
  after the call last until the VM is recycled;
- `~/.erlang` running anew: it runs when a VM starts;
- running at the same time as another call of the session; the client falls
  back by itself in this case.

Programs that an expression starts run in sessions of their own, in both modes.
After a cancel they are not signaled; they see their pipes to the VM close.
