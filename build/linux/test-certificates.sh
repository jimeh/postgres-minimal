#!/usr/bin/env bash
# Makes a certificate for localhost in /tls, and the authority that signed it.
# Runs in the build container, for test.sh.

set -euo pipefail
cd /tls

openssl req -x509 -newkey rsa:2048 -nodes -days 2 -subj "/CN=Test authority" \
  -keyout ca.key -out ca.crt 2>/dev/null
openssl req -newkey rsa:2048 -nodes -subj "/CN=localhost" \
  -keyout server.key -out server.csr 2>/dev/null
openssl x509 -req -in server.csr -CA ca.crt -CAkey ca.key -CAcreateserial \
  -days 2 -extfile <(echo "subjectAltName=DNS:localhost") \
  -out server.crt 2>/dev/null
# The tests run as another user. These files are only good for this test.
chmod 644 ./*
