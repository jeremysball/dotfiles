# Things that look like bugs

Behavior that reads as broken and is not. Delete an entry when a later change
restores the obvious behavior.

## `install-git-bin` calls `mise run sync-git-bin` instead of declaring `depends`

**What you see.** `sync-git-bin` is a mise task, and the usual way to run one
task before another is `depends = ["sync-git-bin"]`. This task does not use it.
It calls `mise run sync-git-bin` from its body.

**Why.** `init.sh` runs each task here as `mise run --raw --skip-deps <task>`,
and orders them using only the tasks defined in this repo's `mise.toml`.
`sync-git-bin` is defined in dotfiles' global mise config, so at bootstrap a
`depends` on it would be skipped and the links would never be made. Only
`depends = ["install-dotclaude"]` is kept, because that one is local and
`init.sh` orders by it.

**What would make it a real bug.** If `init.sh` stops passing `--skip-deps`, or
`sync-git-bin` moves into this repo's `mise.toml`, the body call is redundant
and `depends` is the right form.

## `install-git-bin` fails after it has already made the links

**What you see.** On a shell where `~/.local/bin` is not on `PATH`, the task
prints `sync-git-bin: ... -> ...` lines, then exits 1 with `git does not list:
mainsync lane`. The links exist.

**Why.** The links are only useful if git can find them, and the check asks git
with the caller's real `PATH`. Failing is the point: a task that reports success
while `git mainsync` still says "not a git command" is how this went unnoticed
for weeks before. Re-running after fixing `PATH` passes.

**What would make it a real bug.** If the task started prepending
`~/.local/bin` to `PATH` before checking, it would pass on a box where the
user's shell still cannot run `git mainsync`.

## `install-gh-axi` pins into a conf.d file instead of using `mise use -g`

**What you see.** The usual way to pin a tool globally is `mise use -g
npm:gh-axi@0.1.52`. This task runs `mise use --path
~/.config/mise/conf.d/gh-axi.toml` instead.

**Why.** `~/.config/mise/config.toml` is a symlink into dotfiles' tracked
`.config/mise/config.toml`, so `mise use -g` would rewrite a tracked file, and a
task that does that has to be `hide = true`, which keeps it out of bootstrap.
mise loads every `conf.d/*.toml` as global config, and `~/.config/mise` is a
real directory, so the fragment is untracked and the task can run unattended.

**What would make it a real bug.** If `~/.config/mise` became a symlink into
dotfiles, the fragment would show up as an untracked file there. If dotfiles'
`config.toml` gained its own `npm:gh-axi` entry, the two pins could disagree and
the task's active-version check would fail.

The fragment goes under `$MISE_CONFIG_DIR/conf.d` when that variable is set, so
a run with it exported writes somewhere other than `~/.config/mise`. The
success line prints the path it wrote.

With `MISE_GLOBAL_CONFIG_FILE` set, mise stops reading `conf.d` at all (the
fragment stays on disk, `mise tool --active npm:gh-axi` prints `[none]`), and
the task exits 1 with `mise reports active npm:gh-axi '[none]'`. That is the
check doing its job. The pin would have to go into that file instead.

## `install-gh-axi` leaves the old `npm install -g` copy in place

**What you see.** After the task, `gh-axi` outside a pinned-node project can
still be the older global npm copy, and the task does not remove it. The same
holds for `serp-axi` and `review-axi` after their tasks, and node `latest`'s bin
directory still has the retired `serper-axi` command.

**Why.** In a directory that uses node `latest`, node's own bin directory comes
before the pinned tool on `PATH`, so `mise which gh-axi` returns that copy. The
task checks `mise tool --active npm:gh-axi` for the active version for that reason. Both
copies were 0.1.42 when this was written. Removing the global copy is a separate
decision from pinning the tool.

**What would make it a real bug.** If the two versions drift apart, the global
copy wins in node-`latest` directories and the pin does nothing there. `npm
uninstall -g gh-axi` removes that copy.

## `install-serper-axi` installs `serp-axi`, not `serper-axi`

**What you see.** The task is named `install-serper-axi`, its repo is
`jeremysball/serper-axi`, and the command it installs is `serp-axi`. Nothing
installs a `serper-axi` command.

**Why.** The package inside that repo was renamed to `serp-axi` (`package.json`
`name` and `bin`). The task keeps its old name so `mise-sys install-serper-axi`
and the bootstrap listing keep working. The script checks the package name
against `serp-axi` and fails if they differ.

**What would make it a real bug.** The retired `serper-axi` name is still called
from `~/.dotfiles/init.sh` and several skills. If the old global npm copy is
uninstalled while those callers remain, they fail with `command not found`.

## `install-serper-axi` and `install-review-axi` build a pinned commit, not the latest

**What you see.** The task used to `git pull` the dev clone in
`~/projects/serper-axi` and install whatever was there. It now builds one commit
from a SHA (`REVIEW_AXI_REV` in `mise.toml`, `SERP_AXI_REV` in
`scripts/serp-axi-pin.sh`), from its own source copy, and never touches the dev
clone. New upstream commits do not show up until the SHA is edited.

**Why.** A pinned SHA makes the install reproducible and a bump a reviewed
one-line change. The dev clone can hold uncommitted work or any branch, and
`npm install -g .` from it published that state as the tool.

**What would make it a real bug.** If the pinned commit disappears upstream
(force-push, deleted repo), the fetch fails with git's `not our ref` error and
the task exits non-zero. That is the intended loud failure; a reused build in
`~/.local/share/mise-en-system/axi/` keeps working until the SHA is bumped.

## The axi tasks unpack with `git archive` and keep one directory per commit

**What you see.** `~/.local/share/mise-en-system/axi/NAME/` collects a directory
for every commit the task has built, none removed. The `source` directories hold
no `.git`. The README has the layout.

**Why.** A version label such as `0.1.0-93aa5b4` is linked to its commit's
`prefix`, and that mapping must not change under an old label, so a bump builds
beside the old one. The source is unpacked with `git archive` because `git
checkout` runs git's post-checkout hook in a bash that loads mise through
`BASH_ENV`, and mise then ran the cloned repo's own `enter` hook (`npm install`)
in the source directory when that repo was trusted.

**What would make it a real bug.** A `complete` file in a directory whose build
failed, or a label whose `prefix` holds a different commit than its directory
name. Disk use from old revisions is expected.

## The axi tasks run a build script instead of mise's git npm backend

**What you see.** mise can install straight from git, `mise install
'npm:github:jeremysball/serper-axi@SHA'`, and the tasks do not use it. They run
a build script.

**Why.** Run on 2026-10-23 with mise 2026.10.11, that command finished in 1.5
seconds and left only `package.json`, `node_modules` and a lockfile. It ran no
build and produced no `bin/`, and both packages ship TypeScript that has to be
compiled first. The script is what builds it.

**What would make it a real bug.** If mise's git npm backend gains a build step,
the script is redundant, and `mise install` with a pinned SHA is the smaller
form.

## A failed axi rebuild leaves the old build and label in place

**What you see.** Changing `BUILD_NODE` (or deleting a build's `source`) makes
`install-axi-from-git.sh` build in `REV.building` and only then replace `REV`. If
the fetch or build fails, the previous `REV` and the `npm:NAME` label that
points at it stay as they were. A `complete` file that exists but cannot be read
makes the script stop with `cannot read .../complete` instead of rebuilding.

**Why.** The label is what mise and a project's shim resolve, so deleting the
old prefix before the new build is known to run would leave the active label
dangling. The marker is the only evidence that a directory is a finished build;
if it cannot be read, treating it as absent and rebuilding would delete a build
that may well be the one the label names. The same reasoning is why the link is
made without `--force`: if `mise where` cannot resolve a live label (for
example because its target is unreadable), mise still refuses to replace it
rather than letting a lookup failure repoint it silently.

**What would make it a real bug.** A successful new build that fails to replace
`REV`, leaving no build at the path the label names. Or a stale label that plain
`mise link` refuses to replace when the target really is gone; mise replaces a
link whose target is missing, which is what makes a stale label repairable
without `--force`.

## `pin-axi.sh` runs the tool after it checks the active version

**What you see.** After `mise tool --active` already reports the pinned version,
the script runs `NAME --help` once more.

**Why.** `mise tool --active` answers from config alone. With the install
removed (`mise uninstall npm:review-axi@LABEL`) it still prints the pinned
version and exits 0, while `mise ls` shows `(missing)` and `mise exec` fails.
The version check passes for a tool that does not run.

**What would make it a real bug.** If `NAME --help` ever needs the network or
credentials, the check fails on a good install. Both tools and `gh-axi` print
help without either.

## `install-ladder-cli` and `install-serper-axi` share one SHA, and only `install-ladder-cli` moves both

**What you see.** The full commit SHA for serp-axi is written once, as
`SERP_AXI_REV` in `scripts/serp-axi-pin.sh`, a file both tasks source. Running
`install-ladder-cli` builds the parent at that commit, so it needs no earlier
`install-serper-axi`; running `install-serper-axi` alone after a bump moves only
the parent. The repo is fetched once per build, as `jeremysball/serper-axi`; the
child is copied out of that checkout instead of being fetched again.

**Why.** The parent (`serp-axi`, npm) and the child (`ladder-cli`, Python)
exchange a numbered protocol, and the parent refuses a child that announces
another number, so the pair has to be one commit. Two copies of the SHA drifted
once and a check that they matched was the only thing holding them together, so
the SHA now has one home and `scripts/test/pinned-install.test.sh` fails if
`mise.toml` carries a literal copy of it or if either task stops sourcing the
file. README.md has the full order, cache and check rules; this entry explains
why they look wrong.

The task pins the parent last, and the suite holds that order with a line-order
test (`test_the_ladder_task_moves_the_pin_only_after_the_child_is_verified`) that
reads the task text and does not run it. The behavior was checked once end to end,
by a run that killed a fetch and asserted the pin did not move; that
script is not in this repo, so nothing re-runs it. Things that can still look wrong:

- The switch is not atomic. The pin and the symlink are two local steps after
  every network and build step and every check, and a failure between them
  (a full disk, say) leaves the new parent with the old child. `pin-axi.sh` also
  runs its own final check after writing the parent fragment, so a failure there
  has the same effect. That state is loud:
  the parent prints `ladder-cli protocol mismatch` at the first ladder scrape, and
  re-running `install-ladder-cli` converges.
- `install-serper-axi` alone can leave the parent ahead of the child, for the same
  reason and with the same message.
- The check reads mise's pin, not the `serp-axi` a given shell finds first on
  `PATH`, so a shell opened before the pin moved keeps the old one until mise
  re-activates there.
- The `SERP_AXI_LADDER_BIN` check runs `mise exec` with
  `MISE_EXEC_AUTO_INSTALL=0`, so it reads the environment without installing
  every tool the home config names. A missing unrelated tool is reported by mise
  but does not fail the check; a config mise cannot parse still does.

**What would make it a real bug.** A bump that passes the checks but leaves a
parent and child on different protocols. The exact path comparison rules out an
active parent that is not the build of `REV`. What remains is a child whose ready
line reports the right number while speaking another protocol, which nothing here
can see. The parent would then fail at the first ladder scrape. Also a literal
copy of the SHA back in `mise.toml`, which the test catches.

## `install-ladder-cli` sits outside mise's tools, rebuilds beside the old build, and fetches Camoufox only when needed

**What you see.** The task is hidden (`hide = true`), so `mise tasks` does not
list it and a bootstrap does not run it. `ladder-cli` is a symlink in
`~/.local/bin` plus a `SERP_AXI_LADDER_BIN` entry in
`~/.config/mise/conf.d/ladder-cli.toml`, not a mise tool, so `mise ls` does not
list it. Its build lives under `mise-en-system/ladder-cli/` in a directory named
for the commit and a key, so a new Python, uv version or recipe builds beside
the old one; a successful run then removes the other builds of the same commit.
A run that reuses a finished build still runs the handshake and, unless the
build recorded an executable browser, the Camoufox check.

**Why.** README.md has the full order and cache rules; this entry explains why
the behavior looks wrong. The task is hidden because a bootstrap runs every
visible task, and this one builds over the network and can download a 1.3 GB
browser. Run it by name (`mise-sys install-ladder-cli`). The child is a Python
package with a lockfile, not an npm package, so it does not use `mise link` or
`pin-axi.sh`, and the parent finds it through `SERP_AXI_LADDER_BIN`. The commit
is fetched once, by the parent build, and the child is copied out of that
checkout; the marker, lock, lookup, generation and path helpers come from
`scripts/lib/pinned-install.sh`, which the axi build script also uses.
Camoufox is about 1.3 GB under `~/.cache/camoufox`, and re-downloading it on
every run would make the task slow and network-bound. A virtual environment's
console scripts carry absolute paths and cannot be renamed into position, so
the build goes into a directory beside the one `ladder-cli` points at and the
link moves only after the checks pass.

**What would make it a real bug.** `SERP_AXI_LADDER_BIN` pointing at a path whose
symlink target is gone, which makes `serp-axi scrape --ladder` fail at the
child's startup. A failed rebuild must not cause it: a run that fails at the
parent build, the copy or a check leaves the old directory and the old link
alone. A one-off run that killed a fetch before the pin asserted that; its script
is not in this repo, so nothing re-runs it. Pruning is the one way to cause it by
design: a scrape already running from a superseded build can fail when that build
is removed after a later successful run, and a build you wanted to keep and left
under a matching name is removed. Also a build directory with a `complete` marker
whose environment does not run, or a Camoufox that loads but no longer works with
the pinned Playwright, which the headless smoke test is there to catch. If the
bootstrap were meant to install ladder-cli automatically, hiding the task would
be the bug instead of the fix.

## `scripts/lib/pinned-install.sh` exits the caller when it is sourced without `set -e` and `pipefail`

**What you see.** Sourcing the library from a script that did not turn on
`set -e` and `set -o pipefail` prints `pinned-install.sh: source it under 'set
-e'` (or `'set -o pipefail'`) and ends that script with status 1 before any
helper runs. The helpers also end the shell with `exit`, not `return`, when
they fail, so a failing `pinned_fail` inside `$(...)` stops only the
substitution's subshell and relies on the caller's `set -e` to stop the script.

**Why.** Two helpers are only correct under those options. `pinned_extract` is
`git archive | tar`, whose first stage can fail without the pipeline failing
unless `pipefail` is on. And `pinned_fail` runs inside command substitutions, so
its `exit` reaches the caller only through `set -e`. Without them a script would
carry on after a failed fetch or a missing `HOME` with an empty or wrong path.
The guard turns that into a loud stop at the `source` line, and
`scripts/test/pinned-install.test.sh` has a test per option that sources the
library without it. A helper that builds on another one assigns its output
first and passes failure on with `|| return`, because `printf "$(helper)"`
ignores a failed `helper`; the test for that unsets `HOME`.

**What would make it a real bug.** A caller that sources the library under both
options and still continues after a helper failed. Or a new helper that
calls another inside a larger word without the assign-then-`|| return` form,
which the existing test only covers for the four path helpers it names.

## `scripts/test/pinned-install.test.sh` fails when the real installs cannot be read

**What you see.** The suite exits 1 with `not ok - the real installs could not be
read, so the tests cannot prove they were left alone`, or stops before the first
test with tar's `Permission denied`, even though every test that ran passed.

**Why.** The last check compares a before/after fingerprint of the real
`mise-en-system` tree, the `conf.d` fragments and the `ladder-cli` link. The
fingerprint reads file contents and symlink targets, and an existing path it
cannot read is a failure rather than an empty contribution: hashing nothing
would give the same value before and after and the suite would report that
nothing changed without ever reading it. A missing path is normal on a fresh
machine and is recorded as missing.

**What would make it a real bug.** A real install the suite genuinely cannot read
on a normal developer machine, or the fingerprint failing on a path that does
not exist. Either would make the check unusable rather than protective.
