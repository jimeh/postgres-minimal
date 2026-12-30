#!/usr/bin/env bash
# Makes certificates for the server localhost and the user app in DIRECTORY, and
# the authority that signs them. test.sh runs it, on Linux in the build container.

set -euo pipefail
cd "$1"

openssl req -x509 -newkey rsa:2048 -nodes -days 2 -subj "/CN=Test authority" \
  -keyout ca.key -out ca.crt 2>/dev/null
# certificate FILE NAME
certificate() {
  openssl req -newkey rsa:2048 -nodes -subj "/CN=$2" \
    -keyout "$1.key" -out "$1.csr" 2>/dev/null
  openssl x509 -req -in "$1.csr" -CA ca.crt -CAkey ca.key -CAcreateserial \
    -days 2 -extfile <(echo "subjectAltName=DNS:$2") -out "$1.crt" 2>/dev/null
}
certificate server localhost
certificate client app
# The tests run as another user. These files are only good for this test.
chmod 644 ./*
