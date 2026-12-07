#!/bin/bash
# Builds dist/Orbit.app (Apple silicon, ad-hoc signed).
set -euo pipefail
cd "$(dirname "$0")/.."

swift build -c release --product Orbit
BIN="$(swift build -c release --show-bin-path)/Orbit"

if [ ! -f build/Orbit.icns ] || [ scripts/make-icon.swift -nt build/Orbit.icns ]; then
  mkdir -p build
  rm -rf build/Orbit.iconset
  swift scripts/make-icon.swift build/Orbit.iconset
  iconutil -c icns build/Orbit.iconset -o build/Orbit.icns
fi

APP=dist/Orbit.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
# SwiftPM stamps the deployment target (14.0) as the SDK too, and macOS then draws Orbit like a macOS 14 app:
# old window corners, square search fields, old pop-ups. Stamp the SDK it was really built with.
xcrun vtool -set-build-version macos 14.0 "$(xcrun --show-sdk-version)" -replace -output "$BIN.stamped" "$BIN"
mv "$BIN.stamped" "$BIN"
cp "$BIN" "$APP/Contents/MacOS/Orbit"
cp macos/Info.plist "$APP/Contents/Info.plist"
cp build/Orbit.icns "$APP/Contents/Resources/Orbit.icns"
# The photo globe's planet (Natural Earth, public domain; regenerate with scripts/make-globe.swift).
cp -R macos/Globe "$APP/Contents/Resources/Globe"
printf 'APPL????' > "$APP/Contents/PkgInfo"

# Ad-hoc signature. Pinning the designated requirement to the bundle ID keeps macOS privacy
# permissions (Desktop, Documents, Full Disk Access…) across rebuilds.
codesign --force --sign - -r='designated => identifier "io.github.pvn-ptl.orbit"' "$APP"
codesign --verify --strict "$APP"
echo "Built $APP ($(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' "$APP/Contents/Info.plist"))"
