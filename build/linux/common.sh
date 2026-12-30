# shellcheck shell=bash disable=SC2034
# Shared by build.sh and test.sh.

system=linux
source build/common.sh

jobs="${BUILD_JOBS:-$(nproc 2>/dev/null || getconf _NPROCESSORS_ONLN)}"
# Every checkout has its own images, so that builds at the same time do not use
# those of each other. The tag has no path in it, only a checksum.
image="$(pwd -P | checksum | cut -c 1-12)"
image="postgres-minimal-build:$image-$major"
