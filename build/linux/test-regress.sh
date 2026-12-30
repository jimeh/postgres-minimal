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
  # pg_regress itself is from the compiled tree and needs the libpq from there.
  if ! LD_LIBRARY_PATH="$PWD/src/interfaces/libpq" \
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

"$bin/pg_ctl" --pgdata "$data" --log /tmp/log --wait start >/dev/null
run src/test/regress installcheck-parallel
while read -r extension; do
  if [[ "$extension" != pg_stat_statements ]]; then
    run "contrib/$extension" installcheck
  fi
done </repo/build/extensions

# These tests need a setting that an installed server usually does not have, so
# PostgreSQL disables them here with NO_INSTALLCHECK.
cat contrib/pg_stat_statements/pg_stat_statements.conf \
  >>"$data/postgresql.conf"
"$bin/pg_ctl" --pgdata "$data" --log /tmp/log --wait restart >/dev/null
run contrib/pg_stat_statements installcheck NO_INSTALLCHECK=
"$bin/pg_ctl" --pgdata "$data" --wait stop >/dev/null
