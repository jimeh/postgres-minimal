# shellcheck shell=bash disable=SC2034,SC2154
# Shared by the scripts of build/linux and build/macos that compile and check an
# archive: what every archive has. The caller sets repo to this repository.

programs=(initdb pg_amcheck pg_basebackup pg_checksums pg_combinebackup
  pg_controldata pg_ctl pg_dump pg_dumpall pg_receivewal pg_resetwal pg_restore
  pg_rewind pg_upgrade pg_verifybackup pg_waldump postgres psql vacuumdb)

# Shows the output of a command only if it fails.
quietly() {
  local output
  if ! output="$("$@" 2>&1)"; then
    printf '%s\n' "$output" >&2
    return 1
  fi
}

# unpack_libraries SOURCES DIRECTORY
unpack_libraries() {
  local name tag
  while read -r name _ tag _; do
    mkdir -p "$2/$name"
    tar -xf "$1/$name-${tag##*[v-]}.tar.gz" -C "$2/$name" --strip-components 1
  done <"$repo/build/libraries"
}

# copy_licenses UNPACKED DIRECTORY
copy_licenses() {
  cp "$1/openssl/LICENSE.txt" "$2/openssl"
  cp "$1/zlib/LICENSE" "$2/zlib"
  # LICENSE is not about xxHash, which has its terms in its first comment.
  {
    cat "$1/lz4/lib/LICENSE"
    printf '\nlz4 contains xxHash:\n\n'
    sed '/\*\//q' "$1/lz4/lib/xxhash.c"
  } >"$2/lz4"
  # LICENSE is the BSD license. COPYING has the GPL, the other choice.
  cp "$1/zstd/LICENSE" "$2/zstd"
}

# Prints the comments of a source file that state a copyright or a license.
# Comments without code between them belong together.
notice() {
  awk '
    function flush() {
      if (tolower(text) ~ /copyright|public domain|licen[sc]e/) {
        printf "%s", text
        found = 1
      }
      text = ""
    }
    !inside && /^[ \t]*\/\*/ { inside = 1 }
    inside || /^[ \t]*$/ { text = text $0 "\n" }
    !inside && !/^[ \t]*$/ { flush() }
    /\*\// { inside = 0 }
    END { flush(); exit !found }
  ' "$1"
}

# Prints THIRD-PARTY-NOTICES. Runs in the source of PostgreSQL.
# notices LICENSES, the directory of copy_licenses
notices() {
  local file name tag
  echo "PostgreSQL contains the following code and data with terms of their own."
  while read -r file; do
    printf '\n==== %s ====\n\n' "$file"
    if [[ "$file" == */COPYRIGHT ]]; then
      cat "$file"
    elif ! notice "$file"; then
      echo "$file has no notice, see build/notices" >&2
      exit 1
    fi
  done <"$repo/build/notices"
  printf '\n==== %s ====\n\n' \
    "Snowball stemmers and stop words (src/backend/snowball)"
  cat "$repo/build/licenses/snowball.txt"
  printf '\n==== %s ====\n\n' \
    "Data of the Unicode character database, its mapping tables, and CLDR"
  cat "$repo/build/licenses/unicode.txt"

  printf '\n%s\n' "The archive also contains these libraries. OpenSSL is in \
lib/ and inside libpq, and the others are parts of the programs and of pgcrypto."
  while read -r name _ tag _; do
    printf '\n==== %s %s ====\n\n' "$name" "${tag##*[v-]}"
    if [[ "$name" == openssl ]]; then
      printf '%s\n\n' "This build changes the names of the libraries, and the \
paths where they look for certificates."
    elif [[ "$name" == zstd ]]; then
      printf '%s\n\n' "Zstandard has a choice between the BSD license and the \
GPL. It is used here under the BSD license:"
    fi
    cat "$1/$name"
  done <"$repo/build/libraries"
}
