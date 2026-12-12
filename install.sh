#!/usr/bin/env bash
# Builds, replaces /Applications/Apoché.app, and re-registers the Finder Sync
# extension so Finder picks it up without a logout.
set -euo pipefail
cd "$(dirname "$0")"

APP_NAME="Apoché"
BUILD_APP="$PWD/build/$APP_NAME.app"
TARGET_APP="/Applications/$APP_NAME.app"
BUNDLE_ID="com.pavel.apoche"
APPEX_ID="$BUNDLE_ID.FinderSync"
LSREGISTER="/System/Library/Frameworks/CoreServices.framework/Versions/A/Frameworks/LaunchServices.framework/Versions/A/Support/lsregister"

./build.sh

echo "==> Quitting running copy"
"$BUILD_APP/Contents/MacOS/Apoche" --quit >/dev/null 2>&1 || true
for _ in 1 2 3 4 5; do
  pgrep -x Apoche >/dev/null 2>&1 || break
  sleep 0.5
done
pkill -x Apoche >/dev/null 2>&1 || true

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

echo "==> Registering app and extension"
"$LSREGISTER" -f "$TARGET_APP"
pluginkit -a "$TARGET_APP/Contents/PlugIns/FinderSync.appex" || true
pluginkit -e use -i "$APPEX_ID" || true

echo "==> Launching"
open "$TARGET_APP"

echo
echo "Installed: $TARGET_APP"
