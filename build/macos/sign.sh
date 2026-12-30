#!/bin/bash
# Signs the archives of build.sh in dist/ with a Developer ID, for both
# architectures, and lets Apple notarize them. The results are in dist/signed.
# This never runs a program of an archive. The release workflow runs it with these
# variables, which docs/releasing.md describes:
#   MACOS_CERTIFICATE, MACOS_CERTIFICATE_PASSWORD, APPLE_TEAM_ID
#   NOTARY_KEY, NOTARY_KEY_ID, NOTARY_ISSUER_ID

set -euo pipefail
cd "$(dirname "$0")/../.."
repo="$(pwd -P)"
source build/macos/common.sh
system=macos
source build/common.sh

missing=""
for name in MACOS_CERTIFICATE MACOS_CERTIFICATE_PASSWORD APPLE_TEAM_ID \
  NOTARY_KEY NOTARY_KEY_ID NOTARY_ISSUER_ID; do
  if [[ -z "${!name:-}" ]]; then
    missing+=" $name"
  fi
done
if [[ -n "$missing" ]]; then
  echo "cannot sign, because these values are empty:$missing." \
    "The environment macos-signing needs them, see docs/releasing.md" >&2
  exit 1
fi

archives=()
for name in arm64 x64; do
  archive="dist/postgresql-$VERSION-$BUILD-macos-$name.tar.gz"
  if [[ ! -f "$archive" ]]; then
    echo "there is no $archive" >&2
    exit 1
  fi
  archives+=("$archive")
done
rm -rf dist/signed

umask 077
temporary="$(mktemp -d)"
keychain="$temporary/signing.keychain-db"
finish() {
  # This also removes it from the list of keychains.
  security delete-keychain "$keychain" 2>/dev/null || true
  rm -rf "$temporary"
}
trap finish EXIT

# The files have the secrets from here on, so that no other program gets them
# with its environment.
base64 --decode <<<"$MACOS_CERTIFICATE" >"$temporary/certificate.p12"
printf '%s\n' "$NOTARY_KEY" >"$temporary/notary.p8"
certificate_password="$MACOS_CERTIFICATE_PASSWORD"
unset MACOS_CERTIFICATE MACOS_CERTIFICATE_PASSWORD NOTARY_KEY

# A keychain with a random password, only for this run. codesign finds the
# certificates between ours and Apple's only in the listed keychains, so this one
# comes before those of the user.
keychain_password="$(openssl rand -hex 32)"
security create-keychain -p "$keychain_password" "$keychain"
security set-keychain-settings -lut 21600 "$keychain"
security unlock-keychain -p "$keychain_password" "$keychain"
security import "$temporary/certificate.p12" -k "$keychain" -f pkcs12 \
  -P "$certificate_password" -T /usr/bin/codesign >/dev/null
rm "$temporary/certificate.p12"
# Without this, codesign asks a person for the permission to use the key.
security set-key-partition-list -S apple-tool:,apple: \
  -k "$keychain_password" "$keychain" >/dev/null
listed="$(security list-keychains -d user)"
keychains=("$keychain")
while read -r name; do
  if [[ "$name" == \"*\" && "$name" != "\"$keychain\"" ]]; then
    name="${name#\"}"
    keychains+=("${name%\"}")
  fi
done <<<"$listed"
security list-keychains -d user -s "${keychains[@]}"

# Only lists valid certificates.
identity="$(security find-identity -v -p codesigning "$keychain" |
  sed -n "s/^ *[0-9]*) \([0-9A-F]*\) \"Developer ID Application: .* ($APPLE_TEAM_ID)\"\$/\1/p")"
if [[ ! "$identity" =~ ^[0-9A-F]+$ ]]; then
  echo "MACOS_CERTIFICATE does not have exactly one valid certificate of the" \
    "type Developer ID Application for the team $APPLE_TEAM_ID. It can be of" \
    "another type or team, or have expired" >&2
  exit 1
fi

# The packages keep the permissions of the archives.
umask 022
mkdir -p "$temporary/submission" "$temporary/signed"
for archive in "${archives[@]}"; do
  name="$(basename "$archive" .tar.gz)"
  echo "== Sign $name"
  mkdir "$temporary/submission/$name"
  tar -xpzf "$archive" -C "$temporary/submission/$name"
  sign "$temporary/submission/$name/postgresql" "$identity" \
    --keychain "$keychain" --timestamp
  pack "$temporary/submission/$name" "$temporary/signed/$name.tar.gz"
done

echo "== Notarize"
ditto -c -k "$temporary/submission" "$temporary/submission.zip"
notary=(--key "$temporary/notary.p8" --key-id "$NOTARY_KEY_ID"
  --issuer "$NOTARY_ISSUER_ID")
# The status decides, because notarytool can succeed for a rejected submission.
xcrun notarytool submit "$temporary/submission.zip" "${notary[@]}" \
  --wait --timeout 45m --output-format json >"$temporary/result.json" || true
status="$(plutil -extract status raw -o - "$temporary/result.json" \
  2>/dev/null)" || status="unknown"
if [[ "$status" != Accepted ]]; then
  echo "Apple did not notarize the archives. The status is: $status" >&2
  cat "$temporary/result.json" >&2
  if id="$(plutil -extract id raw -o - "$temporary/result.json" \
    2>/dev/null)"; then
    xcrun notarytool log "$id" "${notary[@]}" >&2 || true
  fi
  exit 1
fi

# check_signature FILE checks what differs from an ad hoc signature.
check_signature() {
  local signature
  signature="$(codesign --display --verbose=4 "$1" 2>&1)"
  if ! grep -q -x -F "TeamIdentifier=$APPLE_TEAM_ID" <<<"$signature" ||
    ! grep -q '^Authority=Developer ID Application: ' <<<"$signature" ||
    ! grep -q '^Timestamp=' <<<"$signature"; then
    printf '%s\n%s\n' "$1 does not have the right signature:" "$signature" >&2
    return 1
  fi
  # Asks Apple. The answer can take a moment after the notarization.
  for _ in {1..10}; do
    if codesign --verify --strict --check-notarization -R=notarized "$1" \
      2>"$temporary/output"; then
      return
    fi
    sleep 6
  done
  cat "$temporary/output" >&2
  return 1
}

for archive in "$temporary"/signed/*.tar.gz; do
  name="$(basename "$archive" .tar.gz)"
  echo "== Check $name"
  case "$name" in
  *-arm64) machine=arm64 ;;
  *) machine=x86_64 ;;
  esac
  mkdir "$temporary/check"
  /bin/bash build/macos/test-contents.sh "$archive" "$machine" \
    "$temporary/check"
  for file in "$temporary"/check/unpacked/postgresql/{bin,lib}/*; do
    check_signature "$file"
  done
  rm -r "$temporary/check"
done

# Only complete results get here.
mkdir dist/signed
cp "$temporary"/signed/*.tar.gz dist/signed/
echo "signed and notarized:"
(cd dist/signed && checksum -- *.tar.gz)
