#!/usr/bin/env bash
# Pin npm:NAME@VERSION in a global mise conf.d fragment, install it if it is not
# installed yet, fail unless mise reports that version active from $HOME, and
# fail unless `NAME --help` runs.
#
# Why a fragment and not `mise use -g`: ~/.config/mise/config.toml is a symlink
# into dotfiles' tracked config, so `mise use -g` would rewrite a tracked file.
# mise loads every conf.d/*.toml as global config, so a fragment gives the same
# pin without touching dotfiles. See docs/things-that-look-like-bugs.md.
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PINNED_PROG=pin-axi
. "$here/lib/pinned-install.sh"

if [ "$#" -ne 2 ]; then
    echo "usage: pin-axi.sh NAME VERSION" >&2
    exit 2
fi
name="$1"
version="$2"

# NAME becomes a file name under conf.d and an npm spec, so it may not carry a
# path or start with a hyphen.
pinned_check_name "$name"

conf_dir="$(pinned_conf_dir)"

# Writes the pin into the fragment (creating the file and its directory) and
# installs that version unless mise already has it.
mise use --path "$conf_dir/$name.toml" "npm:$name@$version"

# Ask mise which version is active from $HOME, not from the caller's directory
# (pinned_active_version says why).
active="$(pinned_active_version "$name")"
if [ "$active" != "$version" ]; then
    echo "pin-axi: from $HOME mise reports active npm:$name '$active', expected $version (see: mise tool npm:$name)" >&2
    exit 1
fi

# The check above is answered from config alone: it passes for a pin whose
# install is gone or whose bin is broken. Run the tool once from $HOME.
if ! pinned_from_home mise exec "npm:$name@$version" -- "$name" --help > /dev/null; then
    echo "pin-axi: npm:$name $version is pinned but '$name --help' failed under mise exec (see: mise ls npm:$name)" >&2
    exit 1
fi

echo "pin-axi: mise reports npm:$name $version active from $HOME, pinned in $conf_dir/$name.toml, and '$name --help' runs"
