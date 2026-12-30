#!/usr/bin/env bash
# Checks that DIRECTORY has the archives of MAJOR for every target and nothing
# else, and adds SHA256SUMS.

set -euo pipefail

major="$1"
directory="$2"

# shellcheck source=versions/19.env
source "versions/$major.env"
cd "$directory"

# The targets that .github/workflows/build.yml builds. A release has all of them.
expected="$(printf "postgresql-$VERSION-$BUILD-%s.tar.gz\n" \
  linux-arm64 linux-x64 macos-arm64 macos-x64)"
if [[ "$(LC_ALL=C ls)" != "$expected" ]]; then
  printf 'expected:\n%s\nfound:\n%s\n' "$expected" "$(ls)" >&2
  exit 1
fi
sha256sum -- *.tar.gz | tee SHA256SUMS
