#!/usr/bin/env bash
# Runs PostgreSQL's regression tests against a server from the archive. Runs in
# the build container, for test.sh, because the tests need the compiled tree.

set -euo pipefail

mkdir /tmp/unpacked
tar --extract --gzip --file /archive.tar.gz --directory /tmp/unpacked
bin=/tmp/unpacked/postgresql/bin
data=/tmp/data
export PGHOST=/tmp PGUSER=postgres
cd /build/source

"$bin/initdb" --pgdata "$data" --username postgres --auth trust --no-sync \
  --encoding UTF8 --locale C --locale-provider builtin \
  --builtin-locale C.UTF-8 --no-instructions >/dev/null
cat >>"$data/postgresql.conf" <<CONF
listen_addresses = ''
unix_socket_directories = '/tmp'
fsync = off
CONF

# run DIRECTORY TARGET [VARIABLE]
run() {
  # pg_regress itself is from the compiled tree and needs the libraries there.
  if ! LD_LIBRARY_PATH="$PWD/src/interfaces/libpq:/build/libraries/lib" \
    make --silent -C "$1" "$2" bindir="$bin" "${@:3}" >/tmp/output 2>&1; then
    cat /tmp/output
    if [[ -f "$1/regression.diffs" ]]; then
      cat "$1/regression.diffs"
    fi
    exit 1
  fi
  # Also fails if no test ran.
  grep '^# All [1-9][0-9]* tests passed' /tmp/output | sed "s|^#|$1:|"
}

# The tests of pg_logicalinspect need this module, which the archive lacks.
make --silent -C contrib/test_decoding >/dev/null
cp contrib/test_decoding/test_decoding.so /tmp/unpacked/postgresql/lib/

"$bin/pg_ctl" --pgdata "$data" --log /tmp/log --wait start >/dev/null
run src/test/regress installcheck-parallel
special=()
while read -r extension; do
  if ! grep --quiet '^\(REGRESS\|ISOLATION\) ' "contrib/$extension/Makefile"; then
    echo "contrib/$extension: PostgreSQL has no such tests"
  elif grep --quiet '^NO_INSTALLCHECK' "contrib/$extension/Makefile"; then
    special+=("$extension")
  else
    run "contrib/$extension" installcheck
  fi
done </repo/build/extensions

# These tests need settings that an installed server usually does not have, so
# PostgreSQL disables them here with NO_INSTALLCHECK.
echo "include 'special.conf'" >>"$data/postgresql.conf"
for extension in "${special[@]}"; do
  cat "contrib/$extension"/*.conf >"$data/special.conf"
  "$bin/pg_ctl" --pgdata "$data" --log /tmp/log --wait restart >/dev/null
  run "contrib/$extension" installcheck NO_INSTALLCHECK=
done
"$bin/pg_ctl" --pgdata "$data" --wait stop >/dev/null
