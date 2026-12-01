#!/usr/bin/env bash
# Darni.sdef's real AppleScript surface, with nothing on screen (security PRE, ruling 7).
# Builds surface-probe.swift into a throwaway UI-element app carrying Resources/Darni.sdef and runs
# it: it sends Apple Events to itself and fails if anything outside the dictionary answers
# (get properties, every window, count tabs, URL of a tab, make, set, delete, close, save, print,
# duplicate, Chromium's execute javascript and bookmarks). Its own bundle ID, so no other app is
# ever addressed; events to its own process need no Automation consent (no privacy prompt).
#
#   check-surface.sh [--bundle <built ReArc.app>]
#
# It first runs install-dictionary.sh on a copy of the engine's Info.plist keys and a stand-in
# scripting.sdef, and checks scripting.sdef is gone and Info.plist names Darni.sdef (AS-01). With
# --bundle it also checks a built bundle the same way (read only).
set -euo pipefail
SHELL_DIR="$(cd "$(dirname "$0")/../.." && pwd)"
BUILT=""
if [ "${1:-}" = "--bundle" ]; then BUILT="${2:?--bundle needs a path}"; fi
WORK="$(mktemp -d "${TMPDIR:-/tmp}/darni-sdef-probe.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT
APP="$WORK/DarniSdefProbe.app"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$SHELL_DIR/Resources/Darni.sdef" "$APP/Contents/Resources/Darni.sdef"
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleIdentifier</key><string>ae.imara.darni.sdef-probe</string>
  <key>CFBundleName</key><string>DarniSdefProbe</string>
  <key>CFBundleExecutable</key><string>probe</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>LSUIElement</key><true/>
  <key>NSPrincipalClass</key><string>NSApplication</string>
  <key>NSAppleScriptEnabled</key><true/>
  <key>OSAScriptingDefinition</key><string>Darni.sdef</string>
</dict></plist>
PLIST
# AS-01: the bundle step on a bundle as the engine makes it (Chromium's keys and its dictionary).
ENGINE_LIKE="$WORK/EngineLike.app"
mkdir -p "$ENGINE_LIKE/Contents/Resources"
cat > "$ENGINE_LIKE/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleIdentifier</key><string>ae.imara.darni.engine-like</string>
  <key>NSAppleScriptEnabled</key><true/>
  <key>OSAScriptingDefinition</key><string>scripting.sdef</string>
</dict></plist>
PLIST
printf '<dictionary><suite name="Chromium Suite" code="CrSu"><command name="execute" code="CrSuExJa"/></suite></dictionary>\n' \
  > "$ENGINE_LIKE/Contents/Resources/scripting.sdef"
if "$SHELL_DIR/scripts/applescript/install-dictionary.sh" --check "$ENGINE_LIKE" >/dev/null; then
  echo "FAIL the check passed a bundle that still has Chromium's dictionary"; exit 1
fi
"$SHELL_DIR/scripts/applescript/install-dictionary.sh" "$ENGINE_LIKE"
echo "PASS install-dictionary.sh removes scripting.sdef and names Darni.sdef (AS-01)"
if [ -n "$BUILT" ]; then "$SHELL_DIR/scripts/applescript/install-dictionary.sh" --check "$BUILT"; fi

xcrun swiftc -O -o "$APP/Contents/MacOS/probe" "$SHELL_DIR/scripts/applescript/surface-probe.swift"
# Run directly (not through Launch Services): it never becomes the active app and shows nothing.
"$APP/Contents/MacOS/probe"
