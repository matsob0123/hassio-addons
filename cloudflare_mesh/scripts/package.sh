#!/bin/sh
# Builds cloudflare_mesh_haos.zip + SHA256SUMS.txt from the repository root.
set -eu
root=$(cd "$(dirname "$0")/../.." && pwd)
out="${1:-$root/..}"
cd "$root"
find . \( -name __pycache__ -o -name .pytest_cache \) -exec rm -rf {} + 2>/dev/null || true
rm -f "$out/cloudflare_mesh_haos.zip"
zip -qr -X "$out/cloudflare_mesh_haos.zip" repository.yaml README.md cloudflare_mesh -x '*/__pycache__/*' '*.pyc'
(cd "$out" && sha256sum cloudflare_mesh_haos.zip > SHA256SUMS.txt)
