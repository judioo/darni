#!/usr/bin/env bash
# The on-screen AppleScript step for the first RC with Darni.sdef (security/PRE-agent-integration-
# applescript.md, run condition 2). For a break, with the screen token: it talks to a running QA
# Darni through osascript, as an agent would, and checks each outcome in Darni's own log
# (<data dir>/scripting.log), not on the screen.
#
#   onscreen-check.sh --app /path/to/QA/ReArc.app --data-dir <the QA run's REARC_DATA_DIR> \
#                     [--input-cmd '<posts one key or click in Darni>'] \
#                     [--sheet-cmd '<opens a sheet in Darni>'] [--sheet-close-cmd '<closes it>'] \
#                     [--private-cmd '<opens a private window>']
#
# Without a --*-cmd hook the step says what to do and waits for Return.
#
# Before it runs:
# - The QA build has the product's identifier: scripts/release.sh --qa --real-id-for onscreen-check.
#   (A plain --qa bundle is a verify copy, com.rearc.browser.verify, and is refused here.)
# - The QA build is running, with --data-dir as its data folder, and it is the only Darni running
#   (the script checks: an osascript to the bundle ID must not reach the owner's Darni).
# - The first command from this terminal shows macOS's Automation prompt ("<terminal> wants to
#   control Darni"). Only the owner may answer it; the script waits for it. Remove the consent
#   afterwards in System Settings › Privacy & Security › Automation if it should not stay.
# - The switch (Settings › Advanced › Allow other apps to control Darni) lives in the
#   com.rearc.browser defaults, which a QA build shares with the owner's Darni. The script saves its
#   value, turns it on for the run and puts the saved value back at the end.
set -euo pipefail

APP="" DATA="" INPUT_CMD="" SHEET_CMD="" SHEET_CLOSE_CMD="" PRIVATE_CMD=""
while [ $# -gt 0 ]; do
  case "$1" in
    --app) APP="$2"; shift 2 ;;
    --data-dir) DATA="$2"; shift 2 ;;
    --input-cmd) INPUT_CMD="$2"; shift 2 ;;
    --sheet-cmd) SHEET_CMD="$2"; shift 2 ;;
    --sheet-close-cmd) SHEET_CLOSE_CMD="$2"; shift 2 ;;
    --private-cmd) PRIVATE_CMD="$2"; shift 2 ;;
    *) echo "unknown argument $1" >&2; exit 2 ;;
  esac
done
[ -d "$APP" ] && [ -d "$DATA" ] || { echo "usage: $0 --app <QA ReArc.app> --data-dir <its data folder>" >&2; exit 2; }
[ "$DATA" != "$HOME/Library/Application Support/ReArc" ] || { echo "refusing: that is the owner's data folder" >&2; exit 2; }
# This step is on the exceptions list (scripts/release/real-id-exceptions.txt, "onscreen-check"):
# the switch it turns is in the com.rearc.browser defaults and the Automation consent is for the
# product's identifier, so the QA build keeps com.rearc.browser. A verify copy
# (com.rearc.browser.verify, the default for release.sh --qa) reads another domain: refused.
"$(cd "$(dirname "$0")/../release" && pwd)/verify-bundle.sh" require-real "$APP" "onscreen-check.sh" \
  || { echo "build the QA bundle with: scripts/release.sh --qa --real-id-for onscreen-check" >&2; exit 2; }
LOG="$DATA/scripting.log"
DOMAIN=com.rearc.browser KEY=ReArcAllowOtherAppsControl
# One key of the person's domain, never the whole domain: through the defaults guard (QD-06).
# shellcheck source=../release/defaults_guard.sh
source "$(dirname "$0")/../release/defaults_guard.sh"

# Only the QA build may be running. Each Darni is the QA build only by the program the system says
# it runs (release/running_program.py runs-own: inside the QA app, or the same file as its main
# program with that file's CDHash, as its code-sign clone is), never by `ps`'s name, argv[0].
RUNNING_PROGRAM="$(cd "$(dirname "$0")/../release" && pwd)/running_program.py"
APP_PATH="$(cd "$APP" && pwd)"
running="$(pgrep -f "/Contents/MacOS/ReArc( |$)" || true)"
[ -n "$running" ] || { echo "no Darni running" >&2; exit 2; }
for pid in $running; do
  python3 -I "$RUNNING_PROGRAM" runs-own "$pid" "$APP_PATH" && continue
  path="$(python3 -I "$RUNNING_PROGRAM" program "$pid" 2>/dev/null || echo "process $pid, its program unread")"
  echo "refusing: another Darni is running ($path)" >&2; exit 2
done

saved="$(defaults read "$DOMAIN" "$KEY" 2>/dev/null || echo absent)"
restore() {
  if [ "$saved" = absent ]; then defaults_guard_delete_key "$DOMAIN" "$KEY"
  else defaults_guard_write_key "$DOMAIN" "$KEY" -bool "$([ "$saved" = 1 ] && echo YES || echo NO)"; fi
}
trap restore EXIT

as() { osascript -e "tell application \"$APP\"" -e "$1" -e "end tell" 2>&1; }
hook() { if [ -n "$1" ]; then sh -c "$1"; else read -r -p "$2 Then press Return. " _; fi; }
# Input must be in Darni within the last 2 s: a hook posts it; by hand, the tester keeps clicking.
recent_input() {
  if [ -n "$INPUT_CMD" ]; then sh -c "$INPUT_CMD"
  else read -r -p "Press Return, then keep clicking in Darni's window for 5 seconds. " _; sleep 2; fi
}
fail() { echo "FAIL $*"; exit 1; }
last_log() { tail -n 1 "$LOG" 2>/dev/null || true; }

echo "1. The switch off: every command fails."
defaults_guard_write_key "$DOMAIN" "$KEY" -bool NO
out="$(as 'list spaces')" || true
case "$out" in *"does not allow other apps"*) echo "PASS switch off: $out" ;; *) fail "switch off answered: $out" ;; esac

echo "2. The switch on: list spaces."
defaults_guard_write_key "$DOMAIN" "$KEY" -bool YES
sleep 1
out="$(as 'list spaces' )" || fail "list spaces: $out"
echo "   $out"
spaces="$(grep -o 'space-[0-9a-f]\{16\}' <<<"$out" | sort -u)"
[ -n "$spaces" ] || fail "no space ids in: $out"
first="$(head -n1 <<<"$spaces")"
second="$(sed -n 2p <<<"$spaces")"
[ -n "$second" ] || fail "the QA profile needs two spaces"
grep -q -i 'http\|/Users/\|private' <<<"$out" && fail "the listing names more than spaces: $out"
echo "PASS list spaces ($(wc -l <<<"$spaces" | tr -d ' ') spaces)"

echo "3. open url while the person's input is recent: a tab added, not selected."
recent_input
out="$(as "open url \"https://example.com/onscreen-check\" in space \"$first\"")" || fail "open url: $out"
line="$(last_log)"
case "$line" in *"open url space=$first url=https://example.com done: opened in the background"*) echo "PASS $line" ;; *) fail "log: $line" ;; esac
echo "   Check on screen: a new example.com tab, not selected, and the toast \"Opened by <terminal>\"."

echo "4. focus space within 2 s of the person's input: refused."
recent_input
out="$(as "focus space \"$second\"")" && fail "focus space was not refused"
case "$out" in *"The person is using Darni"*) echo "PASS refused: $out" ;; *) fail "focus space: $out" ;; esac

echo "5. focus space while a sheet is open: refused."
hook "$SHEET_CMD" "Open a sheet in Darni (for example a space's Rename) and leave it open."
sleep 2.5
out="$(as "focus space \"$second\"")" && fail "focus space was not refused with a sheet open"
case "$out" in *"sheet, prompt or dialog"*) echo "PASS refused: $out" ;; *) fail "focus space: $out" ;; esac
hook "$SHEET_CLOSE_CMD" "Close the sheet."

echo "6. focus space when idle: the space comes on screen, Darni stays behind other apps."
sleep 2.5
front_before="$(lsappinfo front)"
out="$(as "focus space \"$second\"")" || fail "focus space: $out"
[ "$(lsappinfo front)" = "$front_before" ] || fail "the front app changed"
echo "PASS focus space; front app unchanged"

echo "7. A private window is never listed."
before="$(as 'list spaces')"
hook "$PRIVATE_CMD" "Open a private window (Shift-Command-N) and load any page in it."
sleep 1.1
after="$(as 'list spaces')"
[ "$before" = "$after" ] || fail "the listing changed with a private window open: $after"
echo "PASS private window not listed"

echo "8. What the log keeps: scheme and host only."
grep -q 'onscreen-check' "$LOG" && fail "the log kept a path"
echo "PASS log has no path"
echo "APPLESCRIPT ONSCREEN PASS"
