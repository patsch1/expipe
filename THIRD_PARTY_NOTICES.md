# Third-party notices

expipe is published under the [MIT license](LICENSE). This page names what comes from others:
what is included in this repository, what the tests download, and what expipe needs on your
system. It lists what is known. It is not a guarantee that nothing else in the repository
resembles code published elsewhere; what was compared, and what such a comparison cannot
show, is described under
[Licensing and provenance](docs/AI_DEVELOPMENT.md#licensing-and-provenance).

`make install` does not install this file, because nothing listed under "Included" is part of
an installation: it concerns two test helpers and one image in the documentation. The
license of expipe is installed as `share/expipe/LICENSE`.

## Included in this repository

### Powerlevel10k: three setup lines

[test/compat/lib.zsh](test/compat/lib.zsh) quotes the three lines that turn on the "instant
prompt" (`if`, `source`, `fi`) from the README of
[Powerlevel10k](https://github.com/romkatv/powerlevel10k) v1.21.0. The compatibility tests
write them into the startup file of a test shell, as a user of Powerlevel10k has them. The
license file of that version says:

```text
Copyright (c) 2009-2014 Robby Russell and contributors (see https://github.com/robbyrussell/oh-my-zsh/contributors)
Copyright (c) 2014-2017 Ben Hilburn <bhilburn@gmail.com>
Copyright (c) 2019 Roman Perepelitsa <roman.perepelitsa@gmail.com> and contributors (see https://github.com/romkatv/powerlevel10k/contributors)

MIT LICENSE

Permission is hereby granted, free of charge, to any person obtaining a copy of
this software and associated documentation files (the "Software"), to deal in
the Software without restriction, including without limitation the rights to
use, copy, modify, merge, publish, distribute, sublicense, and/or sell copies of
the Software, and to permit persons to whom the Software is furnished to do so,
subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY, FITNESS
FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE AUTHORS OR
COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER LIABILITY, WHETHER
IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM, OUT OF OR IN
CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE SOFTWARE.
```

One pattern in [test/zsh/lib.zsh](test/zsh/lib.zsh), which removes escape sequences from a
transcript, is in part the same as one in `internal/p10k.zsh` of Powerlevel10k. Where it came
from is not established. If it came from there, the license above applies to it.

### JetBrains Mono: the font in the demo recording

The image [docs/demo/demo.gif](docs/demo/demo.gif) shows text rendered with JetBrains Mono NL
2.304, "Copyright 2020 The JetBrains Mono Project Authors
(https://github.com/JetBrains/JetBrainsMono)", which is licensed under the
[SIL Open Font License 1.1](https://github.com/JetBrains/JetBrainsMono/blob/v2.304/OFL.txt).
The font file itself is not in this repository. The license requires fonts to remain under it,
and says that this requirement "does not apply to any document created using the Font
Software". So the image is part of expipe like the rest of the documentation, and the font is
named here as a credit. The image was rendered with
[agg](https://github.com/asciinema/agg), which is not included either.

## Downloaded for tests, not distributed

`make fetch-compat` downloads these projects into `_build/compat`, which Git ignores, for the
[tests with real Zsh frameworks and plugins](docs/COMPATIBILITY.md). The versions and checksums
are in [test/compat/manifest](test/compat/manifest). Apart from the three setup lines of
Powerlevel10k, the pattern named above and the two lines that load plugins as the README of zinit
recommends, nothing of them is known to be in this repository.
Nothing of them is in an installation of expipe.

| Project | Version | License |
| --- | --- | --- |
| [Oh My Zsh](https://github.com/ohmyzsh/ohmyzsh) | commit `aa66aabd` | MIT |
| [Powerlevel10k](https://github.com/romkatv/powerlevel10k) | v1.21.0 | MIT; the directory `gitstatus` in it has the GPL 3.0 |
| [zsh-autosuggestions](https://github.com/zsh-users/zsh-autosuggestions) | v0.7.1 | MIT |
| [zsh-syntax-highlighting](https://github.com/zsh-users/zsh-syntax-highlighting) | 0.8.0 | BSD 3-Clause |
| [fast-syntax-highlighting](https://github.com/zdharma-continuum/fast-syntax-highlighting) | v1.56 | BSD 3-Clause |
| [zsh-vi-mode](https://github.com/jeffreytse/zsh-vi-mode) | v0.14.0 | MIT |
| [antidote](https://github.com/mattmc3/antidote) | v2.4.0 | MIT |
| [zsh-defer](https://github.com/romkatv/zsh-defer) | commit `53a26e28` | GPL 3.0 |
| [zinit](https://github.com/zdharma-continuum/zinit) | v3.17.2 | MIT |
| [fzf](https://github.com/junegunn/fzf), program | v0.77.0 | MIT |
| [Atuin](https://github.com/atuinsh/atuin), program | v18.30.0 | MIT |
| [zsh-history-substring-search](https://github.com/zsh-users/zsh-history-substring-search) | v1.1.0 | BSD 3-Clause |
| [zsh-autocomplete](https://github.com/marlonrichert/zsh-autocomplete) | 26.08.04 | MIT |
| [Starship](https://github.com/starship/starship) | v1.28.1 | ISC |

The licenses were read on 2026-12-30, those of the last seven projects before Starship on
2026-12-31, in the license files of the downloaded archives. Those of Starship and fzf were read
in their repositories at the tag, because the archives hold only the program; that of
zsh-history-substring-search is in its code.
Single plugins and files inside these projects can have licenses of their own; they were not
examined one by one.

`make test-container` also downloads a [hexpm/elixir](https://hub.docker.com/r/hexpm/elixir)
image and Debian packages, and the CI workflow uses published GitHub Actions. They are not
part of expipe either.

## Needed on your system

expipe uses these programs and does not include them. Each has its own license:

- Zsh, for the interactive part;
- Elixir and Erlang/OTP, to build expipe and to run every expression;
- a C compiler, for the native client (without one, every call starts its own VM);
- `make`, to build and install from source;
- a POSIX shell and the standard Unix tools, which every supported system has;
- Homebrew, if you install expipe with it.

expipe has no Hex dependencies; see [mix.exs](mix.exs).
