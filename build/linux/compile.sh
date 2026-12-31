#!/usr/bin/env bash
# Compiles PostgreSQL and packs the archive. Runs in the build container, where
# build.sh calls it. The paths are fixed, so that they do not change the result.

set -euo pipefail
version="$1"
jobs="$2"
umask 022
repo=/repo
# shellcheck source=build/package.sh
source "$repo/build/package.sh"

echo "Toolchain:"
rpm -q gcc-toolset-14-gcc gcc-toolset-14-binutils glibc-devel make bison flex \
  perl-interpreter

source=/build/source
stage=/build/stage
package=/build/package/postgresql
mkdir -p "$source" "$stage" "$package/bin" "$package/lib"
bash /repo/build/linux/libraries.sh "$jobs"
libraries=/build/libraries
# The programs that the build runs find OpenSSL here.
export LD_LIBRARY_PATH="$libraries/lib"

tar -xf "/sources/postgresql-$version.tar.bz2" -C "$source" --strip-components 1
cd "$source"

# DT_RPATH, unlike DT_RUNPATH, wins over LD_LIBRARY_PATH, so an application
# cannot replace libpq by accident. The static libraries stay invisible, so that
# an extension from elsewhere uses its own ones. The flags go through configure,
# because then every make uses them. Make turns $$ into $, and the quotes are for
# its shell.
# shellcheck disable=SC2016
./configure --quiet \
  --prefix=/opt/postgresql \
  --disable-rpath \
  --without-icu \
  --without-readline \
  --with-lz4 \
  --with-ssl=openssl \
  --with-zstd \
  --with-includes="$libraries/include" \
  --with-libraries="$libraries/lib" \
  LZ4_CFLAGS=' ' LZ4_LIBS='-llz4' \
  ZSTD_CFLAGS=' ' ZSTD_LIBS='-lzstd -lpthread' \
  CPPFLAGS='-D_FORTIFY_SOURCE=2' \
  CFLAGS='-O2 -fPIE -fstack-protector-strong' \
  LDFLAGS='-Wl,-z,relro,-z,now -Wl,--disable-new-dtags -Wl,--exclude-libs,libz.a:liblz4.a:libzstd.a' \
  LDFLAGS_EX="-pie -Wl,-rpath,'\$\$ORIGIN/../lib'" \
  LDFLAGS_SL="-Wl,-rpath,'\$\$ORIGIN'"

# libpq has an OpenSSL of its own inside. An application can export functions with
# the same names, as Node.js does, and they win over those of any shared library.
# OpenSSL is made to stay loaded until the process ends, so libpq stays too.
make --silent --jobs "$jobs" -C src/interfaces/libpq all \
  SHLIB_LINK="$libraries/lib/libssl.a $libraries/lib/libcrypto.a \
-ldl -lm -lpthread -Wl,-z,defs,-z,nodelete"

mapfile -t extensions </repo/build/extensions
make --silent --jobs "$jobs" all
make --silent install-strip DESTDIR="$stage"
for extension in "${extensions[@]}"; do
  make --silent --jobs "$jobs" -C "contrib/$extension" all
  make --silent -C "contrib/$extension" install-strip DESTDIR="$stage"
done

installed="$stage/opt/postgresql"
for program in "${programs[@]}"; do
  cp "$installed/bin/$program" "$package/bin/"
done
# The rest of lib is for compiling other programs, and the libraries of ecpg.
cp "$installed"/lib/*.so "$package/lib/"
rm "$package"/lib/lib{ecpg,ecpg_compat,pgtypes,pq}.so
cp "$installed/lib/libpq.so.5" "$package/lib/"
for library in crypto ssl; do
  file="$package/lib/lib$library-postgres-minimal.so.3"
  cp "$libraries/lib/${file##*/}" "$file"
  strip --strip-unneeded "$file"
done
cp -R "$installed/share" "$package/"
rm -r "$package/share/doc"
cp COPYRIGHT "$package/"
notices "$libraries/licenses" >"$package/THIRD-PARTY-NOTICES"

tar --create --sort=name --owner=0 --group=0 --numeric-owner \
  --mtime="@$(stat --format=%Y configure)" \
  --directory /build/package postgresql |
  gzip -9 --no-name >/build/postgresql.tar.gz
