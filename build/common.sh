# shellcheck shell=bash disable=SC2034
# Shared by build/linux and build/macos, on the machine that builds or tests.
# Sets the variables that name one build. The caller sets system, and
# arguments if it has more than the major version.

if [[ $# -ne 1 || ! "$1" =~ ^[0-9]+$ || ! -f "versions/$1.env" ]]; then
  echo "usage: $0 ${arguments:-MAJOR}, where versions/MAJOR.env exists" >&2
  exit 2
fi
major="$1"

# shellcheck source=versions/19.env
source "versions/$major.env"
if [[ "$VERSION" != "$major."* ]]; then
  echo "versions/$major.env pins PostgreSQL $VERSION" >&2
  exit 1
fi

case "$(uname -m)" in
x86_64) arch=x64 ;;
aarch64 | arm64) arch=arm64 ;;
*)
  echo "unsupported architecture: $(uname -m)" >&2
  exit 1
  ;;
esac

target="${system:?}-$arch"
archive="dist/postgresql-$VERSION-$BUILD-$target.tar.gz"
# The compiled tree stays here, because PostgreSQL's own tests need it.
work=".build/postgresql-$major-$target"

# checksum [FILE] prints the SHA-256 in the format of sha256sum, which not every
# macOS has.
checksum() {
  if command -v sha256sum >/dev/null; then
    sha256sum "$@"
  else
    shasum --algorithm 256 "$@"
  fi
}

has_checksum() {
  [[ -f "$1" && "$(checksum "$1")" == "$2 "* ]]
}

# download URL SHA256 puts a source archive into .build/sources.
download() {
  local file=".build/sources/${1##*/}" new
  if has_checksum "$file" "$2"; then
    return
  fi
  # Another build in this checkout can download the same file now.
  new="$(mktemp "$file.XXXXXX")"
  if ! curl --fail --silent --show-error --location --retry 3 \
    --output "$new" "$1"; then
    rm "$new"
    exit 1
  fi
  if ! has_checksum "$new" "$2"; then
    rm "$new"
    echo "$1 differs from the pinned checksum" >&2
    exit 1
  fi
  mv "$new" "$file"
}

download_sources() {
  mkdir -p .build/sources
  download \
    "https://ftp.postgresql.org/pub/source/v$VERSION/postgresql-$VERSION.tar.bz2" \
    "$SHA256"
  local name repository tag sha256
  while read -r name repository tag sha256; do
    download "https://github.com/$repository/releases/download/$tag/$name-${tag##*[v-]}.tar.gz" \
      "$sha256"
  done <build/libraries
}
