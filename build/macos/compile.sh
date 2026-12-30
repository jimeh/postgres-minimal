#!/bin/bash
# Compiles PostgreSQL in the directory BUILD and packs the archive. build.sh calls
# it in a clean environment.
# compile.sh VERSION JOBS BUILD

set -euo pipefail
version="$1"
jobs="$2"
build="$3"
umask 022
repo="$(pwd -P)"
source build/macos/common.sh
source build/package.sh
export MACOSX_DEPLOYMENT_TARGET="$oldest_macos"
# With Rosetta, the compiler would choose arm64.
CC="cc -arch $(uname -m)"
export CC

echo "Toolchain:"
echo "macOS $(sw_vers -productVersion), SDK $(xcrun --show-sdk-version)"
for tool in cc make bison flex; do
  "$tool" --version | sed -n 1p
done

source="$build/source"
stage="$build/stage"
package="$build/package/postgresql"
libraries="$build/libraries"
mkdir -p "$source" "$stage" "$package/bin" "$package/lib"
/bin/bash build/macos/libraries.sh "$jobs" "$build"

tar -xf "$repo/.build/sources/postgresql-$version.tar.bz2" -C "$source" \
  --strip-components 1
cd "$source"

# libpq must never end the process of an application. PostgreSQL's build checks
# this, and rejects every function with "exit" in its name. The OpenSSL inside
# libpq uses atexit, which is harmless, so the check allows exactly this name.
check=src/interfaces/libpq/libpq_check.pl
sed -i '' 's@next if /__cxa_atexit/;@next if /__cxa_atexit|: _atexit$/;@' "$check"
# shellcheck disable=SC2016
if [[ "$(grep -c 'next if /__cxa_atexit|: _atexit$/;' "$check")" != 1 ]] ||
  [[ "$(grep -c '^	$(PERL) $(srcdir)/libpq_check.pl --input_file $< ' \
    src/interfaces/libpq/Makefile)" != 1 ]]; then
  echo "PostgreSQL checks the functions that libpq calls in another way" >&2
  exit 1
fi

# The paths of the libraries are only in the environment, because the server shows
# the options of configure. For the same reason, there is no path of the SDK.
#
# A function that is newer than the oldest macOS gives a weak import, and the
# linker rejects it. The names of the libraries change below, and that needs
# space in the headers.
export CPATH="$libraries/include" LIBRARY_PATH="$libraries/lib"
rpath='-Wl,-rpath,@loader_path/../lib'
./configure --quiet \
  --prefix=/opt/postgresql \
  --disable-rpath \
  --without-icu \
  --without-readline \
  --with-lz4 \
  --with-ssl=openssl \
  --with-zstd \
  PG_SYSROOT=none \
  LZ4_CFLAGS=' ' LZ4_LIBS='-llz4' \
  ZSTD_CFLAGS=' ' ZSTD_LIBS='-lzstd' \
  CPPFLAGS='-D_FORTIFY_SOURCE=2' \
  CFLAGS='-O2 -fstack-protector-strong' \
  LDFLAGS='-Wl,-headerpad_max_install_names -Wl,-no_weak_imports' \
  LDFLAGS_EX="$rpath" \
  LDFLAGS_SL="$rpath"

# libpq has an OpenSSL of its own inside, as on Linux. OpenSSL makes sure that
# libpq stays loaded until the process ends, as soon as it is in use.
make --silent --jobs "$jobs" -C src/interfaces/libpq all \
  SHLIB_LINK="$libraries/lib/libssl.a $libraries/lib/libcrypto.a"
make --silent --jobs "$jobs" all
make --silent install DESTDIR="$stage"
while read -r extension; do
  make --silent --jobs "$jobs" -C "contrib/$extension" all
  make --silent -C "contrib/$extension" install DESTDIR="$stage"
done <"$repo/build/extensions"

installed="$stage/opt/postgresql"
for program in "${programs[@]}"; do
  cp "$installed/bin/$program" "$package/bin/"
done
# The rest of lib is for compiling other programs, and the libraries of ecpg.
cp "$installed"/lib/*.dylib "$package/lib/"
rm "$package"/lib/lib{ecpg,ecpg_compat,pgtypes}.*
rm "$package/lib/libpq.dylib"

# During the build, programs find the libraries by their absolute paths. In the
# archive, they find them relative to their own path.
names=(-change /opt/postgresql/lib/libpq.5.dylib @rpath/libpq.5.dylib)
for library in crypto ssl; do
  name="lib$library-postgres-minimal.3.dylib"
  cp "$libraries/lib/$name" "$package/lib/"
  names+=(-change "$libraries/lib/$name" "@rpath/$name")
done
for name in libpq.5 lib{crypto,ssl}-postgres-minimal.3; do
  quietly install_name_tool -id "@rpath/$name.dylib" "$package/lib/$name.dylib"
done
for file in "$package"/{bin,lib}/*; do
  quietly install_name_tool "${names[@]}" "$file"
  quietly strip -x "$file"
done

cp -R "$installed/share" "$package/"
rm -r "$package/share/doc"
cp COPYRIGHT "$package/"
touch -r configure "$package/COPYRIGHT"
notices "$libraries/licenses" >"$package/THIRD-PARTY-NOTICES"

quietly sign "$package" -
pack "$build/package" "$build/postgresql.tar.gz"

# The programs of the regression tests stay here. They need the path of libpq,
# because macOS removes DYLD_LIBRARY_PATH when it starts /bin/sh.
for directory in regress isolation; do
  make --silent --jobs "$jobs" -C "src/test/$directory" all
done
for file in src/test/regress/pg_regress src/test/isolation/isolationtester \
  src/test/isolation/pg_isolation_regress; do
  quietly install_name_tool -change /opt/postgresql/lib/libpq.5.dylib \
    "$source/src/interfaces/libpq/libpq.5.dylib" "$file"
  quietly codesign --force --sign - "$file"
done
