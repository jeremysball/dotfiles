# Helpers shared by the install tasks that build one exact commit and pin it:
# scripts/install-axi-from-git.sh, scripts/pin-axi.sh, and the install-ladder-cli
# task in mise.toml. Sourced, never run.
#
#   . "$(dirname "${BASH_SOURCE[0]}")/lib/pinned-install.sh"
#
# The caller sets PINNED_PROG to its own name before calling anything; every
# error line starts with it. Tests: scripts/test/pinned-install.test.sh.

# Belief 1: every helper below relies on `set -e` and `set -o pipefail` in the
# caller. `pinned_extract` is a pipeline whose first stage can fail, and
# `pinned_fail` exits the shell that runs it, which inside $(...) is only the
# substitution's subshell, so the caller's `set -e` is what turns that into a stop.
# `exit`, not `return`: a caller that kept going without errexit is the failure.
#
# Belief 2: a failure inside a helper reaches the caller. Bash clears `set -e` in
# a command substitution's subshell (unless inherit_errexit is set), and a failed
# `$(...)` used as part of a larger word, as in `printf '%s' "$(helper)"`, is
# ignored by the command around it. So a helper that builds on another helper
# assigns its output first and passes the failure on with `|| return`; written as
# `printf "$(helper)"`, a missing HOME printed an error and went on with the path
# `/axi/...`. scripts/test/pinned-install.test.sh unsets HOME to prove it.
case "$-" in
    *e*) ;;
    *) echo "pinned-install.sh: source it under 'set -e'" >&2; exit 1 ;;
esac
shopt -oq pipefail || { echo "pinned-install.sh: source it under 'set -o pipefail'" >&2; exit 1; }

pinned_fail() {
    echo "${PINNED_PROG:-pinned-install}: $*" >&2
    exit 1
}

# Where every revision-scoped build of this repo lives.
pinned_data_home() {
    : "${HOME:?HOME must be set}"
    printf '%s\n' "${XDG_DATA_HOME:-$HOME/.local/share}/mise-en-system"
}

# Where the global conf.d fragments go: mise loads every conf.d/*.toml as global
# config. Not `mise use -g`, which would rewrite the tracked config.toml.
pinned_conf_dir() {
    : "${HOME:?HOME must be set}"
    printf '%s\n' "${MISE_CONFIG_DIR:-${XDG_CONFIG_HOME:-$HOME/.config}/mise}/conf.d"
}

# The one directory install-axi-from-git.sh builds NAME at REV into. The prefix
# inside it is what `mise link` points a version label at, and what the
# install-ladder-cli task requires the active npm:serp-axi to resolve to.
pinned_axi_root() {
    local data
    data="$(pinned_data_home)" || return
    printf '%s/axi/%s/%s\n' "$data" "$1" "$2"
}

pinned_axi_prefix() {
    local root
    root="$(pinned_axi_root "$1" "$2")" || return
    printf '%s/prefix\n' "$root"
}

# The version label install-axi-from-git.sh recorded for the build of NAME at REV
# ("<package.json version>-<first 7 of REV>"), so a caller can pin exactly the
# build it just checked without rebuilding the label from package.json itself.
# Fails when the build recorded none.
pinned_axi_version() {
    local root version
    root="$(pinned_axi_root "$1" "$2")" || return
    if [ -e "$root/version" ] || [ -L "$root/version" ]; then
        version="$(cat "$root/version")" ||
            pinned_fail "cannot read the recorded version for $1 at $2 ($root/version); fix its permissions"
    else
        pinned_fail "no recorded version for $1 at $2 (expected $root/version; run the install that builds it)"
    fi
    [ -n "$version" ] ||
        pinned_fail "no recorded version for $1 at $2 (expected $root/version; run the install that builds it)"
    printf '%s\n' "$version"
}

# The directory under BASE that holds one build of REV made under KEY: REV, a
# hyphen, and the first 12 hex digits of sha256(KEY). KEY is whatever else the
# build depends on besides the commit (the Python and uv versions, the build
# recipe and its constraints), so a change in it names a new directory and the
# build beside the old one is never written over. KEY is hashed, not embedded:
# it is free text and a path must not carry it.
pinned_generation_dir() {
    local sum
    sum="$(printf '%s' "$3" | sha256sum | cut -c1-12)" || return
    printf '%s/%s-%s\n' "$1" "$2" "$sum"
}

# Builds the cache key for one build: RECIPE followed by the output of each
# COMMAND..., where each COMMAND is one command line run in its own assignment.
# A nonzero command stops the caller: in a single `$(a); $(b)` assignment bash
# reports only the last substitution's status, and a broken interpreter would
# silently drop out of the key and the marker.
pinned_build_key() {
    local recipe="$1" key="" value command
    shift
    for command in "$@"; do
        value="$(eval "$command")" || return
        key="${key}${value}; "
    done
    printf '%s%s\n' "$key" "$recipe"
}

# Removes every other build of REV under BASE: the directory a build used before
# its name carried a key (BASE/REV) and BASE/REV-<12 hex digits> for each other
# key. KEEP is the build in use and stays. It matches that shape exactly, so a
# different commit's directory, a hand-built copy that happens to start with REV,
# and BASE/lock all stay. Prints each path it removed, one per line.
pinned_prune_builds() {
    local base="$1" rev="$2" keep="$3" dir suffix
    for dir in "$base/$rev" "$base/$rev"-*; do
        [ "$dir" != "$keep" ] || continue
        [ -d "$dir" ] && [ ! -L "$dir" ] || continue
        # $base/$rev itself is the pre-key directory; every other match has to
        # be exactly 12 lowercase hex digits or it is a different, hand-made
        # directory this must not touch.
        if [ "$dir" != "$base/$rev" ]; then
            suffix="${dir#"$base/$rev"-}"
            [ "${#suffix}" -eq 12 ] || continue
            case "$suffix" in
                *[!0123456789abcdef]*) continue ;;
            esac
        fi
        rm -rf -- "$dir"
        printf '%s\n' "$dir"
    done
}

# Fails unless $1 is a full lowercase commit SHA. A branch, a tag or an
# abbreviation would make the pin move or the directory name ambiguous.
pinned_check_rev() {
    case "$1" in
        *[!0-9a-f]*) pinned_fail "REV must be a full commit SHA, got '$1'" ;;
    esac
    [ "${#1}" -eq 40 ] || pinned_fail "REV must be 40 characters, got ${#1}: '$1'"
}

# Fails unless $1 is a usable tool NAME. It becomes a package, a bin, a build
# directory and a conf.d file, so a leading hyphen (read as an option) and any
# character outside lowercase letters, digits and hyphens are refused.
pinned_check_name() {
    case "$1" in
        '') pinned_fail "NAME must not be empty" ;;
        -*) pinned_fail "NAME must not start with a hyphen, got '$1'" ;;
        *[!a-z0-9-]*) pinned_fail "NAME must be lowercase letters, digits and hyphens, got '$1'" ;;
    esac
}

# Fails unless $1 is an exact three-part version. A complete marker stores it as
# the cache key, so `26` or `26.5` would keep calling a build current while mise
# resolved a newer patch for the rebuild.
pinned_check_build_node() {
    [[ "$1" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] ||
        pinned_fail "BUILD_NODE must be an exact version such as 26.5.1, got '$1'"
}

# Succeeds when ROOT/complete holds exactly KEY. A missing marker is a failed
# build the caller rebuilds; a marker that exists but cannot be read is not the
# same fact (permissions, or a directory in its place), so fail rather than
# rebuild over a build the marker may well describe. Callers that need more than
# the marker (a source tree, a runnable binary) check that separately.
pinned_complete_matches() {
    local root="$1" key="$2" marker
    [ -e "$root/complete" ] || [ -L "$root/complete" ] || return 1
    [ -r "$root/complete" ] ||
        pinned_fail "cannot read $root/complete; fix its permissions or remove it to rebuild"
    marker="$(cat "$root/complete")" ||
        pinned_fail "cannot read $root/complete; fix its permissions or remove it to rebuild"
    [ "$marker" = "$key" ]
}

# Writes KEY to ROOT/complete, the marker pinned_complete_matches reads. The one
# writer, so the marker format has one home. Both callers write it last, after
# their checks pass, so a directory without it is a failed build.
pinned_write_complete() {
    printf '%s\n' "$2" > "$1/complete"
}

# Takes the lock file DIR/lock, creating DIR, and holds it on fd 9 until the
# shell exits, so a second run waits instead of wiping a build in progress.
# The descriptor stays open in every child, including an `exec`ed script.
pinned_lock() {
    mkdir -p "$1"
    exec 9> "$1/lock"
    flock 9
}

# Fetches exactly REV from REPO into a new bare repository at GITDIR and fails
# unless that is the commit that arrived: a remote that answers with another
# object must not become the build.
pinned_fetch() {
    local gitdir="$1" repo="$2" rev="$3" got
    git init -q --bare "$gitdir"
    git --git-dir="$gitdir" fetch -q --depth 1 "$repo" "$rev"
    got="$(git --git-dir="$gitdir" rev-parse FETCH_HEAD)"
    [ "$got" = "$rev" ] || pinned_fail "fetched $got from $repo, expected $rev"
}

# Unpacks REV (or only the named paths) from the bare repository at GITDIR into
# the existing directory DEST. `git archive`, not `git checkout`: a checkout runs
# git's post-checkout hook in a shell that activates mise (BASH_ENV), and mise
# would then run the cloned repo's own `enter` hook.
pinned_extract() {
    local gitdir="$1" rev="$2" dest="$3"
    shift 3
    git --git-dir="$gitdir" archive "$rev" "$@" | tar -x -C "$dest"
}

# Runs a command from $HOME, so mise answers with the global pin rather than
# whatever the caller's directory resolves. The one copy of that rule, used by
# the lookups below, pin-axi.sh and the install-ladder-cli task.
pinned_from_home() {
    (cd "$HOME" && "$@")
}

# The version mise reports active for npm:NAME, asked from $HOME so the answer is
# the global pin and not whatever the caller's directory resolves. Not
# `mise which NAME`: under node "latest" that returns an older `npm install -g`
# copy in node's own bin dir, and says nothing about the pin. Prints `[none]`
# when mise has none, so a caller compares the value rather than testing for
# empty output.
pinned_active_version() {
    pinned_from_home mise tool --active "npm:$1"
}

# The resolved directory mise has installed for npm:NAME at VERSION, or nothing
# when it has none or the path cannot be resolved. Never fails: a missing
# install is a fact the caller reports, and mise's own error is left on stderr
# instead of being replaced by that report.
pinned_install_dir() {
    local dir
    if dir="$(pinned_from_home mise where "npm:$1@$2")"; then
        readlink -f "$dir" || :
    fi
}
