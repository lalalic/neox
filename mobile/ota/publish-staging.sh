#!/usr/bin/env bash
# Build -> sign locally -> upload -> independently verify. NO native build.
set -euo pipefail
umask 077
repo="$(cd "$(dirname "$0")/../.." && pwd)"
origin="$(printenv NEO_PERSONAL_OTA_ORIGIN || true)"
if [[ -z "$origin" ]]; then origin="https://my.neo.qili2.com"; fi
app="$(printenv NEO_OTA_APP_ID || printf neo-mobile)"
secure="$HOME/.neo/secrets/personal-ota/apps/$app"
cert="$secure/cert.pem"
key="$secure/key.pem"
token="$secure/publisher-token"
mkdir -p "$HOME/.neo/data/personal-ota/publish/$app/staging"
release_dir="$(mktemp -d "$HOME/.neo/data/personal-ota/publish/$app/staging/$(date +%Y%m%dT%H%M%S)-XXXXXXXX")"
export NEO_MOBILE_UPDATE_URL="$origin/ota/v1/apps/$app/manifest"
export NEO_MOBILE_UPDATE_CERTIFICATE="$cert"
export NEO_MOBILE_UPDATE_CHANNEL=staging
runtime="$(cd "$repo/mobile" && node -e "process.stdout.write(require('./app.config.js')().runtimeVersion)")"
test -s "$key" && test -s "$cert" && test -s "$token"
echo "Exporting JavaScript only for $runtime staging (no Xcode)..."
(cd "$repo/mobile" && ./node_modules/.bin/expo export --platform ios --output-dir "$release_dir/dist") > "$release_dir/export.log" 2>&1
node "$repo/mobile/ota/publish-personal.mjs" prepare "$release_dir/dist" "$release_dir/release.json" "$origin" "$key" "$runtime" staging "$app"
if [[ "$#" -gt 0 && "$1" == "--prepare-only" ]]; then
  echo "PREPARED_ONLY $release_dir/release.json"
  exit 0
fi
node "$repo/mobile/ota/publish-personal.mjs" publish "$release_dir/release.json" "$origin" "$token" "$app"
node "$repo/mobile/ota/publish-personal.mjs" verify "$release_dir/release.json" "$origin" "$cert" "$app"
printf '%s\n' "$release_dir/release.json" > "$HOME/.neo/data/personal-ota/publish/$app/staging/latest-release-path"
echo "NEO_PERSONAL_JS_OTA_RELEASED $release_dir/release.json"
