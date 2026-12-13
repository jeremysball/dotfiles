# mise-en-system

Personal install/bootstrap `mise` tasks, kept out of `~/.dotfiles`'
`~/.config/mise/config.toml`.

That file is mise's global config: it's what puts `[tools]` on `PATH` from
any directory, so it has to stay loaded globally. But a `[tasks]` table
loaded globally rides along with it, so every task defined there shows up in
`mise tasks`/`mise run` from inside *every* project on the machine, not just
this one.

The bundled `mise-en-system/mise.toml` in dotfiles is a plain project-local
config, so its tasks are scoped to bootstrap. Run them with:

```sh
mise -C ~/.dotfiles/mise-en-system run <task>
```

or, if `~/.dotfiles` is applied, the `mise-sys` fish function, which wraps
exactly that call. `~/.dotfiles/init.sh` runs every task listed by
`mise tasks ls` here, in `depends` order, then prints a pass/fail report.

### Adding a task

Because init.sh enumerates instead of naming tasks, a new task runs on the
next bootstrap automatically. That makes three things mandatory (the header
of `mise.toml` has the full reasoning):

- **Idempotent.** A re-run converges. Guard clones, use `pacman --needed
  --noconfirm`.
- **Ordering in `depends`.** E.g. `install-dotclaude` depends on
  `install-secrets`.
- **`hide = true` for anything that must not run unattended.**
  `monolisa-nerd-font-patch` is hidden because it rewrites a font file
  dotfiles tracks, `secrets-sync` because it reads `pass` entries that
  need the GPG key unlocked first, and `install-ladder-cli` because a
  bootstrap should not download a browser and build a Python venv. Hidden
  tasks still run by name and show in `mise tasks ls --hidden`.

## Tasks

### secrets-sync vs install-secrets

- `install-secrets` is for **first-time bootstrap**: it clones `secret-management`
  and `password-store` only when the target directory is missing, then runs
  `install.sh`. Re-running it when the repos already exist does nothing, so
  new secrets pushed elsewhere are not pulled.

- `secrets-sync` is for **updates**: it `git pull --ff-only` both repos,
  re-runs `install.sh` to (re-)link any changed scripts, and adopts any new
  `pass` entries: `ssh/shared` (private) to `~/.ssh/id_ed25519` (`600`, backed
  up if it differs) + `ssh/shared.pub` to `~/.ssh/id_ed25519.pub` (`644`) and
  `~/.ssh/authorized_keys` (`600`), and every entry under `ssh/authorized_keys/*`
  (one pubkey line each) rebuilt into `authorized_keys`. After it reports
  `global/env changed`, run `secrets-unlock` from a real terminal to refresh
  `$XDG_RUNTIME_DIR/secrets/global.env`. It is hidden, so bootstrap never
  runs it; run it by name once the store is unlocked.

```fish
mise-sys secrets-sync   # or: mise -C ~/.dotfiles/mise-en-system run secrets-sync
secrets-unlock          # only if global/env was updated
```

Current tailnet trust: single shared ed25519 at `pass` `ssh/shared` (private) +
`ssh/shared.pub` (one line `ssh-ed25519 AAAAC3Nza...IA+M...`), created from
`coding-workspace`'s `~/.ssh/id_ed25519` and adopted by `secrets-sync` as
above. Per-host `ssh/authorized_keys/<hostname>` entries are also supported.

### exempt-tool-owned-repos

`pass` commits from the store's only checkout. dotfiles' pre-commit refuses
commits from a primary checkout unless the repo sets
`worktree.requireLinked false`. That key lives in `.git/config`, which git
never tracks, so a fresh clone loses it. This task sets it again after
`install-secrets` clones the store, and `secrets-sync` runs it when it has
to clone the store itself. All three use `$PASSWORD_STORE_DIR` when it is
set, falling back to `~/.password-store`, the same as `pass`. It only touches a repo that has its
ownership marker (`.gpg-id` for the store), and it fails if the key is set
globally, since the gate ignores a global value.

```fish
mise-sys exempt-tool-owned-repos
git -C ~/.password-store config --local --get worktree.requireLinked   # false
```

### install-git-bin

Any executable named `git-<name>` on `PATH` becomes a git subcommand, so
`~/.local/bin/git-mainsync` and `~/.local/bin/git-lane` are what make `git
mainsync main` and `git lane` work. The links are made by dotfiles'
`sync-git-bin` task, which lives in dotfiles' global mise config and so was
never run at bootstrap. This task runs it, then asks git itself
(`git --list-cmds=others`) whether both subcommands are visible on your real
`PATH`. That proves git can find them, not that they run. It depends on
`install-dotclaude`, which provides `git-mainsync`; `git-lane` comes from
dotfiles' own `scripts/` directory. Link handling (a stale link is repointed,
a real file is refused) is `sync-git-bin`'s. `~/.local/bin` has to be on
`PATH`, and the task fails if it is not.

```fish
mise-sys install-git-bin
git --list-cmds=others | rg -x 'mainsync|lane'
```

### install-gh-axi

`gh-axi` had been installed with `npm install -g`, which puts it in the bin
directory of whichever node was active then (node `latest` here). A project
that pins its own node, like taskferry with `26.5.1`, does not have that
directory on `PATH`, and inside it the mise shim fails with `No version is set
for shim: gh-axi`. This task makes `npm:gh-axi` a mise tool instead, so it
resolves whatever node the project uses.

The pin lives in `~/.config/mise/conf.d/gh-axi.toml` (`$MISE_CONFIG_DIR/conf.d`
when that is set), which mise loads as global config. The task calls
`scripts/pin-axi.sh`, which runs `mise use --path` on that file (that writes the
pin and installs it), then asks `mise tool --active npm:gh-axi` from `$HOME` for
the active version and fails if it is not the pin. To bump the version, edit
`GH_AXI_VERSION` in `mise.toml` and re-run: `mise use --path` replaces the old
entry in the fragment. The old `npm install -g` copy stays; what that does to
`PATH` is in `docs/things-that-look-like-bugs.md`.

```fish
mise-sys install-gh-axi
cd (mktemp -d); printf '[tools]\nnode = "26.5.1"\n' > .mise.toml; mise trust .; mise install
set shim (mise doctor --json | jq -r .dirs.shims)/gh-axi; $shim --version   # prints the pin; before the task: No version is set for shim
```

The last line calls the shim by path because a bare `gh-axi` can find the old
copy first, depending on how your shell built `PATH`. It asks `mise doctor` for
the shims directory, so the path follows `MISE_DATA_DIR` and `XDG_DATA_HOME`.

### install-serper-axi and install-review-axi

`serp-axi` (built from `jeremysball/serper-axi`, whose repo kept the old name)
and `review-axi` are not on npm. Both had the `gh-axi` problem: `npm install -g`
put them in node `latest`'s bin directory, and their shims failed with `No
version is set for shim` inside a project that pins its own node.

Each task builds one exact commit and registers the result as a mise tool, then
pins it the way `install-gh-axi` does. For `review-axi` the commit is the
`REVIEW_AXI_REV` constant at the top of its task in `mise.toml`, next to its
`BUILD_NODE`, the node that repo's own `.mise.toml` pins at that commit. For
`serp-axi` it is `SERP_AXI_REV` in `scripts/serp-axi-pin.sh`, with its
`SERP_AXI_BUILD_NODE` and the repository URL. That file is sourced, never
run, and is the only place the commit is written, because `install-ladder-cli`
below needs the same commit. `scripts/install-axi-from-git.sh` does the work:

1. Fetches that commit into a bare repo, checks that the fetched commit is the
   one asked for, unpacks it with `git archive`, drops the bare repo, and
   checks that `package.json` has the expected name.
2. Under `BUILD_NODE` (installed through mise when missing), runs `npm ci
   --ignore-scripts`, `npm run build` (the package's own build script and its
   pre/post hooks, so that script does run) and `npm install -g --prefix
   --ignore-scripts`. Then it runs the built tool once with `--help`, and only a
   build that starts gets its `complete` marker.
3. Runs `mise link npm:NAME@VERSION-SHORTSHA <prefix>` without `--force` (it
   stops if that label already points at a different build that still exists,
   and mise refuses to replace a live target even when the label lookup could
   not resolve it), runs the tool once through `mise exec`, and calls
   `scripts/pin-axi.sh` for the pin, the active-version check and a last
   `--help` run.

Everything for one commit lives in
`${XDG_DATA_HOME:-~/.local/share}/mise-en-system/axi/NAME/REV/`: `source`,
`prefix`, a `complete` file holding the `BUILD_NODE` of the build, and a `version`
file holding the label below. A directory without a matching `complete`, or one
whose `source` or runnable `prefix` is gone, is rebuilt: the new build goes into
`REV.building` and replaces `REV` only after its smoke test passes, so a failed
fetch or build leaves the previous build and the label pointing at it alone. A
`complete` that exists but cannot be read stops the run instead of being taken
for a failed build. Changing `BUILD_NODE` rebuilds the same commit. Because it is
the cache key, `BUILD_NODE` has to be an exact three-part version such as
`26.5.1`; the script refuses `26` and `26.5`, which mise resolves to whatever
patch is newest while the marker would keep calling the build current. `version` is
written last, on every run including a reuse, so it only ever names a build that
linked and ran; `install-ladder-cli` reads it to pin exactly the build it
checked. `prefix` links back into `source`, so `source` is part of the install: do
not edit or remove it. `install-axi-from-git.sh --build-only NAME URL REV NODE`
stops after the build and the smoke test and pins nothing; that is how
`install-ladder-cli` builds the parent before the child is verified. `NAME/lock` makes a
second run of the same task wait for the first. A commit that is already built
is reused, so a second run takes about two seconds. The version label is the
`package.json` version plus the first seven characters of the commit, and
`mise ls npm:NAME` shows it.

The directory layout, the lock, the exact-commit fetch and extract, and the two
mise lookups (the active version and the install directory of a label) live in
`scripts/lib/pinned-install.sh`. `install-axi-from-git.sh`, `pin-axi.sh` and the
`install-ladder-cli` task all source it, so a change to the library changes all
three. It exits 1 when sourced without `set -e` and `set -o pipefail`, because
its helpers depend on both. `bash scripts/test/pinned-install.test.sh` runs the
library and both scripts in a scratch `HOME`, XDG tree and mise data directory,
with a throwaway package built from a throwaway git repository, and fails if the
real installs or `conf.d` fragments changed or could not be read while it ran.
`mise run test-scripts` from this directory runs the same file; that task
is hidden so a bootstrap never runs it. The repo has no CI, so nothing
runs the tests unless you do. They do not run the
`install-ladder-cli` task.

To bump `review-axi`, put the new full SHA in `mise.toml` and re-run the task. To
bump `serp-axi`, put it in `scripts/serp-axi-pin.sh` and re-run
`install-ladder-cli`, which builds and pins both halves (see its section). Running
`install-serper-axi` alone after a bump builds and pins only the parent, which then
runs against the previous child until `install-ladder-cli` runs. The old
revision stays installed. To remove an old one: `mise uninstall npm:NAME@LABEL`,
then delete its `REV` directory. `mise uninstall` on a linked version removes
only the link, so the build stays on disk until you delete it. Removing the
revision that is pinned also takes deleting
`~/.config/mise/conf.d/NAME.toml`; with the pin left in place, `mise exec` tries
to install the label from npm and fails. Re-running the task relinks a build
that is still on disk without rebuilding it.

`BUILD_NODE` is only the build. At run time the shim uses whichever node the
calling project resolves. Both packages declare `engines.node >= 26`.
`--help` for both ran fine under a project pinned to node `24.21.0`, which says
nothing about the other subcommands.

```fish
mise-sys install-review-axi
mise-sys install-serper-axi    # runs install-secrets first; export SERPER_API_KEY before using serp-axi
cd (mktemp -d); printf '[tools]\nnode = "24.21.0"\n' > .mise.toml; mise trust .
set shims (mise doctor --json | jq -r .dirs.shims)
$shims/review-axi --help; $shims/serp-axi --help   # before the tasks: No version is set for shim
```

The old `npm install -g` copies stay here too, as above.

### install-ladder-cli

Run `mise-sys install-ladder-cli` to install the Python child that
`serp-axi scrape <url> --ladder` starts, together with the parent that starts it.
The task is hidden (`hide = true`), so a bootstrap does not run it; that keeps a
possible 1.3 GB browser download out of the unattended path. Run it by name.
The child and the parent talk over a numbered protocol, and a parent refuses a
child that announces a different number at startup, so the two have to come from
one commit. That commit is `SERP_AXI_REV` in `scripts/serp-axi-pin.sh`, the one
place it is written; `install-serper-axi` reads the same file. The task does not
depend on `install-serper-axi`: it builds the parent at that commit itself, with
`install-axi-from-git.sh --build-only`, which builds and smoke-tests it and pins
nothing. `bash scripts/test/pinned-install.test.sh` fails if `mise.toml` carries
a literal copy of the SHA or if either task stops sourcing the pin file.

The pin moves last. The order is: build the parent, build and verify the child
(the ready handshake, then Camoufox when the build has not recorded a working
browser), check that the parent label resolves to that build, write and verify
`SERP_AXI_LADDER_BIN`, and only then pin the parent and link the child. A failed
fetch, build or check before the pin leaves the previous parent pinned and the
previous child linked, so the machine keeps a working pair. The steps from there
on are local writes (the pin and one symlink) and can still fail on their own, for
example on a full disk; `pin-axi.sh` also runs its own final check after writing
the parent fragment, so that window is small but not zero. Running
`install-serper-axi` alone after a bump is the way to move only the parent, and
it leaves the parent ahead of the child until you run this task.

The task builds the child once per commit, Python version, uv version and build
recipe, each in its own directory,
`${XDG_DATA_HOME:-~/.local/share}/mise-en-system/ladder-cli/REV-KEY/`, where `KEY`
is the first 12 hex digits of a hash of the Python and uv versions and the recipe
(the `uv sync` arguments and the `hatchling` build constraint). A build copies
`ladder-cli` out of the parent build's already-unpacked tree at that commit,
installs the lockfile's browser dependencies with
`uv sync --frozen --extra browsers`, and writes a `complete` file holding that
key after the checks below pass. A later run that finds a matching `complete`
file and a runnable console script skips the copy and `uv sync`, so the child
needs no network and does not read the parent's tree again. A
directory without a matching `complete` file is a failed build and is wiped and
rebuilt, which is safe because it is never the one `~/.local/bin/ladder-cli`
points at. A `complete` that exists but cannot be read stops the run instead of
being taken for a failed build.

Because a new Python, uv version or build recipe builds beside the old directory
and not over it, the old child keeps working until the new one has passed its
checks. When the run succeeds, it removes the other builds of the same `REV`: the
directory an earlier version of this task used (`ladder-cli/REV`, with no key) and
every other `REV-` followed by exactly 12 hex digits. It touches nothing else, so
another commit's directory, a hand-made copy named `REV-something`, and the `lock`
file stay. Each removal is printed. Two consequences are deliberate: the first run
after upgrading to this layout rebuilds the child once, because the old directory
is not reused, and a scrape already running from a superseded build can break when
that build is removed. To keep an older build, copy its directory somewhere the
pattern does not match.

Every run, built or skipped, reads the protocol number the parent speaks out of
`src/ladder.ts` in the source that built the parent binary (`LADDER_PROTOCOL`)
and starts the child. It judges the first ready-shaped line in the child's NDJSON
the way the parent does: startup lines before it are skipped, extra fields are
ignored, and its `protocol` has to be that number. It also checks Camoufox when
the build has not recorded a browser that is still executable: an installed,
supported Camoufox is used as is; when none is installed or the installed one is
unsupported it runs `camoufox fetch` with no build argument, so the `camoufox`
pinned in the child's lockfile chooses the build. It then launches the browser
headless once to render a small page and records the executable. It links the
console script to `~/.local/bin/ladder-cli`, and refuses to replace a non-symlink
command at that path.

Before the pin, the task resolves the install directory of the `npm:serp-axi`
label `install-axi-from-git.sh` just built and fails unless it is the build of
exactly `REV` at `axi/serp-axi/REV/prefix`; after the pin, `pin-axi.sh` checks
that mise reports that label active from `$HOME`. A shell opened before the pin
moved can still find the old `serp-axi` first on `PATH` until mise re-activates
there. The path comes from `pinned_axi_prefix` in
`scripts/lib/pinned-install.sh`, which `install-axi-from-git.sh` also uses to name
its prefix, so the two cannot drift apart. The parent's fetch and extract, the
lock, generation naming, install-directory lookup and complete marker are the
library's too. The Python build, the child copy, the handshake and the Camoufox
check are not shared and stay in the task.

This installs rungs 1 to 4. Rung 5 is deferred upstream: `--rung-ceiling 5`
currently stops at rung 4. Rungs 3 and 4 drive Chromium, and rung 4 runs it under
Xvfb; `install-chromium` and `install-xvfb` install them, and this task does not
launch them. Cookie jars work
(`--cookie-state jar` with `--jar-in` and `--jar-out` on rungs 3 and 4,
`--http-jar-in` and `--http-jar-out` on rung 1). `--tab-state`, `--cache-state`
and `--fingerprint-state` are reserved and not applied at this commit. The
launcher speaks NDJSON over stdin and stdout and has no `--help`; use
`serp-axi scrape --help` for the parent's flags.

This revision also changes the installed `serp-axi` for every user, ladder or
not. Scraped text omits raw HTML by default (`--include-markup` restores it), and
`--max-chars` and `--full-max-chars` cap output length. Every provider response,
search or scrape, is read under a 64 MiB cap. A larger one stops the run with an
error instead of returning part of the body; `--max-response-bytes`,
`SERP_AXI_MAX_RESPONSE_BYTES` or the `maxResponseBytes` config key moves the cap.
The npm package also ships its own `ladder-cli` launcher now. It has uv sync an
environment without the `browsers` extra, so it reaches rung 1 only, and the
`SERP_AXI_LADDER_BIN` this task sets takes precedence over it. All of these
arrive when `SERP_AXI_REV` moves.

The task sets `SERP_AXI_LADDER_BIN` in mise's global `conf.d/ladder-cli.toml`
fragment so the parent uses this installation rather than an unconfigured
checkout launcher bundled with its source. It honors `MISE_CONFIG_DIR` and
`XDG_CONFIG_HOME`. Re-activate mise in an existing shell to load the setting.
Writing the fragment is not the end of the check: the task then asks mise, from
`$HOME` and with `SERP_AXI_LADDER_BIN` unset in its own environment, what the
variable resolves to, and fails unless it is the console-script path the link
will use. That read sets `MISE_EXEC_AUTO_INSTALL=0`, so an unrelated missing tool
in the home config is reported rather than installed and does not turn a correct
fragment into a failure; a config mise cannot parse still fails the run.

To roll back to an earlier pair, put the earlier SHA in `scripts/serp-axi-pin.sh`
and re-run `install-ladder-cli`. A run for one `REV` never removes another
`REV`'s directory, so the earlier commit's parent build and, if this layout made
it, its child build are still on disk and are reused without the network. A child
directory from before the per-key layout (`ladder-cli/REV`, no key) is not reused;
it is rebuilt, which needs the network.

Run `mise tasks` from the bundled directory (or `mise -C
~/.dotfiles/mise-en-system tasks`) for the current list with descriptions.
