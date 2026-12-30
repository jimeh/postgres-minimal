#!/usr/bin/env bash
# Compiles PostgreSQL and packs the archive. Runs in the build container, where
# build.sh calls it. The paths are fixed, so that they do not change the result.

set -euo pipefail
jobs="$1"
umask 022

echo "Toolchain:"
rpm -q gcc-toolset-14-gcc gcc-toolset-14-binutils glibc-devel make bison flex \
  perl-interpreter

source=/build/source
stage=/build/stage
package=/build/package/postgresql
mkdir -p "$source" "$stage" "$package/bin" "$package/lib"
tar -xf /source.tar.bz2 -C "$source" --strip-components 1
cd "$source"

# DT_RPATH, unlike DT_RUNPATH, wins over LD_LIBRARY_PATH, so an application
# cannot replace libpq by accident. The flags go through configure, because then
# every make uses them. Make turns $$ into $, and the quotes are for its shell.
# shellcheck disable=SC2016
./configure --quiet \
  --prefix=/opt/postgresql \
  --disable-rpath \
  --without-icu \
  --without-readline \
  --without-zlib \
  CPPFLAGS='-D_FORTIFY_SOURCE=2' \
  CFLAGS='-O2 -fPIE -fstack-protector-strong' \
  LDFLAGS='-Wl,-z,relro,-z,now -Wl,--disable-new-dtags' \
  LDFLAGS_EX="-pie -Wl,-rpath,'\$\$ORIGIN/../lib'" \
  LDFLAGS_SL="-Wl,-rpath,'\$\$ORIGIN'"

mapfile -t extensions </repo/build/extensions
make --silent --jobs "$jobs" all
make --silent install-strip DESTDIR="$stage"
for extension in "${extensions[@]}"; do
  make --silent --jobs "$jobs" -C "contrib/$extension" all
  make --silent -C "contrib/$extension" install-strip DESTDIR="$stage"
done

installed="$stage/opt/postgresql"
for program in initdb pg_controldata pg_ctl pg_dump pg_dumpall pg_resetwal \
  pg_restore pg_upgrade postgres psql vacuumdb; do
  cp "$installed/bin/$program" "$package/bin/"
done
# The rest of lib is for compiling other programs, and the libraries of ecpg.
cp "$installed"/lib/*.so "$package/lib/"
rm "$package"/lib/lib{ecpg,ecpg_compat,pgtypes,pq}.so
cp "$installed/lib/libpq.so.5" "$package/lib/"
cp -R "$installed/share" "$package/"
cp COPYRIGHT "$package/"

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

{
  echo "PostgreSQL contains the following code and data with terms of their own."
  while read -r file; do
    printf '\n==== %s ====\n\n' "$file"
    if [[ "$file" == */COPYRIGHT ]]; then
      cat "$file"
    elif ! notice "$file"; then
      echo "$file has no notice, see build/notices" >&2
      exit 1
    fi
  done </repo/build/notices
  printf '\n==== %s ====\n\n' \
    "Snowball stemmers and stop words (src/backend/snowball)"
  cat /repo/build/licenses/snowball.txt
  printf '\n==== %s ====\n\n' \
    "Data of the Unicode character database, its mapping tables, and CLDR"
  cat /repo/build/licenses/unicode.txt
} >"$package/THIRD-PARTY-NOTICES"

tar --create --sort=name --owner=0 --group=0 --numeric-owner \
  --mtime="@$(stat --format=%Y configure)" \
  --directory /build/package postgresql |
  gzip -9 --no-name >/build/postgresql.tar.gz
