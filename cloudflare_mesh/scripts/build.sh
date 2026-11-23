#!/bin/sh
# Local image build (requires Docker). Usage: build.sh [amd64|aarch64]
set -eu
arch="${1:-amd64}"
dir=$(cd "$(dirname "$0")/.." && pwd)
case "$arch" in amd64) plat=linux/amd64 ;; aarch64) plat=linux/arm64 ;; *) echo "unknown arch" >&2; exit 1 ;; esac
docker build --platform "$plat" --build-arg BUILD_ARCH="$arch" -t "local/cloudflare-mesh-ha:$arch" "$dir"
