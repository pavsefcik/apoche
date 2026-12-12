#!/usr/bin/env bash
# Creates the repo-local self-signed code-signing identity used by build.sh.
#
# macOS keys Accessibility/TCC grants to the code signature. With an ad-hoc
# signature every rebuild is a new identity and every permission has to be
# granted again; a persistent certificate avoids that.
#
# Idempotent: running it twice leaves the same identity and keychain behind.
set -euo pipefail
cd "$(dirname "$0")/.."

NAME="Apoche Local Signing"
KEYCHAIN="$PWD/signing/Apoche.keychain-db"
# Keep in sync with build.sh, which unlocks the keychain before signing.
PASSWORD="${APOCHE_SIGNING_PASSWORD:-apoche-local}"
IMPORT_PASSWORD="apoche-import"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

# macOS /usr/bin/openssl is LibreSSL: its pkcs12 has no -legacy flag. Prefer a
# Homebrew OpenSSL 3 when present and pass -legacy only there.
OPENSSL="$(command -v openssl)"
PKCS12_LEGACY=()
for candidate in /opt/homebrew/opt/openssl@3/bin/openssl /usr/local/opt/openssl@3/bin/openssl; do
  if [ -x "$candidate" ]; then
    OPENSSL="$candidate"
    PKCS12_LEGACY=(-legacy)
    break
  fi
done

mkdir -p signing

add_to_search_list() {
  # Add the keychain to the user search list without dropping existing entries.
  local current
  current="$(security list-keychains -d user | sed 's/^ *//; s/"//g')"
  if ! printf '%s\n' "$current" | grep -Fqx "$KEYCHAIN"; then
    # shellcheck disable=SC2086
    security list-keychains -d user -s "$KEYCHAIN" $current
  fi
}

if security find-identity -p codesigning "$KEYCHAIN" 2>/dev/null | grep -q "$NAME"; then
  security unlock-keychain -p "$PASSWORD" "$KEYCHAIN" >/dev/null 2>&1 || true
  add_to_search_list
  echo "Signing identity already exists: $NAME"
  echo "Keychain: $KEYCHAIN"
  exit 0
fi

if [ ! -f "$KEYCHAIN" ]; then
  security create-keychain -p "$PASSWORD" "$KEYCHAIN"
fi
security set-keychain-settings -lut 21600 "$KEYCHAIN"
security unlock-keychain -p "$PASSWORD" "$KEYCHAIN"

"$OPENSSL" req -x509 -newkey rsa:2048 -sha256 -days 3650 -nodes \
  -keyout "$WORK/key.pem" -out "$WORK/cert.pem" \
  -subj "/CN=$NAME/O=Apoche/C=DE" \
  -addext "basicConstraints=critical,CA:false" \
  -addext "keyUsage=critical,digitalSignature" \
  -addext "extendedKeyUsage=critical,codeSigning" >/dev/null 2>&1

"$OPENSSL" pkcs12 -export "${PKCS12_LEGACY[@]}" \
  -inkey "$WORK/key.pem" -in "$WORK/cert.pem" \
  -out "$WORK/identity.p12" -passout "pass:$IMPORT_PASSWORD" >/dev/null 2>&1

security import "$WORK/identity.p12" -k "$KEYCHAIN" -P "$IMPORT_PASSWORD" \
  -T /usr/bin/codesign -T /usr/bin/security >/dev/null 2>&1
security set-key-partition-list -S apple-tool:,apple: -s -k "$PASSWORD" "$KEYCHAIN" >/dev/null 2>&1

add_to_search_list

echo "Created code-signing identity: $NAME"
echo "Keychain: $KEYCHAIN"
echo
echo "Note: the certificate is self-signed and not trusted for distribution."
echo "That is fine for a locally built app."
