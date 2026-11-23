#!/bin/sh
# Static + stubbed-runtime validation. Run from the repository root.
set -u
root=$(cd "$(dirname "$0")/../.." && pwd)
cd "$root" || exit 1
fail=0
run() { printf '\n$ %s\n' "$*"; "$@" || fail=1; }
run yamllint -d '{extends: default, rules: {line-length: disable, document-start: disable, truthy: disable}}' repository.yaml cloudflare_mesh/config.yaml cloudflare_mesh/translations
run shellcheck -s sh cloudflare_mesh/rootfs/opt/ha/run.sh cloudflare_mesh/rootfs/opt/ha/lib/common.sh cloudflare_mesh/rootfs/opt/ha/bin/mesh-diag cloudflare_mesh/scripts/*.sh
for f in cloudflare_mesh/rootfs/opt/ha/run.sh cloudflare_mesh/rootfs/opt/ha/lib/common.sh cloudflare_mesh/rootfs/opt/ha/bin/mesh-diag cloudflare_mesh/scripts/*.sh; do run sh -n "$f"; done
run python3 -m pytest -q cloudflare_mesh/tests
exit "$fail"
