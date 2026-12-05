#!/usr/bin/env bash
# Does the engine ask Google whether AI Mode is available (AimEligibilityService,
# https://www.google.com/async/folae, traffic annotation aim_eligibility_fetch) when it starts
# with Darni's feature lists? Checked with nothing on screen and nothing leaving this Mac:
#
#   1. "darni":   the engine out dir's Chromium, headless, on an empty scratch profile, with the
#                 --enable-features and --disable-features of ChromiumLaunchArguments.swift (read
#                 from the source, so the check follows the list), for --seconds. Its net log
#                 must hold no such request.
#   2. "control": the same launch with the AI Mode features (AimEnabled, AimUrlNavigationFetchEnabled
#                 and the four NA-01 added) taken out of --disable-features. Its net log must show the request made and failed at the
#                 name lookup. Without this the first result would prove nothing.
#
# The engine starts through the shared launcher (engine_probe.py, security 12-05): a QA copy of
# Chromium.app with its one QA identifier (engine_probe.QA_ID) under ~/Library/Caches/rearc-qa/, mock keychain,
# basic password store, a scratch profile and home folder, and the feature lists a shipped
# Darni's engine starts with.
#
# Every name lookup fails: both launches carry --host-resolver-rules="MAP * ~NOTFOUND", which
# this script always passes and no option removes. What the rules do not cover is closed too:
#   - the resolver's IPv6 probe connects a UDP socket to 2001:4860:4860::8888 (it sends nothing,
#     but a firewall sees it). Before each launch the script asks for a route to that address and
#     does not launch when there is one (security/PRE-tab-117-no-ipv6-probe.md);
#   - automatic Secure DNS would dial its resolver's address: the scratch profile starts with it off;
#   - the launch is stopped at once if the engine says it dropped a switch.
# The QA copy and its scratch home folder read and write no preferences or Keychain item of the
# person's own Darni (the out dir's Chromium has Darni's bundle identifier).
#
# Usage: scripts/heavy-job.sh aim-egress -- scripts/check-aim-eligibility-egress.sh [options]
#   --out-dir <dir>   default: <main checkout>/engine/chromium/src/out/ReArc-codecs-arm64, the
#                     release engine. REARC_ENGINE_OUT names another.
#   --seconds <n>     how long each launch runs (default 60; the request goes out in the first second)
#   --scratch <dir>   keep the copy, profiles, net logs and summaries there; under
#                     ~/Library/Caches/rearc-qa/ (default: a new folder there, removed on exit)
#   --only <run>      darni or control: one launch only (exit status is that run's)
#   -h, --help        this text
# Exit status: 0 both verdicts as expected; 1 a verdict failed; 2 wrong usage or no engine;
#              3 not launched (a route to the probe address exists) or stopped (a switch was dropped).
set -euo pipefail

SHELL_DIR="$(cd "$(dirname "$0")/.." && pwd)"
MAIN="$(cd "$SHELL_DIR" && git rev-parse --path-format=absolute --git-common-dir)"
MAIN="$(dirname "$MAIN")"
OUT_DIR="${REARC_ENGINE_OUT:-$MAIN/engine/chromium/src/out/ReArc-codecs-arm64}"
SECONDS_TO_RUN=60
SCRATCH=""
ONLY=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    --out-dir) OUT_DIR="$2"; shift 2 ;;
    --seconds) SECONDS_TO_RUN="$2"; shift 2 ;;
    --scratch) SCRATCH="$2"; shift 2 ;;
    --only) ONLY="$2"; shift 2 ;;
    -h|--help) sed -n '2,38p' "$0"; exit 0 ;;
    *) echo "check-aim-eligibility-egress: unknown argument $1" >&2; exit 2 ;;
  esac
done
[[ $SECONDS_TO_RUN =~ ^[0-9]+$ && $SECONDS_TO_RUN -ge 10 ]] || { echo "check-aim-eligibility-egress: --seconds needs a number, 10 or more" >&2; exit 2; }
[[ -z $ONLY || $ONLY == darni || $ONLY == control ]] || { echo "check-aim-eligibility-egress: --only darni or control" >&2; exit 2; }
ENGINE_APP="$OUT_DIR/Chromium.app"
[[ -f $ENGINE_APP/Contents/Info.plist ]] || { echo "check-aim-eligibility-egress: no Chromium in $OUT_DIR" >&2; exit 2; }
LAUNCH_ARGUMENTS="$SHELL_DIR/Sources/ReArc/Engine/ChromiumLaunchArguments.swift"
ANALYSE="$SHELL_DIR/scripts/check-aim-eligibility-egress.py"
ENGINE_PROBE="$SHELL_DIR/scripts/engine_probe.py"

# The feature lists as the shell passes them (the launcher passes them, with the two the
# engine's own launch, ReArcEngineRun, adds to --enable-features). The control takes the AI
# Mode features out of the off list.
DISABLED="$(python3 -I "$ANALYSE" --features disabled "$LAUNCH_ARGUMENTS")"
CONTROL_DROP="$(python3 -I "$ANALYSE" --features control-drop "$LAUNCH_ARGUMENTS")"
[[ ",$DISABLED," == *,AimEnabled,* && ",$DISABLED," == *,AimUrlNavigationFetchEnabled,* ]] \
  || { echo "check-aim-eligibility-egress: FAIL: $LAUNCH_ARGUMENTS does not turn AimEnabled and AimUrlNavigationFetchEnabled off" >&2; exit 1; }

REMOVE_SCRATCH=0
if [[ -z $SCRATCH ]]; then
  SCRATCH="$(python3 -I "$ENGINE_PROBE" scratch --name aim-egress)"
  REMOVE_SCRATCH=1
fi
mkdir -p "$SCRATCH"
SCRATCH="$(cd "$SCRATCH" && pwd -P)"
ENGINE_PID=""
finish() {
  if [[ -n $ENGINE_PID ]] && kill -0 "$ENGINE_PID" 2>/dev/null; then kill -KILL "$ENGINE_PID" 2>/dev/null || true; fi
  if [[ $REMOVE_SCRATCH == 1 ]]; then
    python3 -I "$ENGINE_PROBE" cleanup "$SCRATCH" || true
  else
    python3 -I "$ENGINE_PROBE" cleanup --keep "$SCRATCH" || true
  fi
}
trap finish EXIT
# One QA copy for both launches (the launcher refuses a scratch folder outside rearc-qa).
COPY="$SCRATCH/Chromium.app"
if [[ ! -d $COPY ]]; then
  COPY="$(python3 -I "$ENGINE_PROBE" copy --app "$ENGINE_APP" --name aim-egress --into "$SCRATCH")" || exit 2
fi

# No launch when this Mac has a route to the resolver's IPv6 probe address. `route` exits 0
# either way: only its "not in table" answer allows the launch.
PROBE_ADDRESS="2001:4860:4860::8888"
route_guard() {
  local answer
  answer="$(route -n get -inet6 "$PROBE_ADDRESS" 2>&1 || true)"
  if [[ $answer != *"not in table"* ]]; then
    echo "check-aim-eligibility-egress: NOT LAUNCHED ($1): this Mac has a route to $PROBE_ADDRESS, so the engine's IPv6 probe would reach the network" >&2
    echo "$answer" | sed 's/^/    /' >&2
    exit 3
  fi
  echo "route guard ($1): no route to $PROBE_ADDRESS (\"not in table\")"
}

# run_engine <name> <features the control takes out of the off list, or "">
run_engine() {
  local name="$1" drop="$2" dir="$SCRATCH/$1"
  rm -rf "$dir"
  mkdir -p "$dir/profile"
  # Secure DNS off before the first start (ChromiumLaunchArguments.prepareSelfTestUserDataDir).
  printf '%s' '{"dns_over_https":{"mode":"off"}}' >"$dir/profile/Local State"
  route_guard "$name"
  echo "==> $name: $SECONDS_TO_RUN s, the shipped off list${drop:+ without $drop}"
  # The launcher becomes the engine (exec), so $! is the engine's pid.
  python3 -I "$ENGINE_PROBE" exec --app "$COPY" --profile "$dir/profile" --folder "$dir" --drop-disabled "$drop" -- \
    --headless=new --no-first-run \
    --enable-logging=stderr \
    --host-resolver-rules="MAP * ~NOTFOUND" \
    --log-net-log="$dir/netlog.json" \
    about:blank >"$dir/engine.log" 2>&1 &
  ENGINE_PID=$!
  local waited=0 sampled=0
  while [[ $waited -lt $SECONDS_TO_RUN ]]; do
    sleep 1
    waited=$((waited + 1))
    if grep -q "ignoring launch switch" "$dir/engine.log" 2>/dev/null; then
      kill -KILL "$ENGINE_PID" 2>/dev/null || true
      echo "check-aim-eligibility-egress: STOPPED ($name): the engine dropped a launch switch" >&2
      grep "ignoring launch switch" "$dir/engine.log" >&2
      exit 3
    fi
    kill -0 "$ENGINE_PID" 2>/dev/null || { echo "check-aim-eligibility-egress: FAIL ($name): the engine ended after $waited s" >&2; tail -20 "$dir/engine.log" >&2; exit 1; }
    # Once, a third of the way in: the sockets of every engine process, as the system sees them
    # (the net log shows only the network service's own).
    if [[ $sampled == 0 && $waited -ge $((SECONDS_TO_RUN / 3)) ]]; then
      sampled=1
      local pids
      pids="$( { echo "$ENGINE_PID"; pgrep -P "$ENGINE_PID" || true; } | paste -sd, -)"
      { nice lsof -a -i -n -P -p "$pids" 2>/dev/null || true; } >"$dir/lsof.txt"
    fi
  done
  kill -TERM "$ENGINE_PID" 2>/dev/null || true
  local closing=0
  while kill -0 "$ENGINE_PID" 2>/dev/null && [[ $closing -lt 20 ]]; do sleep 1; closing=$((closing + 1)); done
  kill -KILL "$ENGINE_PID" 2>/dev/null || true
  wait "$ENGINE_PID" 2>/dev/null || true
  ENGINE_PID=""
  python3 "$ANALYSE" --expect "$name" --scratch "$SCRATCH" --lsof "$dir/lsof.txt" \
    --annotations "$OUT_DIR/../../tools/traffic_annotation/summary/annotations.xml" "$dir/netlog.json" | tee "$dir/summary.txt"
  return "${PIPESTATUS[0]}"
}

echo "engine: $(ls "$OUT_DIR/Chromium.app/Contents/Frameworks/Chromium Framework.framework/Versions" | grep -v Current | paste -sd' ' -) ($(basename "$OUT_DIR"))"
status=0
if [[ $ONLY != control ]]; then run_engine darni "" || status=1; fi
# The control makes the request on purpose. It runs only after the first launch showed that
# the resolver rules hold (its verdict covers that).
if [[ $ONLY != darni && $status == 0 ]]; then run_engine control "$CONTROL_DROP" || status=1; fi
if [[ $status == 0 ]]; then echo "check-aim-eligibility-egress: PASS"; else echo "check-aim-eligibility-egress: FAIL"; fi
exit $status
