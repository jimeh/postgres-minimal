#!/bin/bash
# Checks the files of an archive for the architecture ARCH, arm64 or x86_64. Does
# not run any of its programs, so the architecture can be another one.

set -euo pipefail

if [[ $# -ne 3 ]]; then
  echo "usage: $0 ARCHIVE ARCH TEMPORARY, with absolute paths" >&2
  exit 2
fi
archive="$1"
arch="$2"
temporary="$3"
repo="$(cd "$(dirname "$0")/../.." && pwd -P)"
export LC_ALL=C
# shellcheck source=build/macos/common.sh
source "$repo/build/macos/common.sh"

# The tar of macOS hides some of what is wrong, such as the files ._* with the
# attributes of others. So this reads the headers themselves, before anything
# unpacks the archive.
# shellcheck disable=SC2016
if ! headers="$(gunzip --stdout "$archive" | perl -e '
  use strict; use warnings;
  binmode STDIN;
  $/ = \512;
  my ($failed, $time) = (0);
  while (defined(my $block = <STDIN>)) {
    next if $block !~ /[^\0]/;
    my ($name, $mode, $uid, $gid, $size, $mtime, $type, $user, $group, $prefix)
      = unpack "Z100 Z8 Z8 Z8 Z12 Z12 x8 a1 x100 x8 Z32 Z32 x16 Z155", $block;
    ($size, $mtime) = (oct $size, oct $mtime);
    $name = "$prefix/$name" if $prefix ne "";
    $time = $mtime if !defined $time;
    my $right = $type eq "5" || $name =~ m{^postgresql/(bin|lib)/} ? 0755 : 0644;
    my @wrong;
    push @wrong, "type $type" if $type !~ /^[05]$/;
    push @wrong, "name" if $name =~ m{(^|/)\._};
    push @wrong, "mode $mode" if oct $mode != $right;
    push @wrong, "owner" if oct $uid || oct $gid || "$user$group" ne "";
    push @wrong, "time" if $mtime != $time;
    if (@wrong) { print "$name: @wrong\n"; $failed = 1 }
    <STDIN> for 1 .. int(($size + 511) / 512);
  }
  exit $failed')"; then
  printf 'wrong headers in the archive:\n%s\n' "$headers" >&2
  exit 1
fi

ending=dylib
libraries='libpq[.]5[.]dylib|lib(crypto|ssl)-postgres-minimal[.]3[.]dylib'
# shellcheck source=build/test-contents.sh
source "$repo/build/test-contents.sh"

# The checkout with the build directory, and the person or runner that built it.
for text in "$repo" "$HOME" "$(id -un)"; do
  if found="$(grep -r -a -l -w -F -e "$text" .)"; then
    fail "files with the text $text: $found"
  fi
done
if other="$(find share COPYRIGHT THIRD-PARTY-NOTICES -type f -print0 |
  xargs -0 file | grep Mach-O)"; then
  fail "programs in the wrong place: $other"
fi

entitlements="$(plutil -convert xml1 -o - \
  "$repo/build/macos/entitlements.plist")"
checked=0
for file in bin/* lib/*; do
  if ! archs="$(lipo -archs "$file" 2>/dev/null)"; then
    fail "$file is not a Mach-O file"
    continue
  fi
  checked=$((checked + 1))
  if [[ "$archs" != "$arch" ]]; then
    fail "$file is for $archs"
  fi
  # Lines such as "LC_RPATH @loader_path/../lib".
  commands="$(otool -l "$file" | awk '
    $1 == "cmd" { command = $2 }
    command ~ /DYLIB$|^LC_RPATH$/ && ($1 == "name" || $1 == "path") {
      sub(/^ *(name|path) /, "")
      sub(/ \(offset [0-9]+\)$/, "")
      print command, $0
    }
    $1 == "minos" { print "minos", $2 }')"
  symbols="$(nm -m "$file")"

  if [[ "$(grep '^minos ' <<<"$commands")" != "minos $oldest_macos" ]]; then
    fail "$file is not for macOS $oldest_macos"
  fi
  if [[ "$(grep '^LC_RPATH ' <<<"$commands")" != "LC_RPATH @loader_path/../lib" ]]; then
    fail "$file does not have exactly the rpath @loader_path/../lib"
  fi
  while read -r command library; do
    case "$library" in
    /usr/lib/libSystem.B.dylib) ;;
    @rpath/libpq.5.dylib) ;;
    @rpath/libcrypto-postgres-minimal.3.dylib) ;;
    @rpath/libssl-postgres-minimal.3.dylib) ;;
    *) fail "$file needs $library" ;;
    esac
    if [[ "$command" == LC_ID_DYLIB && "$library" != "@rpath/${file#lib/}" ]]; then
      fail "$file has the name $library"
    fi
  done <<<"$(grep 'DYLIB ' <<<"$commands")"
  if grep '(undefined) weak' <<<"$symbols" >/dev/null; then
    fail "$file has weak imports, of something newer than macOS $oldest_macos"
  fi

  private='inflate|deflate|LZ4_|ZSTD_'
  if [[ "$file" == lib/libpq.5.dylib ]]; then
    private+='|(SSL|TLS|EVP|X509|OPENSSL|CRYPTO|ERR)_'
    if [[ "$commands" == *"/libcrypto"* || "$commands" == *"/libssl"* ]]; then
      fail "$file uses a shared OpenSSL"
    fi
  fi
  if grep -v '(undefined)' <<<"$symbols" |
    grep -E " external _($private)" >/dev/null; then
    fail "$file exports the functions of a static library"
  fi
  if grep ' non-external ' <<<"$symbols" >/dev/null; then
    fail "$file is not stripped"
  fi
  case "$file" in
  lib/libpq.5.dylib | lib/libcrypto-*)
    if ! grep -a -q -F /etc/ssl/cert.pem "$file"; then
      fail "$file does not look for the certificates of macOS"
    fi
    ;;
  esac

  if ! problem="$(codesign --verify --strict "$file" 2>&1)"; then
    fail "the signature is not valid: $problem"
  fi
  signature="$(codesign --display --verbose=2 "$file" 2>&1)" || true
  granted="$(codesign --display --entitlements - --xml "$file" 2>/dev/null)" ||
    true
  if [[ "$file" == lib/* ]]; then
    if [[ -n "$granted" ]]; then
      fail "$file has entitlements, which only programs need"
    fi
    continue
  fi
  if ! otool -hv "$file" | grep ' EXECUTE .* PIE' >/dev/null; then
    fail "$file is not position independent"
  fi
  if ! grep -E '^CodeDirectory .* flags=[^ ]*[(,]runtime[,)]' <<<"$signature" \
    >/dev/null; then
    fail "$file does not have the hardened runtime"
  fi
  if [[ "$(plutil -convert xml1 -o - - <<<"$granted" 2>&1)" != "$entitlements" ]]; then
    fail "$file has other entitlements than build/macos/entitlements.plist"
  fi
done
finish Mach-O "$checked"
