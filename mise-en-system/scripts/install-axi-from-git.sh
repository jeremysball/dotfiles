#!/usr/bin/env bash
# Build an unpublished npm CLI from one exact git commit and make it a pinned
# mise tool, so its shim resolves in projects that pin their own node.
#
#   install-axi-from-git.sh [--build-only] NAME REPO_URL REV BUILD_NODE
#
# NAME is the package and bin name, REV a full 40-character commit SHA, and
# BUILD_NODE the exact node version that runs `npm ci` and the build.
#
# Without --build-only the run ends by pinning the build as a global mise tool
# (pin-axi.sh). With it the run stops once the build is linked and smoke-tested,
# and pins nothing: the caller pins `pinned_axi_version NAME REV` when it is ready
# to, which lets a caller build this tool and then something that depends on it
# before moving the pin.
#
# Each REV gets its own directory, so bumping the pin never changes what an
# older version label points at. The directory is pinned_axi_root in
# lib/pinned-install.sh, <XDG data home>/mise-en-system/axi/NAME/REV, holding
# {source,prefix,complete,version}:
# The version label is "<package.json version>-<first 7 of REV>", and
# `mise link` points mise's install dir for that label at the prefix.
# `prefix` holds a link back into `source` (npm links a folder install), so
# `source` has to stay. `complete` holds the BUILD_NODE the build ran under, and
# `version` the label, written last so it is only ever the label of a build that
# passed the smoke test. A run takes NAME/lock first, so a second run waits
# instead of wiping a build.
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PINNED_PROG=install-axi-from-git
. "$here/lib/pinned-install.sh"

build_only=0
if [ "${1:-}" = "--build-only" ]; then
    build_only=1
    shift
fi
if [ "$#" -ne 4 ] || [ "${1#-}" != "$1" ]; then
    echo "usage: install-axi-from-git.sh [--build-only] NAME REPO_URL REV BUILD_NODE" >&2
    exit 2
fi
name="$1"
repo="$2"
rev="$3"
build_node="$4"

pinned_check_name "$name"
pinned_check_build_node "$build_node"
pinned_check_rev "$rev"

root="$(pinned_axi_root "$name" "$rev")"
src="$root/source"
prefix="$(pinned_axi_prefix "$name" "$rev")"

# A neutral directory: the checkout carries its own .mise.toml, which mise
# would otherwise try to read (and warn that it is untrusted) on every call.
cd "$HOME"

# Held until this process (or the pin-axi.sh it execs) exits. The second run of
# the same NAME waits here, then finds the finished build and reuses it.
pinned_lock "$(dirname "$root")"

# Every node and npm call runs under BUILD_NODE. `mise exec` installs it when
# missing and puts it first on PATH.
build() {
    mise exec "node@$build_node" -- "$@"
}

# Reads package.json once. Fails unless it is the package asked for, so a wrong
# repo or commit stops before anything is built. Sets pkg_version.
load_package() {
    local found
    found="$(build node -e 'const p = JSON.parse(require("fs").readFileSync(process.argv[1], "utf8")); console.log(p.name + " " + p.version)' "$src/package.json")"
    [ "${found% *}" = "$name" ] || pinned_fail "package.json at $rev is named '${found% *}', expected '$name'"
    pkg_version="${found#* }"
}

# The marker is written last and holds the BUILD_NODE of the build. A changed
# BUILD_NODE, or a matching marker whose source or prefix is gone, rebuilds the
# same commit; a marker that exists but cannot be read stops the run instead of
# being mistaken for an absent one. The rebuild happens in $root.building and
# replaces $root only after the fetch, the build and the smoke test passed, so a
# failed rebuild leaves the previous build and the label pointing at it alone.
if pinned_complete_matches "$root" "$build_node" &&
    [ -f "$src/package.json" ] && [ -x "$prefix/bin/$name" ]; then
    :
else
    staging="$root.building"
    rm -rf "$staging"
    mkdir -p "$staging/source"
    # Fetch into a bare repo and unpack with `git archive`, not `git checkout`
    # (pinned_extract says why).
    pinned_fetch "$staging/git" "$repo" "$rev"
    pinned_extract "$staging/git" "$rev" "$staging/source"
    # Nothing reads the bare repo again.
    rm -rf "$staging/git"
    src="$staging/source"
    prefix="$staging/prefix"
    load_package

    # --ignore-scripts: the repos' `prepare` script only sets git hooks, and a
    # dependency's install script has no business running here. `npm run build`
    # is the one script that does run, with its pre/post hooks.
    build npm --prefix "$src" ci --ignore-scripts
    build npm --prefix "$src" run build
    build npm install -g --prefix "$prefix" --ignore-scripts "$src"

    [ -x "$prefix/bin/$name" ] || pinned_fail "build produced no executable $prefix/bin/$name"
    # A build that cannot start must not get the marker, or every re-run would
    # skip the rebuild and fail the same way.
    build "$prefix/bin/$name" --help > /dev/null
    pinned_write_complete "$staging" "$build_node"

    # npm's links inside prefix are relative, so moving the whole directory
    # keeps them and the label's path is the same before and after.
    rm -rf "$root"
    mv "$staging" "$root"
    src="$root/source"
    prefix="$root/prefix"
fi

[ -n "${pkg_version:-}" ] || load_package
version="$pkg_version-${rev:0:7}"

# Never use --force here: a force link repoints a label without asking. Two
# commits can share a package.json version and the first seven characters of
# their SHA, and the older one would then silently run the newer build, so
# refuse to repoint a label whose link still reaches a different build. mise
# itself refuses to replace a link whose target still exists, even when the
# `mise where` above could not resolve it (an unreadable target), so a lookup
# failure cannot become a silent repoint. A link to a directory that is gone is
# stale, and plain `mise link` replaces it.
if linked="$(mise where "npm:$name@$version" 2>/dev/null)" && [ -e "$linked" ]; then
    [ "$(readlink -f "$linked")" = "$(readlink -f "$prefix")" ] ||
        pinned_fail "npm:$name@$version already points at $(readlink -f "$linked"), not at this build; run 'mise uninstall npm:$name@$version' and re-run if that is stale"
fi
mise link "npm:$name@$version" "$prefix"

# Run the tool once through mise: a listing proves the link exists, not that
# the build loads under the node mise resolves for the tool.
mise exec "npm:$name@$version" -- "$name" --help > /dev/null

# Last of the build, so the file only ever names a label that linked and ran.
# Written on every run, not only a fresh build: a finished build from before this
# file existed is reused as it is and still has to be pinnable by its label.
printf '%s\n' "$version" > "$root/version"

if [ "$build_only" -eq 1 ]; then
    echo "install-axi-from-git: built $name $version at $rev, not pinned (--build-only)"
    exit 0
fi
exec bash "$here/pin-axi.sh" "$name" "$version"
