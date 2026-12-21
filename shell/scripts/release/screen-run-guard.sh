#!/bin/bash
# The owner-away guard for a run that puts Darni on screen while the owner is away (a release.sh
# with the self-test, run 5 of an engine merge). Security MERGE-next-engine-build-1203.md, 12-02:
#   1. It watches the whole run, from the first command to the last process of it, build included.
#   2. On input it stops the whole process tree of the run: every descendant and process-group
#      member of the step, and every process whose executable is inside the run's own folder
#      (the bundle that LaunchServices starts, which is not our child). Never a name pattern.
#   3. It starts and resumes only when the gate file is there, the screen is unlocked, there has
#      been no input for 3 minutes, and the app in front is not the login window, a password or
#      authorization prompt, the screen saver or a Little Snitch alert. Which apps show prompts
#      is asked of scripts/release/prompt-window-watch.py (`is-prompt-owner`), the one list.
#   4. The same check runs again just before each step that starts Darni (release.sh
#      --screen-check, which this script answers in --check mode).
#   5. Every stop, wait, resume and check is logged.
#   6. Tests: scripts/release/tests/test_screen_run_guard.py.
#   7. While the step has a first look at this Mac's windows, the windows are compared with it
#      every few seconds, and a new prompt window stops the whole run at once (security
#      MERGE-eae75a852..4dbef5db2-pt-01-prompt-window-guard.md, "should, next round"). Nothing is
#      started again after that: the prompt is the owner's to answer, and a new attempt's first
#      look would take it for one that was already there.
#   8. A new window of a prompt owner stops the run when it is there at two of those looks in a
#      row, not at the first (security's ruling, the same file, addendum 2 (c), after the trial
#      run of 2026-12-14: docs/releases/next/guard-trial-1214.md). One of the system's prompt
#      owners shows a window for a fraction of a second when a newly signed copy of the previous
#      release is first started; a prompt stays. The rule is the watch's (`compare --twice`): no
#      owner is excused, every other failure of a look still stops the run at once, and a window
#      seen once is logged. release.sh's own look after each step does not wait a look.
#
# Usage: screen-run-guard.sh --work DIR --log FILE [--deadline EPOCH] [--max-attempts N] -- CMD…
#   Runs CMD (one step) until it ends. Attempt N runs with SCREEN_RUN_DIR=DIR/attempt-N (a new,
#   empty folder: put the run's output and bundle there) and SCREEN_RUN_CHECK set to the command
#   release.sh --screen-check takes. On input the step is stopped and, once the owner has been away
#   again for 3 minutes, started again from its beginning in a new attempt folder. The exit status
#   is the step's; 4 when the deadline passed, 5 after --max-attempts stopped attempts; 77 when a
#   prompt window appeared and the run was stopped (2 or 3 when the windows could no longer be
#   looked at: stopped as well).
#   The prompt watch (point 7): attempt N also runs with SCREEN_RUN_PROMPT_LOOK=DIR/attempt-N.prompt-look.json.
#   A step that starts a copy of Darni writes its first look there (release.sh does:
#   scripts/release/prompt-window-watch.py snapshot) just before its first start, and removes it
#   after its last. While the file is there the guard runs the watch's `compare --keep` on it
#   every SCREEN_GUARD_PROMPT_POLL seconds (with `--twice DIR/attempt-N.prompt-seen-once.json`,
#   point 8: what each look tells the next). So the guard and the step agree on which windows
#   were already there, and the hours of a build, with no copy running, are not watched. The
#   windows of the run's own copies are no prompt, for the title rule only: a program inside the
#   attempt's folder, and a program inside one of the copies of the previous release that the
#   upgrade checks make. The program is the one the system says the process runs, never the
#   name `ps` prints; a copy's main program named by its code-sign clone counts when it is the
#   same file with that file's CDHash (the watch's rule, GATE-FIX-BRIEF.md of the 2819 nightly).
#   Those copies are named one by one, never by the folder they are in
#   (security MERGE-eae75a852..4dbef5db2-pt-01-prompt-window-guard.md, addendum 2 (a)): attempt
#   N runs with SCREEN_RUN_PROMPT_OWN_APPS=DIR/attempt-N.prompt-own-apps, release.sh hands that
#   file to its upgrade checks, and upgrade-bundles.sh writes the path of each copy it makes
#   there, one a line. The guard takes a line only when, with every link in it followed, it is
#   a folder of the shape that script makes (<work folder>/previous-app-<build>/<name>.app)
#   inside the attempt's own folder for the upgrade checks: a new folder the guard makes for each
#   attempt (SCREEN_RUN_UPGRADE_TMP), which release.sh gives its upgrade checks as their
#   temporary folder. So a line whose previous-app-<build> folder is a link to /Applications
#   excuses nothing (security's review of f22140812..7b9335b30). Any other line is logged and
#   ignored. The guard removes that folder when the attempt has ended. A prompt
#   owner's window is never excused. A step that writes no look is not watched this way; its own
#   looks still are taken (qa_start_guard starts no copy without one).
#   Read-only: the watch reads the window list and the process list.
# screen-run-guard.sh STEP (one argument, not an option): the check of point 3, for release.sh
#   --screen-check "$SCREEN_RUN_CHECK" (needs the SCREEN_GUARD_* environment the guard exports).
#
# Input is (a) an event of any type in PERSON_TYPES, whatever is in front, by the HID system's
# per-type idle times (CGEventSourceSecondsSinceLastEventType(.hidSystemState, type)), or (b) a
# reset of IOHIDSystem's HIDIdleTime while the app in front is not the run's own bundle; a Little
# Snitch alert in front is no exception (that input is the owner answering it). The app in front
# is the run's own by the program the system says its process runs (running_program.py runs-own:
# inside the attempt folder, or the same file as a bundle's main program there with that file's
# CDHash, as its code-sign clone is), never by the name `ps` prints, argv[0], which the process
# chooses (consistency REVIEW-f338f3b81-e0517acaa should 1).
#
# Measured 12-02 (scripts/release/screen-guard-measure.swift and screen-guard-sample.py, the owner
# away, about 0.5 s resolution), what pointer events posted the self-test's ways do:
#   posted at the HID tap (.cghidEventTap, .hidSystemState source), as the self-test did before:
#     mouseMoved moves mouseMoved (5); left down/up move 1 and 2; left drags move 6.
#   CGWarpMouseCursorPosition: no type moves.
#   posted at the session tap (.cgSessionEventTap, .privateState source), as the self-test does
#   now (ChromiumSelfTest.postSessionMouse): a mouseMoved, a left down and up, and a left down,
#     3 drags and up move no type, and the window under the point still gets the click and every
#     drag (2 runs, 14:55 and 14:58). HIDIdleTime is reset by them.
# So the self-test's own clicks, drags and pointer moves move no per-type idle time, and every
# type counts as the owner's, the self-test's own window in front included. They do reset
# HIDIdleTime, hence (b) only while another app is in front.
# PERSON_TYPES holds only the types measured above. Run 5e (12-02 19:47 and 19:58) showed that a
# self-test click posted at the session tap does move type 32, which had not been measured: both
# attempts stopped 282 s into the self-test, at its first posted click (Choose a Theme). Types not
# measured (14, 23, 24, 29-34) are left out. Not covered: a person's event of such a type alone,
# with the self-test's own window in front and no button, move, drag, key or scroll.
#
# Test hooks: SCREEN_GUARD_PROBE (a command printing "hid_ms person_ms person_type locked front_pid
# front_name"), SCREEN_GUARD_PERSON_TYPES,
# SCREEN_GUARD_GATE (the gate file), SCREEN_GUARD_AWAY_SECS (180), SCREEN_GUARD_POLL (0.25),
# SCREEN_GUARD_INPUT_MS (1500), SCREEN_GUARD_TERM_WAIT (10 s before SIGKILL), SCREEN_GUARD_WAIT_POLL (5),
# SCREEN_GUARD_PROMPT_POLL (5 s between looks at the windows; the watch itself reads
# DARNI_WINDOW_LIST_FILE in tests).
set -uo pipefail

GATE="${SCREEN_GUARD_GATE:-$HOME/Library/Caches/rearc-input-allowed}"
AWAY_SECS="${SCREEN_GUARD_AWAY_SECS:-180}"
POLL="${SCREEN_GUARD_POLL:-0.25}"
INPUT_MS="${SCREEN_GUARD_INPUT_MS:-1500}"
TERM_WAIT="${SCREEN_GUARD_TERM_WAIT:-10}"
WAIT_POLL="${SCREEN_GUARD_WAIT_POLL:-5}"
PROMPT_POLL="${SCREEN_GUARD_PROMPT_POLL:-5}"
# The measured types: mouse buttons, moves and drags (1-7, 25-27), keys (10-12), scroll (22).
PERSON_TYPES="${SCREEN_GUARD_PERSON_TYPES:-1 2 3 4 5 6 7 10 11 12 22 25 26 27}"
SELF="$(cd "$(dirname "$0")" && pwd)/$(basename "$0")"
PROMPT_WATCH="$(dirname "$SELF")/prompt-window-watch.py"
RUNNING_PROGRAM="$(dirname "$SELF")/running_program.py"

now() { date +%T; }

# "hid_ms person_ms person_type locked front_pid front_name": HIDIdleTime; the idle time of the
# newest event of a type in PERSON_TYPES and that type; whether the screen is locked (1/0); and the
# app in front.
probe() {
  if [[ -n ${SCREEN_GUARD_PROBE:-} ]]; then $SCREEN_GUARD_PROBE; return; fi
  local hid person locked asn info fpid fname
  hid=$(ioreg -c IOHIDSystem | awk '/HIDIdleTime/ {print int($NF/1000000); exit}')
  person=$(python3 -I -c 'import ctypes, sys
cg = ctypes.CDLL("/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics")
f = cg.CGEventSourceSecondsSinceLastEventType
f.restype = ctypes.c_double
f.argtypes = [ctypes.c_int32, ctypes.c_uint32]
print(*min((int(f(1, int(t)) * 1000), t) for t in sys.argv[1:]))' $PERSON_TYPES)
  locked=0
  ioreg -n Root -d1 -a | plutil -extract IOConsoleUsers.0.CGSSessionScreenIsLocked raw - 2>/dev/null | grep -qx true && locked=1
  asn=$(lsappinfo front)
  info=$(lsappinfo info "$asn")
  fpid=$(sed -n 's/^ *pid = \([0-9]*\).*/\1/p' <<<"$info" | head -1)
  fname=$(sed -n '1s/^"\(.*\)" ASN:.*/\1/p' <<<"$info")
  echo "${hid:-0} ${person:-0 ?} $locked ${fpid:-0} ${fname:-?}"
}

# The program process $1 runs, as the system says it (proc_pidpath, read again while empty), never
# `ps`'s name. Empty when it cannot be read.
exe_of() { python3 -I "$RUNNING_PROGRAM" program "$1" 2>/dev/null; }

# Whether process $1 runs one of the run's own apps ($2…, absolute): running_program.py runs-own.
# Anything but its yes (no such process, an unread program, the script not run) is a no.
runs_own() { python3 -I "$RUNNING_PROGRAM" runs-own "$@" >/dev/null 2>&1; }

# `ps`'s name for process $1 as a program's file name ("(name)" or a path). Only ever to
# name a prompt owner, which is stricter; it never excuses.
ps_name_of() {
  local name
  name=$(ps -o comm= -p "$1" 2>/dev/null)
  name=${name#(}; name=${name%)}
  echo "${name##*/}"
}

# The owner away, now: "ok" or why not. $1 = whether to require AWAY_SECS of idle (1), or only
# no input within INPUT_MS (0, while the run is going).
away_reason() {
  local need_idle=$1 hid person ftype locked fpid fname seen_now
  # Captured, not read through `< <(probe)`: the shell waits for probe's end here, so it cannot
  # interrupt a later write of this script (see release.sh, the fixture host).
  seen_now=$(probe)
  read -r hid person ftype locked fpid fname <<<"$seen_now"
  [[ -e $GATE ]] || { echo "no gate file"; return; }
  [[ $locked == 0 ]] || { echo "the screen is locked"; return; }
  # The guard's own: the login window and the screen saver. Whether the app in front shows
  # prompts (a password, permission or Keychain prompt, a Little Snitch alert) is the prompt
  # watch's rule, asked with the app's name and its program's, so the two never differ
  # (consistency REVIEW-eae75a852-4dbef5db2, should 2). An answer that is neither yes nor no
  # (the watch could not be run) is no "ok".
  case "$fname" in
    loginwindow|ScreenSaverEngine)
      echo "$fname is in front"; return ;;
  esac
  # The names are the watch's (prompt_owner): the app's, its program's, and `ps`'s.
  local asked=0 program
  program=$(exe_of "$fpid")
  python3 -I "$PROMPT_WATCH" is-prompt-owner "$fname" "${program##*/}" "$(ps_name_of "$fpid")" >/dev/null 2>&1 || asked=$?
  case "$asked" in
    0) echo "$fname is in front"; return ;;
    1) ;;
    *) echo "the prompt watch could not say whether $fname shows prompts (status $asked)"; return ;;
  esac
  if [[ $need_idle == 1 ]]; then
    (( hid >= AWAY_SECS * 1000 )) || { echo "input $((hid / 1000)) s ago"; return; }
    (( person >= AWAY_SECS * 1000 )) || { echo "event type $ftype $((person / 1000)) s ago"; return; }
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
  local hid person ftype locked fpid fname seen_now
  seen_now=$(probe)
  read -r hid person ftype locked fpid fname <<<"$seen_now"
  [[ -e $GATE ]] || { echo "the gate file is gone"; return; }
  [[ $locked == 0 ]] || { echo "the screen locked"; return; }
  (( person < INPUT_MS )) && { echo "event type $ftype ${person} ms ago (the self-test moves none), $fname in front"; return; }
  # Any other HID event counts unless the run's own app is in front (the self-test's own clicks),
  # known by its verified program (runs_own), never by a name.
  # A Little Snitch alert in front is no exception: input then is the owner answering it.
  if (( hid < INPUT_MS )) && ! runs_own "$fpid" "$1"; then
    echo "input ${hid} ms ago with $fname in front"
  fi
}

# The copies of the previous release the step named ($1 = its list, one path a line; $2 = the
# attempt's own folder for the upgrade checks, a real path), as the watch's options:
# `--own-app PATH` for each line that names a copy upgrade-bundles.sh made there. The line is
# resolved first, every link in it followed (a link at the line, or at any folder above it),
# and it is the resolved path that must be a folder, lie inside $2, and have the shape
# <work folder>/previous-app-<build>/<name>.app from $2 down. It is the resolved path that is
# excused. Any other line is logged once and ignored: no folder that merely holds copies, no
# app reached through a link, no other app.
OWN_APPS=() OWN_APPS_REFUSED=""
own_apps() {
  local list=$1 inside=$2 line real
  OWN_APPS=()
  [[ -f $list && -n $inside ]] || return 0
  while IFS= read -r line; do
    [[ -n $line ]] || continue
    real=""
    [[ $line == /* ]] && real=$(cd "$line" 2>/dev/null && pwd -P)
    if [[ -n $real && $real == "$inside"/* && ${real#"$inside"/} =~ ^[^/]+/previous-app-[0-9]+/[^/]+\.app$ ]]; then
      OWN_APPS+=(--own-app "$real")
    elif [[ $'\n'"$OWN_APPS_REFUSED" != *$'\n'"$line"$'\n'* ]]; then
      OWN_APPS_REFUSED+="$line"$'\n'
      log "PROMPT WATCH: not a copy the upgrade checks made (or no longer there), not excused: $line"
    fi
  done <"$list"
}

# The windows against the step's first look (point 7). $1 = the look, $2 = the attempt folder;
# OWN_APPS holds the step's copies of the previous release (own_apps, just before).
# $3 = what each of these looks tells the next (point 8): a new window of a prompt owner fails at
# the second look in a row that finds it, and is printed (ONCE) at the first.
# Returns 0 when there is no look (no copy is running) or the look passed, and then prints only
# the watch's lines about a prompt owner's window seen once. Otherwise prints what the watch said
# and returns its status: 77 a new prompt window, 2 or 3 the windows or their titles could not
# be read.
prompt_seen() {
  local look=$1 dir=$2 once=$3 out status
  [[ -s $look ]] || return 0
  out=$(python3 -I "$PROMPT_WATCH" compare --before "$look" --keep --twice "$once" --own-app "$dir" ${OWN_APPS[@]+"${OWN_APPS[@]}"} 2>&1)
  status=$?
  # The step removed its look while we were reading it: its last start is behind.
  [[ -s $look ]] || return 0
  if [[ $status == 0 ]]; then
    grep -E "prompt windows: (ONCE|NOTE: .* is no memory)" <<<"$out"
    return 0
  fi
  grep -E "FAIL|NOTE|ONCE" <<<"$out"
  return "$status"
}

# The attempt has ended and nothing of it runs: its look, its list of copies and its folder for
# the upgrade checks (the guard's own mktemp folder, and nothing else) are removed.
attempt_files_gone() {
  rm -f "$look" "$own" "$once"
  [[ -n ${upgrade_tmp:-} && $upgrade_tmp == */rearc-guard-upgrade.* && -d $upgrade_tmp ]] && rm -rf "$upgrade_tmp"
  upgrade_tmp=""
}

# Every process of the run: descendants and process-group members of $1, and every process whose
# executable is inside $2 or inside the attempt's folder for the upgrade checks (a copy of the
# previous release, which LaunchServices starts and is no child of the step).
run_pids() {
  local root=$1 dir=$2
  ps -axo pid=,ppid=,pgid=,comm= | awk -v root="$root" -v dir="$dir/" -v copies="${upgrade_tmp:+$upgrade_tmp/}" -v self="$$" '
    { pid[NR] = $1; ppid[NR] = $2; pgid[NR] = $3; line = $0; sub(/^ *[0-9]+ +[0-9]+ +[0-9]+ +/, "", line); comm[NR] = line }
    END {
      inrun[root] = 1
      for (changed = 1; changed; ) {
        changed = 0
        for (i = 1; i <= NR; i++) if (!(pid[i] in inrun) && (ppid[i] in inrun || pgid[i] == root)) { inrun[pid[i]] = 1; changed = 1 }
      }
      for (i = 1; i <= NR; i++) if (index(comm[i], dir) == 1 || (copies != "" && index(comm[i], copies) == 1)) inrun[pid[i]] = 1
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
attempt=0 stops=0 upgrade_tmp=""
while true; do
  wait_away || exit 4
  attempt=$((attempt + 1))
  dir="$WORK/attempt-$attempt"
  [[ -e $dir ]] && { log "$dir exists; not reusing it"; exit 2; }
  mkdir -p "$dir"
  log "START attempt $attempt in $dir"
  look="$WORK/attempt-$attempt.prompt-look.json"
  own="$WORK/attempt-$attempt.prompt-own-apps"
  once="$WORK/attempt-$attempt.prompt-seen-once.json"
  rm -f "$look" "$own" "$once"
  OWN_APPS_REFUSED=""
  # The attempt's own folder for the upgrade checks' copies of the previous release: new, the
  # guard's, and known by its real path. Only a copy inside it can be named as the run's own.
  upgrade_tmp=$(mktemp -d "${TMPDIR:-/tmp}/rearc-guard-upgrade.XXXXXX") && upgrade_tmp=$(cd "$upgrade_tmp" && pwd -P)
  [[ -n $upgrade_tmp && -d $upgrade_tmp ]] || { log "no folder for the upgrade checks' copies could be made; nothing was started"; exit 2; }
  set -m
  SCREEN_RUN_DIR="$dir" SCREEN_RUN_CHECK="$SELF" SCREEN_RUN_PROMPT_LOOK="$look" SCREEN_RUN_PROMPT_OWN_APPS="$own" \
    SCREEN_RUN_UPGRADE_TMP="$upgrade_tmp" "$@" &
  root=$!
  set +m
  seen="" prompt="" prompt_status=0 prompt_last=$SECONDS watching=0 looks=0 seen_once=0
  while kill -0 "$root" 2>/dev/null; do
    seen=$(input_seen "$dir")
    [[ -n $seen ]] && break
    if (( DEADLINE > 0 && $(date +%s) > DEADLINE )); then seen="the deadline passed"; break; fi
    # Point 7: the windows, every PROMPT_POLL seconds while the step has a first look.
    if [[ -s $look && $watching == 0 ]]; then
      # A new first look: no look before it has seen anything.
      watching=1; prompt_last=$((SECONDS - PROMPT_POLL)); looks=0; seen_once=0
      rm -f "$once"
      log "PROMPT WATCH on: the step took its first look ($look); the windows are compared with it every ${PROMPT_POLL} s"
    elif [[ ! -s $look && $watching == 1 ]]; then
      watching=0
      log "PROMPT WATCH off: the step removed its first look (its last start is behind); $looks look(s), none found a prompt window, $seen_once time(s) a prompt owner's window was seen at one look only"
    fi
    if (( watching == 1 && SECONDS - prompt_last >= PROMPT_POLL )); then
      prompt_last=$SECONDS
      own_apps "$own" "$upgrade_tmp"
      prompt=$(prompt_seen "$look" "$dir" "$once"); prompt_status=$?
      [[ $prompt_status != 0 ]] && break
      looks=$((looks + 1))
      # Point 8: a prompt owner's window seen at this look and not at the one before. Logged;
      # the run goes on, and stops at the next look if the window is still there.
      if [[ -n $prompt ]]; then
        while IFS= read -r line; do
          [[ $line == *"ONCE new window"* ]] && seen_once=$((seen_once + 1))
          log "PROMPT WATCH: $line"
        done <<<"$prompt"
        prompt=""
      fi
    fi
    sleep "$POLL"
  done
  if [[ $prompt_status != 0 ]]; then
    if [[ $prompt_status == 77 ]]; then
      log "PROMPT attempt $attempt: a prompt window appeared; stopping the run. Answer none, close none: it is the owner's (security PT-01, QD-05)"
    else
      log "PROMPT attempt $attempt: the windows could not be looked at (status $prompt_status); stopping the run"
    fi
    while IFS= read -r line; do log "  $line"; done <<<"$prompt"
    stop_run "$root" "$dir"
    wait "$root" 2>/dev/null
    attempt_files_gone
    log "STOPPED attempt $attempt; nothing is started again (status $prompt_status)"
    exit "$prompt_status"
  fi
  if [[ -n $seen ]]; then
    log "STOP attempt $attempt: $seen"
    stop_run "$root" "$dir"
    wait "$root" 2>/dev/null
    attempt_files_gone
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
  attempt_files_gone
  if [[ $status == 76 ]]; then
    log "REFUSED attempt $attempt: the screen check before a step failed; waiting to start again"
    stops=$((stops + 1))
    (( stops >= MAX_ATTEMPTS )) && { log "GIVING UP after $stops stopped attempts"; exit 5; }
    continue
  fi
  log "END attempt $attempt: status $status"
  exit "$status"
done
