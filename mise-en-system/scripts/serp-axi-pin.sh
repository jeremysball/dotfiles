# The one declaration of which serp-axi commit the machine runs. Sourced by the
# install-serper-axi and install-ladder-cli tasks in mise.toml; never run.
#
# serp-axi (TypeScript, from jeremysball/serper-axi) and ladder-cli (Python, in
# jeremysball/serp-axi) talk over a numbered protocol, and a parent refuses a
# child that speaks another number. They have to be one commit, so the commit is
# written here once. To bump it, change SERP_AXI_REV to a full commit SHA and
# re-run install-ladder-cli, which builds and pins both.
#
# scripts/test/pinned-install.test.sh fails when mise.toml carries a literal copy
# of this SHA, or when either task stops sourcing this file.

SERP_AXI_REV="2b462b905242bf9a76ca2d9cd9aceeb9338318a4"
# The node that runs `npm ci` and the build: what that repo's own .mise.toml pins
# at SERP_AXI_REV.
SERP_AXI_BUILD_NODE="26.5.1"
# The parent is published as jeremysball/serper-axi. ladder-cli, the Python
# child, is in the same repository, so install-ladder-cli copies it out of the
# parent's checkout instead of fetching the commit again.
SERP_AXI_PARENT_URL="https://github.com/jeremysball/serper-axi.git"
