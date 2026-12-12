#!/usr/bin/env bash
# Builds Apoché.app and its embedded Finder Sync extension with swiftc only.
# No Xcode project, no xcodebuild.
set -euo pipefail
cd "$(dirname "$0")"

APP_NAME="Apoché"
APP="$PWD/build/$APP_NAME.app"
APPEX="$APP/Contents/PlugIns/FinderSync.appex"
SIGN_NAME="Apoche Local Signing"
SIGN_ENTITLEMENTS="$PWD/Extension/FinderSync.entitlements"
TARGET="arm64-apple-macos26.0"

echo "==> Cleaning build/"
rm -rf build
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$APPEX/Contents/MacOS"

if [ ! -f Resources/AppIcon.icns ] || [ scripts/gen_icon.swift -nt Resources/AppIcon.icns ]; then
  echo "==> Rendering app icon"
  swift scripts/gen_icon.swift
fi

echo "==> Compiling app"
# macOS bash 3.2 has no globstar, so Sources/**/*.swift must be expanded by find.
# shellcheck disable=SC2046
swiftc -O -swift-version 5 -target "$TARGET" \
  -framework AppKit -framework SwiftUI -framework Carbon -framework ServiceManagement \
  $(find Sources -name '*.swift') \
  -o "$APP/Contents/MacOS/Apoche"

echo "==> Compiling Finder Sync extension"
# The appex module may not be named FinderSync: `import FinderSync` would become
# a self-import and FIFinderSync would vanish. Its principal class is therefore
# ApocheFinderSync.FinderSync in Extension/Info.plist.
# The extension carries its own Localized.swift (a second L symbol cannot share
# a module) and shares the menu model + file types + shortcut cache with the app.
# FinderAction is app-only: it references AppDelegate.urlScheme.
# shellcheck disable=SC2046
swiftc -O -swift-version 5 -target "$TARGET" \
  -module-name ApocheFinderSync -application-extension \
  -framework AppKit -framework FinderSync -framework Carbon \
  -Xlinker -e -Xlinker _NSExtensionMain \
  $(find Extension -name '*.swift') \
  Sources/Finder/NewFileType.swift \
  Sources/Finder/ShortcutConfig.swift \
  Sources/Shared/FinderMenu.swift \
  Sources/Shared/AppPaths.swift \
  -o "$APPEX/Contents/MacOS/FinderSync"

echo "==> Assembling bundle"
cp Resources/Info.plist "$APP/Contents/Info.plist"
cp Extension/Info.plist "$APPEX/Contents/Info.plist"
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
cp -R Resources/en.lproj "$APP/Contents/Resources/en.lproj"

if ! security find-identity -p codesigning 2>/dev/null | grep -q "$SIGN_NAME"; then
  echo "==> Signing identity missing, creating it"
  ./scripts/setup-signing.sh
fi

# The keychain locks on sleep (`-l` in setup-signing.sh), and codesign then puts
# up a "enter the keychain password" dialog that fails an unattended build with
# errSecInternalComponent. Unlock it here every time; the password is the one
# scripts/setup-signing.sh created, overridable for a keychain of your own.
echo "==> Unlocking signing keychain"
security unlock-keychain -p "${APOCHE_SIGNING_PASSWORD:-apoche-local}" \
  "$PWD/signing/Apoche.keychain-db" >/dev/null 2>&1 \
  || echo "    could not unlock signing/Apoche.keychain-db — if the password differs,\n    either set APOCHE_SIGNING_PASSWORD or run scripts/setup-signing.sh --reset"

echo "==> Signing inside-out"
codesign --force --sign "$SIGN_NAME" --entitlements "$SIGN_ENTITLEMENTS" "$APPEX"
codesign --force --sign "$SIGN_NAME" "$APP"

echo
echo "Built:"
echo "  $APP"
echo "  $APPEX"
