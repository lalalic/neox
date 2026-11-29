#!/bin/zsh
set -u

DEST="${NEOY_DEST:-/Applications/Neo.app}"
BACKUP="${NEOY_BACKUP:-/Applications/Neo.previous.app}"
LAUNCH_LABEL="${NEOY_LAUNCH_LABEL:-com.neox.neoy.keepalive}"
LAUNCH_PLIST="${NEOY_LAUNCH_PLIST:-$HOME/Library/LaunchAgents/$LAUNCH_LABEL.plist}"
PORT="${NEOY_PORT:-6767}"
STARTUP_TIMEOUT="${NEOY_STARTUP_TIMEOUT:-30}"
ROLLBACK_TIMEOUT="${NEOY_ROLLBACK_TIMEOUT:-20}"
NEO_HOME="${NEO_HOME:-$HOME/.neo}"
[[ "$NEO_HOME" == /* ]] || exit 1
marker="$NEO_HOME/layout-v1"
if [[ -e "$marker" || -L "$marker" ]]; then
  [[ -f "$marker" && ! -L "$marker" && "$(wc -c < "$marker" | tr -d ' ')" == 2 && "$(cat "$marker")" == 1 ]] || exit 1
  LOG_ROOT="$NEO_HOME/logs"
  APP_DATA="$NEO_HOME/data/app"
else
  [[ ! -e "$NEO_HOME/state/layout-migration.json" && ! -L "$NEO_HOME/state/layout-migration.json" ]] || exit 1
  LOG_ROOT="$HOME/Library/Logs/NeoY"
  APP_DATA="$HOME/Library/Application Support/NeoY"
fi
LOG="${NEOY_UPGRADE_LOG:-$LOG_ROOT/upgrade.log}"
EXPECTED_HASH="${NEOY_EXPECTED_HASH:-}"
HEALTH_URL="${NEOY_HEALTH_URL:-http://127.0.0.1:${PORT}/}"
TEST_MODE="${NEOY_TEST_MODE:-0}"
TRIGGER_FILE="${NEOY_TRIGGER_FILE:-$APP_DATA/upgrade.trigger}"
ARM_TIMEOUT="${NEOY_ARM_TIMEOUT:-20}"

mkdir -p "${LOG:h}"
log() { print -r -- "$(date -u '+%Y-%m-%dT%H:%M:%SZ') $*" >> "$LOG"; }
health_ok() {
  [[ -x "$DEST/Contents/MacOS/NeoY" ]] || return 1
  if [[ -n "$EXPECTED_HASH" ]]; then
    local actual
    actual="$(shasum -a 256 "$DEST/Contents/MacOS/NeoY" 2>/dev/null | awk '{print $1}')" || return 1
    [[ "$actual" == "$EXPECTED_HASH" ]] || return 1
  fi
  /usr/bin/curl -fsS --max-time 2 "$HEALTH_URL" 2>/dev/null | /usr/bin/grep -q '"mcp_endpoint"' || return 1
  # The gateway being online is insufficient if the Rust Core provider has
  # failed to register. Opted in by the Rust-only native installer; the
  # historic watchdog unit fixtures need no Core process.
  if [[ "${NEOY_REQUIRE_CORE_HEALTH:-0}" == "1" ]]; then
    /usr/bin/curl -fsS --max-time 3 -H 'Content-Type: application/json' \
      --data '{"jsonrpc":"2.0","id":1,"method":"tools/list","params":{}}' \
      "http://127.0.0.1:${PORT}/mcp" 2>/dev/null | /usr/bin/grep -q '"name":"shell"' || return 1
  fi
  return 0
}
wait_for_health() {
  local timeout="$1" elapsed=0
  while (( elapsed < timeout )); do
    if health_ok; then return 0; fi
    sleep 1
    (( elapsed += 1 ))
  done
  return 1
}

log "watchdog armed expected_hash=${EXPECTED_HASH:-unknown}"
triggered=0
elapsed=0
while [[ ! -f "$TRIGGER_FILE" && $elapsed -lt $ARM_TIMEOUT ]]; do
  sleep 1
  (( elapsed += 1 ))
done
if [[ ! -f "$TRIGGER_FILE" ]]; then
  log "deployment trigger missing after ${ARM_TIMEOUT}s; treating upgrade as interrupted"
else
  rm -f "$TRIGGER_FILE"
  triggered=1
  log "deployment trigger observed; checking candidate health"
fi
if [[ $triggered -eq 1 && -f "$DEST/Contents/MacOS/NeoY" ]] && wait_for_health "$STARTUP_TIMEOUT"; then
  if [[ "${NEOY_FIRST_LAYOUT_CUTOVER:-0}" == 1 ]]; then
    # Publish a receipt only after the candidate health gate succeeds.
    receipt="$(mktemp "$NEO_HOME/state/.layout-app-ready.XXXXXX")" || exit 4
    if ! printf '1\n' > "$receipt" || ! mv "$receipt" "$NEO_HOME/state/layout-app-ready"; then
      rm -f "$receipt"
      exit 4
    fi
  fi
  log "candidate healthy; keeping previous backup at $BACKUP"
  exit 0
fi

# An old app can overwrite legacy Workspace JSON or recreate old log
# directories. First-cutover rollback requires coordinated data recovery.
if [[ "${NEOY_FIRST_LAYOUT_CUTOVER:-0}" == 1 ]]; then
  log "first layout cutover failed; retaining both bundles for coordinated recovery"
  if [[ "$TEST_MODE" != "1" ]]; then
    launchctl bootout "gui/$UID/$LAUNCH_LABEL" >/dev/null 2>&1 || true
    killall NeoY >/dev/null 2>&1 || true
  fi
  exit 4
fi
log "candidate failed health check; rolling back"
if [[ "$TEST_MODE" != "1" ]]; then
  launchctl bootout "gui/$UID/$LAUNCH_LABEL" >/dev/null 2>&1 || true
  killall NeoY >/dev/null 2>&1 || true
fi
if [[ ! -d "$BACKUP" ]]; then
  log "rollback impossible: backup missing at $BACKUP"
  exit 2
fi
rm -rf "$DEST.failed"
[[ -d "$DEST" ]] && mv "$DEST" "$DEST.failed"
mv "$BACKUP" "$DEST"
rm -rf "$DEST.failed"

if [[ "$TEST_MODE" != "1" ]]; then
  launchctl bootstrap "gui/$UID" "$LAUNCH_PLIST" >/dev/null 2>&1 || true
  launchctl kickstart -k "gui/$UID/$LAUNCH_LABEL" >/dev/null 2>&1 || true
fi
EXPECTED_HASH=""
if wait_for_health "$ROLLBACK_TIMEOUT"; then
  log "rollback healthy; restored previous NeoY.app"
  exit 0
fi
log "rollback attempted but previous NeoY.app did not become healthy"
exit 3
