#!/usr/bin/env bash
# Builds the archive of one major version in dist/, for the architecture of this
# machine. BUILD_JOBS limits the processors, the default is all of them.

set -euo pipefail
cd "$(dirname "$0")/../.."
source build/linux/common.sh

mkdir -p .build/sources dist

has_checksum() {
  [[ -f "$1" ]] && sha256sum --check --status <<<"$2  $1"
}

# download URL SHA256 puts a source archive into .build/sources.
download() {
  local file=".build/sources/${1##*/}"
  if has_checksum "$file" "$2"; then
    return
  fi
  curl --fail --silent --show-error --location --retry 3 \
    --output "$file.download" "$1"
  if ! has_checksum "$file.download" "$2"; then
    echo "$1 differs from the pinned checksum" >&2
    exit 1
  fi
  mv "$file.download" "$file"
}

download \
  "https://ftp.postgresql.org/pub/source/v$VERSION/postgresql-$VERSION.tar.bz2" \
  "$SHA256"
while read -r name repository tag checksum; do
  download "https://github.com/$repository/releases/download/$tag/$name-${tag##*[v-]}.tar.gz" \
    "$checksum"
done <build/libraries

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
sha256sum "$archive"
