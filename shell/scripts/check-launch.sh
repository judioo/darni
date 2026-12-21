#!/usr/bin/env bash
# Launches the Chromium bundle the way Finder, the Dock and other apps do (LaunchServices,
# through `open`), with no engine argument and no REARC_ENGINE, and checks that it reaches
# `ready` on the Chromium path. Two launches: plain, and with a link (the GetURL Apple
# Event other apps send). Each runs `--rearc-launch-probe` on a throwaway profile and never
# builds the sidebar, so the user's data is untouched; `-n` starts a separate instance, so
# a copy that is already running is left alone.
#
# Usage: scripts/check-launch.sh [--crash-baseline FILE] [path/to/Darni.app]
#   (default bundle: dist/chromium/Darni.app; a bundle still named ReArc.app works the same)
#   --crash-baseline FILE  crash reports that existed before; written when FILE is missing.
#                          release.sh takes it once, so a crash from a first attempt still
#                          fails a retry (security RC-0.1.0-564 S-10).
# A verify copy (bundle identifier com.rearc.browser.verify, scripts/release/verify-bundle.sh)
# is found by its path, as every bundle here, and when the check ends it is unregistered from
# LaunchServices and its defaults domain is removed, so the person's `open` and links never
# pick a stale copy (security/PRE-verify-bundle-identifier.md, 6 and 8).
# Exit status: 0 pass; 2 when the only failure was the teardown watchdog after both probes
# reached ready (the one case release.sh retries); 77 when a prompt window appeared while it ran
# by itself (scripts/release/prompt-window-watch.py); 1 for anything else. Every process of a
# probe must also be gone by 60 s after its quit. (NA-03's accept-on-match came out with engine
# tab/119, which takes the startup metrics' LaunchServices reads out of the Mac engine.)
set -euo pipefail

SHELL_DIR="$(cd "$(dirname "$0")/.." && pwd)"
source "$SHELL_DIR/scripts/release/qa-start-guard.sh"
# The probes run between two looks at this Mac's windows (security PT-01): release.sh's own, or,
# run by itself, this script again under the watch (status 77 when a prompt window appeared).
qa_under_prompt_watch "$0" "$@"
BASELINE=""
if [[ ${1:-} == --crash-baseline ]]; then BASELINE="${2:?--crash-baseline needs a file}"; shift 2; fi
APP="$(cd "$(dirname "${1:-$SHELL_DIR/dist/chromium/Darni.app}")" && pwd)/$(basename "${1:-Darni.app}")"
[[ -d $APP ]] || { echo "check-launch: no bundle at $APP" >&2; exit 1; }
# A shipped release bundle ignores REARC_DATA_DIR, --user-data-dir and the verification modes
# (RC-0.1.0-602 T-04): launched here it would open the person's own profile. Only the bundle
# scripts/release.sh is verifying (ReArcReleaseVerification in its signed Info.plist) takes them.
plist="$APP/Contents/Info.plist"
if [[ "$(plutil -extract ReArcRelease raw "$plist" 2>/dev/null || true)" == true \
  && "$(plutil -extract ReArcReleaseVerification raw "$plist" 2>/dev/null || true)" != true ]]; then
  echo "check-launch: $APP is a shipped release bundle, which has no verification mode; run this on the bundle release.sh is verifying" >&2
  exit 1
fi
# Whether this is a verify copy is verify-bundle.sh's to say (its identifier is written there).
VERIFY_BUNDLE="$SHELL_DIR/scripts/release/verify-bundle.sh"
if "$VERIFY_BUNDLE" is-verify "$APP" 2>/dev/null; then
  trap '"$VERIFY_BUNDLE" cleanup "$APP" || true' EXIT
  echo "check-launch: a verify copy ($("$VERIFY_BUNDLE" id)): mock keychain, its own defaults domain; unregistered when this ends"
fi
WORK="$(mktemp -d "${TMPDIR:-/tmp}/rearc-launch-check.XXXXXX")"
LINK="http://127.0.0.1:9/rearc-launch-check"
REPORTS="${REARC_CRASH_REPORTS:-$HOME/Library/Logs/DiagnosticReports}"
# Renderer, GPU and utility crashes never reach DiagnosticReports: Chromium's handler writes them
# as minidumps. Since RC-802 AC-02 the shell points it (BREAKPAD_DUMP_LOCATION) at
# <user-data-dir>/Crashpad, the probes' $WORK/profile-*/Crashpad below; builds before that
# used ~/Library/Application Support/Chromium/Crashpad whatever --user-data-dir said
# (security RC-0.1.0-602 T-11), still watched for older bundles. Colon-separated; tests override it.
CRASHPAD="${REARC_CRASHPAD_DIRS:-$HOME/Library/Application Support/Chromium/Crashpad}"
# The app and its helpers (which keep Chromium's names) and crashpad; then minidumps.
reports() {
  ls "$REPORTS" 2>/dev/null | grep -E '^(ReArc|Chromium Helper|chrome_crashpad_handler)' || true
  local dirs dir
  IFS=: read -ra dirs <<<"$CRASHPAD"
  for dir in "${dirs[@]}" "$WORK"/profile-*/Crashpad; do
    [[ -d $dir ]] && find "$dir" -type f -name '*.dmp' 2>/dev/null | sed 's|^|crashpad:|'
  done
  return 0
}
# A minidump names its modules' paths (UTF-16): one of the app's (Darni.app, or ReArc.app, the
# name before build 1054 that an updated copy keeps on disk), not another Chromium's.
rearc_dump() {
  python3 -I -c 'import sys; d = open(sys.argv[1], "rb").read(); sys.exit(0 if any(n.encode() in d or n.encode("utf-16-le") in d for n in ("Darni.app", "ReArc.app")) else 1)' "$1"
}
[[ -n $BASELINE ]] || BASELINE="$WORK/crash-baseline"
[[ -f $BASELINE ]] || reports >"$BASELINE"
failed=0
watchdog=0

probe() {
  local name="$1"; shift
  local result="$WORK/$name.txt" log="$WORK/$name.log"
  # The probe quits by itself after ready. `open -W` can keep waiting after the app
  # exited (first launch of a freshly signed copy), so the probe's own log decides.
  local start=(open -n -W --env REARC_RELEASE_VERIFICATION=1 -a "$APP" --stderr "$log" --stdout "$log" "$@"
               --args --rearc-launch-probe="$result" --user-data-dir="$WORK/profile-$name")
  # Never a start with no mode and no data folder: that copy would run on the person's data (QD-01).
  qa_start_guard "${start[@]}" || exit 64
  "${start[@]}" &
  local opener=$! waited=0
  while (( waited < 120 )); do
    grep -q "launch probe: ReArcEngineRun returned" "$log" 2>/dev/null && break
    kill -0 "$opener" 2>/dev/null || break
    sleep 1; waited=$((waited + 1))
  done
  if ! grep -q "launch probe: ReArcEngineRun returned 0, shutdown ok" "$log" 2>/dev/null; then
    echo "check-launch: $name: the probe did not shut down cleanly within ${waited}s (log $log)" >&2
    if grep -q "Teardown watchdog expired" "$log" 2>/dev/null; then
      # Seen 2026-11-10: a firewall holding the network service's sockets stalls its exit.
      echo "check-launch: $name: teardown watchdog fired; if a network filter (Little Snitch) is" \
        "asking about this copy's helpers, the network service cannot exit: see RELEASE.md" >&2
      watchdog=1
    else
      failed=1
    fi
  fi
  kill "$opener" 2>/dev/null || true
  wait "$opener" 2>/dev/null || true
  # Every process of this probe (by its executable's path inside the bundle) gone by 60 s after
  # the probe's quit; logged either way, and a survivor fails.
  local quit=$SECONDS left=""
  while (( SECONDS - quit <= 60 )); do
    left="$(pgrep -f "$APP/Contents/" | tr '\n' ' ' || true)"
    [[ -z $left ]] && break
    sleep 1
  done
  if [[ -n $left ]]; then
    echo "check-launch: $name: processes of the probe still alive 60 s after its quit: $left" >&2
    failed=1
  else
    echo "check-launch: $name: every process of the probe gone $((SECONDS - quit)) s after its quit"
  fi
  local line; line="$(cat "$result" 2>/dev/null || true)"
  echo "check-launch: $name: ${line:-no probe result} (log $log)"
  [[ $line == *"ready=1 engine=chromium source=infoPlist"* ]] || failed=1
  if [[ $name == link && $line != *"links=$LINK"* ]]; then
    echo "check-launch: link: the GetURL event did not reach the Chromium path" >&2
    failed=1
  fi
}

probe plain
probe link "$LINK"
# New reports since the baseline: the app's own (named after its executable, ReArc), or a
# helper's from a Darni.app or ReArc.app (paths in reports are anonymised, but the bundle
# name stays). Captured first, not read through a process substitution: the shell has waited for
# the listing before the loop writes (see release.sh, the fixture host).
new_reports=$(reports | grep -vxF -f "$BASELINE" || true)
while IFS= read -r report; do
  [[ -n $report ]] || continue
  if [[ $report == crashpad:* ]]; then
    if rearc_dump "${report#crashpad:}"; then
      echo "check-launch: new Chromium crash dump ${report#crashpad:}" >&2
      failed=1
    fi
  elif [[ $report == ReArc* ]] || grep -Eq '(Darni|ReArc)\.app' "$REPORTS/$report" 2>/dev/null; then
    echo "check-launch: new crash report $REPORTS/$report" >&2
    failed=1
  fi
done <<<"$new_reports"
if [[ $failed == 0 && $watchdog == 0 ]]; then
  echo "check-launch: PASS ($APP)"
  exit 0
fi
echo "check-launch: FAIL ($APP)" >&2
[[ $failed == 1 ]] && exit 1
exit 2
