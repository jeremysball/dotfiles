# mise-en-system is the bundled tasks directory in the dotfiles repo. This
# file is symlinked into ~/.config/fish/functions from that same repo, so
# resolving the symlink finds the repo wherever it was cloned, without
# hardcoding ~/.dotfiles.
function mise-sys --description "Run a mise-en-system task (mise -C <dotfiles>/mise-en-system run ...)"
    set -l repo (path dirname (path dirname (path dirname (path dirname (path resolve (functions --details mise-sys))))))
    set -l dir $repo/mise-en-system
    if not test -f $dir/mise.toml
        echo "mise-sys: $dir/mise.toml not found: restore it with 'git -C \"$repo\" restore --source=HEAD -- mise-en-system/mise.toml' or update/re-clone the checkout in $repo" >&2
        return 1
    end
    mise -C $dir run $argv
end
