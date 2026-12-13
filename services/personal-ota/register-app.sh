#!/usr/bin/env bash
# Neo Personal: every registered Expo-compatible app gets a separate trusted
# code-signing certificate and owner-only publisher identity.
set -euo pipefail
umask 077
if [[ "$#" -ne 1 ]]; then echo "Usage: register-app.sh <app-id>" >&2; exit 2; fi
app="$(printf '%s' "$1" | tr '[:upper:]' '[:lower:]')"
if ! [[ "$app" =~ ^[a-z][a-z0-9-]{1,62}$ ]]; then echo "Invalid App ID" >&2; exit 2; fi
repo="$(cd "$(dirname "$0")/../.." && pwd)"
generator="$repo/mobile/node_modules/.bin/expo-updates"
if [[ ! -x "$generator" ]]; then
  echo "Expo signing-certificate generator is missing. Install Neo Mobile Node dependencies first." >&2
  exit 4
fi
apps="$HOME/.neo/secrets/personal-ota/apps"
dir="$apps/$app"
mkdir -p "$apps"
chmod 700 "$apps"
if [[ -e "$dir" ]]; then
  echo "App already registered; refusing to rotate its signing identity: $app" >&2
  exit 3
fi
stage="$(mktemp -d "$apps/.register-$app.XXXXXXXX")"
trap 'rm -rf -- "$stage"' EXIT
mkdir -p "$stage/keys" "$stage/certs"
"$generator" codesigning:generate \
  --key-output-directory "$stage/keys" \
  --certificate-output-directory "$stage/certs" \
  --certificate-validity-duration-years 2 \
  --certificate-common-name "Neo Personal OTA $app" > /dev/null
mv "$stage/keys/private-key.pem" "$stage/key.pem"
mv "$stage/certs/certificate.pem" "$stage/cert.pem"
openssl rand -hex 32 > "$stage/publisher-token"
usage="$(openssl x509 -in "$stage/cert.pem" -noout -text)"
if ! grep -q 'Digital Signature' <<< "$usage" || ! grep -q 'Code Signing' <<< "$usage"; then
  echo "Expo certificate lacks required digitalSignature or codeSigning EKU" >&2
  exit 5
fi
openssl x509 -in "$stage/cert.pem" -checkend 86400 -noout >/dev/null
chmod 600 "$stage/key.pem" "$stage/cert.pem" "$stage/publisher-token"
rm -rf "$stage/keys" "$stage/certs"
mv "$stage" "$dir"
trap - EXIT
echo "NEO_PERSONAL_OTA_APP_REGISTERED $app"
echo "Update URL: https://my.neo.qili2.com/ota/v1/apps/$app/manifest"
echo "Owner-only signing key and publisher token: ~/.neo/secrets/personal-ota/apps/$app"
