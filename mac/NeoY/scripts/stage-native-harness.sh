#!/usr/bin/env bash
# Produce the exact Git-tracked lalalic/neo Rust Harness payload for signing
# and distribution inside Neo.app. Output must not exist yet.
set -euo pipefail
source_root="${1:?usage: stage-native-harness.sh ABSOLUTE_NEO_GIT_ROOT ABSOLUTE_OUTPUT_DIR}"
out="${2:?missing output directory}"
case "$source_root:$out" in /*:/*) ;; *) echo 'Both paths must be absolute' >&2; exit 2;; esac
expected='5660041a5c22904886cb8e1129da96fa67881eb1'
actual=$(git -C "$source_root" rev-parse HEAD)
test "$actual" = "$expected" || { echo "Neo Harness source revision mismatch: $actual" >&2; exit 1; }
test ! -e "$out" || { echo "Refusing to overwrite Harness output: $out" >&2; exit 1; }
export MACOSX_DEPLOYMENT_TARGET=11.0
for target in x86_64-apple-darwin aarch64-apple-darwin; do
  cargo build --release --locked --manifest-path "$source_root/Cargo.toml" -p neo-harness-cli --target "$target"
done
binroot="${CARGO_TARGET_DIR:-$source_root/target}"
lipo -create "$binroot/x86_64-apple-darwin/release/neo-rs" "$binroot/aarch64-apple-darwin/release/neo-rs" -output "${TMPDIR:-/tmp/}/neo-harness-universal-$$"
combined="${TMPDIR:-/tmp/}/neo-harness-universal-$$"
trap 'rm -f "$combined"' EXIT
lipo "$combined" -verify_arch arm64 x86_64
min=$(xcrun vtool -arch x86_64 -show-build "$combined" | awk '/minos/ {print $2;exit}')
test "$min" = 11.0 || { echo "Neo Harness CLI minimum macOS $min, expected 11.0" >&2; exit 1; }
# Stage tracked assets through the owning Rust CLI; never copy a mutable
# source checkout, unrelated Git symlinks, or private ~/.neo settings.
native="$binroot/aarch64-apple-darwin/release/neo-rs"
test "$(uname -m)" = x86_64 && native="$binroot/x86_64-apple-darwin/release/neo-rs"
NEO_HARNESS_ROOT="$source_root" "$native" package stage "$out" >/dev/null
cp "$combined" "$out/bin/neo"
cp "$(cd "$(dirname "$0")/.." && pwd)/Resources/DefaultGlobalAgentRules.md" "$out/default-global-AGENTS.md"
python3 - "$out/manifest.json" <<'PY'
import json,sys
p=sys.argv[1];j=json.load(open(p));assert j['name']=='neo-harness-rust' and j['revision']=='5660041a5c22904886cb8e1129da96fa67881eb1';j['architecture']='universal';open(p,'w').write(json.dumps(j,indent=2)+'\n')
PY
"$out/bin/neo" --help >/dev/null
ls -l "$out/bin/neo"
