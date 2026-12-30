# AlmaLinux 8 has glibc 2.28, the oldest version that the archives support.
FROM almalinux:8@sha256:768bedc30fe0a536adb0a65d2eddb7caad364e514fbddd0ae9e026975f590342

# hadolint ignore=DL3041
RUN dnf install -y -q --setopt=install_weak_deps=False \
    bison \
    bzip2 \
    diffutils \
    flex \
    gcc-toolset-14-binutils \
    gcc-toolset-14-gcc \
    make \
    openssl \
    perl-Data-Dumper \
    perl-IPC-Cmd \
    perl-Time-Piece \
    perl-interpreter \
  && dnf clean all

ENV PATH=/opt/rh/gcc-toolset-14/root/usr/bin:$PATH

# The user of the host owns the mounted build directory, and PostgreSQL needs
# an entry in /etc/passwd to run its tests.
ARG BUILD_UID=1000
RUN useradd --uid "$BUILD_UID" build
# hadolint ignore=DL3066
USER build
