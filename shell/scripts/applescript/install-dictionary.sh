#!/usr/bin/env bash
# Puts Darni's AppleScript dictionary in an app bundle, in place of Chromium's (security AS-01,
# PRE-agent-integration-applescript.md). bundle-chromium.sh runs it before signing.
#
#   install-dictionary.sh <ReArc.app>           install
#   install-dictionary.sh --check <ReArc.app>   check a built bundle: Darni.sdef present and the
#                                               same as the repo's, scripting.sdef absent, Info.plist
#                                               naming Darni.sdef. Exit 1 on any difference.
#
# Chromium's scripting.sdef (Standard Suite, windows, tabs, bookmarks, execute javascript, make new
# window) is turned on by the engine's own Info.plist, and its classes are live in the framework.
# Darni.sdef has three commands that all fail until the person turns on Settings › Advanced › Allow
# other apps to control Darni, and macOS asks the person once for each sending app. A receiver needs
# no entitlement, and none is added.
set -euo pipefail
SHELL_DIR="$(cd "$(dirname "$0")/../.." && pwd)"
SDEF="$SHELL_DIR/Resources/Darni.sdef"
check=0
if [ "${1:-}" = "--check" ]; then check=1; shift; fi
APP="${1:?usage: install-dictionary.sh [--check] <app bundle>}"
PLIST="$APP/Contents/Info.plist"
RES="$APP/Contents/Resources"

if [ "$check" = 0 ]; then
  cp "$SDEF" "$RES/Darni.sdef"
  rm -f "$RES/scripting.sdef"
  plutil -replace NSAppleScriptEnabled -bool true "$PLIST"
  plutil -replace OSAScriptingDefinition -string Darni.sdef "$PLIST"
fi

failures=0
problem() { echo "FAIL $*"; failures=$((failures + 1)); }
[ -f "$RES/Darni.sdef" ] && cmp -s "$SDEF" "$RES/Darni.sdef" || problem "Resources/Darni.sdef missing or not the repo's"
[ ! -e "$RES/scripting.sdef" ] || problem "Resources/scripting.sdef (Chromium's dictionary) is present (AS-01)"
[ "$(plutil -extract OSAScriptingDefinition raw -o - "$PLIST" 2>/dev/null)" = Darni.sdef ] || problem "Info.plist OSAScriptingDefinition is not Darni.sdef"
[ "$(plutil -extract NSAppleScriptEnabled raw -o - "$PLIST" 2>/dev/null)" = true ] || problem "Info.plist NSAppleScriptEnabled is not true"
if grep -q -r --include='*.sdef' -l 'CrSuExJa\|corecrel' "$RES" 2>/dev/null; then problem "a dictionary in Resources declares execute javascript or make"; fi
if [ "$failures" = 0 ]; then echo "DICTIONARY PASS ($APP)"; else exit 1; fi
