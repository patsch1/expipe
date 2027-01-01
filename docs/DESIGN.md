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
| Input | `lib/expipe/input.ex` | Read the input to EOF as bytes, validate UTF-8 |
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

The tokens before the boundary are then classified. Lists (`;`, `&&`, `||`,
`&`), heredocs, compound commands, subshells and braces, array assignments
and multi-line buffers are refused with a message, before anything runs. An
operator glued to the marker (`||>`, `>|>`, `&|>`) is refused as ambiguous,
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
`elixir --erl "+Bd +fnu" -pa EBIN -e
EXPR -- ARGS`, where EXPR calls `Expipe.CLI.one_shot/1`. Mix is never started, so there is
no project discovery and no dependency resolution per call.

**A broken or unsuitable installation.** The usual cause is a version manager that
puts another Elixir on `PATH` than the one that compiled expipe: Erlang does not
promise to load code compiled for a newer release. One-shot calls report this in
one line with the remedy and exit 127. There is no check that costs time on every
call:

- `one_shot/1` looks for the file of the `JSON` module (about 0.02 ms). Without it
  Elixir is older than 1.18.
- An undefined function of a module of expipe is caught where all other errors
  are. `Expipe.Helpers` and `Expipe.Render`, which every call needs anyway, are
  loaded before the input is read, so that the call fails before the expression runs.
- If `Expipe.CLI` itself cannot be loaded, a second `-e` expression in the launcher
  says so. It is not even parsed otherwise, because `one_shot/1` never returns. The
  first one consists of function calls only: `if`, `case` or a capture at this
  place costs 2 to 3 ms per call, because the VM loads more of the compiler for it.
  A test compares the loaded modules with those of a plain call of `one_shot/1`. Before
  Elixir 1.20 it allows one more, the small `elixir_utils`, which Elixir needs to
  compile any call of a function of `:erlang`: every call that evaluates an expression
  loads it anyway, so it only comes earlier.

- The same expression finds out whether the code has `one_shot/1`. Code of 0.1.0-rc.1 has
  only `main/1`, which reads the VM's standard input. That is empty with this launcher, so
  such code, for example behind an old `EXPIPE_EBIN`, would compute with empty input and
  report success. It is refused with the same line. The other way round works: `main/1` is
  still there for a launcher that passes the input as standard input, because `make
  install` replaces the code first and the launchers last.
- `one_shot/1` looks whether Erlang has the function that reads from a descriptor
  ([below](#input-and-output)), and otherwise says so in one line, with status 127.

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
all names that it and `elixir` use to `__EXPIPE_SAVED_NAME`, and `one_shot/1` puts them
back and removes the copies. That takes no process. The names are a list in the
launcher; a test compares it with the variables the launcher assigns, but a future
`elixir` script could use others. A `PATH` that is not UTF-8 is not put back,
because the VM could only set it re-encoded. To tell it from a `PATH` with
characters such as `ü`, `one_shot/1` runs one `sh`, only for a `PATH` whose characters
are all in Latin-1 and not all in ASCII. `SHELLOPTS`, if exported, carries every
`set` of a script into the next one when `/bin/sh` is bash: `nounset` of the launchers
made `elixir` fail, and `errexit` of `elixir` reached the programs of the expression.
So both launchers turn `nounset` off before they start `elixir`, and the one-shot
launcher saves this variable too. Reserved names instead of `EXPIPE_...`
keep the launcher's variables apart from those of a user.

One check runs in the launcher because the VM cannot make it: with
descriptor 1 closed, the VM opens `/dev/null` in its place, so every write
would succeed; `true 3>&1` (a builtin, no extra process) fails exactly when
descriptor 1 is not open, and the launcher exits 1 with `expipe: cannot write
to standard output`.

**The input is not the VM's standard input.** The VM gets `/dev/null` there, and a
duplicate of the caller's descriptor 0 on another number, which `__EXPIPE_STDIN` tells
`one_shot/1`. Two reasons:

- OTP 26 and 27 read standard input from boot on, whether or not somebody asks for it.
  A call with a syntax error, which only the parser in the VM can find, consumed input
  that the next program was meant to read, and an unreadable stdin made the VM hang.
- Every release reads standard input at most 1 KiB at a time.

A descriptor that the caller has opened is never replaced, because an expression can
read it (`File.read!("/dev/fd/3")`). The native client makes the duplicate, on a free
number above 9. It puts its process number in front, which the launcher has inherited by
`exec`, so that a value left over from another program is not taken for it. In a build
without the client the launcher takes the first of 9 to 3 that is free; there is no higher
number in POSIX `sh`. If all seven are in use it exits 1 and says so, before the VM starts.
With the input as its standard input the VM would lose it on OTP 26 and 27 whenever the
expression turns out to be wrong. In the launcher alone the redirections belong to the
command that starts `elixir`: some shells close descriptors that a separate `exec 9<&0`
has opened.

For `--help`, `--version` and usage errors the launcher passes no input at all. The
launcher's function `without_expression` repeats the rules of `parse_args/1` in
`lib/expipe/cli.ex` for this, and a test compares the two. In doubt the VM gets the
descriptor, and does not read it: an expression that is blank only by Unicode's rules
is a usage error that the launcher does not see. For the same reason the launcher does not
judge the input itself, not even a directory. Whether it can be read is found out last, so
usage and syntax errors do not depend on it.

So the launcher and the compiled code must agree on what a call without an expression is.
During an upgrade they can come from two versions. `make install` writes the launchers last,
after the compiled code: a launcher is the entry point, and none is ever newer than the code
it starts. What can occur is an older launcher in front of newer code. For ordinary calls that
makes no difference. A launcher from before `--check` takes a check for a usage error and
withholds its input, and a check that is true for empty input would pass. The variable
`__EXPIPE_CHECK` covers this case: a launcher that knows the option sets it, and without it the
CLI refuses a check with status 2 before anything is evaluated.

- **Current directory.** Erlang's code path contains `.`; on OTP 26 and
  older it comes first, and a planted `.beam` file in the current directory
  could be loaded even during VM boot. The launcher therefore starts the VM
  in the trusted ebin directory; `Expipe.CLI.one_shot/1` removes `.` from the code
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
  `:os.set_signal(:sigterm, :default)` restores the default action, so the VM dies from
  the signal (143 in a shell) without output. The launcher has this evaluated as early
  as a switch can, and `one_shot/1` does it again; see [SIGTERM during the
  start](#sigterm-during-the-start).
- **Encodings.** `+fnu` treats file names as UTF-8 in any locale.
  The input does not pass through the VM's terminal driver, which decodes it, so
  output is switched to unicode at once.

### SIGTERM during the start

One process passes through all of the start: the native client, the launcher, the script
`elixir`, the script `erl` and the VM replace each other with `exec`, so the caller's `$!`
stays valid. Who handles a SIGTERM depends on the moment. The times are from macOS with
OTP 29, in steps of 10 ms with three calls each, for a call that takes about 220 ms:

| Phase | From | SIGTERM |
| --- | --- | --- |
| Client, launcher, `elixir`, `erl` | 0 ms | Default action: status 143 |
| The VM has installed its handler; its process `erl_signal_server` does not exist yet | 70 to 80 ms | The C code of the VM finds no receiver and drops the signal. The expression runs, status 0 |
| `erl_signal_server` runs, with the standard handler | about 160 ms | `init:stop/0`: a notice on the terminal, status 0, although nothing was evaluated |
| `os:set_signal(sigterm, default)` | 210 ms before, now 160 to 170 ms | Default action: status 143 |

These are observations and no bounds: each phase lasts as long as the VM needs for what it
does in it, for example to read a file that a switch names.

The third phase was the worse one, because it reported success for a call that did nothing.
The launcher now shortens it to a few milliseconds: it puts `-eval
os:set_signal(sigterm,default).` in front of the caller's `ELIXIR_ERL_OPTIONS`, the only
place in front of the switches that start Elixir. Only `ERL_AFLAGS` comes before it: what
that evaluates runs in the third phase. `one_shot/1` puts the variable back. This
loads two modules earlier that every evaluation loads anyway, and costs every one-shot call
about 1.1 ms on macOS ([measurement](ACCEPTANCE.md#cost-for-small-input-2026-12-31)).

On Linux, in a container with OTP 26 and 29, the same phases follow each other faster: in steps
of 20 ms with two calls each, the second began within the first 40 ms, and the fourth now
begins at about 120 to 140 ms instead of 180 to 200 ms.

The second phase remains, and the short rest of the third, as a [known
limitation](TROUBLESHOOTING.md#sigterm-while-a-one-shot-call-starts). A dropped signal
leaves no trace that `one_shot/1` could look for, and no switch of `erl` keeps the VM from
installing its handler.

Both phases can be held without guessing a delay. In the second one the VM waits here for the
end of its configuration, which comes after the signal. `exec` returns when the VM has opened
the FIFO. This prints `ran` and 0:

```sh
mkfifo boot.config
ERL_AFLAGS="-config $PWD/boot.config" expipe --one-shot 'then(fn _ -> "ran" end)' </dev/null &
exec 6>boot.config
kill -TERM $!
printf '[].\n' >&6; exec 6>&-
wait $!; echo $?
```

In the third one it evaluates a switch that comes before that of the launcher. This prints 0,
`held` and `SIGTERM received - shutting down`:

```sh
ERL_AFLAGS='-eval io:write(held),timer:sleep(10000).' \
  expipe --one-shot 'then(fn _ -> "ran" end)' </dev/null >out &
until [ -s out ]; do sleep 0.02; done
kill -TERM $!
wait $!; echo $?; cat out
```

With `ELIXIR_ERL_OPTIONS` instead of `ERL_AFLAGS` the second example ends with 143, because
the switch of the launcher comes first. The other ways were not taken:

| Alternative | Effect | Why not |
| --- | --- | --- |
| A boot script of our own that restores the default action as soon as the modules of the kernel are loaded | A prototype shortened the second phase to about 40 ms and removed the third | It contains the versions of the installed Erlang, so it must be made for each and be replaced with it; an old one keeps the VM from starting. It does not close the window |
| The launcher stays as the parent, takes the signal and ends the VM | Closes the window | Two processes for every call. `$!` is no longer the VM: SIGKILL or a resource limit for it leaves the VM running |
| The native client blocks the signal until the VM can take it | None | The VM has no function to unblock it, so it would never arrive. There is a build without the client, too |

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

**Waiting for standard input.** The client waits with `poll` for its input and for the runtime at
the same time. On macOS `poll` does not report that all writers of a named pipe have gone, so
the end of the input would never come; `select` does report it. So on macOS, and only if stdin
is a named pipe, that one wait uses `select`. A pipe of the shell and every other input keep
`poll`, which has no limit for the number of a descriptor. Neither reports an end for a named pipe
that was opened in non-blocking mode and has had no writer yet, although `read` returns 0 there;
the client then waits ([limitation](TROUBLESHOOTING.md#the-resident-runtime)).

**When another build is selected.** `EXPIPE_BIN`, `PATH` or a stable link of a package manager
can lead to another build while the runtime of the old one is there. Until 0.1.0-rc.1 the old
one went on answering, also `expipe --version`. Now the client says in its request which build it
belongs to, and a runtime of another build refuses it, as it refuses another protocol version:
the call runs one-shot with the selected build, and the old runtime ends if it is idle. The
version of the protocol had to change for that, which is also what makes 0.1.0-rc.1 and later
builds notice each other, in both directions.

- *What a build is.* The file of the native client, by device, inode and the time of its last
  status change: each installation and each checkout has its own. The version number is the same
  in two checkouts or in two states of one. A path would need the same normalization on both
  sides; what `stat` says is the same through every symbolic link. The inode alone is not enough,
  because a file system can use it again once the old client is deleted. The modification time
  would not help either: package managers set it to a fixed value, and copies can keep it. The
  price is that `touch` or `chmod` on an unchanged client costs one start of the runtime. The client computes the id for the runtime that it starts and for each request with
  the same code, so the two cannot differ for one build because Erlang or the launcher writes
  a path or a number in another way. Such a difference would make every call slow. If only the
  compiled code changes, the look at the directories, above, covers that.
- *Why not the directory with the compiled code,* which is what counts? To find it, the client
  has to resolve its own path and that of the launcher, which it otherwise does only for a
  one-shot call or a start. In a first version that cost a warm call more than the one `stat`. The
  client does so only if its file has several hard links, because a package manager can join
  equal files of two builds that way, and if variables for tests select other code.
- *Who compares.* The process that would evaluate, in the step in which it gives away its slot.
  So there is no moment between the check and the call, no file that can be out of date, and
  no additional connection. A warm call costs the client one system call more
  ([measured](ACCEPTANCE.md#cost-of-the-build-id-w24-2026-12-31)); no VM is started to ask for a
  version.
- *A running request.* A runtime that is told to stop finishes its request, but not one that
  has blocked the file server for 3 seconds, because nobody could reach that VM later. Another
  build being selected is no reason to end a request, so a busy runtime only refuses.
- *Two builds in turn* replace each other's runtime again and again. Each call is then about as
  slow as one-shot, and right. Rejected: a runtime for each build, because each costs memory
  until its idle timeout and the plugin would have to stop them all.
- *Limit:* the client of 0.1.0-rc.1 still tells a busy runtime of a later build to stop.

| Alternative | Reason against it |
| --- | --- |
| Compare the version numbers | Misses two builds with the same number, which is the usual case in development |
| A hash of the compiled files, or an id written by the build | Reading or shipping one more file; a copy of a build would count as the same, although one of the two can change |
| The runtime leaves its id in a file beside the socket, and the client compares before it connects | No new protocol version, but the file can belong to another VM than the one that answers, and a client of 0.1.0-rc.1 would not look at it |
| Ask for the status before every request | One more connection for each call |
| Only show the difference in `expipe-zsh status` | The wrong build goes on answering until somebody looks |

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

`dbg/2` prints the source of each stage. So the generated variable is renamed to `input` in
the parsed expression, with a context of its own as in a macro: the output is readable, and
`input` in an expression is still an undefined variable. `Macro.dbg/3` colors its heading and
arrows unless its option `syntax_colors` is `[]`, whether or not Elixir has colors switched on.
So a call of `dbg` in the expression means a macro of `Expipe.Eval` that calls Elixir's own one
and makes `[]` the default while `IO.ANSI.enabled?/0` is false. It gets there by the metadata of
the call in the parsed expression, the same that a `quote` writes for an imported macro. The
obvious ways have effects outside the expression: the setting `:dbg_callback` belongs to the whole
VM, and a module that is compiled while it names a function of expipe needs expipe to run; an
import reaches into the modules and quotes that the expression contains. These are left alone, as
is an expression that has an `import` or `use`, which could bring a `dbg` of its own. A qualified
`Kernel.dbg()` names its module itself, which the metadata cannot change, and `&dbg/0` has no
argument that would make it an ordinary function; both stay plain Elixir, too. What the
macro returns has no reference to expipe, and it leaves the options as they are if somebody has
set another callback. In the resident runtime it is always false. Colors in a warm call at a terminal would need a new
field in the request frame that says which descriptors of the client are terminals, and so a new
version of the protocol. That is not worth it for the colors of a debugging aid.

## Input and output

`Expipe.Input` reads the input to EOF as bytes and validates UTF-8, reporting the
offset of the first invalid byte instead of echoing data. In a one-shot call it reads
the [descriptor of the launcher](#one-shot-launcher), after the arguments and the
syntax have been checked. These ways to read were compared on macOS with OTP 29, for
21 MB, without the start of the VM:

| Way | 21 MB | Correct for every kind of input? |
| --- | --- | --- |
| Standard IO server (`IO.binread(:stdio, :eof)`), as before | 3.9 s | Yes, but OTP 26 and 27 read too early |
| Raw file opened as `/dev/fd/N` | 8 to 26 ms | No. On Linux this opens a file again: it starts at offset 0 instead of where the caller has stopped, and needs the permission to open it |
| Port on the descriptor (`{:fd, N, N}`) | 15 ms (pipe) | No. On macOS it never sees the end of a file or a FIFO, and stops within a FIFO; on both systems it waits forever on a descriptor that is not open for reading |
| Raw file made from the descriptor (`:prim_file.file_desc_to_ref/2`) | 6 to 30 ms | Yes, if the descriptor is in blocking mode, or no more is read than is there |
| `cat` as a helper process | not measured | One more process per call, and the VM closes the descriptor in its child processes |

So the last but one is used. The function is not documented. It has been the same in the
sources of OTP 26 to 29; the tests of the one-shot input fail if a release changes it, and
without it every one-shot call ends with a message and status 127.

A file is read from the current position in one piece of what is left, at most 256 MiB. A
read returns less than it was asked for only at the end, so nothing is read after that: at
a terminal it would take a second Ctrl+D.

**Streams that are shared.** Non-blocking mode (`O_NONBLOCK`) belongs to the pipe, socket or
terminal that is open, not to the descriptor. Another program that has it open can have set
it, or do so during the call. In this mode `:file.read/2` fails when it does not get all it
was asked for, and drops the part that it has read. To change the mode, as a port on the
descriptor does, would change it for the other program, too, and nothing could put it back
if a signal ends the call. So expipe never changes it, and reads in a way that depends on
the kind of input:

| Input | Linux | macOS |
| --- | --- | --- |
| Pipe | Opened again as `/proc/self/fd/N`: this gives an open file of its own, in blocking mode | Its size (`fstat`) is what there is to read: just that is read, or one byte to wait for more |
| Terminal | as a pipe | Opened again as `/dev/ttysNNN` or `/dev/tty` |
| Stream socket, seen by the native client | cannot be opened again: in pieces of 64 KiB in blocking mode, which `/proc/self/fdinfo/N` tells, else with the module `socket` | as a pipe |
| Other socket, or one whose type is not known | in blocking mode with one read of up to 256 MiB, else with the module `socket` | the same |
| FIFO | as a pipe | neither is possible: in pieces of 64 KiB in blocking mode, else byte by byte. Only the native client can ask for the mode, and marks it with a `+` in `__EXPIPE_STDIN` |

**Sockets with messages.** This is how a one-shot call reads them. On a datagram or seqpacket socket a read that asks for less than the
next message drops the rest of it, without an error. So one byte must never be read there to
wait for more, and no piece may end inside a message. In blocking mode one large read takes
message after message until the end. If it comes back full, the last message may have been cut,
and the call fails with `message too long`. In non-blocking mode `:file.read/2` would drop the
messages that it has when the next one is not there yet. The module `socket` of
Erlang/OTP waits without that and takes one message at a time. It puts a socket into
non-blocking mode when it takes it over, which is why expipe uses it only for one that is in
this mode, and into blocking mode when it closes it, so expipe never closes it: the end of the
VM does not change the mode.

The type of a socket cannot be found out in the VM without taking it over. The native client
asks for it and marks a stream with an `s` in `__EXPIPE_STDIN`. Without the mark a socket is
read as if it had messages, which is right for a stream, too, but limits it to 256 MiB in
blocking mode. Without the client the VM does not know the mode on macOS either. There it asks
`lsof`, a part of macOS, which took 25 ms; this happens only if the input is a socket.

An empty message is the end of the input, as in 0.1.0-rc.1 and for every program that calls
`read(2)`, which returns 0 for it as at the end.

This is about the input. On OTP 26 and 27 the VM puts its standard error into blocking mode,
so a terminal that is both ends up in this mode, as in 0.1.0-rc.1.

A read of one byte loses nothing if it fails; expipe then asks again every 10 ms. Byte by byte
takes about 7 seconds for 1 MB. What remains are inputs that become non-blocking while they are
read: a FIFO on macOS, and a socket, except a stream on macOS with the native client; and on
macOS a FIFO in this mode in a build without the client. There the call can fail with `resource
temporarily unavailable` ([known
limitation](TROUBLESHOOTING.md#one-shot-calls-and-large-input)). A one-shot
call never computes with a part of the input. A warm call does in one case: the client reads at
most 64 KiB at a time, so it [cuts a longer message of a
socket](TROUBLESHOOTING.md#a-long-message-from-a-socket-is-cut). On Linux a FIFO is opened for writing as well for a moment, because to open it
for reading waits for a writer if there is none any more.

A launcher of 0.1.0-rc.1 passes the input as standard input. For it `Expipe.Input` still reads
the standard IO server in latin1 binary mode, which on the BEAM means "bytes unchanged", and
then switches the device to unicode for the output.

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
