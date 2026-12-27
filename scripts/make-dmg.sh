#!/bin/bash
# Makes dist/ScreenSalvage.dmg for other Macs: a universal build (Apple
# silicon and Intel), signed ad hoc so that nobody's personal signing
# identity ends up in a public download. Not notarised: the first launch
# needs "Open Anyway" in System Settings, Privacy & Security.
set -euo pipefail
cd "$(dirname "$0")/.."

VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' Support/Info.plist)"
STAGE="$(mktemp -d "${TMPDIR:-/tmp}/screensalvage-dmg.XXXXXX")"
APP="$STAGE/ScreenSalvage.app"

swift build -c release --arch arm64 --arch x86_64
BIN="$(swift build -c release --arch arm64 --arch x86_64 --show-bin-path)/ScreenSalvage"

mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Library/LaunchAgents" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/ScreenSalvage"
# The debug map names the folder the app was built in. Leave it out.
strip -S "$APP/Contents/MacOS/ScreenSalvage"
# Read all of it first: with pipefail, a grep that stops at the first match
# ends strings early and the test would come out false.
NAMED="$(strings -a "$APP/Contents/MacOS/ScreenSalvage" | grep -e "/Users/" -e "$HOME" || true)"
if [ -n "$NAMED" ]; then
    echo "The binary still names a home folder; not packaging it." >&2
    echo "$NAMED" | head -5 >&2
    exit 1
fi
cp Support/Info.plist "$APP/Contents/Info.plist"
cp Support/local.screensalvage.agent.plist "$APP/Contents/Library/LaunchAgents/"
cp Support/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
cp LICENSE "$APP/Contents/Resources/LICENSE.txt"
codesign --force --sign - --timestamp=none "$APP"
codesign --verify --deep --strict "$APP"

ln -s /Applications "$STAGE/Applications"
mkdir -p dist
rm -f dist/ScreenSalvage.dmg
hdiutil create -quiet -volname "ScreenSalvage $VERSION" -srcfolder "$STAGE" -ov -format UDZO dist/ScreenSalvage.dmg
rm -rf "$STAGE"

echo "Built dist/ScreenSalvage.dmg (version $VERSION)"
lipo -archs "$BIN"
shasum -a 256 dist/ScreenSalvage.dmg
