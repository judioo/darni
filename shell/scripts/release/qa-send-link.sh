#!/usr/bin/env bash
# Sends links to one running test copy of Darni, checking first that the copy is the one that
# will get them (security QD-02).
#
# `open -g -a <copy> <link>` reaches the copy only while LaunchServices lists it as running at
# that path. A copy with the bundle identifier of the person's own Darni that is not running
# there loses the link to the other running app with that identifier: the person's Darni
# (2026-12-06 07:19, a link sent after a copy's refused start opened in it). A verify copy
# (com.rearc.browser.verify, what `release.sh --qa` builds) shares no identifier with it; the
# checks below hold for it all the same, so a link never starts a copy that had quit.
# No script and no agent runs `open -a` on a copy by hand. They run this, with the process
# number of the copy they started.
#
# Usage: scripts/release/qa-send-link.sh --pid PID --app /path/to/Darni.app URL…
#
# Before each link, and the link is not sent unless all three hold:
#   1. process PID is running;
#   2. it runs APP's own program (Contents/MacOS/<CFBundleExecutable>), so PID is no reused
#      number and no other Darni;
#   3. LaunchServices lists PID as the app running at APP, which is what `open -a APP` goes by.
#      A copy that started a moment ago can be running and not listed yet.
# APP is never a shipped release bundle and never in an Applications folder: those are the
# person's. After each link the process is looked at again. If it ended during the send, the
# link may have gone to another Darni: this stops with status 70 and says so.
#
# Prints one line per link, naming the process it went to.
# Exit status: 0 every link sent; 64 wrong usage; 69 refused (that link and the ones after it
# were sent to nobody); 70 the copy ended during a send, tell the owner; 1 `open` failed.
#
# For a copy with the product's identifier this narrows the gap and does not close it: between
# the look and the send the copy can still end. The route no other Darni can answer is a test
# copy with a bundle identifier of its own (docs/releases/next/qd-02-03.md): a verify copy. The
# self-test sends by process number.
set -euo pipefail

die() { echo "qa-send-link: $*" >&2; exit "${STATUS:-64}"; }
refuse() { echo "qa-send-link: refused, nothing sent: $*" >&2; exit 69; }

PID=""
APP=""
LINKS=()
while [[ $# -gt 0 ]]; do
  case "$1" in
    --pid) PID="${2:-}"; shift 2 || die "--pid needs a process number" ;;
    --app) APP="${2:-}"; shift 2 || die "--app needs the copy's path" ;;
    -h|--help) sed -n '2,33p' "$0"; exit 0 ;;
    -*) die "unknown option $1" ;;
    *) LINKS+=("$1"); shift ;;
  esac
done
[[ $PID =~ ^[1-9][0-9]*$ ]] || die "--pid PID is required: the process number of the copy that was started"
[[ -n $APP ]] || die "--app /path/to/Darni.app is required"
(( ${#LINKS[@]} > 0 )) || die "no link given"
for link in "${LINKS[@]}"; do
  [[ $link =~ ^[A-Za-z][A-Za-z0-9+.-]*: ]] || die "not a link: $link"
done
[[ -d $APP ]] || die "no bundle at $APP"

# Real paths: /tmp is /private/tmp, and a symlinked folder is the folder.
real() { python3 -I -c 'import os, sys; print(os.path.realpath(sys.argv[1]))' "$1"; }
APP="$(real "$APP")"
plist="$APP/Contents/Info.plist"
[[ -f $plist ]] || die "$APP has no Info.plist"
case "$APP/" in
  /Applications/*|"$HOME"/Applications/*) refuse "$APP is in an Applications folder: that is the person's Darni, not a test copy" ;;
esac
if [[ "$(plutil -extract ReArcRelease raw "$plist" 2>/dev/null || true)" == true \
  && "$(plutil -extract ReArcReleaseVerification raw "$plist" 2>/dev/null || true)" != true ]]; then
  refuse "$APP is a shipped release bundle: it runs on the person's own data"
fi
name="$(plutil -extract CFBundleExecutable raw "$plist" 2>/dev/null || true)"
[[ -n $name ]] || die "$APP names no CFBundleExecutable"
PROGRAM="$APP/Contents/MacOS/$name"

# The program process $1 runs, as the system says it (never `ps`, which prints the path as it was
# typed): running_program.py, the one reader of a process's program for the release scripts,
# then its real path. Empty when the process has gone or its program cannot be read.
RUNNING_PROGRAM="$(cd "$(dirname "$0")" && pwd)/running_program.py"
program_of() {
  local path
  path="$(python3 -I "$RUNNING_PROGRAM" program "$1" 2>/dev/null)" || return 0
  real "$path"
}

# The bundle LaunchServices lists process $1 as running from. Empty when it lists none.
listed_bundle_of() {
  local asn path
  asn="$(lsappinfo find pid="$1" 2>/dev/null || true)"
  [[ -n $asn ]] || return 0
  path="$(lsappinfo info -only bundlepath "$asn" 2>/dev/null | sed -n 's/^ *bundle path="\(.*\)" *$/\1/p' | head -1)"
  [[ -z $path ]] || real "$path"
}

# Whether process PID still runs the copy's program. A process that ended and was not yet
# collected by its parent still answers `kill -0`, so the program is read as well.
still_the_copy() { kill -0 "$PID" 2>/dev/null && [[ "$(program_of "$PID")" == "$PROGRAM" ]]; }

# Why nothing may be sent now; empty when the copy is running, is the copy, and is listed.
why_not() {
  local runs listed
  kill -0 "$PID" 2>/dev/null || { echo "process $PID is not running"; return; }
  runs="$(program_of "$PID")"
  [[ -n $runs ]] || { echo "process $PID is not running"; return; }
  [[ $runs == "$PROGRAM" ]] || { echo "process $PID runs $runs, not the copy's $PROGRAM"; return; }
  listed="$(listed_bundle_of "$PID")"
  [[ -n $listed ]] || { echo "LaunchServices does not list process $PID as a running app yet, so a link sent now would go to another Darni"; return; }
  [[ $listed == "$APP" ]] || { echo "LaunchServices lists process $PID at $listed, not $APP"; return; }
}

sent=0
for link in "${LINKS[@]}"; do
  reason="$(why_not)"
  [[ -z $reason ]] || refuse "$reason ($sent of ${#LINKS[@]} links were sent before this)"
  open -g -a "$APP" "$link" || STATUS=1 die "the send of $link failed (process $PID); it is not known who got the link"
  if ! still_the_copy; then
    echo "qa-send-link: process $PID ended during the send of $link. LaunchServices may have given the link to another" \
      "Darni with the same bundle identifier (the person's own). Touch nothing of theirs; record it and tell the owner." >&2
    exit 70
  fi
  sent=$((sent + 1))
  echo "qa-send-link: sent $link to process $PID ($APP)"
done
