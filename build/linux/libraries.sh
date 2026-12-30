#!/usr/bin/env bash
# Compiles the libraries of build/libraries into /build/libraries. Runs in the
# build container, for compile.sh.

set -euo pipefail
jobs="$1"
prefix=/build/libraries
mkdir -p "$prefix/lib" "$prefix/include" "$prefix/licenses"

while read -r name _ tag _; do
  mkdir -p "/build/$name"
  tar -xf "/sources/$name-${tag##*[v-]}.tar.gz" -C "/build/$name" \
    --strip-components 1
done </repo/build/libraries

# Shows the output of a command only if it fails.
quietly() {
  if ! "$@" >/tmp/output 2>&1; then
    cat /tmp/output >&2
    return 1
  fi
}

flags='-O2 -fPIC -fstack-protector-strong -D_FORTIFY_SOURCE=2'

# The compression libraries are static, because only programs and pgcrypto need
# them, and never an application that loads libpq.
cd /build/zlib
CFLAGS="$flags" quietly ./configure --static --prefix="$prefix"
quietly make --jobs "$jobs" libz.a
cp libz.a "$prefix/lib/"
cp zlib.h zconf.h "$prefix/include/"
cp LICENSE "$prefix/licenses/zlib"

cd /build/lz4
quietly make --jobs "$jobs" -C lib CFLAGS="$flags" liblz4.a
cp lib/liblz4.a "$prefix/lib/"
cp lib/lz4.h lib/lz4hc.h lib/lz4frame.h "$prefix/include/"
# LICENSE is not about xxHash, which has its terms in its first comment.
{
  cat lib/LICENSE
  printf '\nlz4 contains xxHash:\n\n'
  sed '/\*\//q' lib/xxhash.c
} >"$prefix/licenses/lz4"

cd /build/zstd
quietly make --jobs "$jobs" -C lib CFLAGS="$flags" libzstd.a-mt
cp lib/libzstd.a "$prefix/lib/"
cp lib/zstd.h lib/zstd_errors.h "$prefix/include/"
# LICENSE is the BSD license. COPYING has the GPL, the other choice.
cp LICENSE "$prefix/licenses/zstd"

# The server and sslinfo must use the same OpenSSL, so they need the shared
# libraries. The static ones are for libpq.
cd /build/openssl
# The certificates of the system are in a file on RHEL, and in a directory on new
# versions of Fedora, and on Debian, SUSE, Arch, and others. OpenSSL looks at all.
sed -i \
  -e 's|^\(#define X509_CERT_FILE\) OPENSSLDIR .*|\1 "/etc/pki/tls/cert.pem"|' \
  -e 's|^\(#define X509_CERT_DIR\) OPENSSLDIR .*|\1 "/etc/ssl/certs:/etc/pki/tls/certs"|' \
  include/internal/common.h
if [[ "$(grep -c '"/etc/pki/tls/cert.pem"\|"/etc/ssl/certs:' \
  include/internal/common.h)" != 2 ]]; then
  echo "OpenSSL defines the paths of the certificates in another way" >&2
  exit 1
fi
# OpenSSL reads its configuration from openssldir. Only root can create this
# one, and it is not the file of the system, which is for another version.
#
# The build date in the library is the one of the source.
SOURCE_DATE_EPOCH="$(stat --format=%Y VERSION.dat)"
export SOURCE_DATE_EPOCH
# shellcheck disable=SC2016
quietly ./Configure --config=/repo/build/linux/openssl.conf \
  "postgres-minimal-$(uname -m)" \
  --prefix=/etc/postgres-minimal --openssldir=/etc/postgres-minimal \
  --libdir=lib --release \
  no-apps no-docs no-engine no-module no-quic no-tests \
  CFLAGS='-O2 -fstack-protector-strong' CPPFLAGS='-D_FORTIFY_SOURCE=2' \
  LDFLAGS='-Wl,-z,relro,-z,now -Wl,--disable-new-dtags -Wl,-rpath,\$$ORIGIN'
quietly make --jobs "$jobs" build_libs
quietly make install_dev DESTDIR=/build/openssl-stage
cp -P /build/openssl-stage/etc/postgres-minimal/lib/lib* "$prefix/lib/"
cp -R /build/openssl-stage/etc/postgres-minimal/include/openssl \
  "$prefix/include/"
cp LICENSE.txt "$prefix/licenses/openssl"
