#!/bin/bash
# Compiles the libraries of build/libraries into BUILD/libraries, for compile.sh.
# libraries.sh JOBS BUILD

set -euo pipefail
jobs="$1"
build="$2"
repo="$(pwd -P)"
source build/package.sh
prefix="$build/libraries"
mkdir -p "$prefix/lib" "$prefix/include" "$prefix/licenses"

unpack_libraries "$repo/.build/sources" "$build"
copy_licenses "$build" "$prefix/licenses"

# The compression libraries are static, as on Linux. The linker of macOS cannot
# hide their functions, so the compiler does. lz4 and zstd ask for visible ones,
# unless these macros are empty.
flags='-O2 -fvisibility=hidden -fstack-protector-strong -D_FORTIFY_SOURCE=2'

cd "$build/zlib"
CFLAGS="$flags" quietly ./configure --static --prefix="$prefix"
quietly make --jobs "$jobs" libz.a
cp libz.a "$prefix/lib/"
cp zlib.h zconf.h "$prefix/include/"

cd "$build/lz4"
quietly make --jobs "$jobs" -C lib liblz4.a \
  CFLAGS="$flags -DLZ4LIB_VISIBILITY= -DLZ4FLIB_VISIBILITY="
cp lib/liblz4.a "$prefix/lib/"
cp lib/lz4.h lib/lz4hc.h lib/lz4frame.h "$prefix/include/"

cd "$build/zstd"
quietly make --jobs "$jobs" -C lib libzstd.a-mt \
  CFLAGS="$flags -DZSTDLIB_VISIBLE= -DZSTDERRORLIB_VISIBLE= -DZDICTLIB_VISIBLE="
cp lib/libzstd.a "$prefix/lib/"
cp lib/zstd.h lib/zstd_errors.h "$prefix/include/"

# The shared libraries are for the server and its extensions, and the static ones
# are for libpq, as on Linux.
cd "$build/openssl"
# macOS has the certificates that it trusts in this file. The directory is empty,
# but an administrator can use it.
sed -i '' \
  -e 's|^\(#define X509_CERT_FILE\) OPENSSLDIR .*|\1 "/etc/ssl/cert.pem"|' \
  -e 's|^\(#define X509_CERT_DIR\) OPENSSLDIR .*|\1 "/etc/ssl/certs"|' \
  include/internal/common.h
if [[ "$(grep -c -E '"/etc/ssl/(cert.pem|certs)"$' \
  include/internal/common.h)" != 2 ]]; then
  echo "OpenSSL defines the paths of the certificates in another way" >&2
  exit 1
fi
# As on Linux, OpenSSL reads its configuration from a directory that only root can
# create, and the build date in the library is the one of the source.
SOURCE_DATE_EPOCH="$(stat -f %m VERSION.dat)"
export SOURCE_DATE_EPOCH
quietly perl ./Configure --config="$repo/build/macos/openssl.conf" \
  "postgres-minimal-$(uname -m)" \
  --prefix=/etc/postgres-minimal --openssldir=/etc/postgres-minimal \
  --libdir=lib --release \
  no-apps no-docs no-engine no-module no-quic no-tests \
  CFLAGS='-O2 -fstack-protector-strong' CPPFLAGS='-D_FORTIFY_SOURCE=2' \
  LDFLAGS='-Wl,-headerpad_max_install_names -Wl,-no_weak_imports -Wl,-rpath,@loader_path/../lib'
quietly make --jobs "$jobs" build_libs
quietly make install_dev DESTDIR="$build/openssl-stage"
cp -RP "$build"/openssl-stage/etc/postgres-minimal/lib/lib* "$prefix/lib/"
cp -R "$build/openssl-stage/etc/postgres-minimal/include/openssl" \
  "$prefix/include/"

# The programs that the build runs find the libraries by these paths. macOS
# removes DYLD_LIBRARY_PATH when it starts /bin/sh, so that is not an option.
# compile.sh changes the paths in the files that it packs.
crypto=libcrypto-postgres-minimal.3.dylib
ssl=libssl-postgres-minimal.3.dylib
cd "$prefix/lib"
chmod u+w "$crypto" "$ssl"
quietly install_name_tool -id "$prefix/lib/$crypto" "$crypto"
quietly install_name_tool -id "$prefix/lib/$ssl" \
  -change "/etc/postgres-minimal/lib/$crypto" "$prefix/lib/$crypto" "$ssl"
quietly codesign --force --sign - "$crypto" "$ssl"
