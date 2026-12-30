# Systems on which the archives must work. Each one trusts the authority of the
# test, and finds its certificates in another way.

# The oldest glibc that the archives support.
FROM debian:10-slim@sha256:bb3dc79fddbca7e8903248ab916bb775c96ec61014b3d02b4f06043b604726dc AS oldest
# hadolint ignore=DL3008,DL3015
RUN echo "deb http://archive.debian.org/debian buster main" \
    >/etc/apt/sources.list \
  && apt-get update -qq \
  && apt-get install -y -qq ca-certificates >/dev/null \
  && rm -rf /var/lib/apt/lists/*
# hadolint ignore=DL3022
COPY --from=tls ca.crt /usr/local/share/ca-certificates/test.crt
RUN update-ca-certificates

# The same glibc, on a system like RHEL 8, which has an OpenSSL of its own.
FROM almalinux:8@sha256:768bedc30fe0a536adb0a65d2eddb7caad364e514fbddd0ae9e026975f590342 AS redhat
# hadolint ignore=DL3022
COPY --from=tls ca.crt /etc/pki/ca-trust/source/anchors/test.crt
RUN update-ca-trust

# A recent glibc.
FROM fedora:45@sha256:a7d72ba2745b100a3351087472e5ee7b2450af7cf331e7673007e3817612839c AS newest
# hadolint ignore=DL3022
COPY --from=tls ca.crt /etc/pki/ca-trust/source/anchors/test.crt
RUN update-ca-trust
