#!/usr/bin/env bash
# Build and Developer ID sign a universal Neo DMG on the owner's Mac.
# GitHub Actions notarizes/staples/publishes this exact locally built artifact.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
NEOX_ROOT="$(cd "$HERE/../.." && pwd)"
HARNESS_ROOT="${1:?usage: build-release-local.sh PINNED_NEO_HARNESS_ROOT OUTPUT_DIR}"
OUT="${2:?missing output directory}"
[[ "$HARNESS_ROOT" == /* && "$OUT" == /* ]] || { echo 'Use absolute paths' >&2; exit 2; }
[[ ! -e "$OUT" ]] || { echo "Refusing to overwrite $OUT" >&2; exit 2; }
[[ -d "$HARNESS_ROOT/.git" || -f "$HARNESS_ROOT/.git" ]] || { echo 'Harness source must be a Git checkout' >&2; exit 2; }
[[ -z "$(git -C "$NEOX_ROOT" status --porcelain)" ]] || { echo 'Release source must be a clean Git checkout' >&2; exit 2; }
for program in xcodegen xcodebuild cargo lipo codesign security hdiutil; do
  command -v "$program" >/dev/null || { echo "Missing $program" >&2; exit 2; }
done
VERSION=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$HERE/Resources/Info.plist")
[[ "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo 'Invalid app version' >&2; exit 2; }
IDENTITY=$(security find-identity -v -p codesigning | sed -n 's/^.*"\(Developer ID Application: [^"]*\)"$/\1/p')
[[ -n "$IDENTITY" && "$(printf '%s\n' "$IDENTITY" | wc -l | tr -d ' ')" == 1 ]] || { echo 'Expected one valid Developer ID Application identity' >&2; exit 2; }

mkdir -p "$OUT/derived" "$OUT/rust" "$OUT/stage" "$OUT/harness"
export MACOSX_DEPLOYMENT_TARGET=11.0
xcodegen generate --spec "$HERE/project.yml"
xcodebuild -project "$HERE/NeoY.xcodeproj" -scheme NeoY -configuration Release \
  -derivedDataPath "$OUT/derived" -arch arm64 -arch x86_64 ONLY_ACTIVE_ARCH=NO \
  CODE_SIGNING_ALLOWED=NO build
APP="$OUT/stage/Neo.app"
ditto "$OUT/derived/Build/Products/Release/NeoY.app" "$APP"

for crate in CoreRust FileServer ClusterRust; do
  manifest="$HERE/$crate/Cargo.toml"
  for arch in aarch64-apple-darwin x86_64-apple-darwin; do
    CARGO_TARGET_DIR="$OUT/rust/$crate" cargo build --release --locked \
      --manifest-path "$manifest" --target "$arch"
  done
  case "$crate" in
    CoreRust) binary=neoy-core-rust ;;
    FileServer) binary=neoy-file-server ;;
    ClusterRust) binary=neo-cluster-rust ;;
  esac
  lipo -create "$OUT/rust/$crate/aarch64-apple-darwin/release/$binary" \
    "$OUT/rust/$crate/x86_64-apple-darwin/release/$binary" \
    -output "$APP/Contents/Resources/$binary"
  lipo "$APP/Contents/Resources/$binary" -verify_arch arm64 x86_64
  test "$(xcrun vtool -arch x86_64 -show-build "$APP/Contents/Resources/$binary" | awk '/minos/{print $2;exit}')" = '11.0'
  codesign --force --options runtime --timestamp --sign "$IDENTITY" "$APP/Contents/Resources/$binary"
done

# Stage the immutable, separately owned Neo Rust Harness from its pinned
# Git revision; never include an arbitrary local working tree in a release.
rmdir "$OUT/harness"
CARGO_TARGET_DIR="$OUT/harness-target" "$HERE/scripts/stage-native-harness.sh" \
  "$HARNESS_ROOT" "$OUT/harness"
ditto "$OUT/harness" "$APP/Contents/Resources/NeoHarness"
codesign --force --options runtime --timestamp --sign "$IDENTITY" \
  "$APP/Contents/Resources/NeoHarness/bin/neo"
lipo "$APP/Contents/MacOS/NeoY" -verify_arch arm64 x86_64
codesign --force --deep --options runtime --timestamp --sign "$IDENTITY" \
  --entitlements "$HERE/Resources/NeoY.entitlements" "$APP"
codesign --verify --deep --strict "$APP"
hdiutil create -volname Neo -srcfolder "$OUT/stage" -format UDZO -ov \
  "$OUT/Neo-${VERSION}-macos.dmg"
shasum -a 256 "$OUT/Neo-${VERSION}-macos.dmg"
echo "LOCAL_SIGNED_DMG=$OUT/Neo-${VERSION}-macos.dmg"
