#!/usr/bin/env bash
# Tests for scripts/lib/pinned-install.sh and the two scripts built on it,
# scripts/install-axi-from-git.sh and scripts/pin-axi.sh.
#
#   bash scripts/test/pinned-install.test.sh
#
# Every test runs under a scratch HOME with its own XDG directories and its own
# mise data directory, so none of it reads or writes the real serp-axi,
# review-axi or ladder-cli installs, the real conf.d fragments, or the real git
# config (which carries the global hooksPath). The one thing taken from the real
# mise is node, linked in read-only so a test does not download it. The last
# check fails the run if the real installs changed or could not be read.
#
# PINNED_TEST_NODE names the node version the build tests use (default 26.5.1,
# the BUILD_NODE in mise.toml). When mise has no such node the build tests are
# reported as skipped, loudly, not passed.
#
# The install-ladder-cli task in mise.toml is not run here: it needs the network,
# uv, Python 3.14.8 and a Camoufox download of over 1 GB. What it shares with the other
# two scripts is exactly what these tests cover.
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo="$(cd "$here/../.." && pwd)"
lib="$repo/scripts/lib/pinned-install.sh"
node_version="${PINNED_TEST_NODE:-26.5.1}"

# Sourced once so the fingerprint below asks the same helpers that name the real
# paths, instead of deriving them again and drifting when an override changes.
. "$lib"

command -v mise > /dev/null || { echo "pinned-install.test: mise is not on PATH" >&2; exit 1; }
command -v flock > /dev/null || { echo "pinned-install.test: flock is not on PATH" >&2; exit 1; }

scratch="$(mktemp -d "${TMPDIR:-/tmp}/pinned-install-test.XXXXXX")"
[ -n "$scratch" ] && [ -d "$scratch" ] || { echo "pinned-install.test: mktemp failed" >&2; exit 1; }
trap 'rm -rf -- "$scratch"' EXIT

# The suite runs from the scratch directory, not from the caller's. mise reads
# `.config/mise/config.toml` in every ancestor of the working directory, whatever
# HOME is set to, so a caller whose directory sits under the real home had mise
# reading that home's untrusted config and failing three tests that pass anywhere
# else (test_the_suite_does_not_read_the_real_mise_config holds this).
real_home="$HOME"
cd "$scratch"

# The real node, found before any test replaces HOME. `mise where` only reads.
live_node=""
if live_node="$(mise where "node@$node_version" 2> /dev/null)" && [ -x "$live_node/bin/node" ]; then
    :
else
    live_node=""
fi

# ---- the real installs, fingerprinted before and after ---------------------

# fingerprint_path PATH: PATH's metadata and contents, for live_fingerprint. A
# path that does not exist is recorded as missing, because a fresh machine has
# none of these yet. An existing path that cannot be read makes the fingerprint
# fail: hashing nothing would let the final comparison pass without reading it.
fingerprint_path() {
    local path="$1"
    if [ ! -e "$path" ] && [ ! -L "$path" ]; then
        printf 'missing %s\n' "$path"
        return 0
    fi
    # tar reads every file and records symlink targets. The fixed mtime, owner
    # and order keep the archive stable, so a content change is what changes it.
    tar --absolute-names --sort=name --mtime='@0' --owner=0 --group=0 \
        --numeric-owner -cf - -- "$path"
}

live_fingerprint() {
    local data installs
    data="$(pinned_data_home)"
    installs="${MISE_DATA_DIR:-${XDG_DATA_HOME:-$HOME/.local/share}/mise}/installs"
    {
        fingerprint_path "$data" || exit 1
        fingerprint_path "$(pinned_conf_dir)" || exit 1
        fingerprint_path "$HOME/.local/bin/ladder-cli" || exit 1
        # A listing, not contents: these are whole toolchain installs, and this
        # check only needs to notice one appearing or disappearing.
        if [ -e "$installs" ]; then
            ls -1 -- "$installs" || exit 1
        else
            printf 'missing %s\n' "$installs"
        fi
    } | sha256sum
}
live_before="$(live_fingerprint)"

# ---- harness ---------------------------------------------------------------

passed=0
failed=0
skipped=0

fail() {
    echo "FAIL: $*"
    exit 1
}

eq() { # eq EXPECTED ACTUAL WHAT
    [ "$1" = "$2" ] || fail "$3: expected '$1', got '$2'"
}

contains() { # contains TEXT NEEDLE WHAT
    case "$1" in *"$2"*) ;; *) fail "$3: expected to find '$2' in: $1" ;; esac
}

# A fresh scratch environment for one test; sets T.
new_env() {
    T="$(mktemp -d "$scratch/t.XXXXXX")"
    mkdir -p "$T/home" "$T/mise-data/installs"
}

link_node() {
    [ -n "$live_node" ] || fail "no node $node_version to link"
    mkdir -p "$T/mise-data/installs/node"
    ln -s "$live_node" "$T/mise-data/installs/node/$node_version"
}

# MISE_DEBUG=1 is on for every call so that a failing test carries mise's own
# trace. test_install_axi_builds_pins_and_reuses_a_finished_build has failed 5
# times: once on a solo run whose output was not kept, and 4 times in one round
# of 4 suites started together (round 4 of 5). The 4 kept outputs all show
# `mise exec npm:fake-axi@LABEL` not finding the version `mise link` had just
# made. 76 later runs, 36 of them under 16 busy loops, all passed, and none of
# the 5 failures was traced, so the cause is unknown.
sandbox() {
    env -i \
        PATH="$PATH" \
        HOME="$T/home" \
        XDG_DATA_HOME="$T/xdg-data" \
        XDG_CONFIG_HOME="$T/xdg-config" \
        XDG_CACHE_HOME="$T/xdg-cache" \
        XDG_STATE_HOME="$T/xdg-state" \
        MISE_DATA_DIR="$T/mise-data" \
        MISE_DEBUG=1 \
        GIT_AUTHOR_NAME=test \
        GIT_AUTHOR_EMAIL=test@example.invalid \
        GIT_COMMITTER_NAME=test \
        GIT_COMMITTER_EMAIL=test@example.invalid \
        "$@"
}

# in_lib SNIPPET [ARG...]: runs SNIPPET in a strict shell that sourced the
# library, with ARG... as $1.. inside the snippet.
in_lib() {
    local snippet="$1"
    shift
    sandbox env PINNED_PROG=test bash -c 'set -euo pipefail; . "$1"; shift; snippet="$1"; shift; eval "$snippet"' _ "$lib" "$snippet" "$@"
}

# pin_value VAR: VAR's value from the pin file, sourced in the same sandbox and
# strict shell as the rest of the suite.
pin_value() {
    sandbox bash -c 'set -euo pipefail; . "$1"; printf "%s" "${!2}"' _ "$repo/scripts/serp-axi-pin.sh" "$1"
}

# make_two_commit_repo DIR CHANGE: commits what is already in DIR as commit one
# and sets REV1, runs CHANGE DIR to edit the tree, commits that as commit two and
# sets REV2. Both fixtures below share this scaffold.
make_two_commit_repo() {
    local r="$1" change="$2"
    sandbox git init -q -b main "$r"
    sandbox git -C "$r" add -A
    sandbox git -C "$r" commit -qm one
    REV1="$(sandbox git -C "$r" rev-parse HEAD)"
    "$change" "$r"
    sandbox git -C "$r" commit -qam two
    REV2="$(sandbox git -C "$r" rev-parse HEAD)"
}

change_remote_second_commit() {
    echo two > "$1/ladder-cli/x.txt"
}

# make_remote: a git repository at $T/remote with two commits; sets REV1, REV2.
make_remote() {
    local r="$T/remote"
    mkdir -p "$r/ladder-cli" "$r/other"
    echo one > "$r/ladder-cli/x.txt"
    echo y > "$r/other/y.txt"
    make_two_commit_repo "$r" change_remote_second_commit
}

run_test() {
    local name="$1" out status
    status=0
    out="$( ( "$name" ) 2>&1 )" || status=$?
    if [ "$status" -eq 0 ]; then
        passed=$((passed + 1))
        echo "ok - $name"
    elif [ "$status" -eq 77 ]; then
        # A test that cannot run returns 77. The counter is updated here, in the
        # parent: a test that updated it itself runs in the subshell above.
        skipped=$((skipped + 1))
        printf '%s\n' "${out:-skip - $name}"
    else
        failed=$((failed + 1))
        echo "not ok - $name"
        printf '    %s\n' "${out//$'\n'/$'\n    '}"
    fi
}

run_node_test() {
    if [ -z "$live_node" ]; then
        skipped=$((skipped + 1))
        echo "skip - $1 (mise has no node $node_version to link; set PINNED_TEST_NODE or run: mise install node@$node_version)"
    else
        run_test "$1"
    fi
}

# ---- the fingerprint and the harness itself --------------------------------

test_the_harness_counts_a_skip_separately() {
    t_skip_for_the_harness() { echo "skip - t_skip_for_the_harness"; return 77; }
    t_pass_for_the_harness() { :; }
    out="$( ( run_test t_skip_for_the_harness; printf 'counts %s %s %s\n' "$passed" "$failed" "$skipped" ) 2>&1 )"
    contains "$out" "skip - t_skip_for_the_harness" "the skip message is printed"
    contains "$out" "counts 0 0 1" "a skipped test was counted as passed"
    # Control: the same wrapper still counts a passing test as passed.
    out="$( ( run_test t_pass_for_the_harness; printf 'counts %s %s %s\n' "$passed" "$failed" "$skipped" ) 2>&1 )"
    contains "$out" "ok - t_pass_for_the_harness" "a passing test still prints ok"
    contains "$out" "counts 1 0 0" "the pass counter"
}

test_the_live_fingerprint_watches_the_configured_conf_dir() {
    new_env
    mkdir -p "$T/mc/conf.d" "$T/xdg-config/mise/conf.d"
    printf 'one\n' > "$T/mc/conf.d/tool.toml"
    fingerprint() {
        (
            HOME="$T/home" XDG_DATA_HOME="$T/xdg-data" \
                XDG_CONFIG_HOME="$T/xdg-config" MISE_DATA_DIR="$T/mise-data" \
                MISE_CONFIG_DIR="$T/mc" live_fingerprint
        )
    }
    before="$(fingerprint)"
    printf 'one changed\n' > "$T/mc/conf.d/tool.toml"
    after="$(fingerprint)"
    [ "$before" != "$after" ] || fail "a change in MISE_CONFIG_DIR's conf.d did not change the fingerprint"
}

test_the_fingerprint_reads_contents_and_refuses_an_unreadable_tree() {
    new_env
    tree="$T/tree"
    mkdir -p "$tree"
    printf 'aaaa\n' > "$tree/file"
    cp -p "$tree/file" "$T/before"
    before="$(fingerprint_path "$tree" | sha256sum)"
    printf 'bbbb\n' > "$tree/file"
    touch -r "$T/before" "$tree/file"
    eq "$(stat -c %Y "$T/before")" "$(stat -c %Y "$tree/file")" "control: the modification time was restored"
    after="$(fingerprint_path "$tree" | sha256sum)"
    [ "$before" != "$after" ] || fail "a same-size content change with the old mtime kept the same fingerprint"
    # A missing path is a normal state on a fresh machine, not a failure.
    missing="$(fingerprint_path "$T/absent")" || fail "a missing path failed the fingerprint"
    contains "$missing" "missing $T/absent" "a missing path is recorded, not an error"
    # An existing path that cannot be read must not hash as if it were empty.
    chmod 000 "$tree"
    if out="$(fingerprint_path "$tree" 2>&1 > /dev/null)"; then
        chmod 755 "$tree"
        fail "an unreadable tree produced a fingerprint"
    fi
    chmod 755 "$tree"
    [ -n "$out" ] || fail "an unreadable tree failed without saying why"
}

# ---- layout ----------------------------------------------------------------

test_data_home_honors_xdg_data_home() {
    new_env
    eq "$T/xdg-data/mise-en-system" "$(in_lib 'pinned_data_home')" "XDG_DATA_HOME"
}

test_data_home_falls_back_to_home() {
    new_env
    got="$(env -i PATH="$PATH" HOME="$T/home" bash -c 'set -euo pipefail; . "$1"; pinned_data_home' _ "$lib")"
    eq "$T/home/.local/share/mise-en-system" "$got" "fallback"
}

test_helpers_that_build_on_home_stop_when_it_is_unset() {
    new_env
    # Each helper is called the way its callers call it, `x="$(helper)"`, and the
    # nesting matters: pinned_axi_prefix calls pinned_axi_root calls
    # pinned_data_home, and a layer that only printed the inner error and went on
    # produced the path /axi/... and exit status 0.
    for call in 'pinned_data_home' 'pinned_conf_dir' 'pinned_axi_root serp-axi abc' 'pinned_axi_prefix serp-axi abc'; do
        if out="$(env -i PATH="$PATH" bash -c 'set -euo pipefail; . "$1"; x="$('"$call"')"; echo "reached [$x]"' _ "$lib" 2>&1)"; then
            fail "'$call' with HOME unset exited 0: $out"
        fi
        contains "$out" "HOME must be set" "message for '$call'"
        case "$out" in *reached*) fail "the caller kept going after '$call' failed: $out" ;; esac
    done
}

test_conf_dir_precedence() {
    new_env
    eq "$T/xdg-config/mise/conf.d" "$(in_lib 'pinned_conf_dir')" "XDG_CONFIG_HOME"
    eq "$T/override/conf.d" "$(sandbox env MISE_CONFIG_DIR="$T/override" bash -c 'set -euo pipefail; . "$1"; pinned_conf_dir' _ "$lib")" "MISE_CONFIG_DIR beats XDG_CONFIG_HOME"
    got="$(env -i PATH="$PATH" HOME="$T/home" bash -c 'set -euo pipefail; . "$1"; pinned_conf_dir' _ "$lib")"
    eq "$T/home/.config/mise/conf.d" "$got" "HOME fallback"
}

test_axi_root_and_prefix_are_one_layout() {
    new_env
    rev=0123456789abcdef0123456789abcdef01234567
    eq "$T/xdg-data/mise-en-system/axi/serp-axi/$rev" "$(in_lib 'pinned_axi_root serp-axi "$1"' "$rev")" "root"
    eq "$T/xdg-data/mise-en-system/axi/serp-axi/$rev/prefix" "$(in_lib 'pinned_axi_prefix serp-axi "$1"' "$rev")" "prefix"
}

test_check_rev_accepts_only_a_full_lowercase_sha() {
    new_env
    in_lib 'pinned_check_rev "$1"' 0123456789abcdef0123456789abcdef01234567 || fail "a 40 character SHA was refused"
    for bad in "" main v1.2.3 0123456 0123456789abcdef0123456789abcdef0123456 0123456789abcdef0123456789abcdef012345678 0123456789ABCDEF0123456789abcdef01234567 0123456789abcdef0123456789abcdef0123456g; do
        if out="$(in_lib 'pinned_check_rev "$1"' "$bad" 2>&1)"; then
            fail "accepted '$bad'"
        fi
        contains "$out" "test: REV must be" "message for '$bad'"
    done
}

test_check_build_node_accepts_only_an_exact_version() {
    new_env
    in_lib 'pinned_check_build_node "$1"' 26.5.1 || fail "an exact three-part version was refused"
    for bad in "" 26 26.5 26.5.1.2 v26.5.1 26.5.x; do
        if out="$(in_lib 'pinned_check_build_node "$1"' "$bad" 2>&1)"; then
            fail "accepted '$bad'"
        fi
        contains "$out" "test: BUILD_NODE must be" "message for '$bad'"
    done
}

test_build_key_runs_every_command_and_includes_the_recipe() {
    new_env
    got="$(in_lib 'pinned_build_key "$1" "printf %s Py" "printf %s uv"' 'uv sync --frozen --extra browsers; hatchling==1.27.0')"
    eq "Py; uv; uv sync --frozen --extra browsers; hatchling==1.27.0" "$got" "the joined key"
    other="$(in_lib 'pinned_build_key "$1" "printf %s Py" "printf %s uv"' 'uv sync --frozen; hatchling==1.27.0')"
    [ "$got" != "$other" ] || fail "a changed recipe kept the same key: $got"
    # A command that fails after printing must stop the key instead of being
    # masked by the next substitution. Without this, a broken `python --version`
    # would silently drop Python out of the key and the complete marker.
    if out="$(in_lib 'pinned_build_key "$1" "printf Py; exit 1" "printf %s uv"' recipe 2>&1)"; then
        fail "a failing first command still produced a key: $out"
    fi
    eq "" "$out" "no key is printed when a command fails"
}

# ---- the belief the library states about its caller ------------------------

test_sourcing_without_errexit_is_refused() {
    new_env
    if out="$(bash -c 'set -o pipefail; . "$1"; echo reached' _ "$lib" 2>&1)"; then
        fail "sourced without set -e: $out"
    fi
    contains "$out" "source it under 'set -e'" "message"
    case "$out" in *reached*) fail "the caller kept going" ;; esac
}

test_sourcing_without_pipefail_is_refused() {
    new_env
    if out="$(bash -c 'set -e; . "$1"; echo reached' _ "$lib" 2>&1)"; then
        fail "sourced without pipefail: $out"
    fi
    contains "$out" "source it under 'set -o pipefail'" "message"
    case "$out" in *reached*) fail "the caller kept going" ;; esac
}

# ---- lock ------------------------------------------------------------------

test_lock_is_held_until_the_shell_exits_even_across_exec() {
    new_env
    dir="$T/locks/nested"
    # The holder takes the lock, writes its own pid, then `exec`s into sleep: the
    # lock has to survive the exec, because install-axi-from-git.sh hands it to
    # pin-axi.sh. A pid does not change across exec, so the pid in the file is
    # the process that holds the lock. `$!` is not: in_lib runs in a forked
    # wrapper, and killing the wrapper orphans the sleep, which keeps the lock.
    in_lib 'pinned_lock "$1"; echo $$ > "$1/held"; exec sleep 30' "$dir" &
    wrapper=$!
    for _ in $(seq 1 100); do
        [ -s "$dir/held" ] && break
        sleep 0.1
    done
    [ -s "$dir/held" ] || { kill "$wrapper" 2> /dev/null || true; fail "the holder never took the lock"; }
    holder="$(cat "$dir/held")"
    if flock -n "$dir/lock" true; then
        kill "$holder" 2> /dev/null || true
        fail "the lock was free while its holder was alive"
    fi
    kill "$holder"
    wait "$wrapper" 2> /dev/null || true
    flock -n "$dir/lock" true || fail "the lock stayed held after its holder exited"
}

# ---- fetch and extract ------------------------------------------------------

test_fetch_takes_exactly_the_requested_commit_and_nothing_else() {
    new_env
    make_remote
    # REV2, not REV1: REV1 is the first commit, so its history is one commit with
    # or without --depth 1 and the test could not tell a shallow fetch from a full
    # one. REV2 has a parent that only a full-history fetch brings along.
    in_lib 'pinned_fetch "$1/bare" "file://$1/remote" "$2"' "$T" "$REV2" || fail "fetch failed"
    eq "$REV2" "$(git --git-dir="$T/bare" rev-parse FETCH_HEAD)" "FETCH_HEAD"
    eq 1 "$(git --git-dir="$T/bare" rev-list --count FETCH_HEAD)" "history depth"
    if git --git-dir="$T/bare" cat-file -e "$REV1" 2> /dev/null; then
        fail "the parent commit came along: the fetch was not shallow"
    fi
}

test_fetch_refuses_an_object_that_is_not_the_requested_rev() {
    new_env
    make_remote
    # git accepts an upper-case SHA and returns the lower-case object, so the
    # object that arrives differs from the string asked for.
    upper="$(printf '%s' "$REV1" | tr 'a-f' 'A-F')"
    [ "$upper" != "$REV1" ] || fail "fixture SHA has no letters to upper-case; the test cannot distinguish"
    if out="$(in_lib 'pinned_fetch "$1/bare" "file://$1/remote" "$2"' "$T" "$upper" 2>&1)"; then
        fail "accepted a rev that is not the commit fetched: $out"
    fi
    contains "$out" "test: fetched $REV1 from" "message"
    contains "$out" "expected $upper" "message"
}

test_fetch_fails_when_the_remote_lacks_the_rev() {
    new_env
    make_remote
    if out="$(in_lib 'pinned_fetch "$1/bare" "file://$1/remote" "$2"' "$T" 0000000000000000000000000000000000000000 2>&1)"; then
        fail "fetched a commit the remote does not have: $out"
    fi
}

test_extract_unpacks_the_whole_tree_or_only_named_paths() {
    new_env
    make_remote
    in_lib 'pinned_fetch "$1/bare" "file://$1/remote" "$2"' "$T" "$REV1" || fail "fetch failed"
    mkdir "$T/all" "$T/part"
    in_lib 'pinned_extract "$1/bare" "$2" "$1/all"' "$T" "$REV1" || fail "whole-tree extract failed"
    in_lib 'pinned_extract "$1/bare" "$2" "$1/part" ladder-cli' "$T" "$REV1" || fail "path extract failed"
    eq one "$(cat "$T/all/ladder-cli/x.txt")" "whole tree holds the requested commit, not the newer one"
    [ -f "$T/all/other/y.txt" ] || fail "whole-tree extract lost other/y.txt"
    eq one "$(cat "$T/part/ladder-cli/x.txt")" "named path"
    [ ! -e "$T/part/other" ] || fail "a path that was not named was extracted"
}

test_extract_never_runs_a_checkout_hook() {
    new_env
    make_remote
    in_lib 'pinned_fetch "$1/bare" "file://$1/remote" "$2"' "$T" "$REV1" || fail "fetch failed"
    mkdir -p "$T/bare/hooks" "$T/control" "$T/dest"
    printf '#!/bin/sh\ntouch "%s/hook-ran"\n' "$T" > "$T/bare/hooks/post-checkout"
    chmod +x "$T/bare/hooks/post-checkout"
    # Control: the hook does fire when something checks out, or the assertion
    # below would pass for any reason at all.
    sandbox git --git-dir="$T/bare" --work-tree="$T/control" checkout -q "$REV1" -- .
    [ -e "$T/hook-ran" ] || fail "control: the hook did not fire on a checkout, so this test proves nothing"
    rm "$T/hook-ran"
    in_lib 'pinned_extract "$1/bare" "$2" "$1/dest"' "$T" "$REV1" || fail "extract failed"
    [ ! -e "$T/hook-ran" ] || fail "extracting ran the post-checkout hook"
}

test_extract_fails_on_an_unknown_rev() {
    new_env
    make_remote
    in_lib 'pinned_fetch "$1/bare" "file://$1/remote" "$2"' "$T" "$REV1" || fail "fetch failed"
    mkdir "$T/dest"
    if out="$(in_lib 'pinned_extract "$1/bare" "$2" "$1/dest"' "$T" 0000000000000000000000000000000000000000 2>&1)"; then
        fail "extracted a commit the repository does not have: $out"
    fi
}

# ---- what mise reports ------------------------------------------------------

# link_tool NAME VERSION: a fake installed npm tool, linked into the scratch mise.
link_tool() {
    mkdir -p "$T/prefix-$2/bin"
    printf '#!/bin/sh\necho "%s help"\n' "$1" > "$T/prefix-$2/bin/$1"
    chmod +x "$T/prefix-$2/bin/$1"
    sandbox mise link "npm:$1@$2" "$T/prefix-$2" > /dev/null 2>&1
}

test_active_version_is_the_global_pin_not_the_callers_directory() {
    new_env
    [ -z "$live_node" ] || link_node
    link_tool foo 1.0.0-aaaaaaa
    link_tool foo 2.0.0-bbbbbbb
    sandbox mise use --path "$T/xdg-config/mise/conf.d/foo.toml" npm:foo@1.0.0-aaaaaaa > /dev/null 2>&1 || fail "could not pin the global version"
    mkdir "$T/proj"
    printf '[tools]\n"npm:foo" = "2.0.0-bbbbbbb"\n' > "$T/proj/.mise.toml"
    sandbox mise trust "$T/proj/.mise.toml" > /dev/null 2>&1
    # Control: asked from the project, mise answers with the project's pin.
    eq 2.0.0-bbbbbbb "$(cd "$T/proj" && sandbox mise tool --active npm:foo)" "control: mise from the project directory"
    eq 1.0.0-aaaaaaa "$(cd "$T/proj" && in_lib 'pinned_active_version foo')" "pinned_active_version"
}

test_active_version_prints_none_when_nothing_is_pinned() {
    new_env
    eq "[none]" "$(in_lib 'pinned_active_version nothing-here')" "an unpinned tool"
}

test_from_home_runs_the_command_from_home() {
    new_env
    eq "$(readlink -f "$T/home")" "$(in_lib 'pinned_from_home pwd -P')" "the command ran from HOME"
}

test_install_dir_resolves_the_linked_prefix() {
    new_env
    link_tool foo 1.0.0-aaaaaaa
    eq "$(readlink -f "$T/prefix-1.0.0-aaaaaaa")" "$(in_lib 'pinned_install_dir foo 1.0.0-aaaaaaa')" "install dir"
}

test_install_dir_prints_nothing_and_succeeds_when_not_installed() {
    new_env
    out="$(in_lib 'pinned_install_dir foo 9.9.9')" || fail "pinned_install_dir failed for a version mise does not have"
    eq "" "$out" "output for a missing install"
}

# fake_mise BODY: a mise on PATH for one call, so a failure mode real mise does
# not produce on demand can be exercised.
fake_mise() {
    mkdir -p "$T/fakebin"
    printf '#!/bin/sh\n%s\n' "$1" > "$T/fakebin/mise"
    chmod +x "$T/fakebin/mise"
}

test_install_dir_succeeds_when_readlink_cannot_resolve_the_path() {
    new_env
    ln -s "$T/loop" "$T/loop"
    fake_mise 'printf "%s\n" "$FAKE_WHERE"'
    # Control first: a path readlink can resolve is printed, so the empty result
    # below is about readlink failing, not about the helper never printing.
    got="$(sandbox env PATH="$T/fakebin:$PATH" FAKE_WHERE="$T" bash -c 'set -euo pipefail; . "$1"; pinned_install_dir foo 1.0.0' _ "$lib")" || fail "pinned_install_dir failed for a resolvable path"
    eq "$(readlink -f "$T")" "$got" "control: a resolvable path"
    out="$(sandbox env PATH="$T/fakebin:$PATH" FAKE_WHERE="$T/loop" bash -c 'set -euo pipefail; . "$1"; pinned_install_dir foo 1.0.0' _ "$lib" 2> /dev/null)" || fail "pinned_install_dir failed when readlink could not resolve its path"
    eq "" "$out" "output for an unresolvable path"
}

test_install_dir_reports_mise_error_but_still_succeeds() {
    new_env
    fake_mise 'printf "%s\n" "$FAKE_WHERE"'
    # Control: a successful lookup still prints a path.
    got="$(sandbox env PATH="$T/fakebin:$PATH" FAKE_WHERE="$T" bash -c 'set -euo pipefail; . "$1"; pinned_install_dir foo 1.0.0' _ "$lib")" || fail "pinned_install_dir failed for a successful lookup"
    eq "$(readlink -f "$T")" "$got" "control: a successful lookup"
    fake_mise 'echo "fake mise: the config could not be read" >&2; exit 1'
    err="$(sandbox env PATH="$T/fakebin:$PATH" bash -c 'set -euo pipefail; . "$1"; pinned_install_dir foo 1.0.0' _ "$lib" 2>&1 > /dev/null)" || fail "pinned_install_dir failed when mise failed"
    contains "$err" "fake mise: the config could not be read" "mise's own error reaches the caller"
}

test_the_complete_marker_is_written_by_one_helper() {
    new_env
    root="$T/build"
    mkdir -p "$root"
    key="Python 3.14.8; uv 0.12.23"
    in_lib 'pinned_write_complete "$1" "$2"' "$root" "$key" || fail "writing the marker failed"
    eq "$key" "$(cat "$root/complete")" "the marker holds the key"
    in_lib 'pinned_complete_matches "$1" "$2"' "$root" "$key" || fail "the written marker did not match"
}

test_complete_marker_is_a_miss_only_when_absent_or_different() {
    new_env
    root="$T/build"
    key="Python 3.14.8; uv 0.12.23; uv sync --frozen --extra browsers; hatchling==1.27.0"
    mkdir -p "$root"
    printf '%s\n' "$key" > "$root/complete"
    in_lib 'pinned_complete_matches "$1" "$2"' "$root" "$key" || fail "a matching marker was refused"
    if in_lib 'pinned_complete_matches "$1" "$2"' "$root" "$key different"; then
        fail "a different key matched"
    fi
    rm "$root/complete"
    if in_lib 'pinned_complete_matches "$1" "$2"' "$root" "$key"; then
        fail "a missing marker matched"
    fi
    # An unreadable marker is not a missing one: a caller that runs `rm -rf`
    # over it deletes the directory the live symlink points into.
    printf '%s\n' "$key" > "$root/complete"
    chmod 000 "$root/complete"
    if out="$(in_lib 'pinned_complete_matches "$1" "$2"' "$root" "$key" 2>&1)"; then
        chmod 644 "$root/complete"
        fail "an unreadable marker was treated as a miss: $out"
    fi
    contains "$out" "cannot read $root/complete" "message about the unreadable marker"
    chmod 644 "$root/complete"
    [ -d "$root" ] || fail "the check deleted the build"
}

# ---- the scripts, end to end, on a fixture package --------------------------

# make_package_remote: $T/pkgremote holds package fake-axi 1.2.3 at REV1 and the
# same package with a one-line change at REV2. Zero dependencies, so `npm ci`
# runs offline.
change_package_second_commit() {
    printf '#!/usr/bin/env node\nconsole.log("fake-axi help v2");\n' > "$1/bin.js"
}

make_package_remote() {
    local r="$T/pkgremote"
    mkdir -p "$r"
    cat > "$r/package.json" << 'EOF'
{"name":"fake-axi","version":"1.2.3","bin":{"fake-axi":"bin.js"},"scripts":{"build":"node build.js"}}
EOF
    printf '#!/usr/bin/env node\nconsole.log("fake-axi help");\n' > "$r/bin.js"
    printf 'require("fs").writeFileSync("built.txt", "built\\n");\n' > "$r/build.js"
    (cd "$r" && sandbox mise exec "node@$node_version" -- npm install --package-lock-only --ignore-scripts --offline > /dev/null 2>&1)
    make_two_commit_repo "$r" change_package_second_commit
}

test_install_axi_builds_pins_and_reuses_a_finished_build() {
    new_env
    link_node
    make_package_remote
    data="$T/xdg-data/mise-en-system/axi/fake-axi"
    label="1.2.3-${REV1:0:7}"

    out="$(sandbox bash "$repo/scripts/install-axi-from-git.sh" fake-axi "file://$T/pkgremote" "$REV1" "$node_version" 2>&1)" || fail "first install failed: $out"
    contains "$out" "pin-axi: mise reports npm:fake-axi $label active" "pin-axi's report"
    for part in source prefix complete; do
        [ -e "$data/$REV1/$part" ] || fail "missing $data/$REV1/$part"
    done
    eq "$node_version" "$(cat "$data/$REV1/complete")" "complete marker"
    [ -e "$data/$REV1/source/built.txt" ] || fail "the build script did not run"
    contains "$(cat "$T/xdg-config/mise/conf.d/fake-axi.toml")" "$label" "the conf.d fragment"
    eq "fake-axi help" "$(cd "$T/home" && sandbox mise exec "npm:fake-axi@$label" -- fake-axi --help)" "the installed tool runs"
    # The coupling install-ladder-cli relies on: the install dir mise reports for
    # the active label is the prefix the layout helper names.
    eq "$(readlink -f "$(in_lib 'pinned_axi_prefix fake-axi "$1"' "$REV1")")" "$(in_lib 'pinned_install_dir fake-axi "$1"' "$label")" "install dir is the layout's prefix"

    # A finished build is reused without touching the remote: point the second
    # run at a URL that does not exist.
    stamp="$(stat -c %Y "$data/$REV1/complete")"
    out="$(sandbox bash "$repo/scripts/install-axi-from-git.sh" fake-axi "file://$T/no-such-remote" "$REV1" "$node_version" 2>&1)" || fail "reusing a finished build failed: $out"
    eq "$stamp" "$(stat -c %Y "$data/$REV1/complete")" "the complete marker was rewritten"

    # A new commit gets its own directory and leaves the old one alone.
    out="$(sandbox bash "$repo/scripts/install-axi-from-git.sh" fake-axi "file://$T/pkgremote" "$REV2" "$node_version" 2>&1)" || fail "bump failed: $out"
    [ -e "$data/$REV1/source/built.txt" ] || fail "the bump damaged the older revision"
    [ -e "$data/$REV2/complete" ] || fail "the newer revision was not built"
    contains "$(cat "$T/xdg-config/mise/conf.d/fake-axi.toml")" "1.2.3-${REV2:0:7}" "the pin moved to the new label"
    eq "fake-axi help v2" "$(cd "$T/home" && sandbox mise exec "npm:fake-axi@1.2.3-${REV2:0:7}" -- fake-axi --help)" "the new build runs"
    eq "fake-axi help" "$(cd "$T/home" && sandbox mise exec "npm:fake-axi@$label" -- fake-axi --help)" "the old label still runs the old build"
}

test_install_axi_build_only_builds_and_records_the_version_but_pins_nothing() {
    new_env
    link_node
    make_package_remote
    data="$T/xdg-data/mise-en-system/axi/fake-axi"
    label="1.2.3-${REV1:0:7}"

    out="$(sandbox bash "$repo/scripts/install-axi-from-git.sh" --build-only fake-axi "file://$T/pkgremote" "$REV1" "$node_version" 2>&1)" || fail "build-only install failed: $out"
    # The positive case first: the build happened, was smoke-tested, and recorded
    # its label. Only then is "nothing was pinned" worth asserting.
    [ -e "$data/$REV1/complete" ] || fail "build-only did not build"
    eq "$label" "$(in_lib 'pinned_axi_version fake-axi "$1"' "$REV1")" "the recorded version"
    eq "fake-axi help" "$(cd "$T/home" && sandbox mise exec "npm:fake-axi@$label" -- fake-axi --help)" "the linked build runs"
    [ ! -e "$T/xdg-config/mise/conf.d/fake-axi.toml" ] || fail "build-only wrote a pin: $(cat "$T/xdg-config/mise/conf.d/fake-axi.toml")"
    case "$out" in *pin-axi:*) fail "build-only ran pin-axi: $out" ;; esac

    # Pinning the recorded label afterwards is what the caller does.
    out="$(sandbox bash "$repo/scripts/pin-axi.sh" fake-axi "$(in_lib 'pinned_axi_version fake-axi "$1"' "$REV1")" 2>&1)" || fail "pinning the recorded version failed: $out"
    contains "$out" "npm:fake-axi $label active" "pin-axi's report"
}

test_install_axi_records_the_version_of_a_build_made_before_it_did() {
    new_env
    link_node
    make_package_remote
    data="$T/xdg-data/mise-en-system/axi/fake-axi"
    label="1.2.3-${REV1:0:7}"
    sandbox bash "$repo/scripts/install-axi-from-git.sh" --build-only fake-axi "file://$T/pkgremote" "$REV1" "$node_version" > /dev/null 2>&1 || fail "first build failed"
    rm "$data/$REV1/version"
    # A finished build from before the file existed is reused offline and gets
    # its version written, or the caller could never pin it.
    out="$(sandbox bash "$repo/scripts/install-axi-from-git.sh" --build-only fake-axi "file://$T/no-such-remote" "$REV1" "$node_version" 2>&1)" || fail "reusing the build failed: $out"
    eq "$label" "$(in_lib 'pinned_axi_version fake-axi "$1"' "$REV1")" "the version written on reuse"
}

# make_finished_build NAME REV NODE: the directory a successful BUILD_NODE build
# leaves behind, without running one, for tests about rebuilding over it.
make_finished_build() {
    local root="$T/xdg-data/mise-en-system/axi/$1/$2"
    mkdir -p "$root/source" "$root/prefix/bin"
    printf '{"name":"%s","version":"1.2.3"}\n' "$1" > "$root/source/package.json"
    printf '#!/bin/sh\necho "%s help"\n' "$1" > "$root/prefix/bin/$1"
    chmod +x "$root/prefix/bin/$1"
    printf '%s\n' "$3" > "$root/complete"
    printf '%s\n' "1.2.3-${2:0:7}" > "$root/version"
    printf '%s\n' "$root"
}

test_install_axi_keeps_the_previous_build_when_a_rebuild_fails() {
    new_env
    # A label's prerelease part cannot start with a digit run like 0123456
    # (semver rejects the leading zero), so use a SHA whose first seven are not
    # all digits.
    rev=abcdef0123456789abcdef0123456789abcdef01
    data="$T/xdg-data/mise-en-system/axi/fake-axi"
    make_finished_build fake-axi "$rev" 26.5.1 > /dev/null
    label="1.2.3-${rev:0:7}"
    sandbox mise link --force "npm:fake-axi@$label" "$data/$rev/prefix" > /dev/null 2>&1 || fail "could not link the previous build"
    # A changed BUILD_NODE makes the marker stale, so this run rebuilds. The
    # remote does not exist, so the fetch fails before anything is built.
    if out="$(sandbox bash "$repo/scripts/install-axi-from-git.sh" fake-axi "file://$T/no-such-remote" "$rev" 26.6.0 2>&1)"; then
        fail "a rebuild that could not fetch was reported as success: $out"
    fi
    eq 26.5.1 "$(cat "$data/$rev/complete")" "the previous complete marker"
    [ -x "$data/$rev/prefix/bin/fake-axi" ] || fail "the failed rebuild deleted the previous prefix"
    eq "$(readlink -f "$data/$rev/prefix")" "$(readlink -f "$(sandbox mise where "npm:fake-axi@$label")")" "the label still reaches the previous build"
}

test_install_axi_keeps_the_previous_build_when_the_marker_is_unreadable() {
    new_env
    rev=abcdef0123456789abcdef0123456789abcdef01
    data="$T/xdg-data/mise-en-system/axi/fake-axi"
    make_finished_build fake-axi "$rev" 26.5.1 > /dev/null
    chmod 000 "$data/$rev/complete"
    if out="$(sandbox bash "$repo/scripts/install-axi-from-git.sh" fake-axi "file://$T/no-such-remote" "$rev" 26.5.1 2>&1)"; then
        fail "a build with an unreadable marker was accepted: $out"
    fi
    contains "$out" "cannot read $data/$rev/complete" "message about the unreadable marker"
    [ -x "$data/$rev/prefix/bin/fake-axi" ] || fail "the unreadable marker caused the previous prefix to be deleted"
    chmod 644 "$data/$rev/complete"
    eq 26.5.1 "$(cat "$data/$rev/complete")" "the marker was not rewritten"
}

test_install_axi_rebuilds_when_a_matching_marker_lost_its_source() {
    new_env
    link_node
    make_package_remote
    data="$T/xdg-data/mise-en-system/axi/fake-axi"
    sandbox bash "$repo/scripts/install-axi-from-git.sh" --build-only fake-axi "file://$T/pkgremote" "$REV1" "$node_version" > /dev/null 2>&1 || fail "first build failed"
    rm -rf "$data/$REV1/source"
    out="$(sandbox bash "$repo/scripts/install-axi-from-git.sh" --build-only fake-axi "file://$T/pkgremote" "$REV1" "$node_version" 2>&1)" || fail "a matching marker without its source was reused instead of rebuilt: $out"
    [ -f "$data/$REV1/source/package.json" ] || fail "the source the marker names was not restored"
    [ -e "$data/$REV1/source/built.txt" ] || fail "the rebuilt source did not run the build"
}

test_install_axi_refuses_to_repoint_a_live_label_it_cannot_look_up() {
    new_env
    link_node
    make_package_remote
    data="$T/xdg-data/mise-en-system/axi/fake-axi"
    label="1.2.3-${REV1:0:7}"
    sandbox bash "$repo/scripts/install-axi-from-git.sh" --build-only fake-axi "file://$T/pkgremote" "$REV1" "$node_version" > /dev/null 2>&1 || fail "first build failed"
    other="$T/other-prefix"
    mkdir -p "$other/bin"
    sandbox mise link --force "npm:fake-axi@$label" "$other" > /dev/null 2>&1 || fail "could not point the label at another build"
    # Control: an unreadable target makes mise unable to resolve the label, but
    # the link still exists and a non-force link refuses to replace it.
    chmod 000 "$other"
    if sandbox mise where "npm:fake-axi@$label" > /dev/null 2>&1; then
        chmod 755 "$other"
        fail "control: mise still resolved an unreadable target"
    fi
    if out="$(sandbox bash "$repo/scripts/install-axi-from-git.sh" --build-only fake-axi "file://$T/pkgremote" "$REV1" "$node_version" 2>&1)"; then
        chmod 755 "$other"
        fail "repointed a live label whose target it could not look up: $out"
    fi
    chmod 755 "$other"
    eq "$(readlink -f "$other")" "$(readlink -f "$(sandbox mise where "npm:fake-axi@$label")")" "the label still reaches the other build"
}

# add_second_run_fails_commit: a third commit whose bin works once and then fails
# (it leaves a marker beside itself), so the build's own `--help` passes and the
# run mise makes afterwards does not.
add_second_run_fails_commit() {
    local r="$T/pkgremote"
    cat > "$r/bin.js" << 'EOF'
#!/usr/bin/env node
const fs = require("fs");
const path = require("path");
const marker = path.join(__dirname, "ran-once");
if (fs.existsSync(marker)) {
  console.error("fake-axi: second run fails");
  process.exit(1);
}
fs.writeFileSync(marker, "x\n");
console.log("fake-axi help v3");
EOF
    sandbox git -C "$r" commit -qam three
    REV3="$(sandbox git -C "$r" rev-parse HEAD)"
}

test_install_axi_records_no_version_for_a_build_that_fails_its_smoke_test() {
    new_env
    link_node
    make_package_remote
    add_second_run_fails_commit
    data="$T/xdg-data/mise-en-system/axi/fake-axi"
    if out="$(sandbox bash "$repo/scripts/install-axi-from-git.sh" --build-only fake-axi "file://$T/pkgremote" "$REV3" "$node_version" 2>&1)"; then
        fail "a build whose tool fails the second run was accepted: $out"
    fi
    # The positive case first: the build finished and its own smoke test passed
    # (it left the marker), and the failure is the later run mise made. Only then
    # is "no version was recorded" worth asserting.
    contains "$out" "fake-axi: second run fails" "the failing run is the one through mise"
    [ -e "$data/$REV3/complete" ] || fail "the build did not finish, so the smoke test under test never ran"
    [ -e "$data/$REV3/source/ran-once" ] || fail "the build's own smoke test did not run the tool"
    [ ! -e "$data/$REV3/version" ] || fail "a version was recorded for a build that failed its smoke test: $(cat "$data/$REV3/version")"
    if in_lib 'pinned_axi_version fake-axi "$1"' "$REV3" > /dev/null 2>&1; then
        fail "pinned_axi_version returned a label for a build that failed its smoke test"
    fi
}

test_install_axi_rejects_an_unknown_option() {
    new_env
    rev=0123456789abcdef0123456789abcdef01234567
    status=0
    out="$(sandbox bash "$repo/scripts/install-axi-from-git.sh" --pin-it fake-axi file:///x "$rev" 26.5.1 2>&1)" || status=$?
    eq 2 "$status" "exit status for an unknown option and five arguments"
    contains "$out" "usage: install-axi-from-git.sh [--build-only]" "usage line"
    [ ! -e "$T/xdg-data" ] || fail "a rejected run created $T/xdg-data"
    # Exactly four arguments, the first an option: the argument count passes, so
    # only the leading-dash check stands between this and a build named "--pin-it"
    # (a name the NAME check would accept, being lowercase letters and hyphens).
    # The five-argument case above is rejected by the count alone and cannot tell.
    for args in "--pin-it file:///x $rev 26.5.1" "--build-only --pin-it file:///x $rev 26.5.1"; do
        status=0
        # shellcheck disable=SC2086
        out="$(sandbox bash "$repo/scripts/install-axi-from-git.sh" $args 2>&1)" || status=$?
        eq 2 "$status" "exit status for: $args"
        contains "$out" "usage: install-axi-from-git.sh [--build-only]" "usage line for: $args"
        [ ! -e "$T/xdg-data" ] || fail "a rejected run created $T/xdg-data for: $args"
    done
}

test_install_axi_stops_before_building_the_wrong_package() {
    new_env
    link_node
    make_package_remote
    if out="$(sandbox bash "$repo/scripts/install-axi-from-git.sh" other-name "file://$T/pkgremote" "$REV1" "$node_version" 2>&1)"; then
        fail "built a package named fake-axi as other-name: $out"
    fi
    contains "$out" "install-axi-from-git: package.json at $REV1 is named 'fake-axi', expected 'other-name'" "message"
    [ ! -e "$T/xdg-data/mise-en-system/axi/other-name/$REV1/complete" ] || fail "a failed install left a complete marker"
    [ ! -e "$T/xdg-config/mise/conf.d/other-name.toml" ] || fail "a failed install wrote a pin"
    [ ! -e "$T/xdg-data/mise-en-system/axi/other-name/$REV1/source/built.txt" ] || fail "the build ran before the name check"
}

test_install_axi_rejects_bad_arguments_before_doing_anything() {
    new_env
    rev=0123456789abcdef0123456789abcdef01234567
    sandbox bash "$repo/scripts/install-axi-from-git.sh" > /dev/null 2>&1 && fail "no arguments were accepted"
    status=0
    sandbox bash "$repo/scripts/install-axi-from-git.sh" > /dev/null 2>&1 || status=$?
    eq 2 "$status" "exit status for a wrong argument count"
    for case in "Bad-Name file:///x $rev 26.5.1|NAME must be" "ok-name file:///x $rev v26|BUILD_NODE must be" "ok-name file:///x $rev 26|BUILD_NODE must be" "ok-name file:///x $rev 26.5|BUILD_NODE must be" "ok-name file:///x $rev 26.5.1.2|BUILD_NODE must be" "ok-name file:///x abc123 26.5.1|REV must be"; do
        args="${case%%|*}"
        want="${case#*|}"
        # shellcheck disable=SC2086
        if out="$(sandbox bash "$repo/scripts/install-axi-from-git.sh" $args 2>&1)"; then
            fail "accepted: $args"
        fi
        contains "$out" "install-axi-from-git: $want" "message for: $args"
    done
    [ ! -e "$T/xdg-data" ] || fail "a rejected run created $T/xdg-data"
}

test_install_axi_stops_when_home_is_unset() {
    new_env
    rev=0123456789abcdef0123456789abcdef01234567
    # No HOME and no XDG_DATA_HOME: the script has nowhere to build, and has to say
    # so and stop. This does not pin the helper fix by itself: with HOME unset,
    # `set -u` and `cd "$HOME"` would stop the script a few lines later even if a
    # helper swallowed the error. The helper test above is what pins that.
    if out="$(env -i PATH="$PATH" bash "$repo/scripts/install-axi-from-git.sh" ok-name file:///x "$rev" 26.5.1 2>&1)"; then
        fail "ran without HOME: $out"
    fi
    contains "$out" "HOME must be set" "message"
}

test_pin_axi_rejects_a_name_that_is_a_path() {
    new_env
    if out="$(sandbox bash "$repo/scripts/pin-axi.sh" ../escape 1.0.0 2>&1)"; then
        fail "accepted a path as NAME: $out"
    fi
    contains "$out" "pin-axi: NAME must be lowercase letters, digits and hyphens" "message"
    [ ! -e "$T/xdg-config" ] || fail "a rejected run wrote under $T/xdg-config"
}

test_pin_axi_rejects_a_name_that_starts_with_a_hyphen() {
    new_env
    for name in --pin-it -x; do
        if out="$(sandbox bash "$repo/scripts/pin-axi.sh" "$name" 1.0.0 2>&1)"; then
            fail "accepted '$name' as NAME: $out"
        fi
        contains "$out" "pin-axi: NAME must not start with a hyphen" "message for '$name'"
    done
}

# ---- builds that sit beside each other --------------------------------------

test_a_build_dir_is_one_commit_and_one_build_key() {
    new_env
    rev=0123456789abcdef0123456789abcdef01234567
    base="$T/base"
    a="$(in_lib 'pinned_generation_dir "$1" "$2" "$3"' "$base" "$rev" "Python 3.14.8; uv 0.12.23")"
    again="$(in_lib 'pinned_generation_dir "$1" "$2" "$3"' "$base" "$rev" "Python 3.14.8; uv 0.12.23")"
    other="$(in_lib 'pinned_generation_dir "$1" "$2" "$3"' "$base" "$rev" "Python 3.14.9; uv 0.12.23")"
    eq "$a" "$again" "the same commit and key must name the same directory"
    [ "$a" != "$other" ] || fail "a different Python must name a different directory, both were $a"
    case "${a#"$base/$rev-"}" in
        *[!0-9a-f]* | '') fail "the suffix is not hex: $a" ;;
    esac
    eq 12 "$(( ${#a} - ${#base} - 1 - 40 - 1 ))" "the suffix is 12 characters"
    # A key is data: a newline or a quote in it must not reach the path.
    odd="$(in_lib 'pinned_generation_dir "$1" "$2" "$3"' "$base" "$rev" $'a\nb; "c"')"
    case "$odd" in *$'\n'* | *\"*) fail "the key leaked into the path: $odd" ;; esac
}

test_pruning_removes_only_the_other_builds_of_one_commit() {
    new_env
    rev=0123456789abcdef0123456789abcdef01234567
    other=89abcdef0123456789abcdef0123456789abcdef
    base="$T/base"
    keep="$base/$rev-bbbbbbbbbbbb"
    mkdir -p "$base/$rev" "$base/$rev-aaaaaaaaaaaa" "$keep" "$base/$other" "$base/$other-cccccccccccc" \
        "$base/$rev-hand-built" "$base/$rev-AAAAAAAAAAAA" "$base/$rev-aaaaaaaaaaa" "$base/$rev-aaaaaaaaaaaaa"
    echo x > "$base/lock"
    echo y > "$base/$rev-aaaaaaaaaaaa/marker"
    # A link named like a build is not a build: it is left alone, and so is its target.
    mkdir -p "$base/linked-target"
    echo z > "$base/linked-target/marker"
    ln -s "$base/linked-target" "$base/$rev-dddddddddddd"
    out="$(in_lib 'pinned_prune_builds "$1" "$2" "$3"' "$base" "$rev" "$keep")" || fail "pruning failed: $out"
    # Two builds are superseded: the directory a build used before its name
    # carried a key, and the one built under another key.
    eq 2 "$(printf '%s\n' "$out" | wc -l)" "the number of directories reported removed: $out"
    # Whole lines: "$base/$rev" is also the start of the other path, so a substring
    # check would pass with only the second one reported.
    for reported in "$base/$rev" "$base/$rev-aaaaaaaaaaaa"; do
        case $'\n'"$out"$'\n' in
            *$'\n'"$reported"$'\n'*) ;;
            *) fail "$reported was not reported as removed: $out" ;;
        esac
    done
    [ ! -e "$base/$rev" ] || fail "the pre-key directory survived"
    [ ! -e "$base/$rev-aaaaaaaaaaaa" ] || fail "the other-key build survived"
    for kept in "$keep" "$base/$other" "$base/$other-cccccccccccc" "$base/$rev-hand-built" "$base/$rev-AAAAAAAAAAAA" "$base/$rev-aaaaaaaaaaa" "$base/$rev-aaaaaaaaaaaaa" "$base/lock" "$base/$rev-dddddddddddd" "$base/linked-target/marker"; do
        [ -e "$kept" ] || fail "pruning removed $kept"
    done
}

test_pruning_with_nothing_to_remove_prints_nothing_and_succeeds() {
    new_env
    rev=0123456789abcdef0123456789abcdef01234567
    mkdir -p "$T/base/$rev-bbbbbbbbbbbb"
    out="$(in_lib 'pinned_prune_builds "$1" "$2" "$3"' "$T/base" "$rev" "$T/base/$rev-bbbbbbbbbbbb")" || fail "pruning failed: $out"
    eq "" "$out" "nothing was removed, so nothing is reported"
    [ -d "$T/base/$rev-bbbbbbbbbbbb" ] || fail "the build to keep is gone"
}

test_the_recorded_version_is_what_the_build_wrote() {
    new_env
    rev=0123456789abcdef0123456789abcdef01234567
    root="$(in_lib 'pinned_axi_root fake-axi "$1"' "$rev")"
    if out="$(in_lib 'pinned_axi_version fake-axi "$1"' "$rev" 2>&1)"; then
        fail "a version was returned for a build that recorded none: $out"
    fi
    contains "$out" "no recorded version for fake-axi at $rev" "message"
    mkdir -p "$root"
    printf '1.2.3-0123456\n' > "$root/version"
    eq "1.2.3-0123456" "$(in_lib 'pinned_axi_version fake-axi "$1"' "$rev")" "the recorded version"
    chmod 000 "$root/version"
    if out="$(in_lib 'pinned_axi_version fake-axi "$1"' "$rev" 2>&1)"; then
        fail "an unreadable version file was reported as no version: $out"
    fi
    contains "$out" "cannot read the recorded version for fake-axi at $rev" "message about the unreadable version file"
    chmod 644 "$root/version"
}

test_the_serp_axi_pin_is_declared_once() {
    # The parent (install-serper-axi) and the child (install-ladder-cli) must be one
    # commit. Held by one declaration, not by two copies and a comparison.
    new_env
    pin="$repo/scripts/serp-axi-pin.sh"
    [ -f "$pin" ] || fail "no $pin"
    rev="$(pin_value SERP_AXI_REV)"
    node="$(pin_value SERP_AXI_BUILD_NODE)"
    in_lib 'pinned_check_rev "$1"' "$rev" || fail "the pinned SHA '$rev' is not a full commit SHA"
    in_lib 'pinned_check_build_node "$1"' "$node" || fail "SERP_AXI_BUILD_NODE '$node' is not an exact version (three numeric parts)"
    toml="$(< "$repo/mise.toml")"
    case "$toml" in
        *"$rev"*) fail "mise.toml holds a literal copy of the serp-axi SHA $rev; it has to come from scripts/serp-axi-pin.sh" ;;
    esac
    for task in install-serper-axi install-ladder-cli; do
        block="$(task_block "$task")"
        # The sourcing line itself: the task's comments also name the file.
        case "$block" in
            *$'\n. "$MISE_PROJECT_ROOT/scripts/serp-axi-pin.sh"\n'*) ;;
            *) fail "the $task task does not source scripts/serp-axi-pin.sh" ;;
        esac
        # Sourcing then overwriting SERP_AXI_REV would pass the two checks above
        # while the parent and child pin different commits.
        while IFS= read -r line; do
            case "$line" in
                '#'*|[[:space:]]*'#'*) continue ;;
            esac
            if [[ "$line" =~ (^|[^[:alnum:]_])SERP_AXI_REV= ]]; then
                fail "the $task task assigns SERP_AXI_REV itself: $line"
            fi
        done <<< "$block"
    done
}

test_xvfb_has_an_install_task_like_chromium() {
    new_env
    toml="$(< "$repo/mise.toml")"
    case "$toml" in
        *$'\n[tasks.install-xvfb]\n'*) ;;
        *) fail "mise.toml has no install-xvfb task" ;;
    esac
    block="$(task_block install-xvfb)"
    contains "$block" "xorg-server-xvfb" "the Arch package that owns /usr/bin/Xvfb"
}

# task_block NAME: one task's text, to its next task header. Not the next line
# that starts with "[": a shell test at the start of a line inside the body
# would end it early.
task_block() {
    local toml block
    toml="$(< "$repo/mise.toml")"
    block="${toml#*"[tasks.$1]"}"
    printf '%s\n' "${block%%$'\n[tasks.'*}"
}

# ladder_task_block: the install-ladder-cli task's text, to its next task header.
ladder_task_block() {
    task_block install-ladder-cli
}

# ladder_task_python: the check script embedded in that task.
ladder_task_python() {
    awk '
        /^\[tasks\.install-ladder-cli\]/ { task = 1 }
        task && /<<.PY.[[:space:]]*$/ { inside = 1; next }
        inside && /^PY$/ { exit }
        inside { print }
    ' "$repo/mise.toml"
}

test_the_child_is_copied_from_the_parent_build_instead_of_fetched_again() {
    new_env
    block="$(ladder_task_block)"
    [ -n "$block" ] || fail "no install-ladder-cli task in mise.toml"
    # Positive control: the copy is what builds the child.
    case "$block" in
        *'cp -a "$PARENT_SOURCE/ladder-cli" "$ROOT/source/ladder-cli"'*) ;;
        *) fail "install-ladder-cli does not copy ladder-cli out of the parent build" ;;
    esac
    # Once that copy is there, the second fetch of the same commit and its
    # second URL are gone.
    for gone in 'pinned_fetch "$ROOT/git"' 'pinned_extract "$ROOT/git"' 'SERP_AXI_CHILD_URL'; do
        case "$block" in
            *"$gone"*) fail "install-ladder-cli still has: $gone" ;;
        esac
    done
    pin="$repo/scripts/serp-axi-pin.sh"
    case "$(< "$pin")" in
        *'SERP_AXI_CHILD_URL'*) fail "serp-axi-pin.sh still declares a second repository URL" ;;
    esac
}

test_the_ladder_task_is_hidden_and_points_at_one_description() {
    new_env
    block="$(ladder_task_block)"
    [ -n "$block" ] || fail "no install-ladder-cli task in mise.toml"
    # Visible tasks run on every bootstrap, and this one may download a browser.
    case "$block" in
        *$'\nhide = true\n'*) ;;
        *) fail "install-ladder-cli is visible, so a bootstrap would run it unattended" ;;
    esac
    desc="$(printf '%s\n' "$block" | sed -n 's/^description = "\(.*\)"$/\1/p')"
    [ -n "$desc" ] || fail "install-ladder-cli has no description"
    contains "$desc" "README.md" "the task description points at the one place with the rules"
    case "$desc" in
        *"Build once per commit and Python version"*) fail "the task description states the cache key itself and has drifted from the code" ;;
    esac
}

test_the_ladder_task_lets_camoufox_choose_the_browser_build() {
    new_env
    python_bin="$(command -v python3 || command -v python)"
    [ -n "$python_bin" ] || fail "no python to run the task's check"
    ladder_task_python > "$T/check.py"
    [ -s "$T/check.py" ] || fail "could not extract the check script from mise.toml"
    cat > "$T/child" <<'EOF'
#!/bin/sh
printf '%s\n' '{"ready": true, "protocol": 7}'
EOF
    chmod +x "$T/child"
    mkdir -p "$T/fake-fetch/camoufox"
    : > "$T/fake-fetch/camoufox/__init__.py"
    cat > "$T/fake-fetch/camoufox/exceptions.py" <<'EOF'
class CamoufoxNotInstalled(Exception):
    pass


class UnsupportedVersion(Exception):
    pass
EOF
    cat > "$T/fake-fetch/camoufox/pkgman.py" <<'EOF'
import os

from .exceptions import CamoufoxNotInstalled


def camoufox_path(download_if_missing=False):
    log = os.environ["CAMOUFOX_FETCH_LOG"]
    if not os.path.exists(log) or os.path.getsize(log) == 0:
        raise CamoufoxNotInstalled("not installed")
    return "/nonexistent"


def launch_path(path):
    return "/bin/true"
EOF
    cat > "$T/fake-fetch/camoufox/sync_api.py" <<'EOF'
class _Page:
    def set_content(self, html):
        pass

    def title(self):
        return "ladder-install-check"


class Camoufox:
    def __init__(self, *args, **kwargs):
        pass

    def __enter__(self):
        return self

    def __exit__(self, *args):
        return False

    def new_page(self):
        return _Page()
EOF
    cat > "$T/fake-fetch/camoufox/__main__.py" <<'EOF'
import os
import sys

with open(os.environ["CAMOUFOX_FETCH_LOG"], "a", encoding="utf-8") as log:
    log.write(repr(sys.argv[1:]) + "\n")
EOF
    : > "$T/fetch-args"
    out="$(sandbox env PYTHONPATH="$T/fake-fetch" CAMOUFOX_FETCH_LOG="$T/fetch-args" "$python_bin" "$T/check.py" "$T/child" 7 "$T/no-such-browser-marker" 2>&1)" ||
        fail "the check failed with a fake camoufox: $out"
    # Positive control: fetch ran. Then the arguments: no build literal, so the
    # version comes from the camoufox pinned in the child's lockfile.
    [ -s "$T/fetch-args" ] || fail "the check never ran 'camoufox fetch'"
    eq "['fetch']" "$(cat "$T/fetch-args")" "the browser build is chosen by the locked camoufox, not a literal here"
}

test_the_ladder_task_reuses_a_complete_build_and_reads_the_parents_protocol() {
    new_env
    block="$(ladder_task_block)"
    [ -n "$block" ] || fail "no install-ladder-cli task in mise.toml"
    # Positive controls: the decisions the fix relies on are present.
    for marker in \
        'pinned_complete_matches "$ROOT" "$BUILD_KEY"' \
        'BUILD_RECIPE=' \
        'pinned_build_key "$BUILD_RECIPE" '\''python --version'\'' '\''uv --version'\''' \
        'PARENT_SOURCE="$(pinned_axi_root serp-axi "$REV")/source"' \
        '"$PARENT_SOURCE/src/ladder.ts"'; do
        case "$block" in
            *"$marker"*) ;;
            *) fail "install-ladder-cli has no line containing: $marker" ;;
        esac
    done
    # The old ways of deciding this are gone. Each pair is meaningful because
    # the marker above it shows the replacement is really in the task.
    for gone in \
        'cat "$ROOT/complete"' \
        '[ ! -d "$ROOT/git" ]' \
        'git --git-dir="$ROOT/git" show' \
        'pinned_active_version serp-axi' \
        'pinned_install_dir serp-axi "$ACTIVE"'; do
        case "$block" in
            *"$gone"*) fail "install-ladder-cli still has: $gone" ;;
        esac
    done
}

test_the_ladder_task_does_not_swallow_or_repeat_the_mise_checks() {
    new_env
    block="$(ladder_task_block)"
    [ -n "$block" ] || fail "no install-ladder-cli task in mise.toml"
    # `printenv` exits 1 for an unset variable, so only its own failure is
    # absorbed; a failing `mise exec` must stop the task instead of looking like
    # an override. The unquoted outer `|| true` did the opposite.
    case "$block" in
        *'if ! EFFECTIVE="$(pinned_from_home env -u SERP_AXI_LADDER_BIN MISE_EXEC_AUTO_INSTALL=0 mise exec -c'*) ;;
        *) fail "the effective-setting check does not test mise exec's status through pinned_from_home" ;;
    esac
    case "$block" in
        *'cd "$HOME"'*) fail "the task still hand-rolls the HOME-anchored mise call" ;;
    esac
    case "$block" in
        *"mise exec -c 'printenv SERP_AXI_LADDER_BIN || true'"*) ;;
        *) fail "the effective-setting check does not absorb printenv's unset status" ;;
    esac
    case "$block" in
        *'MISE_EXEC_AUTO_INSTALL=0 mise exec -c'*) ;;
        *) fail "the effective-setting check can auto-install unrelated tools from the home config" ;;
    esac
    case "$block" in
        *"printenv SERP_AXI_LADDER_BIN' || true)"*) fail "the effective-setting check still discards mise exec's status" ;;
    esac
    # pin-axi.sh has just verified the active label. The task only needs the
    # install directory of that known label, once, before the pin moves.
    case "$block" in
        *'PARENT_TARGET="$(pinned_install_dir serp-axi "$PARENT_VERSION")"'*) ;;
        *) fail "the task does not resolve the verified parent label once" ;;
    esac
    case "$block" in
        *'ACTIVE_TARGET'*) fail "the task still has the post-pin active-version lookup" ;;
    esac
}

test_ladder_handshake_judges_the_ready_line_like_the_parent() {
    new_env
    python_bin="$(command -v python3 || command -v python)"
    [ -n "$python_bin" ] || fail "no python to run the task's check"
    ladder_task_python > "$T/check.py"
    [ -s "$T/check.py" ] || fail "could not extract the check script from mise.toml"
    # Enough of camoufox for the old exact-stdout check to reach its comparison;
    # a marker naming an executable keeps the fixed check away from it.
    mkdir -p "$T/fake-ok/camoufox"
    : > "$T/fake-ok/camoufox/__init__.py"
    cat > "$T/fake-ok/camoufox/exceptions.py" <<'EOF'
class CamoufoxNotInstalled(Exception):
    pass


class UnsupportedVersion(Exception):
    pass
EOF
    cat > "$T/fake-ok/camoufox/pkgman.py" <<'EOF'
def camoufox_path(download_if_missing=False):
    return "/nonexistent"


def launch_path(path):
    raise AssertionError("the browser ran even though a usable marker named one")
EOF
    cat > "$T/fake-ok/camoufox/sync_api.py" <<'EOF'
class Camoufox:
    def __init__(self, *args, **kwargs):
        raise AssertionError("the browser ran even though a usable marker named one")
EOF
    cat > "$T/child" <<'EOF'
#!/bin/sh
printf '%s\n' 'venv banner before the handshake'
printf '%s\n' '{"ready": true, "protocol": 7, "note": "the parent ignores extra fields"}'
EOF
    chmod +x "$T/child"
    printf '%s\n' /bin/true > "$T/browser-checked"
    out="$(sandbox env PYTHONPATH="$T/fake-ok" "$python_bin" "$T/check.py" "$T/child" 7 "$T/browser-checked" 2>&1)" ||
        fail "refused a ready line the parent accepts: $out"
    # Control: the same child is refused when the parent speaks another protocol.
    if out="$(sandbox env PYTHONPATH="$T/fake-ok" "$python_bin" "$T/check.py" "$T/child" 8 "$T/browser-checked" 2>&1)"; then
        fail "accepted protocol 7 for a parent speaking 8"
    fi
    contains "$out" "expected protocol 8" "protocol mismatch message"
}

test_ladder_reuses_the_browser_check_only_while_its_marker_is_usable() {
    new_env
    python_bin="$(command -v python3 || command -v python)"
    [ -n "$python_bin" ] || fail "no python to run the task's check"
    ladder_task_python > "$T/check.py"
    [ -s "$T/check.py" ] || fail "could not extract the check script from mise.toml"
    cat > "$T/child" <<'EOF'
#!/bin/sh
printf '%s\n' '{"ready": true, "protocol": 7}'
EOF
    chmod +x "$T/child"
    mkdir -p "$T/fake-log/camoufox"
    cat > "$T/fake-log/camoufox/__init__.py" <<'EOF'
import os

with open(os.environ["CAMOUFOX_IMPORT_LOG"], "a", encoding="utf-8") as log:
    log.write("imported\n")

raise RuntimeError("the browser check ran")
EOF
    # Control first: with no marker the check reaches the browser import.
    : > "$T/imports"
    if out="$(sandbox env PYTHONPATH="$T/fake-log" CAMOUFOX_IMPORT_LOG="$T/imports" "$python_bin" "$T/check.py" "$T/child" 7 "$T/no-such-marker" 2>&1)"; then
        fail "a missing browser marker still succeeded: $out"
    fi
    eq 1 "$(wc -l < "$T/imports")" "control: the browser import was reached with no marker"
    # A marker naming an executable skips the import and the launch.
    printf '%s\n' /bin/true > "$T/browser-checked"
    : > "$T/imports"
    out="$(sandbox env PYTHONPATH="$T/fake-log" CAMOUFOX_IMPORT_LOG="$T/imports" "$python_bin" "$T/check.py" "$T/child" 7 "$T/browser-checked" 2>&1)" ||
        fail "a usable browser marker did not skip the check: $out"
    eq 0 "$(wc -l < "$T/imports")" "the browser import ran even though the marker was usable"
}

test_the_ladder_task_moves_the_pin_only_after_the_child_is_verified() {
    # Belief: a failed fetch, build or check leaves the previous parent pinned and
    # the previous child linked. The child's checks, the parent label check and the
    # effective-fragment check come before the pin and the link; only local writes
    # follow, and the superseded builds are removed last. This is the order of the
    # lines in the task, a tripwire for someone reordering them. The behavior
    # itself needs real mise, uv, Python and Camoufox, and is not run here: it was
    # exercised by running the task with a fetch killed and asserting the
    # active parent did not move (see the PR description).
    new_env
    block="$(task_block install-ladder-cli)"
    [ -n "$block" ] || fail "no install-ladder-cli task in mise.toml"
    # Each pattern names one step, loose about quoting and flags so a harmless
    # rewording (ln -sfn vs ln -s -f) does not fail the test. A line whose first
    # non-space character is # is a comment and cannot satisfy a step.
    patterns=(
        'install-axi-from-git\.sh.*--build-only'
        '^[[:space:]]*PARENT_VERSION='
        '^[[:space:]]*from[[:space:]]+camoufox\.sync_api[[:space:]]+import[[:space:]]+Camoufox'
        'pinned_write_complete[[:space:]]+"\$ROOT"'
        '^[[:space:]]*PARENT_TARGET='
        '^[[:space:]]*mise[[:space:]]+set[[:space:]]+--file.*ladder-cli\.toml'
        '^[[:space:]]*if[[:space:]]+![[:space:]]+EFFECTIVE='
        'pin-axi\.sh.*serp-axi'
        'ln[[:space:]]+-s.*ladder-cli'
        'pinned_prune_builds[[:space:]]+"\$BASE"'
    )
    previous=-1
    previous_pattern=""
    step=0
    for pattern in "${patterns[@]}"; do
        step=$((step + 1))
        matches=()
        lineno=0
        while IFS= read -r line; do
            lineno=$((lineno + 1))
            case "$line" in
                '#'*|[[:space:]]*'#'*) continue ;;
            esac
            if [[ "$line" =~ $pattern ]]; then
                matches+=("$lineno")
            fi
        done <<< "$block"
        # Once each, so a second copy cannot sit in the wrong place.
        eq 1 "${#matches[@]}" "the number of lines matching step $step ($pattern)"
        [ "${matches[0]}" -gt "$previous" ] || fail "install-ladder-cli runs step $step ($pattern) before step $((step - 1)) ($previous_pattern); the pin moves only after the child is verified, and pruning comes last"
        previous="${matches[0]}"
        previous_pattern="$pattern"
    done
    # The only call that builds the parent is --build-only; the one that pins is the
    # pin-axi.sh call above. Counts invocations, not comments that name the script.
    # The block itself has @ in an array and an npm spec, so strip those before @
    # is used as the marker.
    call='bash "$MISE_PROJECT_ROOT/scripts/install-axi-from-git.sh"'
    plain="${block//@/}"
    all_calls="${plain//"$call"/@}"
    all_calls="${all_calls//[!@]/}"
    build_only_calls="${plain//"$call --build-only"/@}"
    build_only_calls="${build_only_calls//[!@]/}"
    eq 1 "${#all_calls}" "calls to install-axi-from-git.sh in install-ladder-cli"
    eq 1 "${#build_only_calls}" "of those, calls that pass --build-only"
}

test_the_suite_does_not_read_the_real_mise_config() {
    # Belief: nothing a test runs reads the real home's mise config, so the suite
    # gives the same answer from any directory. The leak is real: mise reads
    # `.config/mise/config.toml` in every ancestor of its working directory, and
    # the sandbox's trust database is empty, so the real file is refused with an
    # error. The control shows that from the real home, and the check shows that
    # from here it does not happen.
    new_env
    # Wherever the suite was launched from, it must be running in the scratch tree.
    case "$PWD/" in
        "$scratch"/*) ;;
        *) fail "the suite is running from $PWD, not from its scratch directory $scratch" ;;
    esac
    real_config="$real_home/.config/mise/config.toml"
    [ -f "$real_config" ] || { echo "skip - test_the_suite_does_not_read_the_real_mise_config (no $real_config to leak, so the control cannot fire)"; return 77; }
    leaked="$(cd "$real_home" && sandbox mise config ls 2>&1 || true)"
    contains "$leaked" "$real_config" "control: mise run from the real home should name the real config"
    here_out="$(sandbox mise config ls 2>&1 || true)"
    case "$here_out" in
        *"$real_home/.config"*) fail "mise run from the suite's own directory ($PWD) read the real config: $here_out" ;;
    esac
}

# ---- run -------------------------------------------------------------------

run_test test_the_harness_counts_a_skip_separately
run_test test_the_live_fingerprint_watches_the_configured_conf_dir
run_test test_the_fingerprint_reads_contents_and_refuses_an_unreadable_tree
run_test test_data_home_honors_xdg_data_home
run_test test_data_home_falls_back_to_home
run_test test_helpers_that_build_on_home_stop_when_it_is_unset
run_test test_conf_dir_precedence
run_test test_axi_root_and_prefix_are_one_layout
run_test test_check_rev_accepts_only_a_full_lowercase_sha
run_test test_check_build_node_accepts_only_an_exact_version
run_test test_build_key_runs_every_command_and_includes_the_recipe
run_test test_sourcing_without_errexit_is_refused
run_test test_sourcing_without_pipefail_is_refused
run_test test_lock_is_held_until_the_shell_exits_even_across_exec
run_test test_fetch_takes_exactly_the_requested_commit_and_nothing_else
run_test test_fetch_refuses_an_object_that_is_not_the_requested_rev
run_test test_fetch_fails_when_the_remote_lacks_the_rev
run_test test_extract_unpacks_the_whole_tree_or_only_named_paths
run_test test_extract_never_runs_a_checkout_hook
run_test test_extract_fails_on_an_unknown_rev
run_test test_active_version_is_the_global_pin_not_the_callers_directory
run_test test_active_version_prints_none_when_nothing_is_pinned
run_test test_from_home_runs_the_command_from_home
run_test test_install_dir_resolves_the_linked_prefix
run_test test_install_dir_prints_nothing_and_succeeds_when_not_installed
run_test test_install_dir_succeeds_when_readlink_cannot_resolve_the_path
run_test test_install_dir_reports_mise_error_but_still_succeeds
run_test test_complete_marker_is_a_miss_only_when_absent_or_different
run_test test_the_complete_marker_is_written_by_one_helper
run_node_test test_install_axi_builds_pins_and_reuses_a_finished_build
run_node_test test_install_axi_stops_before_building_the_wrong_package
run_node_test test_install_axi_build_only_builds_and_records_the_version_but_pins_nothing
run_node_test test_install_axi_records_the_version_of_a_build_made_before_it_did
run_node_test test_install_axi_rebuilds_when_a_matching_marker_lost_its_source
run_node_test test_install_axi_refuses_to_repoint_a_live_label_it_cannot_look_up
run_node_test test_install_axi_records_no_version_for_a_build_that_fails_its_smoke_test
run_test test_install_axi_keeps_the_previous_build_when_a_rebuild_fails
run_test test_install_axi_keeps_the_previous_build_when_the_marker_is_unreadable
run_test test_install_axi_rejects_an_unknown_option
run_test test_install_axi_rejects_bad_arguments_before_doing_anything
run_test test_install_axi_stops_when_home_is_unset
run_test test_pin_axi_rejects_a_name_that_is_a_path
run_test test_pin_axi_rejects_a_name_that_starts_with_a_hyphen
run_test test_a_build_dir_is_one_commit_and_one_build_key
run_test test_pruning_removes_only_the_other_builds_of_one_commit
run_test test_pruning_with_nothing_to_remove_prints_nothing_and_succeeds
run_test test_the_recorded_version_is_what_the_build_wrote
run_test test_the_serp_axi_pin_is_declared_once
run_test test_xvfb_has_an_install_task_like_chromium
run_test test_the_child_is_copied_from_the_parent_build_instead_of_fetched_again
run_test test_the_ladder_task_is_hidden_and_points_at_one_description
run_test test_the_ladder_task_lets_camoufox_choose_the_browser_build
run_test test_the_ladder_task_reuses_a_complete_build_and_reads_the_parents_protocol
run_test test_the_ladder_task_does_not_swallow_or_repeat_the_mise_checks
run_test test_ladder_handshake_judges_the_ready_line_like_the_parent
run_test test_ladder_reuses_the_browser_check_only_while_its_marker_is_usable
run_test test_the_ladder_task_moves_the_pin_only_after_the_child_is_verified
run_test test_the_suite_does_not_read_the_real_mise_config

# The belief these tests rest on: they never touched the real installs.
if ! live_after="$(live_fingerprint)"; then
    failed=$((failed + 1))
    echo "not ok - the real installs could not be read, so the tests cannot prove they were left alone"
elif [ "$live_after" = "$live_before" ]; then
    passed=$((passed + 1))
    echo "ok - the real installs, conf.d fragments and ladder-cli link did not change"
else
    failed=$((failed + 1))
    echo "not ok - the real installs, conf.d fragments or ladder-cli link CHANGED while the tests ran"
fi

echo "passed $passed, failed $failed, skipped $skipped"
[ "$failed" -eq 0 ]
