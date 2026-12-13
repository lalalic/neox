#!/usr/bin/env bash
# Neo Personal owner-local registration; works for any Expo-supported app.
set -euo pipefail
umask 077
app="$(printf '%s' "$1" | tr '[:upper:]' '[:lower:]')"
if ! [[ "$app" =~ ^[a-z][a-z0-9-]{1,62}$ ]]; then echo "Invalid App ID" >&2; exit 2; fi
dir="$HOME/.neo/secrets/personal-ota/apps/$app"
if [[ -e "$dir/key.pem" || -e "$dir/cert.pem" || -e "$dir/publisher-token" ]]; then
  echo "App already registered; refusing to rotate signing identity: $app" >&2
  exit 3
fi
mkdir -p "$dir"
chmod 700 "$dir"
openssl req -x509 -newkey rsa:3072 -sha256 -nodes -days 825 \
  -subj "/CN=Neo Personal OTA $app" -keyout "$dir/key.pem" -out "$dir/cert.pem" > /dev/null 2>&1
openssl rand -hex 32 > "$dir/publisher-token"
chmod 600 "$dir/key.pem" "$dir/cert.pem" "$dir/publisher-token"
echo "NEO_PERSONAL_OTA_APP_REGISTERED $app"
echo "Update URL: https://my.neo.qili2.com/ota/v1/apps/$app/manifest"
echo "Private signing key and publisher token stored under ~/.neo/secrets/personal-ota/apps/$app; never copy into App or Git."
