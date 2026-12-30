#!/usr/bin/env bash
# Uses the unpacked archive as an application does. Runs in clean containers
# without a network and with a read-only file system, for test.sh.

set -euo pipefail

root="$1"
bin="$root/bin"
export PGHOST=/tmp PGUSER=app PGDATABASE=postgres
mkdir "/tmp/some data"
cd "/tmp/some data"
: >log

server=""
stop() {
  if [[ -n "$server" ]]; then
    kill -INT "$server"
    wait "$server"
    server=""
  fi
}
finish() {
  local status=$?
  if [[ "$status" -ne 0 ]]; then
    stop || true
    cat log >&2
  fi
}
trap finish EXIT

start() {
  "$bin/postgres" -D "$1" -c listen_addresses= -c unix_socket_directories=/tmp \
    >>log 2>&1 &
  server=$!
  for _ in {1..150}; do
    if "$bin/psql" --command "SELECT 1" >/dev/null 2>&1; then
      return
    fi
    sleep 0.2
  done
  echo "the server did not start within 30 seconds" >&2
  exit 1
}

create() {
  "$bin/initdb" --pgdata "$1" --username app --auth trust --encoding UTF8 \
    --locale C --locale-provider builtin --builtin-locale C.UTF-8 >>log
}

# expect DATABASE QUERY RESULT
expect() {
  local result
  result="$("$bin/psql" --no-psqlrc --tuples-only --no-align \
    --set ON_ERROR_STOP=1 --dbname "$1" --command "$2")"
  if [[ "$result" != "$3" ]]; then
    printf '%s\nreturned: %s\nexpected: %s\n' "$2" "$result" "$3" >&2
    exit 1
  fi
}

files="$(find "$bin" "$root/lib" -type f)"
while read -r file; do
  libraries="$(ldd "$file")"
  if other="$(grep --extended-regexp --invert-match \
    "statically linked|linux-vdso|/ld-linux-|/(libc|libm|libdl|libpthread|librt)[.]so|$root/(bin/[.][.]/)?lib/libpq[.]so[.]5" \
    <<<"$libraries")"; then
    echo "$file needs other libraries: $other" >&2
    exit 1
  fi
done <<<"$files"

readonly names="SELECT string_agg(name, ',' ORDER BY name) FROM people"
readonly sorted="Zoe,adam,Émile"

create old
start old
expect postgres "CREATE TABLE people (id int PRIMARY KEY, name text)" \
  "CREATE TABLE"
expect postgres "INSERT INTO people VALUES (1, 'Émile'), (2, 'adam'), \
  (3, 'Zoe')" "INSERT 0 3"
expect postgres "$names" "$sorted"
expect postgres "SELECT upper('émile')" "ÉMILE"
expect postgres "SELECT to_tsvector('english', 'running servers')" \
  "'run':1 'server':2"
expect postgres "SELECT timestamptz '2026-07-01 12:00 Europe/London' \
  AT TIME ZONE 'Asia/Tokyo'" "2026-07-01 20:00:00"
while read -r extension; do
  expect postgres "CREATE EXTENSION $extension" "CREATE EXTENSION"
done </repo/build/extensions
expect postgres "SELECT similarity('postgres', 'postgres'), unaccent('é')" "1|e"
stop

start old
expect postgres "$names" "$sorted"
"$bin/pg_dump" --format custom --file dump postgres
expect postgres "CREATE DATABASE restored" "CREATE DATABASE"
"$bin/pg_restore" --exit-on-error --dbname restored dump
expect restored "$names" "$sorted"
"$bin/pg_dumpall" >all.sql
grep --quiet "CREATE DATABASE restored" all.sql
stop

create new
"$bin/pg_upgrade" --old-bindir "$bin" --new-bindir "$bin" \
  --old-datadir old --new-datadir new --username app --socketdir /tmp >>log
start new
expect postgres "$names" "$sorted"
expect restored "$names" "$sorted"
stop
echo "works with $(ldd --version | head -n 1)"
