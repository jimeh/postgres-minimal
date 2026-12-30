#!/bin/bash
# Tests the archive that build.sh made. With "use", only runs the last test. It
# does not need the compiled tree, so the archive can come from another machine.

set -euo pipefail
cd "$(dirname "$0")/../.."
repo="$(pwd -P)"
source build/macos/common.sh
source build/package.sh

only_use=false
if [[ $# -eq 2 && "$2" == use ]]; then
  only_use=true
  set -- "$1"
fi
system=macos
arguments="MAJOR [use]"
source build/common.sh

if [[ ! -f "$archive" ]] ||
  [[ "$only_use" == false && ! -d "$work/source" ]]; then
  echo "run build/macos/build.sh $major first" >&2
  exit 1
fi

# Not below $TMPDIR, because the path of a socket can only have 103 bytes.
temporary="$(mktemp -d /private/tmp/postgres-minimal.XXXXXX)"
trap 'rm -rf "$temporary"' EXIT

if [[ "$only_use" == false ]]; then
  echo "== Contents of $archive"
  mkdir "$temporary/contents"
  /bin/bash build/macos/test-contents.sh "$repo/$archive" "$(uname -m)" \
    "$temporary/contents"

  echo "== PostgreSQL's own tests"
  mkdir "$temporary/regress"
  in_clean_environment "$temporary/regress" /bin/bash build/test-regress.sh \
    "$repo/$archive" "$repo/$work" "$temporary/regress"
fi

echo "== Use on macOS $(sw_vers -productVersion)"
mkdir "$temporary"/{an\ application,tls,use,other}
tar -xzf "$archive" -C "$temporary/an application"
root="$temporary/an application/postgresql"
in_clean_environment "$temporary/tls" /bin/bash build/test-certificates.sh \
  "$temporary/tls"
in_clean_environment "$temporary/other" cc -arch "$(uname -m)" -O2 \
  -Wall -Wextra -Werror -Wl,-export_dynamic \
  -o "$temporary/test-application" build/test-application.c

# A test cannot add an authority to /etc/ssl/cert.pem. test-contents.sh checks
# that OpenSSL looks there.
port=$((20000 + RANDOM % 20000))
while nc -z localhost "$port" 2>/dev/null; do
  port=$((port + 1))
done
in_sandbox() {
  in_clean_environment "$temporary/use" \
    SSL_CERT_FILE="$temporary/tls/ca.crt" PGPORT="$port" \
    sandbox-exec -D "WRITABLE=$temporary/use" -D "BUILD=$repo/.build" \
    -f build/macos/sandbox.sb "$@"
}
# Nobody has the address 192.0.2.1, so only the sandbox gives this answer.
network="$(in_sandbox nc -v -z -w 1 192.0.2.1 80 2>&1)" || true
if in_sandbox touch "$root/file" 2>/dev/null ||
  in_sandbox ls /Library/Developer >/dev/null 2>&1 ||
  [[ "$network" != *"Operation not permitted"* ]]; then
  echo "the sandbox does not work" >&2
  exit 1
fi
in_sandbox /bin/bash build/test-use.sh "$root" "$temporary/use" \
  "$temporary/tls" "$temporary/test-application"

# This libpq has all functions, and ends the process with 42 when it is loaded.
other="$temporary/other"
{
  echo '#include <unistd.h>'
  echo '__attribute__((constructor)) static void loaded(void) { _exit(42); }'
  nm -gUj "$root/lib/libpq.5.dylib" | sed 's/^_\(.*\)/void \1(void) {}/'
} | in_clean_environment "$other" cc -arch "$(uname -m)" -w \
  -dynamiclib -x c - \
  -install_name @rpath/libpq.5.dylib -compatibility_version 5 \
  -o "$other/libpq.5.dylib"
# To prove that, a psql without the hardened runtime loads it. The one of the
# archive has to ignore it.
mkdir "$other/bin"
cp -R "$root/lib" "$other/"
cp "$root/bin/psql" "$other/bin/"
quietly codesign --force --sign - "$other/bin/psql"
"$other/bin/psql" --version >/dev/null
status=0
DYLD_LIBRARY_PATH="$other" "$other/bin/psql" --version || status=$?
if [[ "$status" != 42 ]]; then
  echo "the other libpq does not work for this test: $status" >&2
  exit 1
fi
# Without System Integrity Protection, macOS does not enforce the hardened
# runtime. The runners of GitHub do not have it. test-contents.sh checks that all
# programs ask for this runtime.
if [[ "$(csrutil status)" == *"status: enabled"* ]]; then
  DYLD_LIBRARY_PATH="$other" "$root/bin/psql" --version
  echo "psql does not use the libpq of another application"
else
  echo "not tested, because System Integrity Protection is off: whether psql" \
    "uses the libpq of another application"
fi
