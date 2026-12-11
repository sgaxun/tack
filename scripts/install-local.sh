#!/bin/bash
set -euo pipefail

cd "$(dirname "$0")/.."

IDENTITY="${IDENTITY:-Developer ID Application: Gong Xun Hu (578A2MW824)}"
APP="build/darwin-arm64/Tack.app"
PLIST_SRC="scripts/dev.sgaxun.tack.smc.plist"
PLIST_DST="$APP/Contents/Library/LaunchDaemons/dev.sgaxun.tack.smc.plist"

go tool mygo build

mkdir -p "$(dirname "$PLIST_DST")"
cp "$PLIST_SRC" "$PLIST_DST"

if [ -d "$APP/Contents/Frameworks" ]; then
	find "$APP/Contents/Frameworks" -maxdepth 2 \( -name "*.dylib" -o -name "*.framework" \) -print0 | \
		xargs -0 -I{} codesign --force --options runtime --timestamp --sign "$IDENTITY" "{}"
fi

codesign --force --options runtime --timestamp --sign "$IDENTITY" "$APP"
codesign --verify --deep --strict "$APP"

(osascript -e 'tell application "Tack" to quit' 2>/dev/null || true)
sleep 1
pkill -x Tack 2>/dev/null || true
sleep 0.5

rm -rf /Applications/Tack.app
ditto "$APP" /Applications/Tack.app
codesign --verify --deep --strict /Applications/Tack.app
open -a /Applications/Tack.app
sleep 1
pgrep -x Tack
