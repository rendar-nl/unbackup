#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/../.."
docker run --network none --rm --memory 512m -v "$PWD:/release:ro" \
  --entrypoint bash mcr.microsoft.com/dotnet/sdk:10.0 /release/tests/archive-memory/restore.sh |
  zstd -q -6 -T2 -c | zstd -qdc | tar -tf - | grep -Fx 'mnt/user/system/docker/also'
docker run --network none --rm --memory 512m -v "$PWD:/release:ro" \
  --entrypoint bash node:26-bookworm /release/tests/archive-memory/restore.sh >/dev/null
