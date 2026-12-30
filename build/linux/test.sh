#!/usr/bin/env bash
# Tests the archive that build.sh made.

set -euo pipefail
cd "$(dirname "$0")/../.."
source build/linux/common.sh

if [[ ! -f "$archive" || ! -d "$work/source" ]]; then
  echo "run build/linux/build.sh $major first" >&2
  exit 1
fi

in_container() {
  docker run --rm --init --network none --cpus "$jobs" \
    --volume "$PWD/build:/repo/build:ro" "$@"
}

echo "== Contents of $archive"
in_container --volume "$PWD/$archive:/archive.tar.gz:ro" \
  "$image" bash /repo/build/linux/test-contents.sh

echo "== PostgreSQL's own tests"
in_container --volume "$PWD/$archive:/archive.tar.gz:ro" \
  --volume "$PWD/$work:/build" \
  "$image" bash /repo/build/linux/test-regress.sh

unpacked="$work/unpacked"
rm -rf "$unpacked"
mkdir -m 755 "$unpacked"
tar --same-permissions -xzf "$archive" -C "$unpacked"

for system in oldest newest; do
  echo "== Use on the system with the $system glibc"
  docker build --quiet --tag "$image-$system" --target "$system" \
    --file build/linux/test.Dockerfile build/linux
  in_container --user nobody --read-only --tmpfs /tmp:mode=1777 \
    --volume "$PWD/$unpacked:/opt/an application:ro" \
    "$image-$system" bash /repo/build/linux/test-use.sh \
    "/opt/an application/postgresql"
done
