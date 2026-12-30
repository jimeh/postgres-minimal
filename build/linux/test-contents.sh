#!/usr/bin/env bash
# Checks the files of an archive. Runs in the build container, for test.sh.

set -euo pipefail

readonly max_glibc=2.28
readonly programs="initdb pg_amcheck pg_basebackup pg_checksums \
pg_combinebackup pg_controldata pg_ctl pg_dump pg_dumpall pg_receivewal \
pg_resetwal pg_restore pg_rewind pg_upgrade pg_verifybackup pg_waldump postgres \
psql vacuumdb"
# These have no functions for SQL, and so no control file.
readonly modules="auth_delay auto_explain passwordcheck pg_overexplain \
pg_plan_advice"

failed=0
fail() {
  echo "$*" >&2
  failed=1
}

list="$(tar --list --gzip --file /archive.tar.gz)"
allowed='^postgresql/(
|COPYRIGHT|THIRD-PARTY-NOTICES
|(bin|lib|share|share/extension|share/tsearch_data|share/timezonesets)/
|bin/[a-z_]+
|lib/[a-z0-9_]+[.]so|lib/libpq[.]so[.]5
|lib/lib(crypto|ssl)-postgres-minimal[.]so[.]3
|share/[a-z_]+([.]conf)?[.](bki|sql|sample|txt)
|share/extension/[a-z_]+([.]control|--[0-9.-]+[.]sql)
|share/timezone/.*
|share/timezonesets/[A-Za-z]+([.]txt)?
|share/tsearch_data/[a-z_]+[.](affix|dict|rules|stop|syn|ths)
)$'
if unexpected="$(grep --extended-regexp --invert-match \
  "${allowed//$'\n'/}" <<<"$list")"; then
  fail "unexpected files:"$'\n'"$unexpected"
fi

mkdir /tmp/unpacked
tar --extract --same-permissions --gzip --file /archive.tar.gz \
  --directory /tmp/unpacked
cd /tmp/unpacked/postgresql

if [[ ! -s COPYRIGHT || ! -s THIRD-PARTY-NOTICES ]]; then
  fail "a license file is missing"
fi
for text in "==== openssl " "==== zlib " "==== lz4 " "==== zstd " \
  "Apache License" "xxHash - Extremely Fast Hash algorithm"; do
  if ! grep --quiet --fixed-strings "$text" THIRD-PARTY-NOTICES; then
    fail "THIRD-PARTY-NOTICES does not have: $text"
  fi
done

if [[ "$(ls bin)" != "$(tr ' ' '\n' <<<"$programs")" ]]; then
  fail "unexpected or missing programs: $(ls bin)"
fi
while read -r extension; do
  names="$extension"
  if [[ "$extension" == spi ]]; then
    names="autoinc insert_username moddatetime refint"
  fi
  for name in $names; do
    module="$name"
    if [[ " $modules " != *" $name "* ]]; then
      # shellcheck disable=SC2016
      module="$(sed -n "s|^module_pathname = '\$libdir/\(.*\)'|\1|p" \
        "share/extension/$name.control")" || true
    fi
    if [[ -z "$module" || ! -f "lib/$module.so" ]]; then
      fail "the extension $name is incomplete"
    fi
  done
done </repo/build/extensions
if [[ -n "$(find . -perm /6022)" ]]; then
  fail "files that others can write, or with special rights"
fi

files="$(find . -type f)"
checked=0
while read -r file; do
  if ! header="$(readelf --file-header "$file" 2>/dev/null)"; then
    if [[ "$file" == ./bin/* || "$file" == ./lib/* ]]; then
      fail "$file is not an ELF file"
    fi
    continue
  fi
  checked=$((checked + 1))
  dynamic="$(readelf --dynamic --wide "$file")"

  private='inflate|deflate|LZ4_|ZSTD_'
  if [[ "$file" == ./lib/libpq.so.5 ]]; then
    private+='|(SSL|TLS|EVP|X509|OPENSSL|CRYPTO|ERR)_'
    if [[ "$dynamic" == *"[libcrypto"* || "$dynamic" == *"[libssl"* ]]; then
      fail "$file uses a shared OpenSSL, which an application can replace"
    fi
  fi
  if nm --dynamic --defined-only "$file" |
    grep --extended-regexp " ($private)" >/dev/null; then
    fail "$file exports the functions of a static library"
  fi

  while read -r library; do
    case "$library" in
    "" | libc.so.6 | libm.so.6 | libdl.so.2 | libpthread.so.0 | librt.so.1) ;;
    ld-linux-x86-64.so.2 | ld-linux-aarch64.so.1) ;;
    libpq.so.5 | libcrypto-postgres-minimal.so.3 | libssl-postgres-minimal.so.3)
      # shellcheck disable=SC2016
      case "$file" in
      ./bin/*) rpath='$ORIGIN/../lib' ;;
      *) rpath='$ORIGIN' ;;
      esac
      if ! grep --quiet --fixed-strings \
        "(RPATH)              Library rpath: [$rpath]" <<<"$dynamic"; then
        fail "$file does not have the DT_RPATH $rpath"
      fi
      ;;
    *) fail "$file needs $library" ;;
    esac
  done <<<"$(sed -n 's/.*(NEEDED).*\[\(.*\)\]$/\1/p' <<<"$dynamic")"

  glibc="$(readelf --version-info --wide "$file" |
    sed -n 's/.*Name: GLIBC_\([0-9.]*\) .*/\1/p' | sort -V | tail -n 1)"
  if [[ "$(printf '%s\n' "$glibc" "$max_glibc" | sort -V | tail -n 1)" != "$max_glibc" ]]; then
    fail "$file needs glibc $glibc, newer than $max_glibc"
  fi

  if [[ "$header" != *"DYN ("* || "$dynamic" != *" NOW"* ]] ||
    ! readelf --program-headers --wide "$file" |
    grep GNU_RELRO >/dev/null; then
    fail "$file is not position independent, or without RELRO or bind now"
  fi
  if readelf --section-headers --wide "$file" | grep ' [.]symtab ' >/dev/null; then
    fail "$file is not stripped"
  fi
done <<<"$files"

if [[ "$checked" -lt 20 ]]; then
  fail "found only $checked ELF files"
fi
if [[ "$failed" -ne 0 ]]; then
  exit 1
fi
echo "$(wc -l <<<"$list") entries and $checked ELF files are right"
