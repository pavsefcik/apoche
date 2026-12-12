#!/usr/bin/env bash
# Unattended, re-runnable end-to-end check: build, signature, CLI hooks, launch,
# screenshot. Exits non-zero if any step fails.
set -uo pipefail
cd "$(dirname "$0")/.."

APP="$PWD/build/Apoché.app"
BINARY="$APP/Contents/MacOS/Apoche"
APPEX="$APP/Contents/PlugIns/FinderSync.appex"
SHOT="/tmp/apoche-menubar.png"

PASS=0
FAIL=0
FAILED=""

pass() { echo "PASS  $1"; PASS=$((PASS + 1)); }
fail() { echo "FAIL  $1"; FAIL=$((FAIL + 1)); FAILED="$FAILED$1; "; }

echo "===== build.sh"
if ./build.sh; then pass "build"; else fail "build"; fi

echo
echo "===== codesign --verify"
if codesign --verify --deep --strict "$APP"; then
  pass "codesign verify"
else
  fail "codesign verify"
fi

echo
echo "===== appex entitlement"
if codesign -d --entitlements - "$APPEX" 2>/dev/null | grep -q "com.apple.security.app-sandbox"; then
  pass "appex sandbox entitlement"
else
  fail "appex sandbox entitlement"
fi

echo
echo "===== --version"
VERSION="$("$BINARY" --version 2>&1)"
echo "$VERSION"
if [ "$VERSION" = "Apoché 0.1.0 (1)" ]; then pass "--version"; else fail "--version"; fi

echo
echo "===== --selftest"
if "$BINARY" --selftest; then pass "--selftest"; else fail "--selftest"; fi

echo
echo "===== launch"
"$BINARY" --quit >/dev/null 2>&1 || true
if open "$APP"; then
  sleep 2
  if pgrep -x Apoche >/dev/null 2>&1; then
    pass "launch"
  else
    fail "launch"
  fi
else
  fail "launch"
fi

echo
echo "===== screencapture"
rm -f "$SHOT"
if screencapture -x "$SHOT" && [ -s "$SHOT" ]; then
  pass "screencapture $SHOT"
else
  fail "screencapture"
fi

echo
echo "===== summary"
echo "PASS: $PASS  FAIL: $FAIL"
if [ "$FAIL" -ne 0 ]; then
  echo "Failed: $FAILED"
  exit 1
fi
exit 0
