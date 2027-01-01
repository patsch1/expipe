# expipe design notes

Notes for contributors on how expipe works and why. The behavior itself is
specified in [SPEC.md](SPEC.md), the protocol of the resident runtime in
[PROTOCOL.md](PROTOCOL.md). Where a note compares with an earlier version, it means a
development version from before the first public one.

## Components

| Part | File | Role |
| --- | --- | --- |
| Zsh plugin | `expipe.plugin.zsh` | Key widget, boundary scanner, Enter lowering, recall hooks, session of the resident runtime |
| Native client | `client/expipe.c`, built to `bin/expipe` | Hands a call to the resident runtime, or replaces itself with the one-shot launcher |
| One-shot launcher | `libexec/expipe-oneshot` | POSIX `sh`; finds the compiled code and `elixir`, starts one VM for one call |
| Runtime launcher | `libexec/expipe-runtime` | POSIX `sh`; starts the detached VM of a session |
| Resident runtime | `lib/expipe/runtime.ex`, `lib/expipe/runtime/` | Socket, single execution slot, context, output devices, limits |
| CLI | `lib/expipe/cli.ex` | Arguments, orchestration, exit codes, diagnostics |
| Evaluation | `lib/expipe/eval.ex` | Parse, validate, evaluate `input \|> EXPRESSION` |
| Input | `lib/expipe/input.ex` | Read stdin to EOF as bytes, validate UTF-8 |
| Helpers | `lib/expipe/helpers.ex` | `lines/1`, `json/1`, `to_json/1` |
| Rendering | `lib/expipe/render.ex` | Result to output text |
| Logging | `lib/expipe/log.ex` | Logger to stderr with bounded one-line output; IO driver failure reasons |

`bin/expipe` is a build product: the native client, or a symlink to the one-shot
launcher if there is no C compiler. The CLI does not depend on the plugin. The
plugin only rewrites the command line and starts and stops the runtime; it never
evaluates anything itself.

## Lowering on Enter

The plugin wraps `accept-line`. When the buffer contains a top-level ` |> `,
the wrapper replaces the buffer

```text
printf abc |> String.upcase()
```

with

```text
printf abc | expipe '|>' 'String.upcase()'
```

and calls the previous `accept-line`. Zsh then parses and runs that line as
usual, in the same shell. This is the smallest design that keeps the
producer's semantics: aliases, functions, variables, redirections, job
control, `pipestatus` and `PIPE_FAIL` all behave as for any pipeline, and the
producer runs exactly once. No second shell is involved and the suffix is
never parsed as shell syntax: it is one single-quoted word, built with
`${(qq)...}`. Under `emulate zsh` that writes `'` as `'\''`, which is valid
with and without `RC_QUOTES`, and single quotes keep history expansion out of
the suffix. The quoted `'|>'` is an ordinary argument that the CLI treats like
`--`; it makes the entry recognizable as a candidate on recall.

The CLI appears as the bare word `expipe` when `EXPIPE_BIN` is unset and the
word would run the same file anyway; otherwise the quoted absolute path is
used. Lines without a boundary go to the
previous widget untouched.

Other accept widgets (`accept-line-and-down-history`, `accept-and-hold`,
`accept-and-infer-next-history`) would hand a `|>` line to stock Zsh, where
`|>` means "pipe into a redirection" and can create or truncate a file. They
are wrapped by a guard that refuses such a line with
`expipe: press Enter to run a |> line`. The guard applies the history check
below as well, so a history event that expands to a `|>` line is left
expanded in the buffer and refused the same way.

History expansion is the other way a `|>` line can reach stock Zsh: Zsh
expands `!!` or `^old^new` only after the widget has returned. Entries written
by the plugin are harmless, but a history file can hold raw `|>` lines from an
earlier development version or from a shell without the plugin. With
`BANG_HIST` set, the Enter widget therefore expands a buffer that contains a
history character from `histchars` itself (`.expand-history`) and scans the
result. If the result contains a boundary or an attempt at one, or if the
buffer has a boundary and a history event in the producer, the expanded line
stays in the buffer with `expipe: history expanded; press Enter to run`, like
`HIST_VERIFY`. Otherwise the buffer and cursor are restored exactly and Zsh
expands the line as usual. On a continuation line the trial includes the lines
already entered, because they decide which quotes are open; a hit is refused.

In continuation lines, any `|>` in `PREBUFFER` or the current line that is not
shown to be data is refused with `expipe: |> works on a single line only; press Ctrl+C to
cancel the continuation lines`, because the earlier lines can no longer be
edited.

A widget that calls `zle .accept-line` skips all of this. As a last stop, the
`zle-line-finish` hook lowers a valid `|>` line. The hook cannot keep the editor
open, so for a line that Enter would not run it prints the message, puts the
text on the editor buffer stack (`print -z`) and leaves Zsh an empty line. Nothing
runs or enters history, and the text is in the editor at the next prompt. A
history event that expands to a raw `|>` entry is treated the same way, with the
expansion as the text. On a continuation line the hook does nothing: the
earlier lines have already been read, and an empty line would not cancel them.

What a widget cannot cover: `r` or `fc` on a raw `|>` entry, and any shell
without the plugin. SPEC section 5 states the risk.

## Boundary recognition: prefixes only, with Zsh's lexer

A mixed line is not valid Zsh and not valid Elixir, so neither parser can
read it whole. A raw substring split fails as soon as `|>` appears inside a
quoted string, which a preliminary experiment confirmed. Re-implementing
Zsh's quoting rules would drift from the real shell, especially with options
that change lexing.

The scanner therefore lexes only prefixes of the buffer, with Zsh itself:
for each candidate `|>` from the left, it lexes the text up to and including
the marker with `${(z)...}` (or `${(Z:c:)...}` when `INTERACTIVE_COMMENTS`
is on, so a comment is one token). The candidate is the boundary exactly when
the last two tokens are `|` and `>`. The suffix is never lexed. The lexing runs with the
user's lexer-relevant options copied in (`SH_GLOB`, `KSH_GLOB`,
`IGNORE_BRACES`, `IGNORE_CLOSE_BRACES`, `CSH_JUNKIE_QUOTES`,
`INTERACTIVE_COMMENTS`).

Quotes, escapes, comments and substitutions glue the marker into a longer
token. That alone does not make it data: Zsh executes the `|>` in
`x=$(cmd |> word)`. `_expipe_data` and `_expipe_word` therefore walk the token
from the left, skip every quoted string and substitution that is complete
before the marker, and look into the first open one. The lexer again decides
where a construct ends: a sentinel word appended after it is a token of its own
only then. A substitution body is analyzed as a new command line, with the
backslash level of backticks removed. The marker is skipped only if this shows
that it is data. An executable marker refuses the line, and so does every case
in which Zsh's lexer and its later evaluation can disagree (`$((` that falls
back to a subshell, flags such as `${(e)...}`, heredoc bodies). A wrong refusal
costs a message; a wrong pass could overwrite a file. SPEC section 2 lists the
known wrong refusals; ACCEPTANCE.md describes the random comparison with stock
Zsh that found many of these cases.

The tokens before the boundary are then classified by `_expipe_producer`: a pipeline
whose stages are simple commands or groups. Lists outside of a group, background jobs,
heredocs, other compound commands, array assignments and shell code over several lines are
refused with a message, before anything runs
([the reasons](#groups-lists-and-several-lines)). An operator glued to the marker (`||>`, `>|>`, `&|>`) is refused as ambiguous,
because stock Zsh would redirect into a file named after the suffix.

The § key uses the same lexer: it inserts ` |> ` only when a sentinel word
appended to the text left of the cursor stays a separate token, that is, at
shell top level. Elsewhere on the shell side it inserts a literal §.

After the boundary Zsh's lexer is of no use, because the text is Elixir.
`_expipe_term` reads the text between the boundary and the cursor once from the
left. It keeps a stack of what is open (brackets, quotes, sigils,
interpolations) and whether the last token completes a term, and answers one
question: would an operator make sense here? It is no parser and does not check
the expression. An uncertain case counts as no, because the two mistakes do not
cost the same: a literal § is visible and Elixir reports it, while an operator
inside a string or a regex silently changes what the expression does. Asking
Elixir itself would need a running VM for a key press. The text is cut into
tokens first, since taking each one off a string copies the rest every time. The
cut runs in a function of its own: with its memory kept until the end, the loop
took 10 to 20 times longer at some lengths (1.4 s at 9,528 characters, 0.09 s
without). On a line of 2,000 characters the widget takes 9 to 12 ms, and up to
26 ms if the text is one deep nest of brackets. It took 1 ms when the key was always
literal after the boundary.
With more than 2,000 characters after the boundary the key is literal without a
look. The scanner was compared with Elixir's own tokenizer on every prefix of the
example lines and on random token sequences; SPEC section 1 lists the cases in
which it is wrong.

## Groups, lists and several lines

Up to 0.1.0-rc.1 the shell part was one simple command or pipeline, and the whole line one
physical line ([#3](https://github.com/patsch1/expipe/issues/3)). This is what was found for
each further form, and what was decided. The statements about Zsh were checked with 5.9 and 5.9.3
on macOS.

| Form | What one expects | What Zsh does with the same pipeline | Decision |
| --- | --- | --- | --- |
| `(a; b) \|> f()` | f gets the output of both | the same: `(a; b) \| c` | supported |
| `{ a; b; } \|> f()` | the same | the same. Zsh runs the group in a child process, as every stage of a pipeline but the last: `cd`, assignments and `exit` in it do not reach the shell | supported |
| `a && b \|> f()`, `a \|\| b`, `a; b` | often: f gets the output of both | the pipe belongs to `b` only; `a` writes to the screen, and f does not run at all if `a` fails | refused; write a group |
| `a & b \|> f()` | unclear | `a` is a job of its own, the pipe belongs to `b` | refused |
| `a \|>⏎ f() \|>⏎ g()`, or `\|>` at the start of the next line | one expression, as in an Elixir file | no counterpart | supported if the lines are clearly one expression |
| `a⏎ \|> f()` | the same as on one line | the newline ends the command `a`; a line cannot begin with `\|` | refused |
| `(a⏎ b) \|> f()` | f gets the output of both | the newline is a `;` | refused; write `;` |
| `for`, `while`, `if`, `case` before `\|>` | f gets all output | the same | refused; the CLI takes them |
| `a <<E \|> f()`, then the body | the body is the input of `a` | the same | refused; `<<<` or the CLI |

More on what matters for each of them:

| | Groups | Lists | Expression over several lines | Heredoc |
| --- | --- | --- | --- | --- |
| Status, `pipestatus` | the group is one stage; its status is that of its last command | of the pipeline after the operator; if that does not run, of `a`, with one element | as on one line | as on one line |
| Side effects | none in the shell, for both kinds | `a` runs in the shell itself, so `cd x && ls \|> f()` stays in `x` | none | none |
| History | one entry, `(a; b) \| expipe '\|>' 'f()'`; valid in every shell; Up shows the typed line | would be one entry | one entry, whose quoted word holds the newlines; Up shows the lines as typed | the entry would end with the body, not with the call, so Up could not show the typed line |
| Quotes | Zsh's lexer finds the closing bracket, so `(printf ')')` is no problem | no problem | a string can go on over lines | the lexer reads the body as commands, so a quote in it changes what follows |
| Unfinished input | `(a \|> f()` is refused and stays in the editor | | `f() \|>⏎ g(` is refused and stays in the editor | Zsh asks for the body after the line has been accepted |
| Unambiguous | yes | no | if a line cannot also be the next command | no: is the next line body or expression? |
| Other plugins | nothing special | nothing special | Zsh leaves a paste, or Alt+Enter, in one buffer; tested with highlighters and suggestions | the body comes at the `PS2` prompt, where the first line can no longer be changed |

**Lists.** `a && b |> f()` has two meanings that both make sense: that of the shell, and "all of
it". There were three options:

- *Refuse it* and ask for a group. Nothing runs, and `(a && b) |> f()` says which one is meant.
  This is the present state.
- *Follow the shell.* The lowering would be trivial. But who expects the other meaning gets
  a part of the data without any message, and `false && a |> f()` prints nothing at all.
- *Add the group silently.* It would change the meaning of the shell part: `cd x && ls |> f()`
  would no longer change the directory. It also could not be told from the first one in the
  history.

**Groups.** `_expipe_producer` goes over the tokens of Zsh's lexer once. It keeps the open
brackets and whether a command may begin, must begin or cannot. A bracket is a group only where Zsh
looks for a command; elsewhere it is part of a pattern or an error. In the group it accepts what it
accepts outside, plus `;`, `&&` and `||`. It is stricter than Zsh in places: reserved words,
`[[ ]]`, functions, `always` and `&` are refused, because the tokens alone do not show where such a
construct ends (`(case x in a)`). A mistake here cannot make a file: the generated line holds no
`|>` outside of quotes, so the worst case is a syntax error from Zsh. A test compares random
sequences with Zsh itself.

**Expressions over several lines.** The danger is a paste of two commands:

```text
printf abc |> f()
rm notes.txt
```

As Elixir that is one expression and then another one. expipe rejects it, but only after the first
command has run, and nobody meant the second line as Elixir. So `_expipe_term`, the scanner behind the
key, reads the text and accepts a line break only inside of brackets or quotes, after an operator, or
before a `|>`. A shell command cannot begin with that. A line that ends with `;` or a single `&` is refused.
The expression must also be complete at the end. All in doubt is refused: comments, `"""`, a `do ... end`
outside of brackets, and more than 10,000 characters. Elixir's other operators at the start of a line,
such as `||` and `<>`, are not accepted: `&&` and `||` could belong to the shell.

What this does not do: Enter after `cat file.json |>` does not open a second line. It is refused, as before;
Alt+Enter makes one, or in vi mode Ctrl+V Ctrl+J. Opening a line on Enter would suit the form well, but it changes what Enter does, and an
expression that is only wrong would then look like one that is not finished. At a `PS2` prompt
every `|>` stays refused, because Zsh has read the earlier lines already and Up would bring them back in pieces.

A shell command over several lines was left out because its newlines are part of the shell code:
`a⏎ |> f()` would need the newline removed, so recall could not show the line as it was typed.

## History

The plugin does not touch history. Zsh records the accepted buffer, which is
the generated command, so history options, other `zshaddhistory` hooks, `r`,
`fc` and other shells see an ordinary pipeline. An earlier version stored the
typed line with `print -s` and hid the generated one. That bypassed other
hooks, and a replayed entry was a pipe into a redirection.

Recall turns the stored command back into the typed line. The marker `'|>'`
only identifies candidates, because any program can be called with these
arguments. `_expipe_recall` lexes the entry, builds the typed line, scans it, and
lowers it with the same `_expipe_cli` and `_expipe_lower` that Enter uses. It shows
the typed line only if the result equals the entry byte for byte. An entry of
another program, or of another CLI than the current one, therefore stays as
stored and runs what it names; SPEC section 5 lists when that happens. A list of
known CLI paths, or a look at the file, was not used: it would need state or
file access, and could still be wrong. The CLI lookup runs after the test of the
shape, so ordinary entries do not pay for it, and it does not fork. A blank after
`|>` survives because `_expipe_lower` drops only a single space before a
non-blank.

Four hooks are installed with `add-zle-hook-widget`:

| Hook | Purpose |
| --- | --- |
| `zle-history-line-set` | Marks that the editor moved to a history entry |
| `zle-line-pre-redraw` | Converts a marked, unmodified entry; keeps the name of the last key's widget; after Enter, checks that the [display](#why-the-typed-line-on-the-screen-is-optional) works |
| `zle-isearch-update` | Only shows that an incremental search is active; no conversion then |
| `zle-line-finish` | Lowers a valid `\|>` line that bypassed `accept-line` and withholds one that Enter would not run; marks the next line, which may start as a history entry |

The conversion waits for the redraw because some widgets, such as
`history-beginning-search-backward` and incremental search, set the cursor
after the first hook, from the length of the stored text. The typed line is
shorter, and Zsh crashes when the cursor lies beyond the buffer.

Frameworks replace special widgets with a plain `zle -N`, and highlighters wrap
Zsh's dispatcher. A one-time `precmd` hook therefore checks the four hooks again
before the first prompt after loading. If the dispatcher is not in place, it is
put back and what was there becomes a hook with a free name, so that a second
repair keeps the first saved hook. It then runs last and sees that name in
`$WIDGET`, and it stays after unload, because it is not expipe's. Passing a
wrapped dispatcher to `add-zle-hook-widget` instead would make it call itself.

One `precmd` hook stays, mainly for pasting. `bracketed-paste-magic` replays pasted text
as keys, and with a multibyte key bound that loses or blocks characters, so the key
has its previous binding while the function runs. For that, `_expipe_paste` replaces
it in every widget whose function it is, also in the copy that another plugin has
wrapped, and calls it. The widgets are looked up before each prompt,
because a framework can define them at any time, and `unload`
puts the original back. All widgets are looked at, whatever their names are: an earlier version
took only those with `paste` in the name unless the number of widgets had changed, and missed one that
got the function later. That takes about 0.5 to 1.2 ms, depending on the number of
widgets, and nothing if `bracketed-paste-magic` is not defined. A
search of `$widgets` by value would be faster, but Zsh can crash there after a widget with a key
was deleted. A user's widget can still have saved the function name, so
`unload` leaves a function `_expipe_paste` that only calls `bracketed-paste-magic`.
The rejected alternatives:

- Functions in the `paste-init` and `paste-finish` styles, as in an earlier version.
  Zsh has no way to add to a style: writing one replaces what a dynamic style
  (`zstyle -e`) computes, and hides a style that is set for a pattern. A
  separate, more specific context does not help, since Zsh uses the best match only.
- A widget of its own on the key sequence of a paste. Incremental search and
  `execute-named-cmd` recognize a paste by the widget `bracketed-paste`, so pasting
  there would break.
- A wrapper around whatever `bracketed-paste` is. Two plugins that wrap a widget
  again before each prompt add a layer each time, and a wrapper that another one
  has wrapped cannot be removed.

The second of two presses of the key becomes a literal key. `LASTWIDGET` in the
key's own widget cannot tell that: Zsh 5.9 leaves the name of a widget there that a
`zle -F` handler has called, such as an asynchronous suggestion (5.9.3 restores
it). The redraw hook runs after each key and not after such a handler, so the name
it sees is the right one. Without that hook, `LASTWIDGET` is used.

If a hook is still missing, for example because a widget was replaced later or because
`SH_GLOB` disabled the dispatcher, recall shows the stored command, which is
safe to run.

### Search

Zsh's incremental search and its prefix searches compare with the stored text, in C. A hook
is told about a match, but cannot change what is compared. Ways to make `Ctrl+R` itself find
`|> lines` were considered and rejected:

- Storing the typed line, or both lines: the entry must stay safe to run with `r` and `fc`,
  and additional entries are not wanted.
- Loading a changed copy of the history for the search (`fc -p`): the search then stands in
  another list, and leaving it, sharing the history and an interrupt in between would all
  need care for a small gain.
- Replacing the widget behind `Ctrl+R`: it often belongs to a tool such as fzf or Atuin. These
  read the history list or a database of their own, with the stored command.

So there are two widgets that the user can bind, `expipe-history-search-backward` and
`-forward`. `_expipe_find` compares with the line that recall would show, using the same
function `_expipe_view`. Converting an entry is the expensive part, and so is looking up one entry by
its number, for which Zsh walks along the list. Therefore `_expipe_pattern` makes one pattern
for the stored forms in which the searched text can occur: in an ordinary entry, before the
boundary, in the quoted expression, or across a boundary. Zsh compares the whole list with it in
one step. Only what matches is converted, to be sure. An ordinary entry can look like one of
expipe, for example with `true &&` in front; recall shows it as stored, so the search has to find
it as stored. Where the pattern cannot tell, the conversion does. After 100 different entries that turned
out to be something else the search stops, says so, and goes on from there at the next
press of the key. A test compares the results with a look at every single entry. The time grows with the number
of entries, not with its square ([figures](ACCEPTANCE.md#cost-of-the-search-2026-12-31)).

`_zsh_autosuggest_strategy_expipe` uses the same pattern for zsh-autosuggestions. That plugin
calls it only if the user names it in `ZSH_AUTOSUGGEST_STRATEGY`, but then at every key. So it
takes the newest match, for which Zsh stops reading, and looks at the newest 20,000
entries only: the pattern also matches the text of one entry just beyond that distance. The number of the
match tells whether it is near enough. If the same text comes again later and hides
other matches, another entry is taken, and after three the whole list is read. A cache was not used,
because the plugin usually calls a strategy in a process of its own, which then ends.

## Choosing a key

`expipe-zsh key` runs as a command at the prompt, not in a widget. The terminal treats some
keys itself then: Ctrl+C and Ctrl+Z send signals, and on macOS Ctrl+O and Ctrl+V are
swallowed. So `stty` switches that off while the key is read, and the old settings come back in
an `always` block. Under `ttyctl -f` Zsh undoes what a command does to the terminal, so the
freeze is lifted for that time. The bytes are read with `sysread`,
which returns what has arrived, takes a time limit and does not touch the terminal. Rejected: `vared` with a widget that
reads the key. The line editor sets up the terminal as needed, but also runs the hooks of every
prompt theme and plugin.

**What must not reach the line editor.** Whatever the command leaves unread, Zsh takes for typing
at the next prompt, and runs its lines. A time limit cannot prevent that, because a paste can pause
for any time. So the command switches bracketed paste on, and reads a paste to its closing marker.
SIGINT from outside does not come with the input, so it says nothing about where the input ends,
unlike a Ctrl+C character: half a marker can have arrived. By default it also ends the running
function. An `always` block could read on then, but a second SIGINT can end that one, too. A
trap function of the user, such as `TRAPUSR1`, does the same with any signal if it returns a
failure: it ends all functions that run, and no nesting of `always` blocks holds against enough
signals. So for SIGINT and every signal that has a trap, a trap that is local to the question only
notes the signal. When the input is over, expipe sends it to the shell again, for the trap of the
user or to end the command line. The list of the traps comes from `trap`, through a temporary file,
because `$(trap)` leaves out those that are not functions; without the file only functions are
found. Without
markers, text that pauses looks like typing. If more than one key came, or an unfinished
sequence, which can be half of the opening marker, the command therefore stays and drops
everything until Ctrl+C. One pressed key that is refused gives the prompt back at once: the rest of a
paste could follow there, too, but it cannot be told from what the user types next. Rejected:
a longer time limit, and Ctrl+C after every refusal, which would be a second key press after each
common mistake.

A hangup does not run `always` blocks, but Zsh runs its exit hooks. The one of expipe gives the terminal its
settings back first. No trap for SIGHUP is set, so that of the user stays.

Half a second is the limit for the next byte of a sequence, a little more than Zsh's own
`KEYTIMEOUT` of 0.4 seconds. The final byte of a sequence is recognized, so a normal key does
not wait for it; only Esc alone and incomplete sequences do. Then 0.05 seconds without a further
byte show that it was a single key.

The arrow keys, Home and End are refused for a second reason: many configurations switch
the terminal to application mode while a line is edited, and these keys send something else then
(`^[OA`) than while a command runs (`^[[A`). The chosen key would not work.

### Why there is no second default key

Many keyboards have no §, so Ctrl+X followed by p (`^Xp`) was tried as a second default during the
development after 0.1.0-rc.1. It was bound only in those of `emacs` and `viins` where neither
`^Xp` nor `^X` was in use when the plugin was loaded. In Zsh 5.9 and 5.9.3, after `compinit`,
and in the plugins of the compatibility suite nothing uses `^Xp`; the bindings of Prezto, fzf and
Atuin were only read. All the same it changed what other keys do:

| Case | Without the second key | With it |
| --- | --- | --- |
| `^X` is bound in `isearch`, a keymap that Zsh asks first during an incremental search; Ctrl+X, then p in a search | the action of `^X`, then p | inserts the operator |
| `^X` is bound to a macro after the plugin was loaded; Ctrl+X, then p | the macro, then p | inserts the operator; `^X` alone waits for `KEYTIMEOUT` |
| A longer shortcut such as `^Xpa` exists; `bindkey` calls `^Xp` undefined | Zsh waits for the a | `^Xp` is a shortcut itself, so a slow a can come too late |
| `viins`, where no sequence begins with `^X`; Ctrl+X, then y | y is inserted | y is swallowed |

It also made loading slower: the check needs one more fork. The median time to source the plugin
in a fresh shell was 1.0 ms longer with it than without it in Zsh 5.9, and 1.2 ms in 5.9.3 (100 shells
each, alternating, one Apple silicon Mac, 2026-12-31).

The first three could be checked at load time only in part, because bindings can come later, and
the last one follows from every new prefix. A default must not take or delay a key that somebody
uses, so there is none. Whoever wants Ctrl+X, then p, chooses it: `expipe-zsh key`, then the two keys, or
`EXPIPE_KEY='^Xp'` above the `source` line. The effects in the table are then a choice.

## Loading

Sourcing parses one command at a time, so the plugin first saves the user's
options, switches to `emulate zsh` with `NO_ALIASES`, and restores every
option at the end of the file (not in a function, where `LOCAL_OPTIONS`
would undo the restore). Its own builtins are quoted (`'builtin' 'emulate'`)
until aliases are off. The result is a silent load that leaves options and
aliases as they were, tested with `KSH_ARRAYS` and the other options and
aliases listed in SPEC section 1.

## Why the typed line on the screen is optional

Zsh reads the buffer after `accept-line`, so it must then hold the generated command.
But Zsh also draws the buffer after that, twice: once when the widget has returned, and
once more after the hook `zle-line-finish`, when it leaves the editor. So the screen shows the
generated command, and that is the default.

With `EXPIPE_DISPLAY=typed` the screen keeps the line as it was typed. This was the default for a
while during development. Reviews then found wrappers of `accept-line`, written for the purpose,
under which only this display let Zsh run the typed line, with `|> word` as a redirection, or lose
it. The plugins that are tested here do nothing of that kind, and the cases found are corrected.
But a display is a convenience, and running the wrong line is not a price for it. Until it has
been used in practice for some time, it is the user's choice.
The default takes the shortest way: the command replaces the line in the buffer, and nothing
else is prepared, saved or taken back.

The rest of this section is about `typed`. The plugin separates what is drawn from what is read,
with means of the line editor only. It counts no rows and sends no escape sequences:

1. The generated command goes into the buffer. The widget that was on `accept-line` before
   runs in a function with a `local BUFFER` that has the typed line, because it can draw:
   zsh-autosuggestions does, if expipe was loaded after its start. When the function ends,
   the buffer has the command again. Then `_expipe_hold` notes the line as pending, puts one
   blank into the buffer, shows the typed line as `PREDISPLAY`, with its colors, and puts
   `_expipe_show` in the place of the widget `zle-line-finish`, for this one line.
2. Zsh draws the line, which looks the same, and calls `zle-line-finish`. `_expipe_show`
   gives the widget back to its owner, puts the command into the buffer, and calls the widget.
   All other hooks run, find the typed line in `BUFFER`, and may redraw the prompt.
3. Then `zle -R` and `zle -I` make Zsh draw the line and leave it *now*. Zsh notes that this
   is done and does not repeat it.
4. The buffer has the generated command again. Zsh reads it.

An earlier prototype that redrew the line broke with transient prompts. The failure comes back
if step 3 is `zle -I` alone: the line is on the screen twice, typed and generated. The reason
is in the source of Zsh 5.9: `zle reset-prompt` only notes that
the next drawing has to start anew, and starting anew clears the note of `zle -I` that the
line has been left. So Zsh drew once more, with the new buffer. That is what the `zle -R` is
for: it uses up the first note before `zle -I` sets the second. It helps only if no hook
redraws the prompt afterwards, and the order of hooks is not under expipe's control. Hence
step 1 takes the whole widget and not a place in the list of hooks.

The typed line must not reach Zsh, which would run `|> word` as a redirection. Between Enter
and the moment when Zsh reads the buffer, other code runs: wrappers of `accept-line`, hooks,
signal traps. Any of it can unload expipe, replace its hooks, write into the buffer, or fail.
An earlier version recognized its own pending line by the bytes in `BUFFER` and `PREDISPLAY`.
But these belong to everybody: a wrapper that only cleared `PREDISPLAY` made the line disappear,
and one that filled an empty buffer got its text run. So there is one rule now, and one function
that applies it (`_expipe_settle`): **Zsh gets the checked command, once, or nothing, and then the
typed line comes back with a message.**

- That a line is pending, the line and its command are in variables of expipe. The
  buffer is only compared with what it may contain: the blank, the typed line (`zle undo`, or
  a wrapper that restores what it saved) or the command. Then the command takes its place.
  Everything else is a change that was meant to have an effect, so running the old line would be
  as wrong as running the new text.
- The blank is there instead of an empty buffer for two reasons. Code that fills an *empty* buffer
  leaves it alone, and a buffer that somebody has emptied can be told from it. Zsh
  runs and records nothing for a blank line, so it is also what remains if every hook is gone.
- The buffer is looked at three times: in the first redraw after Enter, when all wrappers have
  ended; in `_expipe_show`; and in the `zle-line-finish` hook, if something has bypassed
  `_expipe_show`. If `zle-line-finish` is not expipe's at the first redraw, this is the
  last chance, and the command goes into the buffer then. If the redraw hook is gone, too, the
  next prompt finds the line still pending and gives it back.
- In the last steps the buffer has the command. The widgets of others and the drawing run in
  functions with a `local BUFFER` for the typed line. When such a function ends, Zsh itself brings the value
  from outside back, also if an error, Ctrl+C or a failing trap has ended it. An `always`
  block, which was here first, can be ended like any other code of the plugin.
- `expipe-zsh unload` waits for the next prompt if a line is being accepted, so no function
  disappears in the middle.

That nothing ran is not known when a line is refused, since code that runs later can still write
into the buffer. An earlier version said so at once, or because the line was still pending at the next
prompt, and put the line back; when Zsh had run it after all, Enter ran the producer again.
Now the line stays pending until the next prompt, and a `preexec` hook clears it as soon as Zsh runs anything.
It is the first in the list, because Zsh skips the others if one fails with an error. The function `preexec`
of the user runs before the list, and expipe cannot see whether it failed. So if there is one and the
line is still pending, or if the hook is gone, the message says that expipe does not know. The
number of the next history entry does not help: a line need not be stored, and other shells add to a shared history.

If a `zle-line-finish` hook has changed the line, shell code that it has put before or after it is
kept as shell code around the command. Any other change is checked and lowered like a line from a
widget that calls `.accept-line`.

An `accept-line` below expipe's may decide not to accept the line, and Zsh does not tell. The
buffer must not stay blank then. So the first redraw after Enter puts a key into the input that
no keyboard has, and binds it for that time to a sequence that is free in the keymaps in use.
`_expipe_show` takes both away. If the editor goes on instead, it reads this key first, and its
widget gives the line back, with the undo list as it was: it undoes what Enter did and one change more, and does
that one again, so that no step leads to the blank. The key comes in the redraw and not in
the widget because wrappers of `accept-line` can read keys and queue some with `zle -U`. When it
is taken out, everything that lies above and below it stays, in its order.

Code that writes the typed line into the buffer after the last of these looks cannot be stopped, because
there is no later point in Zsh where a plugin could look. The default looks once, in its
`zle-line-finish` hook, as 0.1.0-rc.1 did, so a hook that comes after it has the last word. `typed`
looks after all the hooks of `zle-line-finish` as well, because it calls them itself. There it takes code
that wraps `zle-line-finish` after Enter, or removes it and the redraw hook. The conditions for each
display are in [SPEC section 5](SPEC.md#5-editor-quality).

If another plugin has wrapped `_expipe_show`, which needs a line that was held but not
accepted, expipe stops showing typed lines in this shell rather than make a loop.

One gap is left, which 0.1.0-rc.1 has as well and which does not depend on the display. If a
function of the user such as `TRAPUSR1` returns a failure, Zsh ends the function that is
running. If that is expipe's Enter, before the line has been lowered, Zsh runs its own
`accept-line` with the typed line; and if a second signal ends the hook that would lower it
then, or if the trap has also taken the hooks away, Zsh reads a raw `|>`. A plugin cannot prevent that, because any of its functions can be
ended before its first command.

A trap that runs after `zle -I` makes Zsh draw once more, in the end the generated command.
For signals this is a matter of microseconds, but a DEBUG trap runs before every command. So
`_expipe_show` removes it for its last steps, with `localtraps`.

Enter during an incremental search does not call `accept-line`: Zsh accepts the match itself.
The redraw hook runs once more before that line is drawn. If the key that ended the search is
bound to `accept-line`, the hook takes step 1, with the entry as the command. For the other
widgets that accept in a search it leaves the entry as it is stored. After any other key it
shows the typed line, as after any recall.

Rejected:

- Printing over the generated line with cursor movements. That needs the number of
  rows, which depends on wrapping, wide characters, prompts and the size of the terminal.
- Hiding the command with `region_highlight` or `POSTDISPLAY`. The buffer is always drawn.
- Leaving the typed line in the history and lowering it later, for example in `preexec`:
  Zsh has parsed the line by then.

## One-shot launcher

`libexec/expipe-oneshot` was `bin/expipe` before the resident runtime. It is
POSIX `sh` so that it starts fast and has no dependencies. It
resolves its own path through symlinks without `readlink -f`, then looks for
the compiled code in `$EXPIPE_EBIN`, `<libexec>/../ebin`
(installed) and `<libexec>/../_build/prod/lib/expipe/ebin` (checkout). It exits
127 when the code or `elixir` is missing. It runs
`elixir --erl "+Bd +fnu -kernel standard_io_encoding latin1" -pa EBIN -e
EXPR -- ARGS`, where EXPR calls `Expipe.CLI.main/1`. Mix is never started, so there is
no project discovery and no dependency resolution per call.

**A broken or unsuitable installation.** The usual cause is a version manager that
puts another Elixir on `PATH` than the one that compiled expipe: Erlang does not
promise to load code compiled for a newer release. One-shot calls report this in
one line with the remedy and exit 127. There is no check that costs time on every
call:

- `main/1` looks for the file of the `JSON` module (about 0.02 ms). Without it
  Elixir is older than 1.18.
- An undefined function of a module of expipe is caught where all other errors
  are. `Expipe.Helpers` and `Expipe.Render`, which every call needs anyway, are
  loaded before the input is read, so that the call fails before the expression runs.
- If `Expipe.CLI` itself cannot be loaded, a second `-e` expression in the launcher
  says so. It is not even parsed otherwise, because `main/1` never returns. The
  first one consists of function calls only: `if`, `case` or a capture at this
  place costs 2 to 3 ms per call, because the VM loads more of the compiler for it.
  A test compares the loaded modules with those of a plain call of `main/1`. Before
  Elixir 1.20 it allows one more, the small `elixir_utils`, which Elixir needs to
  compile any call of a function of `:erlang`: every call that evaluates an expression
  loads it anyway, so it only comes earlier.

The error handler is shared with the resident runtime, but the runtime has loaded
its modules before the first call and does not look for `JSON`, and a missing
module can still show up there as an `UndefinedFunctionError` with exit 1. The
runtime launcher has no check either, and one that ended the VM would save no time:
if the runtime cannot load its own code, the call that starts it waits for the whole
start timeout (5 seconds by default) and then runs one-shot, giving the reason only
with `EXPIPE_DEBUG`. The calls of the next 60 seconds run one-shot at once, because a
failed start is not repeated before that.

**ELIXIR_PATH.** A package that depends on a certain Elixir installs with `make
install ELIXIR_PATH=DIR:DIR`. This writes the directories into both launchers,
which put them in front of `PATH` to find `elixir` and `erl`. The expression sees
the caller's `PATH` (next paragraph), as in a warm call. A wrapper script around
`bin/expipe` is no alternative: the plugin takes a script for a CLI without the
resident runtime.

**The caller's environment.** An expression must see the same variables in both
modes. A shell gets in the way: when a script assigns to a variable that it got
from its environment, `sh` exports the new value. With `MODE` or `base` exported,
the expression saw values of the script `elixir` or of the launcher; `erl` extends
`PATH`. So before its first assignment the launcher copies the caller's values of
all names that it and `elixir` use to `__EXPIPE_SAVED_NAME`, and `main/1` puts them
back and removes the copies. That takes no process. The names are a list in the
launcher; a test compares it with the variables the launcher assigns, but a future
`elixir` script could use others. A `PATH` that is not UTF-8 is not put back,
because the VM could only set it re-encoded. To tell it from a `PATH` with
characters such as `ü`, `main/1` runs one `sh`, only for a `PATH` whose characters
are all in Latin-1 and not all in ASCII. `SHELLOPTS`, if exported, carries every
`set` of a script into the next one when `/bin/sh` is bash: `nounset` of the launchers
made `elixir` fail, and `errexit` of `elixir` reached the programs of the expression.
So both launchers turn `nounset` off before they start `elixir`, and the one-shot
launcher saves this variable too. Reserved names instead of `EXPIPE_...`
keep the launcher's variables apart from those of a user.

Two checks run in the launcher because the VM cannot make them: with
descriptor 1 closed, the VM opens `/dev/null` in its place, so every write
would succeed; `true 3>&1` (a builtin, no extra process) fails exactly when
descriptor 1 is not open, and the launcher exits 1 with `expipe: cannot write
to standard output`. A directory on stdin crashes the terminal driver's
reader during boot, and OTP 26 and 27 then hang; `[ -d /dev/stdin ]` catches
it before the VM starts. A descriptor that is open but not readable
(`0>file`) cannot be tested from `sh`; OTP 29 reports it, OTP 26 and 27 hang.

For `--help`, `--version` and usage errors the launcher gives the VM `/dev/null`
as stdin, because OTP 26 and 27 read stdin from boot on, whether or not the CLI
asks for it. This comes before the check for a directory, so these calls work with
any stdin. The launcher's function `without_expression` repeats the rules of
`parse_args/1` in `lib/expipe/cli.ex` for this, and a test compares the two. In
doubt the VM gets the input: an expression that is blank only by Unicode's rules
is a usage error that the launcher does not see. Syntax errors are found only by
the parser in the VM, so on OTP 26 and 27 such a call can consume input that it
does not need; measured on 26.2.5.21 and 27.3.4.16 with a file and a pipe. On
29.1.1 it did not. This is a [known
limitation](TROUBLESHOOTING.md#a-syntax-error-uses-up-the-input-on-otp-26-and-27).

- **Current directory.** Erlang's code path contains `.`; on OTP 26 and
  older it comes first, and a planted `.beam` file in the current directory
  could be loaded even during VM boot. The launcher therefore starts the VM
  in the trusted ebin directory; `Expipe.CLI.main/1` removes `.` from the code
  path and only then changes to the caller's directory (passed as
  `__EXPIPE_CWD`, with the logical `PWD` as `__EXPIPE_PWD`). `~/.erlang` is still
  read, as for any Erlang program. When the caller's directory no longer
  exists or cannot be resolved, `__EXPIPE_CWD` and `__EXPIPE_PWD` are `/`: the
  VM still boots from the trusted directory, and the expression runs in `/`.
- **Crash dumps.** `ERL_CRASH_DUMP_SECONDS=0` unless set, so no dump that
  could contain input lands in the current directory.
- **Ctrl+C.** `+Bd` makes SIGINT stop the VM at once instead of opening the
  BREAK menu, which would read from the terminal.
- **SIGTERM.** The VM handles SIGTERM as `init:stop/0`: a notice and exit 0.
  `Expipe.CLI.main/1` calls `:os.set_signal(:sigterm, :default)`, so the VM
  dies from the signal (143 in a shell) without output.
- **Encodings.** `+fnu` treats file names as UTF-8 in any locale.
  `-kernel standard_io_encoding latin1` makes the terminal driver pass stdin
  bytes through unchanged; without it OTP 27 decodes piped input as UTF-8
  under a UTF-8 locale and valid input was rejected. Input and output share
  this setting, and OTP 26 and 27 read stdin from boot on, so the CLI switches
  output to unicode only after the end of the input.

## Resident runtime

Booting a VM was 84 to 90 percent of every call before, and nothing inside
expipe could remove that. The resident runtime keeps one VM for the calls of one
shell. The goal was to change nothing else: the same line, the same command in
the history, the same results, and one-shot as the answer to every doubt.

```text
Zsh ── printf abc | expipe '|>' '...'        producer and client are ordinary jobs
                      │ native client
                      ├─ not usable ───────► exec libexec/expipe-oneshot
                      └─ Unix socket ──────► resident runtime (one VM per shell)
```

**One VM per shell, not one per user.** Working directory and environment are
global in a VM. One VM for all terminals would have to switch them between
unrelated shells, would let one shell's state show in another, and would make
shells wait for each other. A VM per shell costs memory for each shell that uses
expipe and one slow call per shell. It ends with the shell, so there is no
service to manage.

**The client relays the streams.** It copies stdin to the runtime and output
back, in frames. The alternative, passing the descriptors over the socket, would
save copies, but the VM would then hold the caller's terminal or pipe, and an
expression or a program it starts could keep it open after the call. With the
relay, the VM never holds a descriptor of the pipeline. Closing one connection is
also a complete cancel signal.

**One slot, busy instead of a queue.** Because directory and environment are
global, only one request can run at a time. A queue could deadlock: in
`a | expipe X | expipe Y`, Y would hold the slot and wait for the output of X,
which waits for the slot. The same holds for an expression that calls `expipe`.
A second request is therefore refused at once and runs one-shot, which is slower
but always correct.

**Input on demand.** The client could send stdin as soon as the call is
accepted, and in the first version it did. But `expipe --help < file` and a line
with a syntax error need no input, and what the client has read is lost for the
next program that shares the descriptor. Whether it read something depended on
which came first, the input or the exit status. The runtime therefore asks for
the input (`R`) at the moment the CLI code wants it, after the arguments and the
syntax were checked, and the client does not touch stdin before. The request
follows `A` without waiting for anything from the client, so it adds a frame but
no round trip. See
[what is read from standard input](PROTOCOL.md#what-is-read-from-standard-input).

**The fallback rule and the boundary at `Z`.** Repeating a call is safe only as
long as nothing has happened. The client therefore reads no stdin before the
runtime has accepted (`A`) and asked for it (`R`), and until `A` it can replace itself with the
one-shot launcher as if the runtime did not exist. After that there is no second
try: output may have been passed on already, and once input has been read it
cannot be read again. The runtime
starts the expression only when it has received `Z`, the end of the input.
Before the client sends `Z`, a lost runtime cannot have run the expression;
afterwards it may have. The messages of exit 69 say which, and in the first case
also whether any input was read. Waiting for the
end of the input costs nothing, because the one-shot CLI buffers all of it, too.

**Who may use the session.** The plugin exports the socket path, and exported
variables reach every descendant of the shell. Scripts and programs should not
find an execution environment with state in it, and an expression that starts
`expipe` would meet its own busy slot. The client therefore compares
`EXPIPE_SESSION_PID` with `getppid()`: a pipeline member of the interactive
shell is its direct child, everything else is not. The check needs no process
list and no cooperation of the programs in between. It decides where a call
runs and is no security measure; that is the private directory.

**Replace instead of clean up.** An expression can leave processes, ports, memory and
atoms behind, and atoms cannot be freed. The runtime does not try to repair a VM. After
each request it looks for what is left, and if there is something or a limit is passed, it
stops listening, answers the request and ends. The same happens after a cancelled
evaluation, with one difference: the client has gone before the VM has left its socket. A
call in between is refused and runs one-shot, without starting a VM, so the replacement
comes with a later call. The client does not wait for the old VM: Ctrl+C gives the prompt
back at once, and a call in between costs time but not its result. A replacement costs one
slow call and never repeats anything. Restored after every request are only directory,
environment, the output devices and the modules that the expression defined, because the
next expression would notice them at once.

**Finding what is left.** Processes and ports are compared by identity with those that
existed after boot. Their numbers alone are not enough: one that ended would hide one that
was left. Listing them scans tables with room for a million entries each and would add
more than a millisecond to every request. So the runtime first checks that the known ones,
those from boot and the open connections, make up the whole count. It reads the count
before it checks which of the known ones still exist, so whatever opens, closes or ends
meanwhile can only make the check fail, never hide something. If it fails, the lists
decide. A process from boot that has ended is no reason to replace the VM. One that was
restarted is, because its state is new. Monitors or a trace for every new process were not
used: monitors report what ended, not what was left, and an expression may use tracing
itself. A service that Erlang starts on first use and keeps counts as left behind, too:
after a host name lookup these are `inet_gethost_native`, its supervisor and their port
(a [known limitation](TROUBLESHOOTING.md#a-host-name-lookup-ends-the-runtime)).

**Starting early.** A VM needs a few hundred milliseconds to start, which is
about the time between § and Enter. The key is a clear sign that a call is
coming, so it starts the runtime in the background. Loading the plugin starts
nothing, because most shells never use expipe. A typed ` |> ` starts nothing
either: noticing it would need a hook on every key.

**What the plugin adds on Enter.** An ordinary line must stay as fast as
possible, so `_expipe_plain` looks only for `|>` and history characters, without a fork
or a file, and passes the line on. The runtime added nothing to this path. For a
` |> ` line the plugin has always checked the CLI and `elixir`; now it also looks
for a session if none was exported at load time, so that a client installed
later is found. It does not ask whether a runtime is there. The client finds out
by connecting, which avoids a second, possibly outdated answer.

**When the shell is gone.** The exit hook of the plugin stops the runtime at once
after `exit` and after a hangup. It cannot be the only way: a shell that is killed
or crashes runs no hook, and if a closing terminal sends two hangup signals almost
at once, the second can end the hook before its first command, which would ignore
further signals. So the VM also looks for its shell. It finds the process id in
`EXPIPE_SESSION_PID`, which it inherits from the client that starts it, checks
every 5 seconds whether that process exists, and stops as after the idle timeout
when it does not. The idle timeout remains the last resort.

- Zsh runs exit hooks also in a subshell that calls `exit` (seen with 5.9 and 5.9.3):
  in `( )`, command and process substitutions, background jobs, coprocesses and all
  parts of a pipeline that are forked. The hook does nothing there. It asks
  `ZSH_SUBSHELL`, which Zsh counts up at every fork of itself and nobody can set. It
  is 0 in the interactive shell, also in the last part of a pipeline, which is not
  forked, so `true | exit` still stops the runtime. A new shell (`zsh -c`, or an
  interactive one) starts at 0 but has no hook, or one for its own session.
  `exec zsh` runs no hook and keeps the session.
- The check runs in a process of its own in the VM, never as part of a request.
  On Linux it looks for `/proc/PID` and starts nothing. macOS has no such file, and
  Erlang has no function for it, so there the VM runs `/bin/kill -0 PID`, which ends
  at once. The search for ports that an expression left behind knows the port of
  this program.
- Only a certain answer ends the VM. If `kill` cannot be started, or the same check
  does not find the VM itself, the shell counts as alive.
- With `kill -0`, "not permitted" counts as gone, while `/proc` shows such a process.
  A process of another user is not our shell: the number was reused, or the shell
  replaced itself with another user's program. This is acceptable because the
  running request finishes and the next call starts a new VM.
- A stopped shell and one in the background exist, so they keep their runtime.
- Limits: if the number of a shell that is gone is given to a new process before the
  next check, the runtime stays until that process ends or the idle timeout is over.
  The same holds for a shell that has ended but whose parent has not collected its
  status.
- Rejected: a descriptor that the shell holds open, because its children would
  inherit it; a process that waits for each shell, because it would be one more to
  leave behind; and a `HUP` trap for the whole shell, because it changes how the
  user's shell reacts to signals.

**Stopping a runtime that is still starting.** A VM that boots cannot be reached: it
has no socket yet, and the client that launched it may be gone, after Ctrl+C or the
start timeout. So the start leaves an id in the lock file, and the VM gets the same id.
`stop` first removes the lock file, whoever holds the lock, and then looks for a
socket. The VM looks for its id before it listens and once more afterwards. Whichever
comes first, one of the two notices the other. A client that waits for the VM or for
the lock sees that the file is gone and gives up.

- A later start makes a new file with a new id, so the stopped VM does not take its
  place. Without a stop the id stays, and the VM of an interrupted call serves the next.
- The stopped VM ends when its boot is over, normally within a second. Until then it is
  an ordinary booting process. If the boot hangs, nothing here ends it.
- The plugin does not start a second VM in order to stop the first, as it did before.
  If the key has just launched a start that has not taken the lock yet, the stop waits
  for that in the background, at most 5 seconds.
- A plugin that is loaded again has a new socket path. A pending stop of the old session
  cannot reach the new one.
- What is left: a call in the background (`... |> ... &`) that has not reached the lock
  when `unload` runs, some milliseconds after Enter, and a start by the key that is just
  as early while the lock file of an earlier, failed start exists. Such a VM ends with
  the shell or after the idle timeout.

| Alternative | Reason against it |
| --- | --- |
| `stop` waits for the start in progress, then stops what appears (`start`, then `stop`, as before) | After an interrupted call nobody holds the lock, so `start` launches a second VM; the first one answers and is stopped, and the second takes the free socket. A boot longer than the start timeout is missed, and any longer wait has the same end |
| The client records the process id of the launcher, and `stop` signals that group | `erl -detached` forks, and an id from a file may have been reused. Proving that it is ours needs `ps` or `/proc` |
| A marker `SOCKET.stopped` | Somebody has to remove it, and a later start needs an id anyway to be told from the stopped one |

**Which socket file is whose.** A VM must know whether the socket file is still its own:
if not, no client can reach it and it has to end, and it must not remove the file of
the VM that took its place. A listening socket does not tell which file it has. The VM
used to bind the socket path and then look at it, but another VM that had found the
same stale socket could replace the file in between. Then both took the second file for
their own, and the first VM stayed, unreachable, until its idle timeout. Now the VM binds a
name that no other uses, looks at that file, and links it to the socket path. The link
is made only if there is no file, so of several VMs one gets the free path.

- The identity is device and inode. A listening socket holds its inode, so the number is
  not given to another file, even after the removal. The status change time, which was
  part of the identity before, changes with each link.
- Removing a stale file is not atomic with the check that it is stale. The VM looks
  a last time directly before the removal. What can happen in the instant that is left is
  that the file of another VM goes, which that VM notices. The same holds for a
  client that removes a stale socket, and for the end of a VM, between the look at
  its file and the removal, if exactly then another VM removes that file by such a mistake.
  Then one more VM ends by itself and a call runs one-shot or starts a new one.

| Alternative | Reason against it |
| --- | --- |
| `rename` onto the socket path instead of a link | Replaces whatever is there, so two VMs that find no file would also replace each other's sockets |
| Bind the socket path, then connect to it and see whether the connection arrives | Needs no second name, but between `bind` and `listen` the new socket refuses connections, and others take it for stale |
| A lock among the VMs | Erlang has no `flock`, and a lock file without it stays behind after a kill |
| The start id in the lock file | Two starts have the same id if the first was interrupted, and a VM launched directly has none |

**When an expression blocks file access.** Most file functions of Erlang go through
one process, the file server. `File.read/1` on a FIFO that nobody writes to blocks it
until a writer comes, also after the expression was killed, and with it every
`File` call in the VM. A raw call (`File.stream!/1`, `:file.open/2` with `:raw`)
blocks one of the few threads for file access instead (10 by default). A program
started by the expression blocks neither. The VM has to end in all these states, so:

- Everything the runtime does after its start uses raw calls: closing the socket,
  the log, restoring the directory, the check of the socket file. A blocked file
  server does not delay a cancel, a signal or the end of the shell.
- Raw calls can block too, when an expression has taken all the threads. The steps
  towards the end therefore have a deadline of 3 seconds, after which the VM calls
  `:erlang.halt/2`, which needs neither the file server nor a thread. The steps
  normally take milliseconds. The deadline is below the 5 seconds that
  `expipe --runtime stop` waits. In this state no file can be removed; the socket
  stays behind and is replaced, as after a crash.
- A running request has no deadline. The VM cannot tell a read that will never end
  from one whose data comes later, so while client and shell are there, it waits.
  Only when the VM is stopping anyway does it ask the file server for an answer; if
  there is none for 3 seconds, it ends without waiting for the request. The same goes
  for an expression that raises an exception while the file server is blocked: Elixir
  asks it for the working directory to describe the exception, also when the
  expression catches it, and the call waits until its client ends.
- After every request the runtime asks the file server for an answer. This takes the
  place of the call that restored the directory and costs the same. Without an
  answer within a second, the result is delivered and the VM replaced.
- Limit: `expipe --runtime stop` while a raw read is blocked and its client is still
  there. That is an ordinary running request, which finishes or is cancelled by its
  client. SIGTERM ends the VM at once.
- The output of a call that is over has no deadline either. It can wait in the VM while
  a pager shows the first page, and the status is behind it. A VM that ends waits for
  the client of such a call for as long as that takes, and for any other connection 1.5
  seconds at most. The client ends with its pipeline, so the VM does too.
- The cleanup after a call that is over also waits for the output devices, and an
  expression can leave these suspended, replaced or busy for good. Without a limit the
  slot stayed taken, and the VM outlived its client, a stop and its shell. So the
  deadline runs from the end of the evaluation. The steps that can block run in a process
  beside the connection, which looks every 50 ms and starts the deadline again only if
  the client is there and output waits for it or some was sent since the last look. A
  limit for each output would have cut off a pager; no limit while the client is there
  would have left it waiting for a status that never comes.
- A deadline that is over does not end the VM at once. If the whole VM was stopped, the
  timer is over before the connection could look. So the timer runs for the first 2.75
  seconds, and the VM ends after the last quarter of a second only if the connection has
  not started another one meanwhile. If the timer itself came late, the VM did not run,
  and the connection gets 3 more seconds, once: a device may be computing.
- What the next call needs before its evaluation can be blocked after a cleanup that went
  well, for example by a timer: the file server (to enter the directory), the two shared
  output devices, Elixir's process that keeps the arguments and the code server, which is
  only asked a question. None of this waits for a client, so a deadline without renewal
  covers all of it. It is cancelled, and a message of it that is on its way is ignored,
  before the expression is parsed: that is work of the call, and its messages may wait
  for a reader.
- Limit: if the code server is blocked only after that question and before the input is
  asked for, the call can hang, and the end of its client goes unnoticed.
- Limit: a request to an output device whose function computes for more than 3 seconds
  after the end of the evaluation, without any output, counts as stuck. These are seconds
  of real time: a stop of the whole VM that ends before the timer is due counts as well.

| Alternative | Reason against it |
| --- | --- |
| Only a deadline, file access as before | Every cancel of such a call would take the whole deadline and leave the files behind |
| Only raw calls | Hangs when all the threads for file access are taken |
| Killing and restarting the file server | A process inside a blocked system call does not end before the call returns; the thread stays blocked |
| The client or the launcher kills the VM | Nobody is left to do it when the shell was killed, and a process id read from somewhere may have been reused |
| A permanent watchdog, in the VM or beside it | One more process for each shell; a timer that exists only during the cleanup does the same |

**When the code on disk changes.** The VM loads a module when it is first used. An
upgrade can remove its files, or put another version under the same path, while the
shell stays open. Calls that need only loaded modules then still work and others fail,
and the code that describes an error may be missing as well. Three things together
deal with that:

- *Before a call is accepted* the runtime looks whether the directories with the
  compiled code of Erlang (`kernel`), Elixir and expipe are as they were at the start.
  If not, it refuses and ends. Nothing was read or evaluated, so the client can run
  one-shot, and the user notices nothing. The runtime keeps the three directories open
  and compares device, inode, status change time, size and number of links: removing or
  replacing a file changes its directory. That is an `fstat` each, about 2 µs. A look at
  the path costs ten times as much on macOS, because Erlang also asks for the access
  rights.
- *During a call* the files can still go; in `brew upgrade |> lines()` the producer does
  it. So the warm-up loads all of expipe and what is needed to report errors and to
  replace the VM, including the translation of crash reports. What an expression needs
  beyond that cannot be known. If the call fails, the runtime looks again, now also at
  the paths, and reports a lost runtime if they have changed. It never tries again.
  If the look has no answer within a second, because the expression has taken all the
  threads for file access, the error is reported as it is, without a word of a change.
- *If an error cannot be described*, a fixed text takes its place. Before, the logger
  printed the whole event when the formatter failed, whatever its size.

A directory that is moved away as a whole, with the old files kept, is noticed only after
the first call that fails. A file that is overwritten in place, by `cp` for example, does
not change its directory and is not noticed; `make install` and a new compilation of
the checkout are. Times have a resolution of one second, so a change in the same second as the last
one before the VM started is not noticed, then or later. The other way round, the
directory also changes when nothing of the code does: a new time (`touch`), an extended
attribute, a `.DS_Store`. Between two calls that costs a new VM. During a call that fails,
the client reports a lost runtime (69) instead of the status of the failure, so the
message says only that a directory was changed. To tell the cases apart, the VM would
have to compare every file with a list from its start. Rejected: loading
all modules at the start (measured: 37 ms and 6 MB more for each shell, and it does not
cover modules of other applications), one marker file (its directory also shows a removal
that has only begun), reacting only to a failure (the first call after each upgrade would
be lost), and following `PATH` to a new version whose files lie next to the old ones (the
old one works, and the search would have to run for each call).

**A failed start.** Without a memory of it, every call would wait for the start
timeout before it runs one-shot. The marker `SOCKET.nostart` makes that happen
once a minute at most.

### The client in C

The client has to start faster than anything that boots a runtime of its own.
`cc` is the only additional build tool, and it is present where `make` usually
is: in Apple's command line tools and in Linux build environments. There is no
package registry and no download. What the client needs, `poll`, `flock`, the
peer's user id, `lstat`, `fork` and `exec`, and signal dispositions, is plain
POSIX or available on both systems. Rust would need the `libc` crate, and with
it a registry, or hand-written bindings; Zig is rarely installed.

The price is a language without memory safety. The risk is limited by keeping
the client small and in one file, by treating input, expression and environment
as opaque bytes that are never parsed, by checking every length from the socket
against a fixed bound, by compiling the tests with `-Wall -Wextra -Werror`, and by
running the client tests under AddressSanitizer and UBSan
(`make test-client-sanitize`, also in CI). A build without a compiler still gives
a complete expipe, only slower.

### Alternatives rejected

| Alternative | Reason |
| --- | --- |
| One VM per user | Shares directory, environment and state between terminals; see above |
| Distribution (`-sname`, `rpc`) | Needs epmd and a TCP listener, and a second VM as the client |
| Passing descriptors to the VM | The VM could hold the terminal or the pipeline open after the call |
| A queue of requests | Deadlock between two stages of one pipeline |
| Checking for an exit status before every read of stdin, without `R` | The status of `--help` may still be on its way; the result depends on timing |
| Sending `A` only when input is wanted | `--help` and errors would have no `A`, and `A` would no longer say that the slot is held. A slow parse would count against the time limit for the answer |
| A credit for every piece of input | Costs a round trip for each piece, and one piece can still be lost when a call ends early |
| Retry after a lost runtime | Could run side effects twice |
| Cleaning a VM instead of replacing it | Incomplete: atoms stay, and unknown state cannot be listed |
| A client in shell or Elixir | A shell script starts further processes; Elixir is the cost to avoid |
| Starting the runtime when the plugin is loaded | A VM in every shell, used or not |

### Open ends

- **A client inside the shell.** The largest part of a warm call is now the start
  of the client process from an interactive shell; see the
  [benchmark](ACCEPTANCE.md#benchmark). A client written in Zsh, for example over
  `zsh/net/socket`, would start none. It would have to reproduce the pipeline
  semantics (statuses, job control, Ctrl+C) that come for free with a process.
  Not implemented.
- **Programs of a cancelled expression** are not signaled, in both modes.

## Evaluation

`Expipe.Eval` parses the expression twice. First alone, so syntax errors are
reported relative to what the user wrote and an empty expression or a second
top-level expression (`a; b`) is rejected before anything runs. A
parenthesized block `(a; b)` has a location and counts as one expression.
Then with a fixed, trusted prefix, `<var> |> ` followed by the expression,
which gives real Elixir operator precedence: `lines() |> length() == 2` means
`(input |> lines() |> length()) == 2`. Stdin is never placed in source code;
it is bound to the generated variable as data. Locations from the second
parse are shifted back into the expression.

Evaluation runs once, with `Expipe.Helpers` imported, in a monitored process,
so exits and crashes of linked processes are reported as errors. Compiler
diagnostics are captured with `Code.with_diagnostics/2` and returned as data.

## Input and output

`Expipe.Input` reads stdin to EOF in latin1 binary mode, which on the BEAM
means "bytes unchanged", then switches the device to unicode for the output,
and validates UTF-8, reporting the offset of the first invalid byte instead of
echoing data.
`Expipe.Render` prints valid UTF-8 strings as plain text (newline appended
only when missing) and everything else with `inspect/2` (pretty, width 80, no
limits, no colors, integer lists as lists, `safe: false`). With `safe: false`
an `Inspect` implementation that raises makes rendering fail, which the CLI
reports as `cannot render result` with exit 1, instead of printing
`#Inspect.Error<...>` with the data and internal stack frames as the result.

The default Logger handler writes to stdout, which carries the result.
`Expipe.Log` moves it to stderr and installs a formatter that writes each
event as one bounded diagnostic line (see below). It also installs a primary
filter for the reports `user_drv` logs when the standard IO writer or reader
fails ("Writer crashed", on OTP 26 "Failed to write to standard out",
"Reader crashed"); the filter drops the report and keeps the reason for the
CLI. When the stdout reader goes away (`epipe`), the CLI exits quietly with
141 (128 + SIGPIPE), like a Unix filter; other write errors give
`cannot write to standard output` and exit 1. A failed stdin read is
reported with the reader's reason, for example
`cannot read standard input: bad file number`.

Before a run ends, `Expipe.Log.flush/0` waits until the events logged so far
are written. The crash report of a plainly spawned process passes through a queue
in the emulator, `logger_proxy` and the handler, and a monitor of the process
can fire before the report has left the first of them. `flush/0` synchronizes
the three in this order, the emulator's queue with `:erlang.trace_delivered/1`.
That this function shares the queue is not documented. The tests in
`runtime_parity_test.exs` that depend on it exercise it on OTP 26, 27, 28
and 29. Processes that are still running are not waited for.

## Diagnostics policy

Error messages may quote values, and values may be input. Every diagnostic
line is therefore sanitized (control characters escaped, whitespace runs
collapsed), cut at 300 characters, and at most 20 lines are printed per run.
Exceptions are shown as banners only (`Expipe.Eval.banner/3`): no stacktrace
and no `Exception.blame/3` details such as the arguments of a
`FunctionClauseError`. The one addition is what `UndefinedFunctionError.blame/2`
knows about a missing function (similar names, a macro, a replacement, a
behaviour that expects it). It gets the exception without its stacktrace, so it
never sees an argument, and if it fails the plain error is shown.
For an exit whose reason carries an exception (a
crashed linked process, a failed `Task.await`), Elixir's
`Exception.format_exit/1` would append that process's stacktrace, whose top
frame can hold the arguments of the failed call, that is, input;
`banner/3` shows the exception banner without it. The generated variable
name is shown as `input`. A message can still quote up to 300 characters of
a value.

Log events take the same path. The formatter in `Expipe.Log` renders the
message with Elixir's `Logger.Formatter` (template `$message`, no colors),
reduces a crash report (an event with `crash_reason` metadata) to its first
line and the banner from `Expipe.Eval.banner/3`, and passes `[LEVEL] message` through
`Expipe.CLI.format_message/1`. A counter shared by all processes limits the
output to 20 events per run, followed by one
`expipe: further log messages not shown`.

## Test strategy

- **ExUnit, pure.** Evaluation, helpers, input and rendering are tested as
  functions; `Expipe.CLI.run/2` takes injectable stdin, stdout and stderr.
- **ExUnit, process level.** The real `bin/expipe` on a real BEAM in OS pipelines
  under `/bin/sh`, with a temporary `HOME`: exit codes, streams, 4 MiB input,
  SIGPIPE, SIGINT, SIGTERM, closed and unreadable streams, bounded log
  output, the current-directory hardening, a deleted working directory, both
  code layouts.
- **ExUnit, runtime.** A real daemon in a temporary runtime directory, driven by
  a small Elixir client: protocol errors, slot, context, cancellation, limits,
  lifecycle, and that nothing of a request is written. `runtime_parity_test.exs`
  compares a list of calls with one-shot, byte for byte.
- **ExUnit, client.** The client against a scripted fake runtime and fake
  launchers that count their calls: every row of the outcome table, every reason
  for one-shot, start, lock, cooldown, stale and unsafe files.
- **Install.** `make install`/`make uninstall` into a temporary prefix, the
  upgrade from an installation older than the resident runtime, builds with and
  without a C compiler.
- **Zsh pty suite.** A real `zsh -d -i` in `zsh/zpty`, temporary `HOME`,
  `ZDOTDIR` and `HISTFILE`. Side channels in the generated `.zshrc` report
  prompts, statuses and the editor buffer. A spy CLI records argv, stdin and
  invocation count; the `*_real_*` tests repeat the core flows with the real
  CLI behind a recording wrapper. The scanner has a table-driven test with
  212 rows (414 checks: most rows run with `INTERACTIVE_COMMENTS` on and
  off).
  `history.test.zsh` runs the same steps with the plugin and in a stock shell
  and compares history and hook calls. `runtime.test.zsh` (W cases) repeats the
  core flows with the native client and a live runtime; all other Zsh tests run
  one-shot.
- **End-to-end probe.** Before the first `*_real_*` test the runner checks the
  CLI once with `printf abc | expipe -- 'String.upcase()'`. A missing
  prerequisite skips the group; a CLI that is present but wrong, failing or
  hanging fails the run, so a broken build cannot pass as "skipped".
  `EXPIPE_TEST_REQUIRE_REAL=1` also forbids skips. The probe runs in a
  pseudo-terminal, which makes it a process group that can be killed as a whole
  after the timeout. `runner.test.zsh` tests this with fake CLIs.
- **Smoke and bench.** `scripts/smoke.zsh` types a session into `zsh -f` and
  renders the screen; `scripts/bench.sh` measures the start of a VM per call;
  `scripts/bench-interactive.sh` measures from Enter to the result and to the
  next prompt.
