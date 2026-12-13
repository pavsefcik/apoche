#!/usr/bin/env bash
# Builds, replaces /Applications/Apoché.app, and re-registers it with
# LaunchServices. No Finder extension: New File lives in the HUD.
set -euo pipefail
cd "$(dirname "$0")"

APP_NAME="Apoché"
BUILD_APP="$PWD/build/$APP_NAME.app"
TARGET_APP="/Applications/$APP_NAME.app"
BUNDLE_ID="com.pavel.apoche"
LSREGISTER="/System/Library/Frameworks/CoreServices.framework/Versions/A/Frameworks/LaunchServices.framework/Versions/A/Support/lsregister"

./build.sh

echo "==> Quitting running copy"
"$BUILD_APP/Contents/MacOS/Apoche" --quit >/dev/null 2>&1 || true
for _ in 1 2 3 4 5; do
  pgrep -x Apoche >/dev/null 2>&1 || break
  sleep 0.5
done
pkill -x Apoche >/dev/null 2>&1 || true

# The Finder extension is gone; unregister the copy the previous build left
# behind so Finder stops offering its old context menu.
pluginkit -r "$TARGET_APP/Contents/PlugIns/FinderSync.appex" 2>/dev/null || true

echo "==> Installing to $TARGET_APP"
rm -rf "$TARGET_APP"
ditto "$BUILD_APP" "$TARGET_APP"

echo "==> Removing other copies of $BUNDLE_ID"
for candidate in /Applications/*.app; do
  [ "$candidate" = "$TARGET_APP" ] && continue
  info="$candidate/Contents/Info.plist"
  [ -f "$info" ] || continue
  identifier="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$info" 2>/dev/null || true)"
  if [ "$identifier" = "$BUNDLE_ID" ]; then
    echo "    removing $candidate"
    rm -rf "$candidate"
  fi
done

echo "==> Registering app"
"$LSREGISTER" -f "$TARGET_APP"

echo "==> Launching"
open "$TARGET_APP"

echo
echo "Installed: $TARGET_APP"
