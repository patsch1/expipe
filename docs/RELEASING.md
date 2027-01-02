# Releasing expipe

For maintainers. The steps are commands for a clean checkout of `main` on macOS or
Linux, with `git`, the GitHub CLI `gh`, and podman or docker for the container runs.

**Not verified yet** marks a step, or a part of one, that had not been run in the form that is
described here when this was written, or of which there is no record. That a release exists does
not show that these commands made it. When you have run such a step, correct it here and remove
the mark. The other steps were run during the private development of expipe.

The version is defined once, as `@version` in `mix.exs`. The CLI, the resident
runtime and `expipe.app` take it from there when they are compiled; the native client
has none of its own. The changelog, the README, the installation guide and the release
notes repeat it, and `test/expipe/version_test.exs` fails if they do not. A version that
ends in `dev` marks the time between releases, when these documents name the last
release.

## Release candidate

These are the steps for every release candidate, such as `0.1.0-rc.2`. The tag is the
version with a `v` in front.

The first one, `0.1.0-rc.1`, was published as the initial commit of the public repository and
therefore did not follow the pull-request steps below.
[How expipe was built](AI_DEVELOPMENT.md) says more about that.

The order follows from these dependencies:

- The complete CI run counts only for the commit that is tagged. So nothing in that commit
  may need a change afterwards: the changelog has no date, and the release notes in it do not
  name the run.
- The formula needs the checksum of the archive that GitHub makes for the tag.
- The smoke test needs only the public tag. It comes before the tap, so that a defect it
  finds does not reach the users of Homebrew.
- The README and the release notes name the `brew` command, and publishing the GitHub release
  notifies the people who watch the repository. So push the tap, wait for both jobs of its
  workflow, which install expipe from it on macOS and Linux, and publish the release only
  after that.

Steps 6 to 11 belong in one sitting: `main` already names a tag that does not exist until
step 6.

1. **Check the preconditions.** Every other pull request meant for the release is merged; how
   to merge several at once is described [below](#integrate-several-pull-requests). Issues
   whose fix is in `main` are closed. The tree is clean, so the last command prints nothing:

   ```sh
   git switch main && git pull --ff-only
   git status --short
   ```

   Look at your identity in git before the first commit. Every pushed commit and tag publishes
   a name and an e-mail address:

   ```sh
   git config user.name; git config user.email
   ```

   The address should be one that may be public, such as the noreply address of your GitHub
   account (GitHub, Settings, Emails). If it is not, set it in this checkout with `git config
   user.email ADDRESS`; another clone does not take that over. A merge on GitHub uses the
   address chosen in the settings of your account. A signature names its key, and so
   leads to the user id of that key, which often contains an address, too. If that must not
   be public, switch signing off here: `git config commit.gpgSign false` and `git config
   tag.gpgSign false`.

2. **Prepare the release in a pull request.**
   - `mix.exs`: set `@version`.
   - `CHANGELOG.md`: rename `## [Unreleased]` to `## [VERSION]`, without a date. The date of a
     release is the date of its tag, which the releases page shows; a date in the file would
     have to be right before the tag exists. Compare the known limitations with
     [the longer list](TROUBLESHOOTING.md#known-limitations) and the open issues. The link
     at the end of the file points to
     `https://github.com/patsch1/expipe/releases/tag/vVERSION`.
   - `README.md`: the tag in `git clone --branch vVERSION`, the version, and the tested
     platforms.
   - `docs/INSTALL.md`: the tag under "Install", in the `git clone` line and in the paragraph
     below it.
   - `docs/README.md`: the index lists every document, new ones too.
   - `packaging/homebrew/`: the status and "What was verified" in its `README.md`. The
     template of the formula has no version; `make-tap.sh` fills it in.
   - `docs/releases/VERSION.md`: the release notes, with the tag in the `git clone` line and
     in every link. They describe the CI run of the tagged commit as a part of the procedure
     and do not link it; step 11 adds the link. Every figure in them must be in
     [ACCEPTANCE.md](ACCEPTANCE.md) or, for memory, in [USAGE.md](USAGE.md#memory).
   - Search for what is left: `git grep -nF OLD_VERSION`, with the version of the last
     release. What remains must be history, or an example in this file.

3. **Run everything** on the last commit of that pull request. The `test` line makes sure
   that the native client was built. No test may fail or be skipped, except eight ExUnit
   tests in the containers: one needs a git checkout, and seven of `tap_scripts` need `python3`.
   `make fetch-compat` downloads:

   ```sh
   make clean && make build
   test ! -h bin/expipe && echo 'native client'
   ./bin/expipe --version </dev/null
   make check
   make test
   make test-client-sanitize
   make smoke
   make fetch-compat && make test-compat
   ```

   On Linux, one container run per Erlang/OTP release, one after the other:

   ```sh
   run='make check && make test && make test-client-sanitize && zsh scripts/smoke.zsh'
   for tag in 1.18.4-erlang-26.2.5.21-debian-trixie-20260824-slim \
              1.18.4-erlang-27.3.4.16-debian-trixie-20260824-slim \
              1.19.5-erlang-28.5.0.5-debian-trixie-20260824-slim \
              1.20.4-erlang-29.1.1-debian-trixie-20261005-slim; do
     BASE_IMAGE=docker.io/hexpm/elixir:$tag sh scripts/container-test.sh "$run" || break
   done
   ```

   Newer tags of the same form are listed at
   [hexpm/elixir](https://hub.docker.com/r/hexpm/elixir/tags). Record platforms, versions and
   counts in [ACCEPTANCE.md](ACCEPTANCE.md#platform-runs) and update the numbers in the
   release notes. If that changes more than documents, start this step again. No cell is left
   open, so this prints nothing:

   ```sh
   git grep -n 'TO BE RECORDED' -- CHANGELOG.md README.md docs/ACCEPTANCE.md docs/releases
   ```

4. **Merge, and run the complete CI matrix** on the merge commit. This step is
   mandatory for every release candidate and every release. The automatic run on `main`
   is not enough: it is the one Linux job `check`. Note the commit: exactly this one will be
   tagged.

   ```sh
   git switch main && git pull --ff-only
   commit=$(git rev-parse HEAD)
   echo "$commit"
   gh workflow run ci.yml --ref main -f scope=full
   ```

   After some seconds the run is in the list. Wait for it, about 20 minutes:

   ```sh
   run=$(gh run list --workflow ci.yml --event workflow_dispatch \
     --commit "$commit" --limit 1 --json databaseId --jq '.[0].databaseId')
   gh run watch "$run" --exit-status
   ```

   Then check that it was a complete run, that it passed, and that it ran for exactly the
   commit that you will tag:

   ```sh
   echo "$commit"
   gh run view "$run" --json headSha,conclusion,jobs --jq '.headSha, .conclusion,
     (.jobs[] | select(.conclusion != "skipped") | "\(.conclusion)  \(.name)")'
   ```

   The two commit ids are the same, and `success` stands alone and in front of seven jobs:
   four on Ubuntu with OTP 26, 27, 28 and 29, one on macOS, and two called "Zsh plugins". A
   single job `check` means that the run had the wrong scope. If a later commit on `main` is
   to be released instead, it needs a new run.

5. **Check all requirements once more.** What the next steps publish cannot be taken back
   completely, so they need the approval of the owner of the repository.

   - The run of step 4 passed for the commit noted there, and `git rev-parse origin/main`
     still prints this commit.
   - The formula works with a local archive
     ([Test with a real Homebrew](../packaging/homebrew/README.md#test-with-a-real-homebrew)).
   - The release notes say what is true on this day.
   - Private vulnerability reporting is on (repository settings, security section), so that the
     button "Report a vulnerability" named in [SECURITY.md](../SECURITY.md) exists.
   - The identity is one that may be public, as in step 1. Look again in the checkout in which
     you tag, and in the clone of the tap, which has settings of its own:

     ```sh
     git config user.name; git config user.email
     ```

6. **Tag** exactly the commit noted in step 4, the one with the complete CI run, whatever
   `main` is by now. **Not verified yet** with exactly these commands: `v0.1.0-rc.1` was
   pushed, and it is an annotated tag of the commit of its complete CI run, but how it was made
   is not recorded. In a new shell, set `commit` to its id again.

   ```sh
   version=$(git show "$commit:mix.exs" | sed -n 's/^  @version "\(.*\)"$/\1/p')
   git tag -a "v$version" "$commit" -m "expipe $version"
   git cat-file -p "v$version" | head -5
   ```

   Check the commit after `object`, the version, and the name and address after `tagger`. A
   wrong tag can be deleted with `git tag -d` as long as it was not pushed. Then push only the
   tag:

   ```sh
   git push origin "v$version"
   ```

   Never move or reuse a tag that was pushed. A mistake is corrected by the next
   version.

7. **Verify the archive and note its checksum** as described
   [below](#verify-a-release-archive). The checksum counts only after the content was
   compared with the tag.

8. **Smoke test in a fresh environment**, with the public tag and not with your checkout.
   **Not verified yet.** It does not need the tap:

   ```sh
   podman run --rm -i -e LANG=C.UTF-8 -e VERSION="$version" \
     docker.io/hexpm/elixir:1.20.4-erlang-29.1.1-debian-trixie-20261005-slim sh -eu <<'END'
   apt-get update
   apt-get install -y --no-install-recommends zsh make gcc git libc6-dev ca-certificates procps
   git clone --branch "v$VERSION" https://github.com/patsch1/expipe.git
   cd expipe
   make build
   zsh scripts/smoke.zsh
   END
   ```

   If this shows a defect of expipe itself, publish neither the tap nor the release. The tag
   stays, and the next candidate gets the next number.

9. **Update the Homebrew tap.** For 0.1.0-rc.1 a new tap was pushed, and then both jobs of its
   workflow passed. **Not verified yet:** the update of a published tap, which was only tried on
   a copy, and a tap whose workflow was written by the script. Follow "Publish a release" in
   [packaging/homebrew/README.md](../packaging/homebrew/README.md#publish-a-release).
   `make-tap.sh release` writes the content of the tap `patsch1/homebrew-expipe`; take the
   checksum from the archive that was verified in step 7:

   ```sh
   packaging/homebrew/make-tap.sh release --update-texts DIR \
     "https://github.com/patsch1/expipe/archive/refs/tags/v$version.tar.gz" SHA256 "$version"
   ```

   Then check that the workflow of the tap and its two scripts are the ones of this checkout.
   This prints nothing but `same scripts`:

   ```sh
   diff -r packaging/homebrew/tap/.github DIR/.github && echo 'same scripts'
   ```

   A file that exists only in the tap, such as a second workflow, is named here and may stay.
   The release after 0.1.0-rc.1 needs this check in particular: the scripts that were published
   with 0.1.0-rc.1 can report a success although the resident runtime served no call.

   `DIR` is a clone of the tap, outside this checkout, for example `../homebrew-expipe`. For
   a tap that does not exist yet it is a new or empty directory, or a new git repository
   without files. The script refuses every other directory, and a tap with local changes;
   commit or remove those first. It always writes the formula. Without `--update-texts` it keeps
   every other file that differs from the text here, and names it after `kept`. With it, look at
   `git -C DIR diff` before you commit: a text that was changed in the tap on purpose can be
   brought back with `git -C DIR checkout HEAD -- FILE`, but not one of the two scripts.

   Test the formula from a copy of `DIR` before you push it, as described there. After the
   push, wait until both jobs of
   [the workflow of the tap](https://github.com/patsch1/homebrew-expipe/actions/workflows/install.yml)
   have passed for the new commit, on macOS and on Linux. A release
   candidate can go without this step if its README and its notes do not promise this version
   with Homebrew; then the tap keeps the version that it has.

10. **Test the installation from the public source**, without credentials for GitHub and
    without a local copy of the tap. For Homebrew the workflow of step 9 has done that on
    macOS and Linux. Do the installation from source by hand, exactly as in the release
    notes, on Linux in a new container. **Not verified yet:** there is no record of this part,
    nor of the quick start below.

    Then by hand in a real terminal, in a new account or a new shell with the installed
    plugin: the quick start of the README with §, Up, a second stage, `expipe-zsh status`,
    and after `exit` no process that `pgrep -fl 'beam.*Expipe.Runtime'` finds for that shell.

    If the Homebrew part fails and cannot be repaired in the tap, go on
    [below](#if-the-tap-cannot-be-published). If this step shows a defect of expipe itself, do
    not publish the release; the tag stays, and the next candidate gets the next number. The
    tap is public by then and would install the defective version. So revert its last commit
    and push that. If the tap has no earlier version, make it private until the next candidate
    is ready:

    ```sh
    gh repo edit patsch1/homebrew-expipe --visibility private \
      --accept-visibility-change-consequences
    ```

11. **Publish the GitHub release.** **Not verified yet** in this form: the release of
    0.1.0-rc.1 was published after the workflow of the tap had passed, but its text is not the
    notes file of the tag, and it does not have the line about the CI run.

    The text is the release notes file of the tag and, added here, the link to the CI run of the
    tagged commit. In a new shell, set `version`, `commit` and `run` again; step 4 shows how to
    find the run. Work on a copy:

    ```sh
    notes=$(mktemp)
    git show "v$version:docs/releases/$version.md" > "$notes"
    url=$(gh run view "$run" --json url --jq .url)
    printf '\n**CI run of this version:** [complete matrix on commit %s](%s)\n' \
      "$commit" "$url" >> "$notes"
    tail -n 3 "$notes"
    ```

    The run must be the one checked in step 4, and this must print the same commit twice:

    ```sh
    gh run view "$run" --json headSha --jq .headSha
    git rev-parse "v$version^{commit}"
    ```

    Both jobs of the workflow of the tap must have passed for its last commit (step 9). Then
    publish:

    ```sh
    gh release create "v$version" --verify-tag --prerelease \
      --title "expipe $version" --notes-file "$notes"
    ```

    Open the page signed out and follow the links, also the one to the CI run. GitHub marks
    the release as "Pre-release".

12. **Open the next version** in a pull request.
    - `mix.exs`: after a release candidate append `.dev` (`0.1.0-rc.2.dev`), after a final
      release take the next patch version with `-dev` (`0.1.1-dev`). Both sort
      between this release and the next one.
    - `CHANGELOG.md`: a new, empty `## [Unreleased]` section above the released one.
    - `docs/ACCEPTANCE.md`: record the run of step 4 and the results of steps 8 to 10,
      which came too late for the tagged commit.
    - `packaging/homebrew/README.md`: the status and what is verified now.
    - This file: correct what was different, and remove the marks of the steps that
      worked.

### If the tap cannot be published

The version can be published without it, because the notes on GitHub are not part of the tag:

1. Copy `docs/releases/VERSION.md` and take the Homebrew part out of the copy: the paragraph
   under "Install", and the mentions under "What was verified" and "Feedback". Add the link
   to the CI run as in step 11, and publish the release with this copy as `--notes-file`.
2. Correct `main` in a follow-up commit: the README ("Quick start", "Install"),
   `docs/INSTALL.md`, the changelog and the notes. The tag keeps the old text; that is why
   `docs/INSTALL.md` already says what to do if Homebrew cannot find the tap.
3. When the tap works, undo both.

## Final release

The same steps, with these differences:

- **Before step 1**, the candidate has been in use for a while, and every issue
  reported against it is fixed or listed as a known limitation. If the fixes change
  behavior, publish another release candidate first.
- **Step 2.** The version has no suffix (`0.1.0`). For the first final release begin its
  section of the changelog with a sentence that says it contains everything of the release
  candidates, and keep their sections. Remove "release candidate" from the README. Write new
  release notes.
- **Step 9** is always part of the release.
- **Step 11** without `--prerelease`. Check that GitHub shows this release as "Latest".

## Integrate several pull requests

Merging many pull requests one by one would start a run for each. Check their combination
once instead. This was done once during the private development, on 2026-12-29, with 18 pull
requests.

1. Merge all branches into one integration branch and push it. If a pull request shows it,
   open that as a draft, which starts no runner.
2. Run the complete matrix on that branch, and check the result with the commands of
   [step 4](#release-candidate), on the integration branch instead of `main`:

   ```sh
   gh workflow run ci.yml --ref INTEGRATION_BRANCH -f scope=full
   ```

3. Merge the pull requests in their order, a parent before the ones that are stacked on it.
   `gh pr merge` merges into the base of the pull request, whatever that is. So if the base
   is another branch, wait until the parent is in `main`, and then set the base to `main`.
   Changing the base starts no run:

   ```sh
   gh pr edit NUMBER --base main
   ```

   In any case look at the base before you merge. This must print `main`:

   ```sh
   gh pr view NUMBER --json baseRefName --jq .baseRefName
   ```

   Merge with `[skip ci]` in the message of the merge commit, which GitHub then skips:

   ```sh
   gh pr merge NUMBER --merge --subject "Merge pull request #NUMBER [skip ci]"
   ```

4. The result must be the tree that was checked:

   ```sh
   git fetch origin
   git diff --exit-code origin/INTEGRATION_BRANCH origin/main && echo 'same tree'
   ```

   If it is not, nothing is lost. Look for a pull request that is not in `main` with
   `gh pr list --state open`, merge it as in step 3, and compare again. If a difference
   remains, the next ordinary push to `main` checks it, or
   `gh workflow run ci.yml --ref main -f scope=check` does so at once.

A release still needs the complete run on the final commit of `main`, because it is
another commit.

## Verify a release archive

For every tag, GitHub offers an archive that it creates itself:
`https://github.com/patsch1/expipe/archive/refs/tags/vVERSION.tar.gz`. This is how anyone
can check that such a file has the content of the tag. It was done for `v0.1.0-rc.1` on
2026-12-30: the archive had the same content and the same file modes as the tag (148 files, 19
of them executable), and two downloads had the same SHA-256,
`fea1362e288a7e19f88d88578680e447426bb97a45e064e07f22e2621e9ad52b`. Build, smoke test,
`make install` into a temporary prefix and `make uninstall` from the archive passed on macOS
arm64.

Work in a clone of the repository that has the tag. In the shell of the release steps,
`version` is already set. Otherwise set it, with the version in the place of `VERSION`:

```sh
version=VERSION
```

Download the archive. The last command prints the checksum for Homebrew:

```sh
work=$(mktemp -d "${TMPDIR:-/tmp}/expipe-verify.XXXXXX")
mkdir "$work/archive" "$work/tag"
curl -fL -o "$work/expipe.tar.gz" \
  "https://github.com/patsch1/expipe/archive/refs/tags/v$version.tar.gz"
shasum -a 256 "$work/expipe.tar.gz"
```

Are they the same files with the same content?

```sh
tar -xzf "$work/expipe.tar.gz" -C "$work/archive" --strip-components 1
git -c core.autocrlf=false archive --format=tar "v$version" | tar -xf - -C "$work/tag"
diff -r "$work/archive" "$work/tag" && echo 'same content'
```

Are the same files executable?

```sh
for tree in archive tag; do
  (cd "$work/$tree" && find . -type f -perm -u+x | sort) > "$work/$tree.x"
done
cmp "$work/archive.x" "$work/tag.x" && echo 'same modes'
```

Then remove the directory:

```sh
rm -r "$work"
```

On Linux, `sha256sum` replaces `shasum -a 256`.

**Do not expect the compressed file to have a certain checksum.** An archive made
locally is reproducible on one machine, but not across tools:

```sh
git archive --format=tar --prefix="expipe-$version/" "v$version" | gzip -n | shasum -a 256
```

Tried on 2026-12-28 on macOS 27.2 with git 2.54.0 and Apple gzip 487.40.2:

| Change | Digest of the `.tar.gz` |
| --- | --- |
| the same command again; another time zone and umask; another clone | the same |
| another implementation of gzip (Python's `gzip`), or `gzip -9` | different, for the same tar |
| `core.autocrlf=true` or another `tar.umask` in the git configuration | different, the tar as well |
| the tree (`TAG^{tree}`) instead of the commit | different: the tar of a commit contains its id and time |

The tar format is up to git, so another version of git can change it; that was not
tried. The attributes `export-subst` and `export-ignore` would change the content.
The repository has no `.gitattributes` and should stay without these two.

GitHub's archive of a commit, downloaded on the same day, contained byte for byte the
tar that `git archive` made here with the same prefix, but the compressed files
differed. Two downloads were identical. GitHub does not guarantee that this stays so.
It follows for the `sha256` of the Homebrew formula:

- Compute it from the file that GitHub serves, never from a local archive.
- Compare the content with the tag first, as above.
- If the checksum of a published archive changes later, compare the content again
  before you change the formula. If the content differs, treat it as a security
  incident.

## Are the builds reproducible?

Partly. There are no binary releases, so nobody has to rely on it. Two builds of one
commit with `make build` on one machine (macOS 27.2 arm64, Elixir 1.20.5 / OTP 29, Apple
clang 21) gave on 2026-12-28:

| | The same directory | Different directories |
| --- | --- | --- |
| `.beam` files and `expipe.app` | identical | `expipe.app` identical, every `.beam` file different |
| native client | different | different |

- The `.beam` files contain the path of the source. Only the chunks `CInf`, `Dbgi` and
  `Docs` differ; the checksum that Erlang computes over the code (`:beam_lib.md5/1`) is
  the same.
- The client is compiled to a temporary name with the process id in it, and the macOS
  linker writes this name into the signature. Compiled twice by hand to the same name,
  in two directories, it was identical.

Not tried: other machines, other versions of the compilers, and Linux.
