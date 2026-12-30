#!/bin/bash
# Build, do not install. Never launch the Neo.app application delegate, never use
# real auth files, API workers or image providers. No npm install in this script.
set -euo pipefail
: "${NEO_REPO:?path to the matching checkout of Neo with Style Workshop backend}"
here="$(cd "$(dirname "$0")" && pwd)"; mac="$(cd "$here/../.." && pwd)"
: "${NEO_STYLE_DERIVED:=$TMPDIR/neo-style-derived}"
cd "$NEO_REPO"; cargo build --locked -p neo-neos-store --bins
bin="$(cargo metadata --no-deps --format-version 1 | python3 -c 'import json,sys;print(json.load(sys.stdin)["target_directory"]+"/debug")')"
cd "$mac"; xcodegen generate --spec project.yml; xcodebuild -quiet -project NeoY.xcodeproj -scheme NeoY -configuration Debug -derivedDataPath "$NEO_STYLE_DERIVED" CODE_SIGNING_ALLOWED=NO build
bd="$NEO_STYLE_DERIVED/Build/Products/Debug"; native="$bd/NeoY.app/Contents"; tmp="$(mktemp -d)"; trap 'rm -rf -- "$tmp"' EXIT
app="$tmp/StyleWorkshopFixture.app/Contents"; mkdir -p "$app/MacOS" "$app/Resources"
cp "$native"/Resources/StyleWorkshop* "$app/Resources/"
printf '%s' '<?xml version="1.0"?><plist version="1.0"><dict><key>CFBundleExecutable</key><string>StyleWorkshopFixture</string><key>CFBundleIdentifier</key><string>com.neox.test.styleworkshop</string></dict></plist>' > "$app/Info.plist"
swiftc -target "$(uname -m)-apple-macos11.0" -parse-as-library -I "$bd" -F "$bd" "$here/StyleWorkshopFixture.swift" "$native/MacOS/NeoY.debug.dylib" -Xlinker -rpath -Xlinker "$native/MacOS" -Xlinker -rpath -Xlinker "$native/Frameworks" -o "$app/MacOS/StyleWorkshopFixture"
node "$here/qa-style-workshop.mjs" "$app/MacOS/StyleWorkshopFixture" "$bin"
