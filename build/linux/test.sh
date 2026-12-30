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
  "$image" bash /repo/build/test-regress.sh /archive.tar.gz /build /tmp

unpacked="$work/unpacked"
rm -rf "$unpacked"
mkdir -m 755 "$unpacked"
tar --same-permissions -xzf "$archive" -C "$unpacked"

# Certificates, and the authority that signs them.
tls="$work/tls"
rm -rf "$tls"
mkdir "$tls"
in_container --volume "$PWD/$tls:/tls" "$image" \
  bash /repo/build/test-certificates.sh /tls

application="$work/application"
rm -rf "$application"
mkdir "$application"
in_container --volume "$PWD/$application:/application" "$image" \
  gcc -O2 -Wall -Wextra -Werror -rdynamic -o /application/test-application \
  /repo/build/test-application.c -ldl

for system in oldest redhat newest; do
  echo "== Use on the system: $system"
  docker build --quiet --tag "$image-$system" --target "$system" \
    --build-context "tls=$tls" --file build/linux/test.Dockerfile build/linux
  in_container --user nobody --read-only --tmpfs /tmp:mode=1777 \
    --volume "$PWD/$unpacked:/opt/an application:ro" \
    --volume "$PWD/$tls:/tls:ro" \
    --volume "$PWD/$application:/application:ro" \
    "$image-$system" bash /repo/build/test-use.sh \
    "/opt/an application/postgresql" /tmp /tls /application/test-application
done
