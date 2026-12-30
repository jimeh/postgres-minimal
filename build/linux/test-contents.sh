#!/usr/bin/env bash
# Checks the files of an archive. Runs in the build container, for test.sh.

set -euo pipefail

readonly max_glibc=2.28

repo=/repo
archive=/archive.tar.gz
temporary=/tmp
ending=so
libraries='libpq[.]so[.]5|lib(crypto|ssl)-postgres-minimal[.]so[.]3'
# shellcheck source=build/test-contents.sh
source "$repo/build/test-contents.sh"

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

finish ELF "$checked"
