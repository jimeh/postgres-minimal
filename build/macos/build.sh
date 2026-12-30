#!/bin/bash
# Builds the archive of one major version in dist/, for the architecture of this
# machine. On arm64, "arch -x86_64 build/macos/build.sh MAJOR" builds the one for
# x64 with Rosetta. BUILD_JOBS limits the processors, the default is all of them.

set -euo pipefail
cd "$(dirname "$0")/../.."
repo="$(pwd -P)"
source build/macos/common.sh
system=macos
source build/common.sh

if [[ "$repo" == *[[:space:]]* ]]; then
  echo "PostgreSQL does not build in a directory with a space: $repo" >&2
  exit 1
fi
jobs="${BUILD_JOBS:-$(sysctl -n hw.ncpu)}"

mkdir -p dist
download_sources

rm -rf "$work"
mkdir -p "$work/temporary"
# The build has no network, and cannot find libraries of Homebrew.
in_clean_environment "$repo/$work/temporary" sandbox-exec -p '(version 1)
  (allow default)
  (deny network*)
  (deny file-read* (subpath "/opt/homebrew") (subpath "/usr/local"))' \
  /bin/bash build/macos/compile.sh "$VERSION" "$jobs" "$repo/$work"

mv "$work/postgresql.tar.gz" "$archive"
checksum "$archive"
