#!/usr/bin/env bash
# Builds the archive of one major version in dist/, for the architecture of this
# machine. BUILD_JOBS limits the processors, the default is all of them.

set -euo pipefail
cd "$(dirname "$0")/../.."
source build/linux/common.sh

tarball=".build/sources/postgresql-$VERSION.tar.bz2"
mkdir -p .build/sources dist

has_checksum() {
  [[ -f "$1" ]] && sha256sum --check --status <<<"$SHA256  $1"
}

if ! has_checksum "$tarball"; then
  curl --fail --silent --show-error --location --retry 3 \
    --output "$tarball.download" \
    "https://ftp.postgresql.org/pub/source/v$VERSION/postgresql-$VERSION.tar.bz2"
  if ! has_checksum "$tarball.download"; then
    echo "the source of PostgreSQL $VERSION differs from the checksum in" \
      "versions/$major.env" >&2
    exit 1
  fi
  mv "$tarball.download" "$tarball"
fi

docker build --tag "$image" --build-arg "BUILD_UID=$(id -u)" \
  --file build/linux/Dockerfile build/linux

rm -rf "$work"
mkdir -p "$work"
docker run --rm --init --network none --cpus "$jobs" \
  --volume "$PWD/build:/repo/build:ro" \
  --volume "$PWD/$tarball:/source.tar.bz2:ro" \
  --volume "$PWD/$work:/build" \
  "$image" bash /repo/build/linux/compile.sh "$jobs"

mv "$work/postgresql.tar.gz" "$archive"
sha256sum "$archive"
