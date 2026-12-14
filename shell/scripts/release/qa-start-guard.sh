#!/usr/bin/env bash
# Every start of a test copy names a mode or a data folder (security QD-01,
# MERGE-2bc5a20fe..cdf447605 decision 2), and is made between two looks at this Mac's windows
# (security PT-01, RC-2026.1214.2606).
#
# A copy that is not a shipped one, started with no mode and no REARC_DATA_DIR, runs on the
# person's own data: their sidebar, their windows, their engine profile. That is right for a
# copy of their own and never for one a script starts. Source this file and give
# `qa_start_guard` the whole command that starts the copy, word for word (build it in an array
# and run the same array):
#
#   start=(env REARC_RELEASE_VERIFICATION=1 "$APP/Contents/MacOS/ReArc" --rearc-selftest --user-data-dir="$PROFILE")
#   qa_start_guard "${start[@]}" || die "…"
#   "${start[@]}" >"$LOG" 2>&1 &
#
# It passes when both of these hold.
#
# 1. One of the words is a mode (`--rearc-selftest`, `--rearc-launch-probe=PATH`,
#    `--rearc-bench` or `--rearc-bench=SUITES`: each gets a data folder of its own from
#    ShellDataLocation) or `REARC_DATA_DIR=<folder>` (as `env` and `open --env` take it). A
#    `REARC_DATA_DIR` only in this script's own environment does not count: `open` does not pass
#    it on. `--user-data-dir` alone does not count either: it names the engine's folder only.
#
# 2. DARNI_PROMPT_WATCH names a first look at this Mac's windows
#    (scripts/release/prompt-window-watch.py). A test copy has the bundle identifier of the
#    person's own Darni, so a privacy prompt or a Little Snitch alert it raises asks about their
#    app. With no look from before the start, a prompt the copy raised cannot be told from one
#    that was already there, and "no prompt appeared" is not shown. The look comes from one of:
#      - `qa_under_prompt_watch "$0" "$@"` just after sourcing this file: with no look in the
#        environment the script runs itself again under `prompt-window-watch.py run`, which
#        takes the first look, runs the script and takes the last look when it has ended
#        (status 77 when a prompt window appeared);
#      - `prompt-window-watch.py run -- COMMAND…` around the script or command that starts it;
#      - for a run of many steps (a clip run): `prompt-window-watch.py snapshot --out FILE`
#        before the start, `export DARNI_PROMPT_WATCH=FILE`, then `compare --before FILE --keep
#        --own-app APP` before every take and `compare --before FILE --own-app APP` after the
#        copy has quit. A status of 77 stops the run: the prompt is left unanswered for the
#        owner (security QD-05).
#
# Returns 0, or 64 with the reason on standard error. Nothing is started here.

QA_START_GUARD_DIR="$(cd "$(dirname "${BASH_SOURCE[0]:-${(%):-%x}}")" && pwd)"

# qa_under_prompt_watch "$0" "$@": returns when a first look is in the environment; otherwise
# replaces this shell with the same script under the watch (it does not return).
qa_under_prompt_watch() {
  [[ -z ${DARNI_PROMPT_WATCH:-} ]] || return 0
  # The shell that is reading the script (bash, or zsh for a clip tool) reads it again.
  local interpreter="${BASH:-}"
  [[ -n $interpreter ]] || interpreter="$(command -v zsh)"
  exec python3 -I "$QA_START_GUARD_DIR/prompt-window-watch.py" run -- "$interpreter" "$@"
}

qa_start_guard() {
  local word named=0
  for word in "$@"; do
    case "$word" in
      --rearc-selftest|--rearc-launch-probe=?*|--rearc-bench|--rearc-bench=?*) named=1 ;;
      REARC_DATA_DIR=?*) named=1 ;;
    esac
  done
  if [[ $named == 0 ]]; then
    {
      echo "qa-start-guard: refused: this start names no mode (--rearc-selftest, --rearc-launch-probe=PATH, --rearc-bench)"
      echo "qa-start-guard: and no REARC_DATA_DIR, so the copy would run on the person's own data (security QD-01):"
      echo "qa-start-guard:   $*"
    } >&2
    return 64
  fi
  # What a first look is, is the watch's to say (`check-look`: status 0, or 2 with the reason).
  if [[ -z ${DARNI_PROMPT_WATCH:-} ]] || ! python3 -I "$QA_START_GUARD_DIR/prompt-window-watch.py" check-look "$DARNI_PROMPT_WATCH" 2>/dev/null; then
    {
      echo "qa-start-guard: refused: no first look at this Mac's windows was taken before this start (DARNI_PROMPT_WATCH"
      echo "qa-start-guard: names none), so a prompt the copy raises could not be told from one already there (security PT-01)."
      echo "qa-start-guard: Run the script under scripts/release/prompt-window-watch.py run -- …, or take the look with its"
      echo "qa-start-guard: snapshot and compare (the head of scripts/release/qa-start-guard.sh says how):"
      echo "qa-start-guard:   $*"
    } >&2
    return 64
  fi
  return 0
}

# Run directly: `qa-start-guard.sh WORD…` checks the words and exits with the same status.
if [[ ${BASH_SOURCE[0]} == "$0" ]]; then
  qa_start_guard "$@"
  exit $?
fi
