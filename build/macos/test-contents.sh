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

# By default, the tar of macOS hides the files ._* with the attributes of others,
# and applies them when it unpacks. This option shows them. The owner has to be
# the number 0 without a name, and the last line has the format, which is another
# one if the archive has extended headers.
headers="$(tar --options '!mac-ext' -tvvzf "$archive")"
if ! wrong="$(awk '
  /^Archive Format: / {
    format = $0 ~ /^Archive Format: POSIX ustar format,/
    next
  }
  {
    mode = "-rw-r--r--"
    if ($NF ~ /^postgresql\/(bin|lib)\/./) mode = "-rwxr-xr-x"
    if ($NF ~ /\/$/) mode = "drwxr-xr-x"
    time = $6 " " $7 " " $8
    if (NR == 1) first = time
    if (NF != 9 || $1 != mode || $3 " " $4 != "0 0" || time != first ||
      $NF ~ /\/[.]_/) {
      print
      failed = 1
    }
  }
  END {
    if (!format) print "another format than ustar"
    exit failed || !format
  }' <<<"$headers")"; then
  printf 'wrong headers in the archive:\n%s\n' "$wrong" >&2
  exit 1
fi

ending=dylib
libraries='libpq[.]5[.]dylib|lib(crypto|ssl)-postgres-minimal[.]3[.]dylib'
# shellcheck source=build/test-contents.sh
source "$repo/build/test-contents.sh"

# The checkout with the build directory, and the home of who built it.
for text in "$repo" "$HOME" "/Users/$(id -un)"; do
  if found="$(grep -r -a -l -F -e "$text" .)"; then
    fail "files with the text $text: $found"
  fi
done
if other="$(find share COPYRIGHT THIRD-PARTY-NOTICES -type f -print0 |
  xargs -0 file | grep Mach-O)"; then
  fail "programs in the wrong place: $other"
fi

entitlements="<key>com.apple.security.cs.allow-unsigned-executable-memory</key>
<true/>
<key>com.apple.security.cs.disable-library-validation</key>
<true/>"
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
  # plutil sorts the keys.
  granted="$(plutil -convert xml1 -o - - <<<"$granted" |
    sed -n '/<dict>/,/<\/dict>/s/^'$'\t''//p')" || true
  if [[ "$granted" != "$entitlements" ]]; then
    fail "$file does not have exactly the two entitlements"
  fi
done
finish Mach-O "$checked"
