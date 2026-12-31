#!/usr/bin/env bash
# Uses the unpacked archive as an application does, for test.sh. On Linux, this
# runs in clean containers without a network and with a read-only file system. On
# macOS, a sandbox has similar limits.

set -euo pipefail

if [[ $# -ne 4 ]]; then
  echo "usage: $0 UNPACKED TEMPORARY CERTIFICATES APPLICATION, with absolute" \
    "paths" >&2
  exit 2
fi
root="$1"
temporary="$2"
tls="$3"
application="$4"
bin="$root/bin"
export PGHOST="$temporary" PGUSER=app PGDATABASE=postgres
mkdir "$temporary/some data"
cd "$temporary/some data"
: >log

server=""
stop() {
  if [[ -n "$server" ]]; then
    kill -INT "$server"
    wait "$server"
    server=""
  fi
}
# Ends the server without a checkpoint, so that the next start reads the WAL.
crash() {
  kill -QUIT "$server"
  wait "$server" || true
  server=""
}
# Also after a signal, when the status can be 0.
finish() {
  local status=$?
  stop || true
  # The replica, and the servers of pg_upgrade.
  for file in */postmaster.pid; do
    if [[ -f "$file" ]]; then
      "$bin/pg_ctl" --pgdata "${file%/*}" --mode immediate --wait stop || true
    fi
  done
  if [[ "$status" -ne 0 ]]; then
    cat log >&2
  fi
}
trap finish EXIT

# start DIRECTORY [OPTION...]
start() {
  "$bin/postgres" -D "$1" -c listen_addresses= \
    -c unix_socket_directories="$temporary" "${@:2}" >>log 2>&1 &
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

# Ends a program that does not stop by itself. macOS 15 has no timeout.
within_a_minute() {
  local program
  "$@" &
  program=$!
  for _ in {1..300}; do
    if ! kill -0 "$program" 2>/dev/null; then
      wait "$program"
      return
    fi
    sleep 0.2
  done
  kill -KILL "$program"
  wait "$program"
}

if [[ "$(uname)" == Linux ]]; then
  system="$(ldd --version)"
  system="${system%%$'\n'*}"
  files="$(find "$bin" "$root/lib" -type f)"
  while read -r file; do
    libraries="$(ldd "$file")"
    if other="$(grep --extended-regexp --invert-match \
      "statically linked|linux-vdso|/ld-linux-|/(libc|libm|libdl|libpthread|librt)[.]so|$root/(bin/[.][.]/)?lib/lib(pq[.]so[.]5|(crypto|ssl)-postgres-minimal[.]so[.]3)" \
      <<<"$libraries")"; then
      echo "$file needs other libraries: $other" >&2
      exit 1
    fi
  done <<<"$files"
else
  system="macOS $(sw_vers -productVersion) on $(uname -m)"
fi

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
for control in "$root"/share/extension/*.control; do
  extension="$(basename "$control" .control)"
  expect postgres "CREATE EXTENSION IF NOT EXISTS $extension CASCADE" \
    "CREATE EXTENSION"
done
for module in auth_delay auto_explain passwordcheck pg_overexplain \
  pg_plan_advice; do
  expect postgres "LOAD '$module'" "LOAD"
done
expect postgres "SELECT similarity('postgres', 'postgres'), unaccent('é')" "1|e"
expect postgres "SELECT pgp_sym_decrypt(pgp_sym_encrypt('secret', 'key',
  'compress-algo=1, cipher-algo=aes256'), 'key')" "secret"
stop

start old
for method in pglz lz4; do
  expect postgres "CREATE TABLE $method (value text COMPRESSION $method)" \
    "CREATE TABLE"
  expect postgres "INSERT INTO $method SELECT string_agg(i::text, ',')
    FROM generate_series(1, 20000) AS i" "INSERT 0 1"
done
expect postgres "SHOW default_toast_compression" "lz4"
# Every method compresses a page of the WAL, and the crash makes the server read
# them all. After a checkpoint, the first change of a page writes all of it.
for method in pglz lz4 zstd; do
  expect postgres "CREATE TABLE wal_$method AS SELECT 1 AS value" "SELECT 1"
done
expect postgres "CHECKPOINT" "CHECKPOINT"
for method in pglz lz4 zstd; do
  label="COMPRESS_$(tr '[:lower:]' '[:upper:]' <<<"$method")"
  position="$("$bin/psql" --tuples-only --no-align \
    --command "SELECT pg_current_wal_insert_lsn()")"
  PGOPTIONS="-c wal_compression=$method" expect postgres \
    "UPDATE wal_$method SET value = 2" "UPDATE 1"
  expect postgres "SELECT count(*) > 0
    FROM pg_get_wal_block_info('$position', pg_current_wal_insert_lsn())
    WHERE '$label' = ANY (block_fpi_info)" "t"
done
crash
start old
for method in pglz lz4 zstd; do
  expect postgres "SELECT value FROM wal_$method" "2"
done
stop

start old
expect postgres "$names" "$sorted"
for method in gzip lz4 zstd; do
  "$bin/pg_dump" --format custom --compress "$method" --file dump postgres
  "$bin/pg_restore" --list dump |
    grep "Compression: $method" >/dev/null
  database="restored_$method"
  expect postgres "CREATE DATABASE $database" "CREATE DATABASE"
  "$bin/pg_restore" --exit-on-error --dbname "$database" dump
  expect "$database" "$names" "$sorted"
done
"$bin/pg_dumpall" >all.sql
grep --quiet "CREATE DATABASE restored_lz4" all.sql
stop

# Backups of the whole server. The table has many pages, and one of them changes,
# so the incremental backup has only a part of its file.
#
# pg_rewind needs the WAL since the last checkpoint that both servers have.
readonly keep="wal_keep_size=64MB"
start old -c summarize_wal=on -c "$keep"
readonly total="SELECT count(*), sum(value) FROM changes"
expect postgres "CREATE TABLE changes AS SELECT i AS id, 0 AS value
  FROM generate_series(1, 20000) AS i" "SELECT 20000"
# Otherwise the server can change all pages later, to mark the rows as visible.
expect postgres "VACUUM (FREEZE) changes" "VACUUM"
table="$("$bin/psql" --tuples-only --no-align \
  --command "SELECT pg_relation_filepath('changes')")"
"$bin/pg_basebackup" --pgdata full --checkpoint fast
expect postgres "UPDATE changes SET value = 1 WHERE id = 1" "UPDATE 1"
"$bin/pg_basebackup" --pgdata incremental --checkpoint fast \
  --incremental full/backup_manifest
if [[ ! -f "incremental/${table%/*}/INCREMENTAL.${table##*/}" ]]; then
  echo "the incremental backup has a whole table" >&2
  exit 1
fi
"$bin/pg_combinebackup" --output combined full incremental
# pg_verifybackup also reads the WAL of a backup, with pg_waldump.
for backup in full incremental combined; do
  "$bin/pg_verifybackup" --quiet "$backup"
done
for method in gzip:gz lz4:lz4 zstd:zst; do
  ending="${method#*:}"
  method="${method%:*}"
  "$bin/pg_basebackup" --pgdata "server_$method" --checkpoint fast \
    --format tar --compress "server-$method" --wal-method fetch
  "$bin/pg_basebackup" --pgdata "client_$method" --checkpoint fast \
    --format tar --compress "client-$method"
  for backup in "server_$method" "client_$method"; do
    if [[ ! -f "$backup/base.tar.$ending" ]]; then
      echo "$backup has another compression: $(ls "$backup")" >&2
      exit 1
    fi
    "$bin/pg_verifybackup" --quiet "$backup"
  done
done
rm -r server_* client_*

# pg_receivewal stops when it gets something after the end position.
mkdir received
"$bin/psql" --quiet --output /dev/null --command "SELECT pg_switch_wal()"
readonly position="SELECT pg_current_wal_insert_lsn()"
from="$("$bin/psql" --tuples-only --no-align --command "$position")"
expect postgres "UPDATE changes SET value = 1 WHERE id = 2" "UPDATE 1"
to="$("$bin/psql" --tuples-only --no-align --command "$position")"
expect postgres "UPDATE changes SET value = 1 WHERE id = 3" "UPDATE 1"
within_a_minute "$bin/pg_receivewal" --directory received --no-loop \
  --endpos "$to"
for file in received/*.partial; do
  mv "$file" "${file%.partial}"
done
"$bin/pg_waldump" --path received --start "$from" --end "$to" |
  grep "UPDATE" >/dev/null

"$bin/pg_amcheck" --database postgres --heapallindexed

# A replica follows the server, and then takes over.
mkdir "$temporary/replica"
"$bin/pg_basebackup" --pgdata replica --checkpoint fast --write-recovery-conf
"$bin/pg_ctl" --pgdata replica --log replica.log --wait start --options \
  "-c listen_addresses= -c unix_socket_directories=$temporary/replica" >>log
expect postgres "UPDATE changes SET value = 1 WHERE id = 4" "UPDATE 1"
for _ in {1..150}; do
  if [[ "$("$bin/psql" --host "$temporary/replica" --tuples-only --no-align \
    --command "$total")" == "20000|4" ]]; then
    break
  fi
  sleep 0.2
done
expect "host=$temporary/replica dbname=postgres" "$total" "20000|4"
stop
expect "host=$temporary/replica dbname=postgres" "SELECT pg_promote()" "t"
expect "host=$temporary/replica dbname=postgres" \
  "UPDATE changes SET value = 1 WHERE id = 5" "UPDATE 1"
"$bin/pg_ctl" --pgdata replica --wait stop >>log

# The old server gets another change, and then has to follow the new one.
cp -R old rewound
start rewound -c "$keep"
expect postgres "UPDATE changes SET value = 100 WHERE id = 5" "UPDATE 1"
stop
"$bin/pg_rewind" --source-pgdata replica --target-pgdata rewound 2>>log
start rewound
expect postgres "$total" "20000|5"
stop

start combined
expect postgres "$total" "20000|1"
stop

# Damage in a table must not stay unnoticed.
"$bin/pg_checksums" --check --pgdata combined >>log
for directory in full combined; do
  printf 'damage' | dd of="$directory/$table" bs=1 seek=10000 conv=notrunc \
    status=none
done
if "$bin/pg_verifybackup" --quiet full >output 2>&1 ||
  ! grep --quiet "checksum mismatch for file \"$table\"" output; then
  echo "pg_verifybackup did not find the damage: $(<output)" >&2
  exit 1
fi
if "$bin/pg_checksums" --check --pgdata combined >output 2>&1 ||
  ! grep --quiet "checksum verification failed in file" output; then
  echo "pg_checksums did not find the damage: $(<output)" >&2
  exit 1
fi
rm -r full incremental combined replica rewound received

# rejects MESSAGE CONNECTION
rejects() {
  if "$bin/psql" --command "SELECT 1" "$2" >output 2>&1 ||
    ! grep --quiet "$1" output; then
    echo "expected to fail with \"$1\": $(<output)" >&2
    exit 1
  fi
}

# The system trusts the authority of the certificates. On macOS, test.sh sets
# SSL_CERT_FILE instead, and a free PGPORT.
cp "$tls/server.key" "$tls/client.key" .
chmod 600 server.key client.key
start old -c listen_addresses=localhost -c ssl=on \
  -c ssl_ca_file="$tls/ca.crt" -c ssl_cert_file="$tls/server.crt" \
  -c ssl_key_file="$PWD/server.key"
readonly verified="host=localhost dbname=postgres sslrootcert=system"
expect "$verified" "SELECT ssl_is_used(), ssl_version(), ssl_cipher() = cipher
  FROM pg_stat_ssl WHERE pid = pg_backend_pid()" "t|TLSv1.3|t"
expect "$verified sslcert=$tls/client.crt sslkey=client.key" \
  "SELECT ssl_client_dn_field('commonName'), ssl_issuer_field('commonName'),
  value FROM ssl_extension_info() WHERE name = 'subjectAltName'" \
  "app|Test authority|DNS:app"
expect "$verified" "SELECT value = (SELECT string_agg(i::text, ',')
  FROM generate_series(1, 20000) AS i) FROM lz4" "t"
"$bin/pg_dump" --schema-only --dbname "$verified" |
  grep people >/dev/null
rejects "does not match host name" "host=127.0.0.1 sslrootcert=system"
SSL_CERT_FILE=/dev/null SSL_CERT_DIR=/nonexistent \
  rejects "certificate verify failed" "$verified"
# libpq.so.5 or libpq.5.dylib
"$application" "$root"/lib/libpq.* "$verified user=app"
stop

# docs/contents.md has this configuration.
cat >openssl.cnf <<'END'
openssl_conf = openssl_init

[openssl_init]
providers = providers

[providers]
default = enabled
legacy = enabled

[enabled]
activate = 1
END
OPENSSL_CONF="$PWD/openssl.cnf" start old
expect postgres "SELECT convert_from(decrypt(encrypt('old', 'key', 'bf'), 'key',
  'bf'), 'UTF8')" "old"
stop

create new
"$bin/pg_upgrade" --old-bindir "$bin" --new-bindir "$bin" \
  --old-datadir old --new-datadir new --username app --socketdir "$temporary" >>log
start new
expect postgres "$names" "$sorted"
expect restored_zstd "$names" "$sorted"
expect postgres "SELECT pg_column_compression(value), length(value) FROM lz4" \
  "lz4|108893"
stop
echo "works with $system"
