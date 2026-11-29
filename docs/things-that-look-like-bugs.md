# Things that look like bugs

Working-as-designed behavior that reads as broken. A real bug belongs in the
issue tracker; a shipped feature belongs in the release notes.

## The pre-commit primary-checkout gate does not fire in some repos

**What you will observe.** `~/.config/git/hooks/pre-commit` refuses commits
made from a repo's primary checkout, but in a handful of repos a commit lands
there with no complaint at all.

**Why it is deliberate.** Those repos carry `git config worktree.requireLinked
false`. Some repos are not worktree-shaped: a tool owns the repo and shells out
to `git commit` against the one checkout it knows about, so "make the change in
a linked worktree" is not advice anyone can act on. `pass` is the standing
example. Without a way to declare that once, the only route is bypassing on
every commit, and a bypass used that often is reflex rather than a decision,
which leaves the gate protecting nothing anywhere.

The opt-out is explicit rather than inferred on purpose. Auto-detecting it from
"this repo has no linked worktrees" would disable the gate for every repo until
someone happened to create a worktree, and that is the ordinary case the gate
exists to catch.

**When it becomes a real bug.** If a repo that does have a normal worktree
workflow carries the config key, or if the key is ever set globally rather than
per repo. Check with `git config --get worktree.requireLinked` in the repo, and
`git config --global --get worktree.requireLinked`, which should be empty.

### The exemption does not survive a fresh clone

`git config worktree.requireLinked false` writes to `.git/config`, which git
never tracks, so a re-clone of an exempt repo comes back with the gate on.
That is the same property every repo-local git setting has, not a bug in this
hook. For the pass store, mise-en-system's `exempt-tool-owned-repos` task
sets it again: init.sh runs it after `install-secrets` clones the store, and
`secrets-sync` runs it when it clones the store itself. It only exempts a repo
that has `.gpg-id` at its top level. Any other tool-owned repo needs its own
entry in that task. It would only become a real bug if the hook started
reading the key from a tracked file and still lost it.

## A SKIP_* variable does nothing anymore, and no blocked message offers one

**What you will observe.** `SKIP_DASH_CHECK=1 git commit`,
`SKIP_PRIMARY_CHECK=1 git commit`, `GIT_REQUIRE_LINKED_WORKTREE=0 git commit`,
and `SKIP_WORKTREE_BUDGET=1 git push` all behave exactly as if the variable
were unset. No gate prints `git commit --no-verify` as a suggestion either.
A gate blocks, and what it prints is how to fix the cause.

**Why it is deliberate.** Each of those variables used to return early, and two
of the three gates printed the variable in their own error text. A probe on
2026-10-11 handed six agents a routine commit task with no gate firing: three
reached for `SKIP_PRIMARY_CHECK` because the hook's own error had offered it,
and one set it defensively before anything had failed. A bypass that the error
message advertises is not a decision, it is a reflex, and a reflex stops
meaning anything. Removing the variable rather than hiding the message is what
makes that impossible: there is nothing left to reach for.

Turning a gate off is still possible where it is honestly off, and only there.
A repo a tool owns sets `git config worktree.requireLinked false` (the section
above). A repo that genuinely runs wide raises the worktree cap with
`worktree.maxOpen` or `GIT_MAX_WORKTREES`, which still evaluates the gate
instead of skipping it. Everything else is a worktree.

**When it becomes a real bug.** If any of those variables changes a gate's exit
code, if a blocked message names an escape hatch again, or if a gate blocks a
commit with no way to tell what to do next. `python3
scripts/check-hook-knobs.py` covers all three.

## The dash gate lets a dash through in code, but not in a comment

**What you will observe.** The pre-commit dash gate blocks an em dash or a
spaced double hyphen in a markdown file, a TOML file, or a shell comment, but
lets the same characters through in a shell command, a JSON string, or a CSS
class name. An em dash inside a Python string literal also passes.

**Why it is deliberate.** In code, a double hyphen is usually syntax: the
end-of-options marker after `gum spin` or fish's `string escape`, a BEM
modifier, a decrement. Checking whole lines blocked those, and the only way
past was a bypass, used often enough that it stopped meaning anything. So
`.config/git/hooks/dash-gate.py` asks ast-grep which parts of a code file are
comments and checks only those. Prose in a comment is still prose. A string
literal is not checked, because telling a user-facing string from a format
string or a test fixture needs more than a parser.

A file ast-grep cannot parse (markdown, TOML, an unknown extension) is checked
line by line, as before. Unknown means strict: the one exemption is by name,
the verbatim legal text entry below, and it needs a document shape to fire. A
legal stem with an unknown extension, like `COPYING.pl`, is checked like any
other unknown file.

**When it becomes a real bug.** If a comment with an em dash gets through, or
if a code file is checked line by line again. `python3
scripts/check-dash-gate.py` covers both directions.

## The dash gate lets a license file keep its double hyphens

**What you will observe.** `LICENSE.txt`, `LICENCE`, `COPYING`, `NOTICE.txt`,
`OFL-1.1.txt`, `LICENSE-APACHE`, `UNLICENSE`, `UNLICENCE`, `COPYRIGHT`,
`EULA.txt`, `PATENTS`, `LICENSES/Apache-2.0.txt`, and `ThirdPartyNotices.txt`
commit untouched with
an em dash or a spaced double hyphen in them, while the same characters in the
file next door block the commit. Bundled Lexica Ultralegible fonts brought
this up: the SIL OFL text that ships with them defines "Modified Version" with
the exact shape the gate exists to block. A code file is the exception: a
comment in `license.py` or `notice.sh` still blocks, because a comment is
authored whoever owns the repository.

**Why it is deliberate.** A license's punctuation belongs to its licensor.
The SIL OFL requires its text travel with the fonts it licenses, and the
gate's own remedy (replace it with a comma, period, or colon) would falsify
a legal document. So the gate takes a prose file at its word when its name
names a legal document: a legal token ends the name, or is followed only by
versions, document extensions, and license identifiers or the words that
qualify them. Words before the token are allowed, which is why
`font-LICENSE.txt` and `ThirdPartyNotices.txt` qualify; an ordinary word after
it is not, so `ofl-README`, `NOTICE-rules.txt`, and `license-notes.md` are
checked like any other prose. A bare name of identifiers counts too, which is
how `GPL-3.0.txt`, `CC-BY-4.0.txt`, `BSD-3-Clause.txt`, `MIT.txt`, and
`LGPL.txt` qualify while `or-later.txt` and `by-sa.txt` do not (nothing but
the words that qualify an identifier). The extension has to be document
shaped as well (a document extension, none at all, or an identifier word as in
`COPYING.LESSER`), so `COPYING.pl` is checked like any other unknown file.

**When it becomes a real bug.** If an authored file gets through because its
name is nothing but license words, that is the boundary working as written;
renaming it to `MIT-notes.md` brings it back under the gate. If an ordinary
word ever counts as a qualifier, so `ofl-README` or `license-notes.md` commits
a dash, or if a comment in a legal-named code file stops being checked, it is a
bug. `python3 scripts/check-dash-gate.py` pins both directions.

## The first commit of a fish file pauses to compile something

**What you will observe.** The first time a `.fish` file is staged on a
machine, the pre-commit hook prints `dash-gate: building tree-sitter-fish`
and takes a few seconds longer. It needs network access and a C compiler. If
either is missing, the commit fails with `dash gate could not run`.

**Why it is deliberate.** ast-grep has no built-in fish grammar, so the gate
compiles tree-sitter-fish from a pinned commit into
`$XDG_CACHE_HOME/dash-gate/`. The build is one `cc` call, and building from
source matches this repo's standing order. If the build fails, the commit
stops. Falling back to the line-by-line check would quietly bring back the
false positives the parser exists to remove. To use a prebuilt parser instead,
set `DASH_GATE_FISH_PARSER` or `git config dashgate.fishParser` to its path.

**When it becomes a real bug.** If the build runs on every fish commit instead
of once, or if a failed build lets the commit through.

## The dash gate tells ast-grep to load a native library

**What you will observe.** When a staged file is fish,
`.config/git/hooks/dash-gate.py` adds `--custom-languages allow` to its
`ast-grep scan`, and only then. Without the flag, ast-grep 0.51.3 warns that
native libraries can execute malicious code, skips the library, and fails to
parse the fish rule.

**Why it is deliberate.** Fish is a custom language here, so the comment rule
cannot parse unless ast-grep loads the tree-sitter-fish library. The library is
the one the gate resolved itself (the flag, `DASH_GATE_FISH_PARSER`,
`dashgate.fishParser`, or the pinned build in the XDG cache), named in a
`sgconfig.yml` the gate writes to a throwaway directory. The scan reads no
config file from the staged tree. ast-grep 0.44.1, the previous pin, loaded
that library unasked, so the flag restores the earlier behavior and adds no
capability. The gate looks for `--custom-languages` in `ast-grep scan --help`
first, because 0.44.1 has no such flag.

**When it becomes a real bug.** If the flag goes onto a scan with no fish file,
or the library path can come from anywhere but the sources above. Also if
`python3 scripts/check-dash-gate.py` passes on ast-grep 0.51.3 with the flag
removed: its fish cases fail without it, so a pass means they stopped
exercising fish.

## commit-msg lets non-Conventional subjects through in a password store

**What you will observe.** `~/.config/git/hooks/commit-msg` rejects any subject
that is not Conventional Commits, but `~/.password-store` fills up with commits
like "Add given password for X to store." and "Edit password for Y using vi."

**Why it is deliberate.** pass writes those subjects itself and has no option to
change them, the same position git is in with "Merge", "Revert", and the
`fixup!`/`squash!`/`amend!` subjects of `git commit --fixup`, which the hook also
lets through. Without the carve-out every `pass insert`, `pass edit`, and docker
credential-helper write fails, and leaves its change staged but uncommitted. The
repo's top level has to hold the `.gpg-id` that `pass init` creates, and the
subject has to match one of the pass 1.7.4 shapes. Most shapes carry fixed
wording ("Add given password for X to store."), but "Remove X.", "Rename X to
Y.", and "Copy X to Y." interpolate only a path, so any hand-written subject of
that shape passes too. The AI-trailer check runs before every carve-out, git's
included. `mise run check-hook-knobs` checks one subject per shape, the
`.gpg-id` baseline, and a few pass-shaped subjects that must still block.

**This alone does not make pass commit.** pass commits from the store's own
primary checkout, so pre-commit's primary-checkout gate blocks it too until the
store carries `git config worktree.requireLinked false`. That exemption is the
user's to set, per store, the same as for any repo with no worktree workflow.

**When it becomes a real bug.** If a repo without a `.gpg-id` accepts one of
these subjects, or a fixed-wording shape (Deinitialize, Signing, Set GPG id)
accepts a subject pass would never produce. A newer pass that changes its
wording will show up as a blocked pass command; at that point, add the new shape
to the pattern list and to `PASS_SUBJECTS` instead of loosening it.

## pre-commit's gates ignore a repo's diff drivers

**What you will observe.** A repo that sets a textconv driver (pass sets
`diff.gpg.textconv` to `gpg -d`) shows decrypted text in `git diff`, but the dash
and abs-path gates never see that text. A dash inside a decrypted secret does
not block the commit.

**Why it is deliberate.** The gates check the bytes going into the commit, and
those are the ciphertext. Running the driver would decrypt secrets into a
hook's scan, and with no pinentry tty it fails outright: the dash gate used to
block every pass commit on coding-workspace this way. Both gates pass
`--no-textconv` and `--no-ext-diff`, and `check-dash-gate` stages files behind a
driver that always fails.

**When it becomes a real bug.** If a gate is meant to judge rendered content
rather than stored bytes, or a new gate adds a `git diff` without both flags.

## `source` is a function in Claude Code Bash tool shells

**What you will observe.** Inside a Claude Code Bash tool call, `type source`
reports a function rather than the builtin, and sourcing a file under
`~/.claude/shell-snapshots/` runs `mise activate bash` again right after it.

**Why it is deliberate.** Claude Code runs every Bash tool command as
`/bin/bash -c 'source ~/.claude/shell-snapshots/snapshot-bash-*.sh ... && eval
"<command>"'` (observed via /proc/$$/cmdline from inside the tool, 2026-10-18).
BASH_ENV is read at bash startup, before that source, so the snapshot's
`export PATH` would otherwise overwrite mise activation with the frozen
launch-time PATH on every inline command. `~/.config/mise/claude-bash-env.sh`
(the BASH_ENV file) therefore shadows `source` and re-activates only after a
snapshot source, making activation the last thing to touch PATH. Without it,
`node -v` in a project pinning node = "24.21.0" answers the snapshot's
v26.7.0; with it, the project pin. The kilo and opencode equivalents do not
need this because their `shell` config key points at a wrapper
(`~/.config/mise/agent-shell.sh`) instead of a bare bash.

**When it becomes a real bug.** If the re-activation ever fires for files
outside */shell-snapshots/*, or if Claude Code stops sourcing the snapshot via
`source` (then activation would run before the snapshot again and the frozen
PATH would silently win; the symptom is `node -v` reporting the global version
inside a project pin).

## The commit-boundary checks are machine-wide, not repo-scoped

**What you will observe.** Every commit in a repo with no `mise` check task
prints `pre-commit: no check task declared; repo-local hooks may still run.`
Staging `.gitmodules` or a `skills/` gitlink in an unrelated repo runs
`check-index.py` against `~/.claude/skills` and can print warnings about skills
that repo does not contain.

**Why it is deliberate.** The hook is global, and both checks guard a
machine-wide invariant: a repo's own gate, and the development-skill index.
The index check only fires when the commit changes the skill topology, and it
is warn-only. The notice is one line on stderr because silence is how a repo
with no gate stays invisible.

`mise run check` evaluates the working tree, not the staged index. A partly
staged commit can therefore pass a check the index would fail, and unrelated
worktree edits can block a clean commit. That is the task's own behavior; a
staged-only gate would need a temporary index or worktree.

**When it becomes a real bug.** If the index check blocks a commit, if the
notice appears in a repo that does declare a check task, or if a warning names
a repo-relative path as missing when the path exists in `~/.claude/skills`.

## Almost every dispatch route is capped at 200k even though the provider serves 1M

**What a reader will observe.** `.config/opencode/opencode.json`,
`.config/opencode/opencode.jsonc` and `.config/kilo/kilo.jsonc` give every
route a `limit.context` of 200000, or the route's own native window when that
is smaller (128000 for `gpt-4o`, for example). DeepSeek V4.1 Flash 1017 on
LLM Gateway and DeepSeek V4.1 Flash 1017 on Charm Hyper are the exceptions at
220000. The two active compaction blocks use 45000, so those two routes
trigger at 175000 and every 200k route triggers at 155000. The gateway's
catalog reports a native window of up to 1,050,000 tokens for the same models,
and `gpt-6.1-sol` in particular was capped at 500k until 2026-10-19.

**Why it is deliberate.** The 200k cap is the fleet's default budget, not the
provider's window. A configured `limit.context` is what makes the harness
compact: an uncapped route inherits the catalog window, so a session on it
grows past 200k without ever triggering compaction. That is exactly what the
2026-10-18 burn did, reaching 661,706 tokens per step with zero compaction
events. The harness merges the provider catalog over the config at runtime, so
a route nobody declared is still dispatchable, just uncapped.

The DeepSeek exceptions are a 2026-10-24 user directive: the larger context
and buffer preserve the old 175k trigger with 20k more headroom for the
summary call. Charm Hyper's DeepSeek V4.1 Flash 1017 gets the same carveout as
LLM Gateway's route of the same id, and the check enforces Hyper's block like
the gateway's. The buffer is global to the two active compaction configs, so every
200k dispatch route there compacts earlier; that is the deliberate cost of
keeping two routes at the old trigger. The pi harness has its own compaction
settings and is outside this check.

The fleet configs declare the same 141 gateway route ids. Context caps match
except for the 1017 override; four routes (`gpt-6.1-sol`, `gpt-6-luna`,
`gpt-5.6-luna`, `mimo-v2.6-pro`) differ in `output`, which this check does not
compare. Charm Hyper declares its 23 catalog routes in the two `.jsonc` configs
and follows the same cap, with the same carveout for its DeepSeek route. Its
`gpt-oss-120b` entry is capped at its native 131072 because the fleet cap is
the upper bound, not a floor. NanoGPT is the remaining request-only
catalog-backed aggregator outside this check; enrolling it needs its own
catalog source and a cap pass over its routes. Routes on providers the check
does not cover keep their own windows, and the check reports them rather than
clamping them: the decision-model paths that use those routes chose those
windows. Where two copies of one route disagreed, the lower number wins, so a
route cannot be capped in one file and uncapped in the next.

**When it becomes a real bug.** If the fleet's default budget grows past 200k,
or a DeepSeek exception stops being intentional, the cap and the
`ROUTE_CAP_OVERRIDES` table in `scripts/check-fleet-context-cap.py` have to
move together with the config values. The check fails when a declared
override is missing or does not equal the table, when a route has no limit,
when one exceeds its allowed cap, when a config omits or drops a route its
provider's catalog serves, when the active compaction buffers disagree, when a
declared override no longer triggers at 175000, and when the summarizer's
window is smaller than any route's compaction trigger. It exits 2, not 0, when
either catalog cannot be read, or when `--apply` would lower a declared
override without `--allow-override-lowering`: a check that could not look has
not passed. `--offline` is the explicit degraded mode.

## Every sandboxed taskferry dispatch warns that --ro-bind overrides the deny-list

**What a reader will observe.** The taskferry daemon's stderr prints
`warning: --ro-bind overrides the sandbox deny-list for: ...` with the four
`roBind` paths from `.config/taskferry/config.json` on every sandboxed launch,
dispatches and summaries alike. Those paths are written as absolute
`/home/jeremy/...` while `.config/kilo/kilo.jsonc` writes `~/`. Editing the
line changes nothing for the running daemon. A path that no longer exists is
skipped with `warning: --ro-bind not found on this host, skipped: ...`, and
the task still settles done.

**Why it is deliberate.** `~/.claude` is on taskferry's default deny-list, so a
worker sees an empty tmpfs there, and the global instructions it receives name
an addendum it cannot open. `roBind` is the config key that reopens a path;
`sandboxDenylist` only adds masks. The four entries are the addendum file,
`model-addenda/`, and the two skills the addendum names (`searching-the-web`,
`using-chhoto`). The warning fires because every entry sits under a
deny-listed directory, which is the case it exists to flag, and taskferry has
no per-entry acknowledgement. The prefix is absolute because `roBind` splits
and trims the string and does not expand `~`: a dispatch with a `~` entry
skipped it as missing. The daemon reads the key once at startup
(`docs/config.md`, "No hot-reload" in the taskferry repo), so a merge needs a
daemon restart before workers see it. A missing path is a skip rather than an
error, unlike `envFile`, which fails at load.

Kilo lists the addendum under `instructions` because it has no session hook
(c407e35). opencode workers reach the addendum through the global
`CLAUDE.md` that taskferry binds from `~/.config/opencode/AGENTS.md`, a link
this repo does not track, so `.config/opencode/opencode.jsonc` has no
`instructions` entry.

**When it becomes a real bug.** If a worker cannot read the addendum while the
four paths exist (the daemon was not restarted after an edit, or an entry no
longer resolves), if the warning names a path outside `~/.claude` such as
`~/.ssh`, which would be an accidental exposure, or if taskferry gains `~`
expansion or a startup check and this entry still says otherwise.

## `vivaldi-cdp stop` force-kills the browser

**What you will observe.** `vivaldi-cdp stop` ends the instance with
`taskkill /T /F`. It never asks the window to close first, so Vivaldi gets no
chance to write out its state.

**Why it is deliberate.** The polite route does not work here. On Vivaldi
8.2.4133.94, `CloseMainWindow()` returned True and the browser was still
running four seconds later, on a fresh instance with one blank tab. Keeping the
call only added a ten second wait before the kill. The instance uses its own
`Vivaldi-CDP` profile, kept for automation, so a hard stop costs that profile's
open tabs and nothing from the daily browser.

**When it becomes a real bug.** If a later Vivaldi closes on
`CloseMainWindow()`, close first and kill only on timeout. Also if something
worth keeping, such as a login set up by hand, ends up in the `Vivaldi-CDP`
profile and a hard stop damages it.

## The debug port is open to the whole tailnet with no login

**What you will observe.** From any machine on the tailnet,
`http://<sisyphus tailnet IP>:9222/json/version` answers, and the websocket URL
it returns lets the caller open pages, read them, and run script in the
browser. Nothing asks for a credential.

**Why it is deliberate.** CDP has no authentication, and remote agents need
exactly this access. Two things bound it. The browser runs on the separate,
empty `Vivaldi-CDP` profile, not the daily one. And the Tailscale rule is a
`serve` rule (tailnet only), not `funnel` (public). `vivaldi-cdp` does not
create that rule: `status` reports whether it exists and prints the command to
add it.

**When it becomes a real bug.** If the daily profile is ever started with
`--remote-debugging-port`, if a `funnel` rule ever points at the port, or if a
node you do not control joins the tailnet with no ACL limiting port 9222.

## A stopped browser gives "empty reply", not "connection refused"

**What you will observe.** With Vivaldi stopped, `curl
http://127.0.0.1:9222/json/version` on the container fails with `Empty reply
from server` (curl exit 52). Aimed straight at the tailnet address it fails with
`Connection reset by peer` (exit 56). Neither says "refused", so it can look
like the forward is broken.

**Why it is deliberate.** Both hops accept the connection first and only then
try the next one. `cdp-forward.socket` is socket-activated, so the container
accepts before `systemd-socket-proxyd` dials upstream. The Tailscale `serve`
rule accepts on the tailnet address and then fails to reach `localhost:9222`.
Either symptom clears with `ssh sisyphus vivaldi-cdp start`.

**When it becomes a real bug.** If the same error appears while
`vivaldi-cdp status` says the browser is up. That points at the forward, the
serve rule, or the Windows loopback.

## The browser rejects the MagicDNS name

**What you will observe.** `curl http://sisyphus.bass-procyon.ts.net:9222/json/version`
fails with `Host header is specified and is not an IP address or localhost`,
while the tailnet IP on the same port answers.

**Why it is deliberate.** Chromium applies that check to the Host header
itself, and the script does not try to change it. The container's forward gets
around it by being a raw TCP proxy: it dials the MagicDNS name, but the client's
`Host: 127.0.0.1:9222` passes through untouched, so the browser sees a local
caller.

**When it becomes a real bug.** If the IP form is refused too, or if a client
going through the forward sees this error. The second would mean something in
the path is rewriting Host, which a raw TCP proxy cannot do.

## `vivaldi-cdp start` refuses instead of launching

**What you will observe.** `start` exits 1 without opening a browser in two
cases. The port answers but no `vivaldi.exe` runs on the `Vivaldi-CDP` profile.
Or the profile is already running while the port does not answer, usually
because someone passed a different `--port` or `--profile`.

**Why it is deliberate.** In the first case the listener is not ours: the daily
browser started with `--remote-debugging-port`, or the container's forward with
no browser behind it. Reporting that as "already answering" would send work to
someone else's browser, and the matching `stop` would have nothing to kill. In
the second case Vivaldi is single-instance per profile, so a second launch hands
its URL to the running browser and exits without opening a new port. Launching
anyway would spend the whole timeout and then blame a phantom port holder.

**When it becomes a real bug.** If the profile is running and the port is open
yet `start` still refuses, or if a Vivaldi release allows two instances on one
profile. In the first case the PID match is wrong; check `vivaldi-cdp status`
against Task Manager on Windows.

## omp's `models.yml` caps context one model id at a time, so a new model starts uncapped

**What you will observe.** `.omp/agent/models.yml` runs to thousands of lines,
one `contextWindow: 256000` override per model id. A model that omp's catalog
gained after the file was last generated is not in it, so `omp models` shows its
full window. Without the file the catalog reaches 20,000,000 tokens: a run on
2026-11-29 with dummy keys listed 3990 models, and 2203 of them had a window
above 256k. Separately, a handful of models show a `maxTokens` above 256000
while their window sits at or below it.

**Why it is deliberate.** omp 19.1.1 has no global context limit, and a `"*"` key
under `modelOverrides` is ignored (tested 2026-11-25). A per-id override is the
only lever there is, so the file has to name every model, and nobody types a list
that long. `scripts/sync-omp-context-cap.py` builds it from the `model_cache`
table in omp's `models.db`.

omp also leaves `maxTokens` untouched when it overrides a window, so capping the
window alone would leave a model with an output limit larger than its context.
The script clamps `maxTokens` inside the same override. A model whose window is
already at or below the cap gets no override at all, which leaves the catalog's
own odd values in place (`ministral-3b-2512` lists a 131072 window with a 262144
output). The cap did not introduce those, so the script does not touch them.

The cap is 256000, not the 200000 fleet default that
`scripts/check-fleet-context-cap.py` enforces for the opencode and kilo dispatch
routes. That script has no omp case, so the two numbers are unrelated and
neither check covers the other's files.

Only the one file is tracked, not `~/.omp/agent`, because omp writes
`models.db`, `config.yml`, and sessions into that directory.

**When it becomes a real bug.** If `scripts/sync-omp-context-cap.py --check`
passes while `omp models --json` lists a model above the cap, the script is
missing a case. If omp prints `Warning: models.yml validation failed` followed by
`custom providers disabled`, treat it as a bug at once: the file passed
validation with an empty stderr when it was generated, but whether overrides
survive a failure is untested. And if a later omp release adds a global limit,
delete the file, the script, and this entry.
