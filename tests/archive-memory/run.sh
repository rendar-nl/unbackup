#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"
image=mcr.microsoft.com/dotnet/sdk:10.0
case ${1:-regression} in
  regression)
    docker run --rm --network none --memory 512m --memory-swap 512m \
      --tmpfs /tmp:size=256m -v "$PWD:/test:ro" --entrypoint bash "$image" /test/regression.sh
    ;;
  scale)
    fixture=$(mktemp -d)
    trap 'rm -rf "$fixture"' EXIT
    cp identity.c scale.sh "$fixture/"
    docker run --rm --network none -v "$fixture:/test" node:26-bookworm \
      gcc -shared -fPIC -O2 -Wall -o /test/identity.so /test/identity.c -ldl
    docker run --rm --network none --memory 12g --memory-swap 12g --cpus 2 \
      --tmpfs /tmp:size=256m -v "$fixture:/test:ro" --entrypoint bash "$image" \
      /test/scale.sh "${2:-1386}" "${3:-candidate}"
    ;;
  *) echo "Usage: bash run.sh [regression|scale [layers]]" >&2; exit 2 ;;
esac
