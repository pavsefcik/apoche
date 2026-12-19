#!/usr/bin/env bash
# Builds Apoché.app with swiftc only. No Xcode project, no xcodebuild, and no
# Finder extension: New File lives in the HUD.
set -euo pipefail
cd "$(dirname "$0")"

APP_NAME="Apoché"
APP="$PWD/build/$APP_NAME.app"
SIGN_NAME="Apoche Local Signing"
TARGET="arm64-apple-macos26.0"

echo "==> Cleaning build/"
rm -rf build
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

if [ ! -f Resources/AppIcon.icns ] || [ scripts/gen_icon.swift -nt Resources/AppIcon.icns ]; then
  echo "==> Rendering app icon"
  swift scripts/gen_icon.swift
fi

echo "==> Compiling app"
# macOS bash 3.2 has no globstar, so Sources/**/*.swift must be expanded by find.
# shellcheck disable=SC2046
swiftc -O -swift-version 5 -target "$TARGET" \
  -framework AppKit -framework SwiftUI -framework Carbon -framework ServiceManagement \
  -framework FoundationModels \
  $(find Sources -name '*.swift') \
  -o "$APP/Contents/MacOS/Apoche"

echo "==> Assembling bundle"
cp Resources/Info.plist "$APP/Contents/Info.plist"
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

echo "==> Signing"
codesign --force --sign "$SIGN_NAME" "$APP"

echo
echo "Built:"
echo "  $APP"
