#!/bin/zsh
set -euo pipefail

HERE="${0:A:h}"
PROJECT="$HERE/NeoY.xcodeproj"
DERIVED="$HERE/build"
APP="$DERIVED/Build/Products/Debug/NeoY.app"
DEST="/Applications/Neo.app"
ENTITLEMENTS="$HERE/Resources/NeoY.entitlements"
LAUNCH_LABEL="com.neox.neoy.keepalive"
LAUNCH_PLIST="$HOME/Library/LaunchAgents/$LAUNCH_LABEL.plist"
WATCHDOG_LABEL="com.neox.neoy.upgrade-watchdog"
WATCHDOG_PLIST="$HOME/Library/LaunchAgents/$WATCHDOG_LABEL.plist"
export NEO_HOME="${NEO_HOME:-$HOME/.neo}"
[[ "$NEO_HOME" == /* ]] || { print -u2 "NEO_HOME must be absolute"; exit 1; }
LAYOUT_READY="$NEO_HOME/state/layout-app-ready"
# Fail early before spending time building if first cutover is not offline
# or the matching active native Harness is missing.
"$HERE/Resources/Scripts/prepare-native-layout.sh" --check
FIRST_LAYOUT_CUTOVER=0
[[ -f "$NEO_HOME/layout-v1" && -f "$LAYOUT_READY" ]] || FIRST_LAYOUT_CUTOVER=1
APP_DATA="$NEO_HOME/data/app"
LOG_ROOT="$NEO_HOME/logs"
LAUNCH_LOG_ROOT="$LOG_ROOT"
WATCHDOG="$APP_DATA/bin/upgrade-watchdog.sh"
if [[ "$FIRST_LAYOUT_CUTOVER" == 1 ]]; then
  BACKUP="/Applications/Neo.pre-layout.app"
else
  BACKUP="/Applications/Neo.previous.app"
fi
UPGRADE_LOG="$LOG_ROOT/upgrade.log"
UPGRADE_TRIGGER="$APP_DATA/upgrade.trigger"

identity="$(
  security find-identity -v -p codesigning |
    sed -n 's/.*"\(Apple Development:[^"]*\)".*/\1/p' |
    head -1
)"

if [[ -z "$identity" ]]; then
  print -u2 "NeoY local install requires a valid Apple Development signing identity."
  exit 1
fi

for dependency in xcodegen xcodebuild cargo; do
  if ! command -v "$dependency" >/dev/null 2>&1; then
    print -u2 "NeoY local install requires '$dependency' on PATH."
    exit 1
  fi
done
# Rust Core is the only packaged executor. No npm Core, Node syntax probe,
# or Node fallback is required on fresh installs.
cargo test --locked --manifest-path "$HERE/CoreRust/Cargo.toml"
cargo build --release --locked --manifest-path "$HERE/CoreRust/Cargo.toml"
cargo test --locked --manifest-path "$HERE/FileServer/Cargo.toml"
cargo build --release --locked --manifest-path "$HERE/FileServer/Cargo.toml"
cargo test --locked --manifest-path "$HERE/ClusterRust/Cargo.toml"
for arch in aarch64-apple-darwin x86_64-apple-darwin; do
  rustup target add "$arch"
done
# Universal native cluster helper: old home98 is x86_64 macOS 11.
for arch in aarch64-apple-darwin x86_64-apple-darwin; do
  cargo build --release --locked --target "$arch" --manifest-path "$HERE/ClusterRust/Cargo.toml"
done
lipo -create "$HERE/ClusterRust/target/aarch64-apple-darwin/release/neo-cluster-rust" \
  "$HERE/ClusterRust/target/x86_64-apple-darwin/release/neo-cluster-rust" \
  -output "$HERE/ClusterRust/target/neo-cluster-rust-universal"
lipo "$HERE/ClusterRust/target/neo-cluster-rust-universal" -verify_arch arm64 x86_64

xcodegen generate --spec "$HERE/project.yml"
rm -rf "$APP"
xcodebuild -project "$PROJECT" -scheme NeoY -configuration Debug \
  -derivedDataPath "$DERIVED" build

# Independently sign all native Rust children before signing the outer app.
CLUSTER_HELPER="$HERE/ClusterRust/target/neo-cluster-rust-universal"
CORE_HELPER="$HERE/CoreRust/target/release/neoy-core-rust"
FILE_HELPER="$HERE/FileServer/target/release/neoy-file-server"
[[ -x "$CORE_HELPER" && -x "$FILE_HELPER" && -x "$CLUSTER_HELPER" ]] || {
  print -u2 "NeoY preflight requires built Rust Core and file-server binaries."
  exit 1
}
for helper in neoy-core-rust neoy-file-server neo-cluster-rust; do
  case "$helper" in
    neoy-core-rust) source="$CORE_HELPER" ;;
    neoy-file-server) source="$FILE_HELPER" ;;
    neo-cluster-rust) source="$CLUSTER_HELPER" ;;
  esac
  cp "$source" "$APP/Contents/Resources/$helper"
  chmod 755 "$APP/Contents/Resources/$helper"
  codesign --force --sign "$identity" --timestamp=none "$APP/Contents/Resources/$helper"
  codesign --verify --strict "$APP/Contents/Resources/$helper"
done
codesign --force --deep --sign "$identity" \
  --entitlements "$ENTITLEMENTS" --timestamp=none "$APP"
codesign --verify --deep --strict "$APP"

# Fail closed before replacing the currently healthy app. The signed native
# Rust Core must answer initialize/tools/list in the installed binary. The
# signed NeoY host repeats that probe during startup and can roll back.
[[ -x "$APP/Contents/Resources/neoy-file-server" && -x "$APP/Contents/Resources/neoy-core-rust" && -x "$APP/Contents/Resources/neo-cluster-rust" ]] || {
  print -u2 "NeoY install preflight failed: signed app lacks one of its Rust helpers."
  exit 1
}
[[ "$("$APP/Contents/Resources/neoy-core-rust" --version)" == "$(grep -E '^version = ' "$HERE/CoreRust/Cargo.toml" | head -1 | cut -d'"' -f2)" ]] || {
  print -u2 "NeoY install preflight failed: signed Rust Core identity mismatch."
  exit 1
}
# ClusterRust currently loads its direct-mode config *before* parsing
# --version; supply an inert, fixed-length token only to that read-only probe.
# This is NOT a service access token and is never persisted or used to start it.
[[ "$(NODE_ACCESS_TOKEN=00000000000000000000000000000000 "$APP/Contents/Resources/neo-cluster-rust" --version)" == "$(grep -E '^version = ' "$HERE/ClusterRust/Cargo.toml" | head -1 | cut -d'"' -f2)" ]] || {
  print -u2 "NeoY install preflight failed: signed Rust Cluster identity mismatch."
  exit 1
}
# The candidate is built and signed. The native installation owns this
# one-time offline migration; do not change the active app until it succeeds.
"$HERE/Resources/Scripts/prepare-native-layout.sh" --apply
# Stage the candidate and install a rollback watchdog before touching the working app.
mkdir -p "$APP_DATA/bin" "$LOG_ROOT" "$LAUNCH_LOG_ROOT"
# The dashboard gateway publishes whatever the local Relay lists in its own
# route file; Neo keeps only the port. Never overwrite the owner's edits.
GATEWAY_MOUNTS="$NEO_HOME/data/service-config/gateway-mounts.json"
if [[ ! -f "$GATEWAY_MOUNTS" ]]; then
  mkdir -p "${GATEWAY_MOUNTS:h}"
  print '{"mounts":[{"port":8787,"routes":"/gateway-routes.json"}]}' > "$GATEWAY_MOUNTS"
fi
cp "$HERE/Resources/Scripts/upgrade-watchdog.sh" "$WATCHDOG"
chmod 755 "$WATCHDOG"
rm -rf "$DEST.new"
ditto "$APP" "$DEST.new"
EXPECTED_HASH="$(shasum -a 256 "$DEST.new/Contents/MacOS/NeoY" | awk '{print $1}')"

# Keep exactly one known-good previous app. Never delete the current working app
# until the fully built and signed candidate has been staged.
# On an interrupted first cutover retain the original pre-migration backup.
if [[ "$FIRST_LAYOUT_CUTOVER" != 1 || ! -d "$BACKUP" ]]; then
  rm -rf "$BACKUP"
  if [[ -d "$DEST" ]]; then
    ditto "$DEST" "$BACKUP"
  elif [[ -d /Applications/NeoY.app ]]; then
    ditto /Applications/NeoY.app "$BACKUP"
  fi
fi

# Arm the watchdog under launchd BEFORE the working NeoY is stopped. The watchdog
# waits for UPGRADE_TRIGGER, so it cannot declare success against the old app.
rm -f "$UPGRADE_TRIGGER"
launchctl bootout "gui/$UID/$WATCHDOG_LABEL" 2>/dev/null || true
xml_escape() { printf '%s' "$1" | sed -e 's/\&/\&amp;/g' -e 's/</\&lt;/g' -e 's/>/\&gt;/g'; }
cat > "$WATCHDOG_PLIST" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple Computer//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>Label</key><string>$WATCHDOG_LABEL</string>
  <key>ProgramArguments</key><array><string>$(xml_escape "$WATCHDOG")</string></array>
  <key>RunAtLoad</key><true/>
  <key>EnvironmentVariables</key><dict>
    <key>NEOY_EXPECTED_HASH</key><string>$EXPECTED_HASH</string>
    <key>NEOY_DEST</key><string>$(xml_escape "$DEST")</string>
    <key>NEOY_BACKUP</key><string>$(xml_escape "$BACKUP")</string>
    <key>NEOY_UPGRADE_LOG</key><string>$(xml_escape "$UPGRADE_LOG")</string>
    <key>NEOY_TRIGGER_FILE</key><string>$(xml_escape "$UPGRADE_TRIGGER")</string>
    <key>NEOY_REQUIRE_CORE_HEALTH</key><string>1</string>
    <key>NEOY_FIRST_LAYOUT_CUTOVER</key><string>$FIRST_LAYOUT_CUTOVER</string>
  </dict>
  <key>StandardOutPath</key><string>$(xml_escape "$LAUNCH_LOG_ROOT")/upgrade-watchdog.out.log</string>
  <key>StandardErrorPath</key><string>$(xml_escape "$LAUNCH_LOG_ROOT")/upgrade-watchdog.err.log</string>
</dict></plist>
PLIST
plutil -insert EnvironmentVariables.NEO_HOME -string "$NEO_HOME" "$WATCHDOG_PLIST"
plutil -lint "$WATCHDOG_PLIST" >/dev/null
launchctl bootstrap "gui/$UID" "$WATCHDOG_PLIST"

launchctl bootout "gui/$UID/$LAUNCH_LABEL" 2>/dev/null || true
killall NeoY 2>/dev/null || true
rm -rf "$DEST"
mv "$DEST.new" "$DEST"
# Migrate only after the new signed app is staged; retain the legacy app until
# watchdog health confirmation, so failed upgrades can still be recovered.


# Runtime code is loaded directly from the NeoY repo; remove all legacy runtime copies/overrides.
rm -rf "$APP_DATA/runtime"
rm -f "$APP_DATA/runtime-source"
mkdir -p "$HOME/Library/LaunchAgents" "$LAUNCH_LOG_ROOT"

# NeoY and its cloudflared child are supervised without PM2. Remove obsolete
# PM2 entries once during installation; optional products may still use PM2.
if command -v pm2 >/dev/null 2>&1; then
  for process_name in neoy neoy-tunnel neoy-runtime-gateway neoy-mcp-gateway; do
    pm2 delete "$process_name" >/dev/null 2>&1 || true
  done
  pm2 save --force >/dev/null 2>&1 || true
fi
rm -f "$APP_DATA/neoy-pm2.config.cjs"

cat > "$LAUNCH_PLIST" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple Computer//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>Label</key><string>$LAUNCH_LABEL</string>
  <key>ProgramArguments</key><array><string>$(xml_escape "$DEST")/Contents/MacOS/NeoY</string></array>
  <key>RunAtLoad</key><true/>
  <key>KeepAlive</key><true/>
  <key>ProcessType</key><string>Interactive</string>
  <key>ThrottleInterval</key><integer>3</integer>
  <key>StandardOutPath</key><string>$(xml_escape "$LAUNCH_LOG_ROOT")/launchd.out.log</string>
  <key>StandardErrorPath</key><string>$(xml_escape "$LAUNCH_LOG_ROOT")/launchd.err.log</string>
</dict></plist>
PLIST
plutil -insert EnvironmentVariables -xml '<dict/>' "$LAUNCH_PLIST"
plutil -insert EnvironmentVariables.NEO_HOME -string "$NEO_HOME" "$LAUNCH_PLIST"
plutil -lint "$LAUNCH_PLIST" >/dev/null

# Purge obsolete bridge-era launchd environment before NeoY starts. Child
# environment scrubbing remains defense-in-depth, but launchd should be clean too.
for key in MAC_DEV_BRIDGE_PUBLIC_URL MAC_DEV_BRIDGE_HTTP_PORT MAC_DEV_BRIDGE_LOG_DIR MAC_DEV_BRIDGE_DATA_DIR; do
  launchctl unsetenv "$key" 2>/dev/null || true
done

launchctl bootstrap "gui/$UID" "$LAUNCH_PLIST"
launchctl kickstart -k "gui/$UID/$LAUNCH_LABEL"
STARTUP_MODE="launch-agent-keepalive"

# Signal the already-armed watchdog only after the candidate has been installed
# and launchd has been asked to start it. If this script dies before this point,
# the watchdog times out its arm phase and restores the previous app.
touch "$UPGRADE_TRIGGER"

echo "Installed $DEST; startup mode: $STARTUP_MODE"
codesign -d -r- "$DEST" 2>&1 | tail -1
