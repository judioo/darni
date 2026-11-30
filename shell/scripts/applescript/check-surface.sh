#!/usr/bin/env bash
# Darni.sdef's real AppleScript surface, with nothing on screen (security PRE, ruling 7).
# Builds surface-probe.swift into a throwaway UI-element app carrying Resources/Darni.sdef and runs
# it: it sends Apple Events to itself and fails if anything outside the dictionary answers
# (get properties, every window, count tabs, URL of a tab, make, set, delete, close, save, print,
# duplicate, Chromium's execute javascript and bookmarks). Its own bundle ID, so no other app is
# ever addressed; events to its own process need no Automation consent (no privacy prompt).
set -euo pipefail
SHELL_DIR="$(cd "$(dirname "$0")/../.." && pwd)"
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
xcrun swiftc -O -o "$APP/Contents/MacOS/probe" "$SHELL_DIR/scripts/applescript/surface-probe.swift"
# Run directly (not through Launch Services): it never becomes the active app and shows nothing.
"$APP/Contents/MacOS/probe"
