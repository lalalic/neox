#!/bin/bash
# Build-only test. No production app host, real account or remote provider.
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"; mac="$(cd "$here/../.." && pwd)"
: "${NEO_STYLE_DERIVED:=${TMPDIR:-/tmp}/neo-dh-fixture-build}"
cd "$mac"
xcodegen generate --spec project.yml
xcodebuild -quiet -project NeoY.xcodeproj -scheme NeoY -configuration Debug -derivedDataPath "$NEO_STYLE_DERIVED" CODE_SIGNING_ALLOWED=NO build
bd="$NEO_STYLE_DERIVED/Build/Products/Debug"; native="$bd/NeoY.app/Contents"; tmp="$(mktemp -d)"; trap 'rm -rf -- "$tmp"' EXIT
app="$tmp/StyleWorkshopFixture.app/Contents"; mkdir -p "$app/MacOS" "$app/Resources"
cp "$native"/Resources/DigitalHuman* "$native"/Resources/{SpriteStudioGNM.mjs,neo-dh-supervise.py,neo_dh_media.py} "$app/Resources/"
printf '%s' '<?xml version="1.0"?><plist version="1.0"><dict><key>CFBundleExecutable</key><string>StyleWorkshopFixture</string><key>CFBundleIdentifier</key><string>com.neox.test.dh</string></dict></plist>' > "$app/Info.plist"
swiftc -target "$(uname -m)-apple-macos11.0" -parse-as-library -I "$bd" -F "$bd" "$here/StyleWorkshopFixture.swift" "$native/MacOS/NeoY.debug.dylib" -Xlinker -rpath -Xlinker "$native/MacOS" -Xlinker -rpath -Xlinker "$native/Frameworks" -o "$app/MacOS/StyleWorkshopFixture"
remote="$tmp/RemoteFixture.app/Contents"; mkdir -p "$remote/MacOS" "$remote/Resources" "$tmp/run"
cp "$native"/Resources/{neo_dh_media.py,neo-dh-gnm-composite.py,neo-dh-gnm-job.py} "$remote/Resources/"
printf '%s' '<?xml version="1.0"?><plist version="1.0"><dict><key>CFBundleExecutable</key><string>RemoteFixture</string><key>CFBundleIdentifier</key><string>com.neox.test.dhremote</string></dict></plist>' > "$remote/Info.plist"
swiftc -target "$(uname -m)-apple-macos11.0" -parse-as-library -I "$bd" -F "$bd" "$here/DigitalHumanRemoteFixture.swift" "$native/MacOS/NeoY.debug.dylib" -Xlinker -rpath -Xlinker "$native/MacOS" -Xlinker -rpath -Xlinker "$native/Frameworks" -o "$remote/MacOS/RemoteFixture"
ffmpeg -nostdin -v error -f lavfi -i 'testsrc2=size=96x64:rate=30' -t 1 -c:v libx264 -pix_fmt yuv420p "$tmp/input.mp4"
ffmpeg -nostdin -v error -f lavfi -i 'sine=frequency=440:sample_rate=44100' -t 1 -ac 2 "$tmp/input.wav"
"$remote/MacOS/RemoteFixture" "$tmp/result.mp4" "$tmp/input.mp4" "$tmp/input.wav" "$tmp/run"
node "$here/qa-dh-lifecycle.mjs" "$app/MacOS/StyleWorkshopFixture"
