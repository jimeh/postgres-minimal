#!/usr/bin/env bash
# Runs PostgreSQL's regression tests against a server from the archive, for
# test.sh. The tests need the compiled tree in BUILD. On Linux, this runs in the
# build container.

set -euo pipefail

if [[ $# -ne 3 ]]; then
  echo "usage: $0 ARCHIVE BUILD TEMPORARY, with absolute paths" >&2
  exit 2
fi
build="$2"
temporary="$3"
extensions="$(cd "$(dirname "$0")" && pwd)/extensions"

mkdir "$temporary/unpacked"
tar --extract --gzip --file "$1" --directory "$temporary/unpacked"
package="$temporary/unpacked/postgresql"
bin="$package/bin"
data="$temporary/data"
export PGHOST="$temporary" PGUSER=postgres
cd "$build/source"

finish() {
  if [[ -f "$data/postmaster.pid" ]]; then
    "$bin/pg_ctl" --pgdata "$data" --mode immediate --wait stop >/dev/null
  fi
}
trap finish EXIT

"$bin/initdb" --pgdata "$data" --username postgres --auth trust --no-sync \
  --encoding UTF8 --locale C --locale-provider builtin \
  --builtin-locale C.UTF-8 --no-instructions >/dev/null
cat >>"$data/postgresql.conf" <<CONF
listen_addresses = ''
unix_socket_directories = '$temporary'
fsync = off
CONF

# run DIRECTORY TARGET [VARIABLE]
run() {
  # pg_regress itself is from the compiled tree and needs the libraries there. On
  # macOS it has their paths inside.
  if ! LD_LIBRARY_PATH="$PWD/src/interfaces/libpq:$build/libraries/lib" \
    make --silent -C "$1" "$2" bindir="$bin" "${@:3}" >"$temporary/output" 2>&1; then
    cat "$temporary/output"
    if [[ -f "$1/regression.diffs" ]]; then
      cat "$1/regression.diffs"
    fi
    exit 1
  fi
  # Also fails if no test ran.
  grep '^# All [1-9][0-9]* tests passed' "$temporary/output" | sed "s|^#|$1:|"
}

# The tests of pg_logicalinspect need this module, which the archive lacks.
make --silent -C contrib/test_decoding >/dev/null
for ending in so dylib; do
  if [[ -f "contrib/test_decoding/test_decoding.$ending" ]]; then
    cp "contrib/test_decoding/test_decoding.$ending" "$package/lib/"
  fi
done

"$bin/pg_ctl" --pgdata "$data" --log "$temporary/log" --wait start >/dev/null
run src/test/regress installcheck-parallel
special=()
while read -r extension; do
  if ! grep --quiet --extended-regexp '^(REGRESS|ISOLATION) ' "contrib/$extension/Makefile"; then
    echo "contrib/$extension: PostgreSQL has no such tests"
  elif grep --quiet '^NO_INSTALLCHECK' "contrib/$extension/Makefile"; then
    special+=("$extension")
  else
    run "contrib/$extension" installcheck
  fi
done <"$extensions"

# These tests need settings that an installed server usually does not have, so
# PostgreSQL disables them here with NO_INSTALLCHECK.
echo "include 'special.conf'" >>"$data/postgresql.conf"
for extension in "${special[@]}"; do
  cat "contrib/$extension"/*.conf >"$data/special.conf"
  "$bin/pg_ctl" --pgdata "$data" --log "$temporary/log" --wait restart >/dev/null
  run "contrib/$extension" installcheck NO_INSTALLCHECK=
done
"$bin/pg_ctl" --pgdata "$data" --wait stop >/dev/null
