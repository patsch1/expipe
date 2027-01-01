# Compatibility with Zsh frameworks, prompts and plugins

expipe wraps `accept-line`, uses four line editor hooks, binds a key and stops
its runtime when the shell exits. Frameworks, prompts and plugins use the same
places. This page says what was tested with their real code, and what was not.

Tested on 2026-12-29 on macOS 27.2 (arm64) with Zsh 5.9 (`/bin/zsh`, the system's
shell) and Zsh 5.9.3 (Homebrew), in a real interactive Zsh in a pseudo-terminal, with
a temporary home: with each Zsh all 220 tests passed in a complete run, and none was
skipped. With `/bin/zsh` that was the second run; in the first one test failed, for a reason
that is not known ([details](ACCEPTANCE.md#release-candidate-tree-2026-12-29)). On 2026-12-30
the complete suite ran again on the same Mac, once with each Zsh, and all 220 tests passed
([details](ACCEPTANCE.md#release-preparation-2026-12-30)). The
[complete CI run](../CONTRIBUTING.md#what-ci-runs), which is started by hand, has the suite
on Ubuntu 24.04 (x86_64) with Zsh 5.9 and the core cases on macOS with `/bin/zsh`. A pull
request that changes the plugin gets a part of the suite on Ubuntu: the core cases in
every configuration with expipe loaded last, the other cases mainly with Oh My Zsh and its
plugins (`make test-compat-quick`). On Ubuntu the complete suite passed on the release
candidate; two tests with Powerlevel10k had failed in the first attempt and passed when the
job was repeated. An earlier complete run on Ubuntu, the first one, found the last entry under
[found and fixed](#found-and-fixed). The latency figures are from macOS only.

On 2026-12-31, with the typed line on the screen, the search widgets, the choice of a key, and the
plugin managers and history tools below, the suite had 513 tests. All passed on the same Mac in a
complete run with each Zsh, and the 178 of the plugin managers and history tools also in a Linux arm64
container (Debian 13, Zsh 5.9)
([details](ACCEPTANCE.md#plugin-managers-and-history-tools-2026-12-31)). After the last changes of that day to the display, the search and pasting, it
ran again completely with Zsh 5.9.3 only, and all 513 passed
([details](ACCEPTANCE.md#display-off-by-default-and-wrappers-that-change-the-line-2026-12-31)). With four tests
of the first start of a framework (K07) the suite now has 517. Together with all other changes of these
days it ran completely on the same Mac, on 2027-01-01 with Zsh 5.9.3 and in the night after it with
`/bin/zsh`, and all 517 passed. On Ubuntu 24.04
(x86_64) one test failed in the first attempt, K04 fzf history, and all 517 passed when the job was repeated. The mistake
was in the test; its correction has not run on Ubuntu
([details](ACCEPTANCE.md#the-complete-tree-2027-01-01)).

The runs up to 2026-12-30 were made while expipe was developed in a private repository. The results are
taken from its records, which readers cannot inspect. You can [repeat the tests](#run-it).

## What the results mean

Every configuration on this page has one of these labels:

| Label | Meaning |
| --- | --- |
| **tested automatically** | The real code of the framework, plugin or program, in a real interactive Zsh in a pseudo-terminal |
| **simulated** | A stand-in for a tool, or bytes that imitate a terminal program |
| **tested in a real terminal program** | Somebody used it in a terminal program and wrote down what happened |
| **reported by users** | The same, reported by somebody outside the project, with version and date |
| **not checked yet** | Nobody has tried it |

Today everything in the tables below is **tested automatically**. Two parts of these tests are
**simulated**: the keys, which are the bytes that a terminal would send, and the answer to the
question for the cursor position, which fzf asks the terminal. Nothing is
tested in a real terminal program, and there are no reports of users yet. You can
[send one](https://github.com/patsch1/expipe/issues/12); it takes about five minutes.

## Short version

- expipe works with every configuration below, loaded first or last.
- Recommended order: framework and prompt, then expipe, then the syntax
  highlighter. If the framework loads the highlighter, as with Oh My Zsh's
  `plugins=(...)`, load expipe after the framework. The only
  difference is the colour of a recalled line (see [limitations](#limitations)).
- Powerlevel10k's instant prompt block stays at the top of the startup file.
  expipe prints nothing when it is loaded.
- With antidote or zinit, load expipe at once, not deferred (`kind:defer`, `wait`), also if
  other plugins are deferred. Deferred, it works as soon as it is loaded, but a ` |> ` line
  that you enter before that goes to Zsh as it is, which can create or overwrite a file
  ([details](#limitations)).
- What you choose in fzf or Atuin is the stored command. It runs as it is, once.

In `~/.zshrc`:

```zsh
source $ZSH/oh-my-zsh.sh
source /path/to/expipe.plugin.zsh
```

## Versions

Pinned with checksums in [`test/compat/manifest`](../test/compat/manifest).

| Upstream | Version |
| --- | --- |
| Oh My Zsh | commit `aa66aabd6b64e90c66d9e177bcd0d8e01c0201a5` (2026-12-28) |
| Powerlevel10k | v1.21.0 |
| Starship | v1.28.1 |
| zsh-autosuggestions | v0.7.1 |
| zsh-syntax-highlighting | 0.8.0 |
| fast-syntax-highlighting | v1.56 |
| zsh-vi-mode | v0.14.0 |
| antidote | v2.4.0 |
| zsh-defer, which antidote uses for `kind:defer` | commit `53a26e287fbbe2dcebb3aa1801546c6de32416fa` |
| zinit | v3.17.2 |
| fzf | v0.77.0, the program of the release |
| Atuin | v18.30.0, the program of the release |
| zsh-history-substring-search | v1.1.0 |
| zsh-autocomplete | 26.08.04 |

## Matrix

Every entry is an automated test and passed, with expipe loaded before and after
everything else in the configuration (plain Zsh: one order), and with both Zsh versions. `-`
means that the case was not run there.

Core (K01): the key; Enter on a mixed line; quoted markers; ordinary commands and
pipelines unchanged; a refused line; `$?` and `$pipestatus`; Up and Enter; Ctrl+C
at the prompt and during a run; `expipe-zsh status`; `expipe-zsh unload`, after
which the other plugins still work; loading again; one warm runtime, gone after
unload and after `exit`. It runs with the real client and runtime.

The other columns are K02: *hooks* (a widget that calls `zle .accept-line`, then
recall), *keys* (`§`, `§` twice, `expipe-zsh key '^Xp'`, the `emacs`, `viins` and
`vicmd` keymaps), *history* (Up, Down, prefix search, Ctrl+R), *reload*
(`source ~/.zshrc` twice, then unload and load twice).

| Configuration | Core | Hooks | Keys | History | Reload | Paste | Continuation lines |
| --- | --- | --- | --- | --- | --- | --- | --- |
| Plain Zsh | pass | pass | pass | pass | pass | pass | pass |
| Oh My Zsh, default theme, `plugins=(git)` | pass | pass | pass | pass | pass | pass | pass |
| Powerlevel10k (lean), instant and transient prompt | pass | pass | pass | pass | pass | - | pass |
| Starship | pass | pass | pass | pass | pass | - | pass |
| zsh-autosuggestions | pass | pass | pass | pass | pass | pass | - |
| zsh-syntax-highlighting | pass | pass | pass | pass | pass | pass | - |
| `bindkey -v` | pass | pass | pass | pass | pass | - | - |
| Oh My Zsh with `vi-mode` | pass | pass | pass | pass | pass | - | - |
| Oh My Zsh, autosuggestions, syntax highlighting | pass | pass | pass | pass | pass | pass | pass |
| The same with Powerlevel10k as its theme | pass | pass | pass | pass | pass | pass | pass |
| Starship, autosuggestions, syntax highlighting | pass | pass | pass | pass | pass | - | pass |
| `bindkey -v`, autosuggestions, syntax highlighting | pass | pass | pass | pass | pass | pass | pass |
| Oh My Zsh with `vi-mode`, autosuggestions, syntax highlighting | pass | pass | pass | pass | pass | - | - |
| fast-syntax-highlighting | pass | pass | pass | pass | - | - | - |
| zsh-vi-mode | pass | pass | pass | pass | - | - | - |

Further automated cases, in both load orders:

| Case | Configurations | Result |
| --- | --- | --- |
| Enter and recall in vi command mode | the five vi configurations | pass |
| Accepting a suggestion fully; accepting one word (where Ctrl+Right does that) and typing on; Enter without accepting | all with autosuggestions | pass |
| Suggestions as typed, with `ZSH_AUTOSUGGEST_STRATEGY=(expipe history)`: accepted and run, after a typed ` \|> `, for ordinary lines, after unload | all with autosuggestions | pass |
| `expipe-history-search-backward`, bound by the user, pressed once and twice | every configuration | pass |
| Two shells sharing a history file (`SHARE_HISTORY`, `EXTENDED_HISTORY`) | plain, Oh My Zsh, both large combinations | pass |
| Paste with `bracketed-paste-magic` and `url-quote-magic` | all with Oh My Zsh in the column *Paste* | pass |
| The same with dynamic `paste-init` and `paste-finish` styles (`zstyle -e`), which `expipe-zsh unload` leaves as they were | Oh My Zsh, Oh My Zsh with both plugins | pass |
| No output during the instant prompt | both with Powerlevel10k | pass |
| Screen after Enter, with `EXPIPE_DISPLAY=typed`: the typed line once, above the output, also over several rows and after Enter in an incremental search (not in the vi configurations without a key for it); the generated command never drawn; by default the generated command, once | every configuration | pass |
| Choose F5 with `expipe-zsh key`; then write a line with it, accept a suggestion as typed after it, and search for the line: one call and one copy of the typed line each time | plain, zsh-autosuggestions, Oh My Zsh with both plugins, with Powerlevel10k and with `vi-mode` too, zsh-vi-mode | pass |
| `cd`, `cd -`, `AUTO_CD`, `AUTO_PUSHD` between warm calls | plain, Oh My Zsh, Oh My Zsh with Powerlevel10k and both plugins | pass |
| A development version from before the fixes [below](#found-and-fixed) unloaded, then this one loaded (one order) | zsh-autosuggestions, Oh My Zsh with both plugins | pass |
| fast-syntax-highlighting loaded by hand at a later prompt, then expipe unloaded and loaded (one order) | Oh My Zsh loaded after expipe | pass |
| Colours of a ` \|> ` line | both highlighters, Oh My Zsh with both plugins | see below |

The configurations differ from a user's in a few settings, so that they need no
network and write only to the test directory. Powerlevel10k and zsh-vi-mode write
compiled files next to their code, so each test uses its own copy of them; the
others are read from the cache. Oh My Zsh: no update check,
no check of the owner of completion directories. Powerlevel10k: `gitstatus` is
off, because it would download a program; the transient prompt is set to `always`.
Starship: an empty configuration file. Every configuration: directories that Zsh's `compaudit`
calls insecure, for example because every user can write to them, are not in `fpath`.

### Plugin managers and history tools

Added on 2026-12-31 in [`test/compat/tools.test.zsh`](../test/compat/tools.test.zsh); all
**tested automatically**, in both load orders. The columns are those of the matrix above.

| Configuration | Core | Hooks | Keys | History | Reload | Paste |
| --- | --- | --- | --- | --- | --- | --- |
| antidote: autosuggestions and syntax highlighting with `kind:defer`, expipe loaded by `source` | pass | pass | pass | pass | pass | pass |
| The same, expipe in antidote's list, deferred too | pass | pass | pass | pass | pass | pass |
| zinit: fast-syntax-highlighting and autosuggestions in turbo mode (`wait`), expipe loaded by `source` | pass | pass | pass | pass | pass | pass |
| The same, expipe loaded by zinit, in turbo mode too | pass | pass | pass | pass | pass | pass |
| fzf, `source <(fzf --zsh)` | pass | pass | pass | pass (without Ctrl+R) | - | pass |
| Atuin with `bind_up_arrow = false` | pass | pass | pass | pass (without Ctrl+R) | - | pass |
| zsh-history-substring-search on the arrow keys | pass | pass | pass | pass | - | pass |
| zsh-autocomplete | pass | pass | pass | - | - | pass |

| Case | Configurations | Result |
| --- | --- | --- |
| The deferred plugins are not there at the first prompt and are there afterwards; expipe prints nothing | the four with a plugin manager | pass |
| Suggestions, also as typed with `(expipe history)` | the four with a plugin manager | pass |
| The screen after Enter with both values of `EXPIPE_DISPLAY`; with `typed` the generated command is not drawn, not even for a moment, also if expipe is loaded last and deferred | all eight | pass |
| `expipe-history-search-backward`, bound by the user, pressed once and twice; a key chosen with `expipe-zsh key` together with it and with the typed line on the screen | all eight | pass |
| fzf, Ctrl+R: an entry is found by a part of it and by the whole line as typed, is put into the line as the stored command, runs once, and Up then shows it as typed; Esc leaves the line; Ctrl+R after `expipe-zsh unload` | fzf; Oh My Zsh with both plugins, then fzf | pass |
| fzf, Ctrl+T and `**` with Tab in the shell command, then the key; Alt+C with an unfinished ` \|> ` line, which comes back | the same | pass |
| Atuin, Ctrl+R: Tab puts the stored command into the line, Enter runs it, once each; an entry is found by the start of the line as typed; Esc leaves the line | Atuin; Oh My Zsh with both plugins, then Atuin | pass |
| Atuin, Up in its default configuration opens the same search; Ctrl+P shows the line as typed | the same | pass |
| Suggestions from Atuin are the stored command; with `ZSH_AUTOSUGGEST_STRATEGY=(expipe history)` after Atuin they are the lines as typed | zsh-autosuggestions, then expipe, then Atuin (one order) | pass |
| zsh-history-substring-search finds and shows the stored command, which runs once | zsh-history-substring-search | pass |
| zsh-autocomplete: an entry chosen in the menu on Up, or in the list of its Ctrl+R with Down, is the stored command and runs once | zsh-autocomplete | pass |

The managers find the plugins where they would have cloned them, and clone nothing: their
download and update commands are **not checked yet**, and neither is a clone of expipe
made by them. fzf used Perl, as it does where Perl is installed; its other way to read the
history is not checked yet. Atuin runs without its server, its daemon and its update check.

**Choosing a key.** Added on 2026-12-30, in every configuration
and both load orders: `expipe-zsh key` reads F5 and Alt+l, names the macro that Oh My Zsh has on Alt+l, and with the
key off all bindings are as before. All 29 cases
passed on 2026-12-31 on macOS with Zsh 5.9 and with 5.9.3. Ubuntu has not run these cases.
The keys are the bytes that a terminal would send, written to a pseudo-terminal. Nobody has
typed them on a keyboard in a terminal program.

## Limitations

- **Colours.** The highlighters do not know Elixir and colour the expression as
  shell text. If the highlighter was loaded before expipe, a recalled line has the
  colours of the stored command until the next key. Neither changes what is
  entered or run.
- **Suggestions come from history,** which holds the generated command. After
  `printf abc |> String.upcase()`, typing `printf a` suggests
  `printf abc | expipe '|>' 'String.upcase()'`. Accepted, it runs as it is, once.
  For a line with a typed ` |> ` nothing is suggested. With
  [`ZSH_AUTOSUGGEST_STRATEGY=(expipe history)`](USAGE.md#search-for-a-typed-line) the
  suggestions are the lines as typed. After `expipe-zsh unload` this strategy stays as a
  function that calls the plugin's own `history`.
- **History search of other tools.** expipe does not touch the keys of fzf, Atuin,
  zsh-history-substring-search and zsh-autocomplete. They show, search and insert the stored
  command, `printf abc | expipe '|>' 'String.upcase()'`, and it runs as it is. fzf and Atuin
  also found it by words of the line as typed; zsh-history-substring-search does
  not find `|> String`. In fzf, the entry stays the stored command in the line; to edit it as
  typed, run it and press Up, or use the [search of expipe](USAGE.md#search-for-a-typed-line).
- **Up with Atuin or zsh-autocomplete** opens their own list, with the stored commands. For the
  line as typed press Ctrl+P with Atuin, or set `bind_up_arrow = false` in its configuration.
- **expipe loaded later than the first prompt,** by a plugin manager with deferred loading:
  until it is loaded, § is an ordinary character and ` |> ` is not handled. Zsh reads
  `cmd |> word` as a redirection then and creates or overwrites the file `word`. expipe cannot
  prevent that, so do not defer it.
  If you also bind `expipe-history-search-backward` in the startup file and
  fast-syntax-highlighting is loaded before expipe, that plugin prints once
  `zsh-syntax-highlighting: unhandled ZLE widget 'expipe-history-search-backward'`. This is
  harmless: the key works as soon as expipe is loaded. Seen with zinit's turbo mode.
- **Oh My Zsh's space key** (`magic-space`) expands history events while you type,
  also in the expression: `!!` followed by a space becomes the previous command.
  The result is visible before Enter. `!q` and `!=` stay as typed unless history has a
  matching entry. To switch it off: `bindkey ' ' self-insert`.
- **Screen after Enter.** By default the screen shows the generated command. With
  `EXPIPE_DISPLAY=typed` the typed line stays, also with a transient prompt, and also if expipe
  is loaded at a prompt, after zsh-autosuggestions has started. For one
  ` |> ` line expipe puts a widget of its own in the place of `zle-line-finish` and gives it
  back before the other hooks run ([how](DESIGN.md#why-the-typed-line-on-the-screen-is-optional)). If fast-syntax-highlighting is loaded after
  expipe, together with zsh-autosuggestions, the line loses its colors and gets them back at
  Enter, at once.
- **Hooks that read or change the accepted line.** By default they find the generated command.
  With `EXPIPE_DISPLAY=typed` a `zle-line-finish` hook finds the typed
  line in `BUFFER`, with ` |> `. If it saves that, for example with `print -s`, it saves a line
  that writes to a file when it is run without the plugin. What it adds before or after the
  line is run as shell code, as always. The same goes for a widget that was on `accept-line`
  before expipe was loaded. Code that wraps expipe's `accept-line` finds one blank in `BUFFER`
  after the call; if it writes something else there, the line is not run and comes back
  ([the rule](SPEC.md#5-editor-quality)). `preexec` and
  `zshaddhistory` hooks get the generated command. None of the frameworks, prompts and plugins
  tested here stores or changes the line in these places: they set the prompt, the cursor, the
  terminal mode or the colors.
- **Unload.** With autosuggestions or fast-syntax-highlighting, `expipe-zsh
  unload` can leave a pass-through widget, because the other plugin has wrapped
  `accept-line`. expipe says so.
- **One function stays after unload** if `bracketed-paste-magic` is defined:
  `_expipe_paste`, which then only calls `bracketed-paste-magic` with the same
  arguments. A widget of yours can have taken this name from
  `$widgets[bracketed-paste]` while expipe was loaded. Without the function, Zsh
  would read a pasted text as typed keys and run its lines. Loading expipe again
  replaces it.
- **Zsh's own hook dispatcher stays after unload,** because other plugins may use it, too:
  the functions `add-zsh-hook`, `add-zle-hook-widget` and `azhw:zle-*`, four widgets such as
  `zle-line-finish` that call them, and the styles `zle-hook types` and
  `zle-line-finish widgets` (one for each of the four). expipe's hooks are no longer in
  these lists, and with an empty list the widgets do nothing.
- **Unload from a widget of your own.** If your widget calls `expipe-zsh unload` directly
  after the key of expipe and then reads `$widgets`, Zsh can crash. Call it at the prompt.
- **Your own copies of expipe's widgets,** such as `zle -A accept-line my-accept`, do
  not work after unload: their key shows an error and nothing runs.
- **Copied keymaps.** expipe binds the key in `emacs` and `viins` only. A keymap
  copied from one of them while expipe is loaded (`bindkey -N mine emacs`) keeps the
  binding, also during a paste: with `bracketed-paste-magic`, a pasted `§` is lost
  there, and a character with the same first byte can block the editor until Ctrl+C.
  `expipe-zsh key` does not change such a keymap, because a binding there can be your
  own; if one is in use, it says so. Copy the keymap before you load expipe, or remove the binding with
  `bindkey -M mine -r $'\u00a7'`; `§` is then an ordinary character there.
- **Unload and other keymaps.** In `emacs` and `viins` the key gets its previous binding
  back. Every other binding to a widget that unload deletes is removed, in all
  keymaps, also one that you made yourself with `bindkey`. The key is then unbound: `§` is
  an ordinary character in a keymap copied from `emacs` or `viins` and does nothing in one
  copied from `vicmd`; `^X|` does nothing in all three. An ASCII key of one byte, such
  as `^T`, does not get the binding back that it had before expipe was loaded.
- **Hooks replaced later.** The hooks are checked once, before the first prompt
  after loading. If `zle-line-finish` is replaced after that, for example by a
  framework loaded by hand at a later prompt, recall shows the stored command, and
  a widget that calls `zle .accept-line` can pass a raw `|>` to Zsh, which then
  creates or truncates a file. Enter is not affected. To repair the hooks,
  load the plugin file again.
- **`precmd_functions=(...)` after expipe.** An assignment that replaces the list
  removes this check. If Oh My Zsh is also loaded after expipe, the
  `zle-line-finish` hook stays lost, with the same consequence, and a pasted `§` is
  not protected in the `bracketed-paste-magic` that it sets up. Use
  `precmd_functions+=(...)` or `add-zsh-hook`, or load expipe last.
- **A hook widget that expipe had to move** runs after the other hooks and sees
  `_expipe_was_line-finish_1` or a similar name in `$WIDGET`. It stays in the list
  of hooks after `expipe-zsh unload`, because it belongs to the other plugin.
- **Pasting.** While expipe is loaded, widgets that run `bracketed-paste-magic` run
  `_expipe_paste`, which calls it with the key switched off. Your styles, such as
  `paste-init` and `paste-finish`, are not read or changed. expipe looks for these
  widgets before each prompt. If one is defined while you edit a line, for example by
  deferred loading in a `zle -F` handler, the key in a pasted text still acts until
  the next prompt: `a§b` becomes `ab`. A widget
  function of your own that calls `bracketed-paste-magic` is not recognized: there a
  pasted `§` can be lost, and a character with the same first byte can block the
  editor. Use the styles instead, or an ASCII key.
- **A new version of the plugin file** takes effect in a new shell, or after
  `expipe-zsh unload`. Sourced over another loaded version, it leaves
  that one as it is and prints nothing.

## Found and fixed

| Problem | With |
| --- | --- |
| No line could be entered (`No such widget`) | fast-syntax-highlighting loaded after expipe |
| The `zle-line-finish` hook was lost, so a widget that calls `zle .accept-line` could pass a raw `\|>` to Zsh, which creates a file | Oh My Zsh loaded after expipe, or its startup file read again |
| Zsh's hook dispatcher called itself when expipe was loaded again | fast-syntax-highlighting |
| A pasted `§` was lost, and a pasted character with the same first byte (`°`, `©`, a no-break space) blocked the editor | `bracketed-paste-magic`, on by default in Oh My Zsh |
| A second replacement of `zle-line-finish` removed the hook saved at the first | two frameworks, or one loaded again |
| Two pastes on one line could switch the key off | `bracketed-paste-magic` with a user's `paste-finish` style |
| A dynamic `paste-init` or `paste-finish` style (`zstyle -e`) was replaced by its source text, also after unload | `bracketed-paste-magic` |
| Enter called itself without end after unloading an older version and loading this one | a plugin that wraps `accept-line`, such as zsh-autosuggestions |
| After unload, a pasted line ran without Enter | a user's widget that had saved the function name of `bracketed-paste` while expipe was loaded |
| A paste started by a paste hook switched the key off for the rest of the session | `bracketed-paste-magic` with such a `paste-init` style |
| After unload, `§` could not be typed in a keymap copied while expipe was loaded, and Zsh could crash when something read `$widgets` | any keymap in which a key was still bound to a deleted widget |
| Zsh could crash at a prompt, because expipe searched `$widgets` by value | a widget that was deleted while a key was bound to it |
| A user's `ERR` trap ran for expipe's own commands: at load, on Enter, and on every key after unload | `trap ... ERR` or `TRAPZERR`, no plugin |
| Up stopped at a ` \|> ` entry and went no further | zsh-history-substring-search |
| `§` pressed twice gave `\|> §` instead of a literal `§` when a suggestion had arrived between the two presses; Zsh 5.9 only, not 5.9.3 | zsh-autosuggestions |

Each has a regression test in `test/zsh/editor.test.zsh` that needs none of these
plugins.

## Latency

Milliseconds from Enter until the next prompt is drawn and takes input. Median and
95th percentile of 50 samples; two runs. `builtin` is `:`, `pipeline` is
`printf 'abc\n' | tr a-z A-Z`, `warm` is `printf 'abc\n' |> String.upcase()`.

| Configuration | Command | Without expipe, run 1 | With, run 1 | Without, run 2 | With, run 2 |
| --- | --- | --- | --- | --- | --- |
| Plain Zsh | builtin | 3.2 / 5.7 | 4.0 / 6.7 | 2.7 / 5.6 | 4.0 / 7.3 |
| Plain Zsh | pipeline | 9.8 / 16.4 | 10.2 / 14.4 | 8.9 / 16.9 | 9.5 / 18.2 |
| Plain Zsh | warm | - | 14.1 / 23.7 | - | 11.9 / 15.0 |
| Oh My Zsh | builtin | 7.0 / 14.8 | 8.4 / 15.1 | 7.4 / 10.8 | 8.0 / 12.4 |
| Oh My Zsh | pipeline | 13.6 / 26.4 | 12.9 / 22.6 | 12.0 / 19.9 | 12.7 / 19.4 |
| Oh My Zsh | warm | - | 14.5 / 22.6 | - | 15.2 / 22.9 |
| Oh My Zsh, Powerlevel10k, both plugins | builtin | 40.8 / 46.5 | 40.9 / 45.7 | 42.1 / 48.0 | 43.2 / 51.7 |
| Oh My Zsh, Powerlevel10k, both plugins | pipeline | 43.2 / 50.8 | 42.9 / 52.9 | 44.2 / 49.8 | 44.5 / 49.7 |
| Oh My Zsh, Powerlevel10k, both plugins | warm | - | 47.9 / 52.6 | - | 46.8 / 56.7 |

With expipe the medians of ordinary commands differ by between 0.6 ms less and
1.4 ms more. For the builtin they were higher with expipe in all six comparisons,
by 0.1 to 1.4 ms; for the pipeline the sign changes. The samples of one command
spread by several milliseconds, so the size of the added delay is known only
roughly. It does not grow visibly with the number of plugins; with
Powerlevel10k most of the time is the prompt.

Measured on 2026-12-28, before the last fixes of the release candidate, and not repeated:
Apple M1 Pro with 10 cores, macOS 27.2, Zsh 5.9.3; one-minute load
averages between 6.4 and 7.3 from other programs, so these figures compare the
setups and are no absolute times. Two shells, with and without expipe, ran side
by side and the samples alternated. Method:
[`scripts/bench-compat.zsh`](../scripts/bench-compat.zsh).

## Not tested

Everything here is **not checked yet**.

- Linux other than Ubuntu 24.04 on x86_64, Intel Macs, and Zsh versions other than
  5.9 and 5.9.3. Zsh 5.9.3 was run on macOS only. Zsh before 5.9 takes another code path in
  zsh-syntax-highlighting; 5.9 and 5.9.3 take the same one. The latency was measured with
  5.9.3 only.
- Plugin managers other than antidote and zinit, such as zplug, zim and sheldon; the download
  and update commands of antidote and zinit.
- Other themes and plugins of Oh My Zsh, Prezto, other configurations of
  Powerlevel10k, `gitstatus`, and Starship modules that need a configuration.
- zsh-vi-mode combined with other plugins; fast-syntax-highlighting with others than
  zsh-autosuggestions.
- fzf and Atuin in vi mode, in tmux and with settings of their own; fzf without Perl;
  fzf-tab, McFly, hstr and other programs that replace Ctrl+R or Tab.
- Other suggestion strategies than `history`, `expipe` and `atuin`.
- Real terminal programs, keyboards and keyboard layouts. The tests write the bytes of a key to
  the pseudo-terminal and read it directly.

Nothing on this page was checked only by hand.

## Run it

```sh
make build
make fetch-compat
make test-compat
```

With another Zsh:

```sh
EXPIPE_ZSH=/bin/zsh make test-compat
```

`make fetch-compat` downloads the pinned archives and checks them before it unpacks them.
`make test-compat` needs no network. It only compares the recorded checksums with the
manifest; it does not notice unpacked files that were changed afterwards. Delete
`_build/compat` to fetch everything again.
