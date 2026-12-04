#!/usr/bin/env bash
# Every start of a test copy names a mode or a data folder (security QD-01,
# MERGE-2bc5a20fe..cdf447605 decision 2).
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
# It passes when one of the words is a mode (`--rearc-selftest`, `--rearc-launch-probe=PATH`,
# `--rearc-bench` or `--rearc-bench=SUITES`: each gets a data folder of its own from
# ShellDataLocation) or `REARC_DATA_DIR=<folder>` (as `env` and `open --env` take it). A
# `REARC_DATA_DIR` only in this script's own environment does not count: `open` does not pass
# it on. `--user-data-dir` alone does not count either: it names the engine's folder only.
#
# Returns 0, or 64 with the reason on standard error. Nothing is started here.

qa_start_guard() {
  local word
  for word in "$@"; do
    case "$word" in
      --rearc-selftest|--rearc-launch-probe=?*|--rearc-bench|--rearc-bench=?*) return 0 ;;
      REARC_DATA_DIR=?*) return 0 ;;
    esac
  done
  {
    echo "qa-start-guard: refused: this start names no mode (--rearc-selftest, --rearc-launch-probe=PATH, --rearc-bench)"
    echo "qa-start-guard: and no REARC_DATA_DIR, so the copy would run on the person's own data (security QD-01):"
    echo "qa-start-guard:   $*"
  } >&2
  return 64
}

# Run directly: `qa-start-guard.sh WORD…` checks the words and exits with the same status.
if [[ ${BASH_SOURCE[0]} == "$0" ]]; then
  qa_start_guard "$@"
  exit $?
fi
