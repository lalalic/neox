#!/bin/zsh
# Private installer protocol. No public path-migration command.
# This must run outside the Neo.app/Core process tree during first cutover.
set -euo pipefail
mode="${1:-}"
[[ "$mode" == "--check" || "$mode" == "--apply" ]] || exit 2
export NEO_HOME="${NEO_HOME:-$HOME/.neo}"
[[ "$NEO_HOME" == /* ]] || { print -u2 "NEO_HOME must be absolute"; exit 1; }
# Use the active installed Harness, not a candidate whose launcher still
# points at an incompatible binary. A fresh install provisions Harness first.
cli="$(command -v neo || true)"
[[ "$cli" == /* && -x "$cli" ]] || { print -u2 "Install the matching native Neo Harness before installing Neo.app"; exit 1; }
"$cli" config paths >/dev/null || { print -u2 "Neo.app needs the matching native Harness with shared storage support"; exit 1; }
"$cli" config --help | grep -q "oauth-callbacks policy-replace" || { print -u2 "Neo.app needs the matching native Harness with OAuth callback config support"; exit 1; }
marker="$NEO_HOME/layout-v1"
if [[ -e "$marker" || -L "$marker" ]]; then
  [[ -f "$marker" && ! -L "$marker" && "$(wc -c < "$marker" | tr -d ' ')" == 2 && "$(cat "$marker")" == 1 ]] || exit 1
  # A pending first application cutover must remain offline even if the
  # data marker was already committed in a previous interrupted attempt.
  ready="$NEO_HOME/state/layout-app-ready"
  if [[ -e "$ready" || -L "$ready" ]]; then
    [[ -f "$ready" && ! -L "$ready" && "$(wc -c < "$ready" | tr -d ' ')" == 2 && "$(cat "$ready")" == 1 ]] || { print -u2 "Invalid Neo app layout receipt"; exit 1; }
    # A completed layout must already have its canonical workspace. Never
    # recreate a missing TOML from stale legacy data on routine upgrades.
    "$cli" config validate >/dev/null
    exit 0
  fi
fi

# Fail closed rather than kill arbitrary Core jobs, Relay workers or project
# services. The maintenance owner unloads the supervisors before first cutover.
for label in com.neox.neoy.keepalive com.neox.neoy.upgrade-watchdog \
             com.neo.models.gateway com.neo.models.tunnel \
             com.neo.compute-web-gateway com.neo.gpu-web-gateway com.neo.gpu-web-tunnel \
             com.neo.shortcuts-monitor com.neo.shortcuts-repair; do
  if /bin/launchctl print "gui/$UID/$label" >/dev/null 2>&1; then
    print -u2 "Neo storage cutover needs offline maintenance: unload $label first"
    exit 1
  fi
done
for executable in NeoY neoy-core-rust neoy-file-server neo-models; do
  if /usr/bin/pgrep -x "$executable" >/dev/null 2>&1; then
    print -u2 "Neo storage cutover needs offline maintenance: $executable is running"
    exit 1
  fi
done

# Private preflight checks collisions and resumption before any mutation.
"$cli" package _install-layout --prepare >/dev/null
[[ "$mode" == "--apply" ]] || exit 0

# Fresh users may not have the default Workspace directory yet. Do not
# synthesize a replacement for an explicit or previously saved path.
if [[ ! -e "$NEO_HOME/config.toml" && ! -L "$NEO_HOME/config.toml" &&
      ! -e "$HOME/.config/neo/workspace.json" && ! -L "$HOME/.config/neo/workspace.json" &&
      -z "${NEO_WORKSPACE_CONFIG+x}" ]]; then
  mkdir -p "$HOME/Workspace"
fi
# Import before moving data when possible, so invalid legacy config blocks
# a new cutover. On interrupted migrations only the installer can resume.
if [[ ! -e "$NEO_HOME/state/layout-migration.json" || -f "$marker" ]]; then
  "$cli" config migrate >/dev/null
  "$cli" config validate >/dev/null
fi
"$cli" package _install-layout --offline >/dev/null
"$cli" config migrate >/dev/null
"$cli" config validate >/dev/null
