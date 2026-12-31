# Installing expipe

Requirements, installation, upgrade and removal in detail. The short version is
in the [README](../README.md#install). There are two ways to install expipe: from source, as
described under [Install](#install), without root and without Homebrew, or with
[Homebrew](#homebrew). Neither edits a shell startup file.

## Requirements

- Zsh 5.9 (interactive use; tested with 5.9 and 5.9.3)
- Elixir 1.18 or newer (uses the built-in `JSON` module) on Erlang/OTP 26, 27,
  28 or 29. The [complete CI run](../CONTRIBUTING.md#what-ci-runs), started by hand and
  mandatory before a release, runs all four; the automatic job runs OTP 29. OTP 25 fails
  tests and is not supported. Elixir 1.17 does not build. `elixir --version` shows both
  versions. It does not matter where Elixir comes from. The package of Debian 13 (1.18.3) is
  new enough, the one of Ubuntu 24.04 (1.14) is not.
  [Elixir's installation page](https://elixir-lang.org/install.html) lists other ways to get
  a newer one. For a version manager see [below](#an-elixir-from-a-version-manager).
- macOS or Linux, a UTF-8 terminal and locale
- To build: GNU make and a POSIX shell. No Hex packages, no network access. Git, to get the
  source as below. On macOS the Command Line Tools have make, git and a C compiler
  (`xcode-select --install`).
- Optional: a C compiler (`cc`, or the one named by `CC`) for the *native
  client*, the small program that talks to the resident runtime. Without a
  compiler everything works, but every call starts its own VM (*one-shot*).

## Install

<!-- test/expipe/upgrade_test.exs runs this block: install -->
```sh
git clone --branch v0.1.0-rc.1 https://github.com/patsch1/expipe.git
cd expipe
make build
make install PREFIX="$HOME/.local"
```

This installs the release `v0.1.0-rc.1`. To work on expipe or to try what is not released
yet, leave out `--branch v0.1.0-rc.1`: that gives a development checkout of `main`. The two
are [upgraded differently](#upgrade).

The clone of a tag ends with a note about a `detached HEAD` state, and some versions of Git
also print `warning: refs/tags/... is not a commit!`. Both are expected.

`make build` says what it made of `bin/expipe`: `native client`, or `one-shot
launcher` with the reason. `EXPIPE_NATIVE=0 make build` skips the C compiler on
purpose. Everything works in such a build, but there is no resident runtime, so every call
takes as long as the first one. To change to the native client later, install a C compiler
and run `make build` and `make install` again. Before you go the other way, see
[below](#from-the-native-client-to-a-one-shot-only-build).

`make install` copies these files and prints the line to add to your
`~/.zshrc`. It never edits shell startup files. It also says when `$PREFIX/bin` is
not on `PATH`, and when another `expipe` comes first there. `make install V=1` shows
the commands it runs.

```text
$PREFIX/bin/expipe                            native client, or a symlink to expipe-oneshot
$PREFIX/lib/expipe/ebin/                      compiled code
$PREFIX/lib/expipe/libexec/expipe-oneshot     starts a VM for one call
$PREFIX/lib/expipe/libexec/expipe-runtime     starts the resident runtime
$PREFIX/share/expipe/expipe.plugin.zsh        Zsh plugin
$PREFIX/share/expipe/LICENSE                  license (MIT)
```

Add the printed line to `~/.zshrc`, then open a new shell. For the prefix above
it is equivalent to the second of these lines; the first one is optional, see below:

```sh
export PATH="$HOME/.local/bin:$PATH"
source "$HOME/.local/share/expipe/expipe.plugin.zsh"
```

Put the `source` line after the lines that load a framework such as Oh My Zsh and a prompt,
and before a syntax highlighter that you load yourself. Another order works as well, with
one difference in colour. [Compatibility](COMPATIBILITY.md) says what was tested.

The default `PREFIX` is `/usr/local` (`make build && sudo make install`);
`make install` runs neither Mix nor the C compiler again when the build is
current. `PREFIX` must be an absolute path; it can contain spaces. `DESTDIR` is supported
for packaging. A
package that depends on a certain Elixir also sets `ELIXIR_PATH=DIR:DIR`, the
directories of its `elixir` and `erl`; the installed launchers then start the VM
with these, while an expression still sees the caller's `PATH`.

With `$PREFIX/bin` on `PATH` scripts find the CLI; the plugin finds the
installed one either way. With it there, the command on the screen and in the
history is the short word `expipe`; without it, the quoted full path.

How the install steps were verified is recorded in
[the release evidence](ACCEPTANCE.md#install-and-documentation-examples). On 2026-12-30 the
commands of this section, of the next one and of a removal from a new clone also ran in a
Debian 13 container (arm64) as an ordinary user, with the Elixir package of Debian. A local
clone stood in for the one on GitHub.

### An Elixir from a version manager

The build uses the `elixir` that comes first on `PATH`, and so does every start of expipe
later. With a version manager that can be another one in some directories, and Erlang does
not promise to load code compiled for a newer release; expipe then says that its code
`was built for a newer Erlang/OTP`. To always use the Elixir of the build, install with its
directories. These commands ask Elixir for them, in the checkout after `make build`. The
`echo` must print two directories with a colon between them:

```sh
elixir_path=$(elixir -e 'IO.puts(Path.expand("../../bin", :code.lib_dir(:elixir)) <>
  ":" <> Path.join(:code.root_dir(), "bin"))')
echo "$elixir_path"
make install PREFIX="$HOME/.local" ELIXIR_PATH="$elixir_path"
```

Install again when you remove that version of Elixir or Erlang. An Elixir from Homebrew or
from the system's packages needs none of this. No particular version manager was tested.

### From a checkout, without installing

Run `make build` once, then source the plugin from the checkout:

```sh
source /path/to/expipe/expipe.plugin.zsh
```

The plugin then uses `bin/expipe` next to it, unless `EXPIPE_BIN` is set or there is an
`expipe` on `PATH`, for example an installed one: these
[come first](#which-cli-the-plugin-uses). A plugin manager that sources
`expipe.plugin.zsh` from a cloned repository should behave the same, provided
`make build` was run in that directory; no plugin manager was tested.

## Which CLI the plugin uses

On every Enter the plugin takes the first of these:

1. `EXPIPE_BIN`, if it is set and not empty: a path, or the name of a command on `PATH`.
   If that is not an executable file, the line is refused; nothing else is tried.
2. `expipe` on `PATH`, no matter which `expipe.plugin.zsh` was sourced.
3. `bin/expipe` next to the plugin, as in a checkout.
4. `PREFIX/bin/expipe`, if the plugin is in `PREFIX/share/expipe`. If it was sourced
   through a link, as in a Homebrew prefix, the prefix with the link counts before the
   one with the real file.

`expipe-zsh status` shows the result in the line `cli:`. The word `expipe` typed as a
command does not depend on the plugin; it is the one on `PATH`.

**Try a checkout while another version is installed.** Name its CLI, and start with a
shell that has no plugin yet:

```sh
cd /path/to/expipe
make build
zsh -f
export EXPIPE_BIN="$PWD/bin/expipe"
source ./expipe.plugin.zsh
expipe-zsh status
```

The line `cli:` of the status now names the checkout: `/path/to/expipe/bin/expipe`. `exit`
brings you back. In a shell that has loaded the installed plugin, `source` would
do nothing. To use such a shell, run `expipe-zsh unload` in it before the last three
lines; that also stops its resident runtime.

**A running runtime does not follow a switch to another build.** If `EXPIPE_BIN` or `PATH`
selects another CLI while the resident runtime of the shell is running, that runtime goes
on answering with the build it was started from
(a [known limitation](TROUBLESHOOTING.md#another-build-is-selected-while-a-runtime-is-running)).
`expipe-zsh status` already shows the new CLI and does not mention this.
`"$EXPIPE_BIN" --runtime status` (or `expipe --runtime status`) shows what is running in the
line `version=`. End it with `--runtime stop` in place of `--runtime status`; the next call
starts the selected build. A change in place, by `make build` or `make install`,
[needs no stop](#shells-that-are-open). For history entries that name the other CLI, see
[History](USAGE.md#history).

## Homebrew

```sh
brew install patsch1/expipe/expipe
```

This adds the tap [patsch1/homebrew-expipe](https://github.com/patsch1/homebrew-expipe) and
builds expipe from the source of the release. Homebrew 6.0 or newer loads a formula that is
not one of its own only if you [trust it](#look-at-the-plan-first). With the full name, as
above, it asks `[y/n]` in a terminal, and the answer holds for this formula only. The short
`brew install expipe` after `brew tap patsch1/expipe` is refused, with a hint to `brew trust`.

Then add the line that `brew` prints under "Caveats" to `~/.zshrc`, and open a new shell.
`brew info patsch1/expipe/expipe` prints it again. The caveats also say what to do without a
§ key: type ` |> `, or set `EXPIPE_KEY` above that line. The line is equivalent to this one:

```sh
source "$(brew --prefix)/share/expipe/expipe.plugin.zsh"
```

Take this path and not one with `Cellar` in it, which the next upgrade removes.

- **Elixir and Erlang** come from Homebrew. If they are installed there already, they are
  used, and not installed a second time. expipe always starts with these two, whatever a
  version manager puts first on `PATH`.
- **On Linux** Homebrew's Erlang needs many other packages, among them graphical libraries.
  In a fresh container all of them together took 4 GB. With an Elixir from another source,
  the installation from source needs much less.
- **Not both.** An `expipe` in `~/.local/bin` and one from Homebrew do not disturb each
  other, but [only one of them is used](#which-cli-the-plugin-uses).

### Look at the plan first

`brew install --dry-run patsch1/expipe/expipe` alone does not work. While the tap is not
added, it ends with `This command requires the tap patsch1/expipe. If you trust this tap, tap
it explicitly and then try again`. After `brew tap` it is refused until the formula is
trusted: `Refusing to load formula patsch1/expipe/expipe from untrusted tap patsch1/expipe`.
These three commands print the plan and install nothing:

```sh
brew tap patsch1/expipe
brew trust --formula patsch1/expipe/expipe
brew install --dry-run patsch1/expipe/expipe
```

They were run on 2026-12-30 with Homebrew 7.0.24 in a Linux container (arm64); on macOS only
the first refusal was seen.

**What the trust decision is about.** A formula is a Ruby program. Homebrew runs it with your
rights, also only to read it, as for a dry run. Homebrew's maintainers have not reviewed the
formulas in other people's taps, so it asks you. You decide whether you trust the owner of
[the tap](https://github.com/patsch1/homebrew-expipe), now and for later versions of the
formula. To decide, read
[the formula](https://github.com/patsch1/homebrew-expipe/blob/main/Formula/expipe.rb), which
is short.

- `y` at the question of `brew install patsch1/expipe/expipe`, and `brew trust --formula`,
  cover this one formula. `brew trust patsch1/expipe` would cover everything that the tap has
  or will have; expipe does not need that.
- In a script, without a terminal, `brew install` with the full name does not ask.
- **To take the trust back** after a look at the plan, without an installation:

  ```sh
  brew untrust --formula patsch1/expipe/expipe
  brew untap patsch1/expipe
  ```

  `brew untap` alone keeps the trust: after the next `brew tap patsch1/expipe` Homebrew would
  load the formula without a question. If expipe was installed, `brew uninstall expipe` removes
  the trust by itself. `brew trust` lists what is trusted. Seen on 2026-12-31 with Homebrew
  7.0.24 in a Linux container (arm64).

What was tested, on which systems, and what was not, is recorded in
[packaging/homebrew](../packaging/homebrew/README.md#what-was-verified). The file `expipe.rb` there is a
template and cannot be installed; the formula made from it is in the tap.

## Upgrade

How to get the new version depends on where the old one came from. In every case use
the same `PREFIX` as before; the `source` line in `~/.zshrc` stays the same. If you
source the plugin from a checkout, leave out `make install`, but run `make build` after
every update. Afterwards [open new shells](#shells-that-are-open).

### A checkout of a release

A clone made with `git clone --branch vVERSION` is on a tag and not on a branch, so
`git pull` stops with `You are not currently on a branch`. Fetch the tags and switch to
the release that you want; put its version in the place of `VERSION`:

<!-- test/expipe/upgrade_test.exs runs this block: release -->
```sh
git fetch --tags
git tag --list 'v*'
git switch --detach vVERSION
make build
make install PREFIX="$HOME/.local"
```

Do not switch to `main` for an upgrade: it holds the unreleased development version.

### A development checkout

This is a clone on the branch `main`:

<!-- test/expipe/upgrade_test.exs runs this block: development -->
```sh
git pull --ff-only
make build
make install PREFIX="$HOME/.local"
```

### Changes of your own in a checkout

`git status --short` lists them. If the new version changes one of the same files, git
stops with `Your local changes to the following files would be overwritten` and leaves
everything as it was. Otherwise it keeps your changes, and they are built into the new
version. To upgrade without them, commit them on a branch of your own or put them aside
with `git stash` first. If you have made commits on `main`, `git pull --ff-only` can stop
with `Not possible to fast-forward`; then merge or rebase as you prefer.

### A source archive

Extract the archive of the new release into a new directory, and run `make build` and
`make install PREFIX="$HOME/.local"` there. This replaces the installed files and also
removes compiled modules that the new version no longer has; files that do not belong to
expipe stay. Do not extract it over the old directory: source files that were dropped
would remain and be compiled again. You can delete the old directory afterwards, unless
you source the plugin from it.

### A Homebrew installation

```sh
brew update
brew upgrade expipe
```

### Shells that are open

Open new shells after an upgrade of expipe: a shell that was open before keeps the old
plugin. To replace it without a new shell, run `expipe-zsh unload` and then the `source`
line from `~/.zshrc`.

The resident runtime of an open shell needs nothing if the files it runs from were replaced
or removed, by `make build`, `make install` over the same prefix, or an upgrade of Elixir or
Erlang. The next call already uses the new version, in a VM of its
own, and the one after it starts a new runtime. A call that is running at that moment can
[fail with status 69](TROUBLESHOOTING.md#troubleshooting). Not noticed are files that were
overwritten in place, for example with `cp`, and a second change within the same second as
the last one before the runtime started. Run `expipe --runtime stop` after these.

If the old version stays in place next to the new one, as some package and version managers
leave it, the runtime goes on with it, which works. After such an upgrade of expipe,
`expipe --version` still prints the old version and `expipe --one-shot --version` the new
one. `expipe --runtime stop` in that shell ends the runtime, and the next call starts the
new version.

### From the native client to a one-shot-only build

This is a build with `EXPIPE_NATIVE=0` or without a C compiler, in the same place as one
with the native client. In every open shell, run `expipe --runtime stop` before `make
install` (or before `make build`, if you source the plugin from the checkout). The new
`expipe` is a script that cannot reach a resident runtime: calls run one-shot,
`expipe --runtime stop` is a usage error, and `expipe-zsh unload` leaves a runtime running
that was started before. If you have already switched, close the shell: the runtime ends
within about 5 seconds after it. Otherwise it ends at its idle timeout.

## Uninstall

In shells that have the plugin loaded, run `expipe-zsh unload` first. It
restores the previous widgets and key bindings and stops the resident runtime, except
[after a switch to a one-shot-only build](#from-the-native-client-to-a-one-shot-only-build).
If `bracketed-paste-magic` is defined, one small function, `_expipe_paste`, stays in that
shell, which keeps pasted text harmless. Zsh's own hook dispatcher (`add-zle-hook-widget`
and its `azhw:` functions and widgets) stays as well, without a hook of expipe. This and the
limits with keys in other keymaps are [described here](COMPATIBILITY.md#limitations); a new
shell has none of it.
Then:

```sh
make uninstall PREFIX="$HOME/.local"
```

This removes exactly the files listed above (and the `lib/expipe` and
`share/expipe` directories if they are then empty). Remove the `source` line
from `~/.zshrc` yourself, and the `PATH` and `EXPIPE_KEY` lines if you added them
for expipe only. A runtime that is still running when its files are removed ends
within about 5 seconds after its shell, or after its idle timeout. If there is
nothing to remove, `make uninstall` says `No expipe installation in ...`; use the
`PREFIX` of the installation. If you no longer have the source, get it again as under
[Install](#install); `make uninstall` needs neither Elixir nor a build. Afterwards you can
delete the source directory.

With Homebrew, use these commands in place of `make uninstall`:

```sh
brew uninstall expipe
brew untap patsch1/expipe
```

By default the first one also removes packages that were only installed for expipe, such as
Elixir and Erlang; an Elixir that you installed yourself with `brew install elixir` stays. To
keep them all, run `HOMEBREW_NO_AUTOREMOVE=1 brew uninstall expipe`. It also ends the
[trust](#look-at-the-plan-first) in the formula, which `brew untap` does not.

Three things can remain:

- Empty directories `bin`, `lib` and `share` in `PREFIX`, also if `make install` created them.
- An empty directory `expipe-UID` (UID is your numeric user id) in
  `XDG_RUNTIME_DIR`, `TMPDIR` or `/tmp`. Remove it with `rmdir`. If a start of a runtime
  was killed, it can contain a file whose name is a dot and six letters or digits. Delete
  that first, when no runtime is running.
- History entries of the form `... | expipe '|>' '...'`. They still call `expipe`,
  and running one gives `command not found: expipe`.

## Try it in a clean session

This leaves your shell configuration alone: `zsh -f` skips your startup files
(only the system-wide `/etc/zshenv` is still read) and writes no history file.

```sh
cd /path/to/expipe
make build
zsh -f
source ./expipe.plugin.zsh
```

If another `expipe` is on `PATH`, set `EXPIPE_BIN` as shown
[above](#which-cli-the-plugin-uses), or that one runs.

Then type `printf 'web\ndb\nweb\n'`, press §, type
`lines() |> Enum.frequencies()` and press Enter. A recorded run of this
session, rendered as the terminal showed it:

```text
demo% source ./expipe.plugin.zsh
demo% expipe-zsh status
key: §
cli: /path/to/expipe/bin/expipe
elixir: <elixir-dir>/elixir
accept-line: user:_expipe_accept
session: /path/to/runtime-dir/expipe-UID/PID-6181240e.sock
runtime: not running
demo% printf 'web\ndb\nweb\n' | '/path/to/expipe/bin/expipe' '|>' 'lines() |> Enum.frequencies()'
%{"db" => 1, "web" => 2}
demo% printf 'web\ndb\nweb\n' | '/path/to/expipe/bin/expipe' '|>' 'lines() |> Enum.frequencies() |> map_size()'
2
demo% expipe-zsh status | tail -n 2
session: /path/to/runtime-dir/expipe-UID/PID-6181240e.sock
runtime: running, process 13241, 2 calls
```

The second command was recalled with Up and extended. `make smoke` runs a
longer scripted session against a temporary install; its transcript is in
[docs/ACCEPTANCE.md](ACCEPTANCE.md#clean-session-smoke-test).

No § key on your keyboard? Run `expipe-zsh key '^Xp'` (Ctrl+X, then p), or
just type ` |> `. [More about keys](USAGE.md#another-key).
