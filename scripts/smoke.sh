#!/usr/bin/env bash
# Unattended, re-runnable end-to-end check: build, signature, CLI hooks, HUD
# faces, screenshots. Exits non-zero if any step fails.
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

# Capture the HUD in one mode. Archicad uses synthetic rows so the shot is
# meaningful on machines without Archicad installed.
capture_face() {
  local mode="$1"
  local extra=()
  [ "$mode" = "archicad" ] && extra=(--demo-rows 3)

  "$BINARY" --quit >/dev/null 2>&1
  sleep 0.4
  "$BINARY" --show "$mode" ${extra[@]+"${extra[@]}"} >/dev/null 2>&1 &
  local pid=$!
  disown "$pid" 2>/dev/null
  sleep 1.5
  rm -f "/tmp/apoche-$mode.png"
  if screencapture -x "/tmp/apoche-$mode.png" && [ -s "/tmp/apoche-$mode.png" ]; then
    pass "hud $mode"
  else
    fail "hud $mode"
  fi
  "$BINARY" --quit >/dev/null 2>&1
  sleep 0.3
}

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
echo "===== appex codesign"
if codesign --verify --deep --strict "$APPEX"; then
  pass "appex codesign"
else
  fail "appex codesign"
fi

echo
echo "===== --menu-selftest"
if "$BINARY" --menu-selftest; then
  pass "--menu-selftest"
else
  fail "--menu-selftest"
fi

echo
echo "===== pluginkit"
PLUGIN="$("pluginkit" -m -i com.pavel.apoche.FinderSync 2>/dev/null || true)"
echo "$PLUGIN"
if printf '%s' "$PLUGIN" | grep -q "com.pavel.apoche.FinderSync"; then
  pass "pluginkit registration"
else
  fail "pluginkit registration"
fi

echo
echo "===== --version"
VERSION="$("$BINARY" --version 2>&1)"
echo "$VERSION"
if [ "$VERSION" = "Apoché 0.1.0 (1)" ]; then pass "--version"; else fail "--version"; fi

echo
echo "===== --selftest"
# Through LaunchServices, not as a child of this shell: TCC attributes a grant
# to the responsible process, so a terminal-spawned run reports the terminal's
# permissions instead of the app's (the same binary read "accessibility not
# granted" from a shell and "granted" through `open`). `open` returns before the
# work is done, hence the wait for the closing line.
SELFTEST_LOG="$(mktemp /tmp/apoche-selftest.XXXXXX)"
"$BINARY" --quit >/dev/null 2>&1
sleep 0.3
open -n --stdout "$SELFTEST_LOG" --stderr "$SELFTEST_LOG" -a "$APP" --args --selftest
for _ in $(seq 1 300); do
  grep -q "selftest finished" "$SELFTEST_LOG" 2>/dev/null && break
  sleep 0.3
done
SELFTEST_OUT="$(cat "$SELFTEST_LOG" 2>/dev/null)"
rm -f "$SELFTEST_LOG"
echo "$SELFTEST_OUT"
if printf '%s\n' "$SELFTEST_OUT" | grep -q "selftest finished (failures: 0)"; then
  pass "--selftest"
else
  fail "--selftest"
fi
for name in "onboarding" "accessibility" "pane vocabulary" "pane in use" "accessibility scope" \
            "screen recording" "automation mapping" "automation finder" "login item" "onboarding window" \
            "settings window" "migration missing source" "migration corrupt source" "migration copy failure"; do
  if printf '%s\n' "$SELFTEST_OUT" | grep -q "^ok  $name "; then
    pass "selftest: $name"
  else
    fail "selftest: $name"
  fi
done

echo
echo "===== --list"
if "$BINARY" --list >/dev/null 2>&1; then pass "--list"; else fail "--list"; fi

echo
echo "===== menu bar"
"$BINARY" --quit >/dev/null 2>&1
sleep 0.4
if open "$APP" --args --no-onboarding; then
  sleep 1.5
  if pgrep -x Apoche >/dev/null 2>&1; then pass "launch"; else fail "launch"; fi
  rm -f "$SHOT"
  if screencapture -x "$SHOT" && [ -s "$SHOT" ]; then
    pass "screencapture $SHOT"
  else
    fail "screencapture menubar"
  fi
else
  fail "launch"
fi
"$BINARY" --quit >/dev/null 2>&1
sleep 0.3

echo
echo "===== HUD faces"
for mode in archicad bookmarks paths copies; do
  capture_face "$mode"
done

echo
echo "===== summary"
echo "PASS: $PASS  FAIL: $FAIL"
if [ "$FAIL" -ne 0 ]; then
  echo "Failed: $FAILED"
  exit 1
fi
exit 0
