#!/usr/bin/env bash
# Install Neo Personal OTA as a local user daemon. Cloudflared route is separate.
set -euo pipefail
repo="$(cd "$(dirname "$0")/../.." && pwd)"
node="$(command -v node)"
launch_dir="$HOME/Library/LaunchAgents"
logs="$HOME/.neo/logs"
file="$launch_dir/com.neo.personal-ota.plist"
mkdir -p "$launch_dir" "$logs" "$HOME/.neo/data/personal-ota" "$HOME/.neo/secrets/personal-ota"
umask 077
cat > "$file" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>Label</key><string>com.neo.personal-ota</string>
  <key>ProgramArguments</key><array>
    <string>$node</string>
    <string>$repo/services/personal-ota/server.mjs</string>
  </array>
  <key>RunAtLoad</key><true/>
  <key>KeepAlive</key><true/>
  <key>StandardOutPath</key><string>$logs/personal-ota.stdout.log</string>
  <key>StandardErrorPath</key><string>$logs/personal-ota.stderr.log</string>
  <key>EnvironmentVariables</key><dict>
    <key>NEO_PERSONAL_OTA_ORIGIN</key><string>https://my.neo.qili2.com</string>
    <key>NEO_PERSONAL_OTA_PORT</key><string>8778</string>
  </dict>
</dict></plist>
PLIST
chmod 600 "$file"
plutil -lint "$file" >/dev/null
domain="gui/$(id -u)"
service="$domain/com.neo.personal-ota"
launchctl bootout "$service" >/dev/null 2>&1 || true
# macOS launchd can briefly return error 5 while bootout finishes. Do not
# leave the OTA tunnel with a dead backend after a normal re-deploy.
started=0
for attempt in 1 2 3 4 5; do
  if launchctl bootstrap "$domain" "$file" >/dev/null 2>&1; then
    started=1
    break
  fi
  if launchctl print "$service" >/dev/null 2>&1; then
    started=1
    break
  fi
  sleep 1
done
if [[ "$started" -ne 1 ]]; then
  echo "Neo Personal OTA launchd bootstrap failed after retries" >&2
  exit 1
fi
launchctl enable "$service"
for i in $(seq 1 20); do
  if curl -fsS --max-time 2 http://127.0.0.1:8778/ota/v1/health | grep -q 'neo-personal'; then
    echo "NEO_PERSONAL_OTA_LAUNCHD_READY on localhost:8778"
    exit 0
  fi
  sleep 1
done
echo "Neo Personal OTA did not start, consult $logs/personal-ota.stderr.log" >&2
exit 1
