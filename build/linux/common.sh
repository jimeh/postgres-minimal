# shellcheck shell=bash disable=SC2034
# Shared by build.sh and test.sh. Sets the variables that name one build.

if [[ $# -ne 1 || ! "$1" =~ ^[0-9]+$ || ! -f "versions/$1.env" ]]; then
  echo "usage: $0 MAJOR, where versions/MAJOR.env exists" >&2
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
x86_64) target=linux-x64 ;;
aarch64 | arm64) target=linux-arm64 ;;
*)
  echo "unsupported architecture: $(uname -m)" >&2
  exit 1
  ;;
esac

jobs="${BUILD_JOBS:-$(nproc)}"
image=postgres-minimal-build
archive="dist/postgresql-$VERSION-$BUILD-$target.tar.gz"
# The compiled tree stays here, because PostgreSQL's own tests need it.
work=".build/postgresql-$major-$target"
