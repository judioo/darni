#!/bin/bash
# The owner-away guard for a run that puts Darni on screen while the owner is away (a release.sh
# with the self-test, run 5 of an engine merge). Security MERGE-next-engine-build-1203.md, 12-02:
#   1. It watches the whole run, from the first command to the last process of it, build included.
#   2. On input it stops the whole process tree of the run: every descendant and process-group
#      member of the step, and every process whose executable is inside the run's own folder
#      (the bundle that LaunchServices starts, which is not our child). Never a name pattern.
#   3. It starts and resumes only when the gate file is there, the screen is unlocked, there has
#      been no input for 3 minutes, and the app in front is not the login window, a password or
#      authorization prompt, the screen saver or a Little Snitch alert.
#   4. The same check runs again just before each step that starts Darni (release.sh
#      --screen-check, which this script answers in --check mode).
#   5. Every stop, wait, resume and check is logged.
#   6. Tests: scripts/release/tests/test_screen_run_guard.py.
#
# Usage: screen-run-guard.sh --work DIR --log FILE [--deadline EPOCH] [--max-attempts N] -- CMD…
#   Runs CMD (one step) until it ends. Attempt N runs with SCREEN_RUN_DIR=DIR/attempt-N (a new,
#   empty folder: put the run's output and bundle there) and SCREEN_RUN_CHECK set to the command
#   release.sh --screen-check takes. On input the step is stopped and, once the owner has been away
#   again for 3 minutes, started again from its beginning in a new attempt folder. The exit status
#   is the step's; 4 when the deadline passed, 5 after --max-attempts stopped attempts.
# screen-run-guard.sh STEP (one argument, not an option): the check of point 3, for release.sh
#   --screen-check "$SCREEN_RUN_CHECK" (needs the SCREEN_GUARD_* environment the guard exports).
#
# Input is a key press at any time (the self-test posts no key events), or any HID event while the
# app in front is not the run's own bundle. The self-test posts its own mouse events through the
# window server with its app in front; a mouse event of the owner's in that window, with nothing
# else, cannot be told from them (the key rule and the front-app rule still hold there).
#
# Test hooks: SCREEN_GUARD_PROBE (a command printing "hid_ms key_ms locked front_pid front_name"),
# SCREEN_GUARD_GATE (the gate file), SCREEN_GUARD_AWAY_SECS (180), SCREEN_GUARD_POLL (0.25),
# SCREEN_GUARD_INPUT_MS (1500), SCREEN_GUARD_TERM_WAIT (10 s before SIGKILL), SCREEN_GUARD_WAIT_POLL (5).
set -uo pipefail

GATE="${SCREEN_GUARD_GATE:-$HOME/Library/Caches/rearc-input-allowed}"
AWAY_SECS="${SCREEN_GUARD_AWAY_SECS:-180}"
POLL="${SCREEN_GUARD_POLL:-0.25}"
INPUT_MS="${SCREEN_GUARD_INPUT_MS:-1500}"
TERM_WAIT="${SCREEN_GUARD_TERM_WAIT:-10}"
WAIT_POLL="${SCREEN_GUARD_WAIT_POLL:-5}"
SELF="$(cd "$(dirname "$0")" && pwd)/$(basename "$0")"

now() { date +%T; }

# "hid_ms key_ms locked front_pid front_name": HID idle (any event), key idle (key down or modifier),
# whether the screen is locked (1/0), and the app in front.
probe() {
  if [[ -n ${SCREEN_GUARD_PROBE:-} ]]; then $SCREEN_GUARD_PROBE; return; fi
  local hid key locked asn info fpid fname
  hid=$(ioreg -c IOHIDSystem | awk '/HIDIdleTime/ {print int($NF/1000000); exit}')
  key=$(python3 -I -c 'import ctypes
cg = ctypes.CDLL("/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics")
f = cg.CGEventSourceSecondsSinceLastEventType
f.restype = ctypes.c_double
f.argtypes = [ctypes.c_int32, ctypes.c_uint32]
print(int(min(f(1, 10), f(1, 12)) * 1000))')
  locked=0
  ioreg -n Root -d1 -a | plutil -extract IOConsoleUsers.0.CGSSessionScreenIsLocked raw - 2>/dev/null | grep -qx true && locked=1
  asn=$(lsappinfo front)
  info=$(lsappinfo info "$asn")
  fpid=$(sed -n 's/^ *pid = \([0-9]*\).*/\1/p' <<<"$info" | head -1)
  fname=$(sed -n '1s/^"\(.*\)" ASN:.*/\1/p' <<<"$info")
  echo "${hid:-0} ${key:-0} $locked ${fpid:-0} ${fname:-?}"
}

exe_of() { ps -o comm= -p "$1" 2>/dev/null; }

# The owner away, now: "ok" or why not. $1 = whether to require AWAY_SECS of idle (1), or only
# no input within INPUT_MS (0, while the run is going).
away_reason() {
  local need_idle=$1 hid key locked fpid fname
  read -r hid key locked fpid fname < <(probe)
  [[ -e $GATE ]] || { echo "no gate file"; return; }
  [[ $locked == 0 ]] || { echo "the screen is locked"; return; }
  case "$fname" in
    loginwindow|ScreenSaverEngine|SecurityAgent|coreautha|"Little Snitch"*|UserNotificationCenter)
      echo "$fname is in front"; return ;;
  esac
  if [[ $need_idle == 1 ]]; then
    (( hid >= AWAY_SECS * 1000 )) || { echo "input $((hid / 1000)) s ago"; return; }
    (( key >= AWAY_SECS * 1000 )) || { echo "a key $((key / 1000)) s ago"; return; }
  fi
  echo "ok idle $((hid / 1000)) s, front $fname"
}

if [[ $# == 1 && $1 != -* ]]; then
  reason=$(away_reason 1)
  echo "$(now) CHECK before the $1: $reason" >>"${SCREEN_GUARD_LOG:-/dev/stderr}"
  [[ $reason == ok* ]]
  exit
fi

WORK="" LOG="" DEADLINE=0 MAX_ATTEMPTS=3
while [[ $# -gt 0 ]]; do
  case "$1" in
    --work) WORK="$2"; shift ;;
    --log) LOG="$2"; shift ;;
    --deadline) DEADLINE="$2"; shift ;;
    --max-attempts) MAX_ATTEMPTS="$2"; shift ;;
    --) shift; break ;;
    *) echo "screen-run-guard: unknown option $1" >&2; exit 2 ;;
  esac
  shift
done
[[ -n $WORK && -n $LOG && $# -gt 0 ]] || { echo "usage: screen-run-guard.sh --work DIR --log FILE -- CMD…" >&2; exit 2; }
mkdir -p "$WORK"; WORK="$(cd "$WORK" && pwd)"
log() { echo "$(now) $*" | tee -a "$LOG"; }
export SCREEN_GUARD_LOG="$LOG" SCREEN_GUARD_GATE="$GATE" SCREEN_GUARD_AWAY_SECS="$AWAY_SECS" SCREEN_GUARD_INPUT_MS="$INPUT_MS"
[[ -n ${SCREEN_GUARD_PROBE:-} ]] && export SCREEN_GUARD_PROBE

# Input while the step runs: "" or what was seen. $1 = the attempt folder (the run's own bundle).
input_seen() {
  local hid key locked fpid fname fpath
  read -r hid key locked fpid fname < <(probe)
  [[ -e $GATE ]] || { echo "the gate file is gone"; return; }
  [[ $locked == 0 ]] || { echo "the screen locked"; return; }
  (( key < INPUT_MS )) && { echo "a key ${key} ms ago, $fname in front"; return; }
  if (( hid < INPUT_MS )); then
    fpath=$(exe_of "$fpid")
    [[ $fpath == "$1/"* ]] && return          # the self-test's own clicks, its app in front
    [[ $fname == "Little Snitch"* ]] && return  # an alert in front; left alone, never answered
    echo "input ${hid} ms ago with $fname in front"
  fi
}

# Every process of the run: descendants and process-group members of $1, and every process whose
# executable is inside $2.
run_pids() {
  local root=$1 dir=$2
  ps -axo pid=,ppid=,pgid=,comm= | awk -v root="$root" -v dir="$dir/" -v self="$$" '
    { pid[NR] = $1; ppid[NR] = $2; pgid[NR] = $3; line = $0; sub(/^ *[0-9]+ +[0-9]+ +[0-9]+ +/, "", line); comm[NR] = line }
    END {
      inrun[root] = 1
      for (changed = 1; changed; ) {
        changed = 0
        for (i = 1; i <= NR; i++) if (!(pid[i] in inrun) && (ppid[i] in inrun || pgid[i] == root)) { inrun[pid[i]] = 1; changed = 1 }
      }
      for (i = 1; i <= NR; i++) if (index(comm[i], dir) == 1) inrun[pid[i]] = 1
      for (p in inrun) if (p != self && p > 1) print p
    }'
}

# Stop the whole run: freeze it (so nothing forks past us), then TERM, then KILL what is left.
stop_run() {
  local root=$1 dir=$2 pids p left
  pids=$(run_pids "$root" "$dir"); kill -STOP $pids 2>/dev/null
  pids=$(run_pids "$root" "$dir"); kill -STOP $pids 2>/dev/null
  for p in $pids; do log "  stopping $p $(exe_of "$p")"; done
  kill -TERM $pids 2>/dev/null; kill -CONT $pids 2>/dev/null
  for _ in $(seq 1 $((TERM_WAIT * 10))); do
    left=$(for p in $pids; do kill -0 "$p" 2>/dev/null && echo "$p"; done)
    [[ -z $left ]] && break
    sleep 0.1
  done
  [[ -n ${left:-} ]] && { log "  SIGKILL $(echo $left)"; kill -KILL $left 2>/dev/null; sleep 0.2; }
  left=$(run_pids "$root" "$dir" | grep -vx "$root")
  for p in $(for q in $pids; do kill -0 "$q" 2>/dev/null && echo "$q"; done) $left; do
    log "  STILL RUNNING $p $(exe_of "$p")"
  done
}

# Wait until the owner has been away for AWAY_SECS (point 3). 1 when the deadline passed.
wait_away() {
  local reason last=""
  while true; do
    if (( DEADLINE > 0 && $(date +%s) > DEADLINE )); then log "DEADLINE passed while waiting ($last)"; return 1; fi
    reason=$(away_reason 1)
    [[ $reason == ok* ]] && { log "AWAY $reason"; return 0; }
    [[ $reason != "$last" ]] && log "WAITING: $reason"
    last=$reason
    sleep "$WAIT_POLL"
  done
}

log "GUARD armed for: $*"
attempt=0 stops=0
while true; do
  wait_away || exit 4
  attempt=$((attempt + 1))
  dir="$WORK/attempt-$attempt"
  [[ -e $dir ]] && { log "$dir exists; not reusing it"; exit 2; }
  mkdir -p "$dir"
  log "START attempt $attempt in $dir"
  set -m
  SCREEN_RUN_DIR="$dir" SCREEN_RUN_CHECK="$SELF" "$@" &
  root=$!
  set +m
  seen=""
  while kill -0 "$root" 2>/dev/null; do
    seen=$(input_seen "$dir")
    [[ -n $seen ]] && break
    if (( DEADLINE > 0 && $(date +%s) > DEADLINE )); then seen="the deadline passed"; break; fi
    sleep "$POLL"
  done
  if [[ -n $seen ]]; then
    log "STOP attempt $attempt: $seen"
    stop_run "$root" "$dir"
    wait "$root" 2>/dev/null
    log "STOPPED attempt $attempt"
    [[ $seen == "the deadline passed" ]] && exit 4
    stops=$((stops + 1))
    (( stops >= MAX_ATTEMPTS )) && { log "GIVING UP after $stops stopped attempts"; exit 5; }
    log "RESUME pending: the step starts again from its beginning once the owner is away"
    continue
  fi
  wait "$root"; status=$?
  # The step has ended: nothing of it may be left running (point 1, to the last process).
  left=$(run_pids "$root" "$dir" | grep -vx "$root")
  if [[ -n $left ]]; then
    log "the step ended with processes left: $(echo $left)"
    stop_run "$root" "$dir"
  fi
  if [[ $status == 76 ]]; then
    log "REFUSED attempt $attempt: the screen check before a step failed; waiting to start again"
    stops=$((stops + 1))
    (( stops >= MAX_ATTEMPTS )) && { log "GIVING UP after $stops stopped attempts"; exit 5; }
    continue
  fi
  log "END attempt $attempt: status $status"
  exit "$status"
done
