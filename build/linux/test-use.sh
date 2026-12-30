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
# Ends the server without a checkpoint, so that the next start reads the WAL.
crash() {
  kill -QUIT "$server"
  wait "$server" || true
  server=""
}
finish() {
  local status=$?
  if [[ "$status" -ne 0 ]]; then
    stop || true
    cat log >&2
  fi
}
trap finish EXIT

# start DIRECTORY [OPTION...]
start() {
  "$bin/postgres" -D "$1" -c listen_addresses= -c unix_socket_directories=/tmp \
    "${@:2}" >>log 2>&1 &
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
    "statically linked|linux-vdso|/ld-linux-|/(libc|libm|libdl|libpthread|librt)[.]so|$root/(bin/[.][.]/)?lib/lib(pq[.]so[.]5|(crypto|ssl)-postgres-minimal[.]so[.]3)" \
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
  position="$("$bin/psql" --tuples-only --no-align \
    --command "SELECT pg_current_wal_insert_lsn()")"
  PGOPTIONS="-c wal_compression=$method" expect postgres \
    "UPDATE wal_$method SET value = 2" "UPDATE 1"
  expect postgres "SELECT count(*) > 0
    FROM pg_get_wal_block_info('$position', pg_current_wal_insert_lsn())
    WHERE 'COMPRESS_${method^^}' = ANY (block_fpi_info)" "t"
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

# Backups of the whole server. pg_verifybackup also reads the WAL of a backup.
# pg_rewind needs the WAL since the last checkpoint that both servers have.
readonly keep="wal_keep_size=64MB"
start old -c summarize_wal=on -c "$keep"
expect postgres "CREATE TABLE changes AS SELECT 1 AS value" "SELECT 1"
"$bin/pg_basebackup" --pgdata full --checkpoint fast
expect postgres "UPDATE changes SET value = 2" "UPDATE 1"
"$bin/pg_basebackup" --pgdata incremental --checkpoint fast \
  --incremental full/backup_manifest
"$bin/pg_combinebackup" --output combined full incremental
for backup in full incremental combined; do
  "$bin/pg_verifybackup" --quiet "$backup"
done
for method in gzip lz4 zstd; do
  "$bin/pg_basebackup" --pgdata "tar_$method" --checkpoint fast --format tar \
    --compress "server-$method"
  "$bin/pg_verifybackup" --quiet "tar_$method"
done

mkdir received
position="$("$bin/psql" --tuples-only --no-align \
  --command "SELECT pg_current_wal_flush_lsn()")"
"$bin/pg_receivewal" --directory received --no-loop --endpos "$position"
if [[ -z "$(ls received)" ]]; then
  echo "pg_receivewal wrote nothing" >&2
  exit 1
fi
"$bin/pg_amcheck" --database postgres --heapallindexed
"$bin/pg_basebackup" --pgdata replica --checkpoint fast
stop
"$bin/pg_checksums" --check --pgdata old >>log
start combined
expect postgres "SELECT value FROM changes" "2"
stop

# The replica takes over. The old server had other changes since then, and has to
# follow the new one.
cp -R old rewound
touch replica/standby.signal
start replica
expect postgres "SELECT pg_promote()" "t"
expect postgres "UPDATE changes SET value = 3" "UPDATE 1"
stop
start rewound -c "$keep"
expect postgres "UPDATE changes SET value = 4" "UPDATE 1"
stop
"$bin/pg_rewind" --source-pgdata replica --target-pgdata rewound 2>>log
start rewound
expect postgres "SELECT value FROM changes" "3"
stop
rm -r full incremental combined replica rewound received tar_*

# rejects MESSAGE CONNECTION
rejects() {
  if "$bin/psql" --command "SELECT 1" "$2" >output 2>&1 ||
    ! grep --quiet "$1" output; then
    echo "expected to fail with \"$1\": $(<output)" >&2
    exit 1
  fi
}

# The system of this container trusts the authority of the certificates.
cp /tls/server.key /tls/client.key .
chmod 600 server.key client.key
start old -c listen_addresses=localhost -c ssl=on -c ssl_ca_file=/tls/ca.crt \
  -c ssl_cert_file=/tls/server.crt -c ssl_key_file="$PWD/server.key"
readonly verified="host=localhost dbname=postgres sslrootcert=system"
expect "$verified" "SELECT ssl_is_used(), ssl_version(), ssl_cipher() = cipher
  FROM pg_stat_ssl WHERE pid = pg_backend_pid()" "t|TLSv1.3|t"
expect "$verified sslcert=/tls/client.crt sslkey=client.key" \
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
/application/test-application "$root/lib/libpq.so.5" "$verified user=app"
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
  --old-datadir old --new-datadir new --username app --socketdir /tmp >>log
start new
expect postgres "$names" "$sorted"
expect restored_zstd "$names" "$sorted"
expect postgres "SELECT pg_column_compression(value), length(value) FROM lz4" \
  "lz4|108893"
stop
echo "works with $(ldd --version | head -n 1)"
