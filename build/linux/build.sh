#!/usr/bin/env bash
# Builds the archive of one major version in dist/, for the architecture of this
# machine. BUILD_JOBS limits the processors, the default is all of them.

set -euo pipefail
cd "$(dirname "$0")/../.."
source build/linux/common.sh

mkdir -p dist
download_sources

docker build --tag "$image" --build-arg "BUILD_UID=$(id -u)" \
  --file build/linux/Dockerfile build/linux

rm -rf "$work"
mkdir -p "$work"
docker run --rm --init --network none --cpus "$jobs" \
  --volume "$PWD/build:/repo/build:ro" \
  --volume "$PWD/.build/sources:/sources:ro" \
  --volume "$PWD/$work:/build" \
  "$image" bash /repo/build/linux/compile.sh "$VERSION" "$jobs"

mv "$work/postgresql.tar.gz" "$archive"
checksum "$archive"
