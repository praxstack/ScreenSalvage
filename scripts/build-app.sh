#!/bin/bash
# Builds build/ScreenSalvage.app from the Swift package and signs it.
set -euo pipefail
cd "$(dirname "$0")/.."

swift build -c release

APP="build/ScreenSalvage.app"
mkdir -p "$APP/Contents/MacOS"
cp .build/release/ScreenSalvage "$APP/Contents/MacOS/ScreenSalvage"
cp Support/Info.plist "$APP/Contents/Info.plist"
mkdir -p "$APP/Contents/Resources"
cp Support/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
# The launch agent: starts the app at login and again after a crash.
mkdir -p "$APP/Contents/Library/LaunchAgents"
cp Support/local.screensalvage.agent.plist "$APP/Contents/Library/LaunchAgents/"

# A stable signing identity keeps the macOS permission across rebuilds.
# Without one the app is ad-hoc signed and macOS asks again after each build.
IDENTITY="${SCREENSALVAGE_SIGN_IDENTITY:-}"
if [ -z "$IDENTITY" ]; then
  IDENTITY="$(security find-identity -v -p codesigning | awk '/Apple Development/ {print $2; exit}')"
fi
codesign --force --sign "${IDENTITY:--}" --identifier local.screensalvage.app "$APP"
echo "Built $APP (signed with ${IDENTITY:-ad-hoc})"
