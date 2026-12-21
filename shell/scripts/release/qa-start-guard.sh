#!/usr/bin/env bash
# Every start of a test copy names a mode or a data folder (security QD-01,
# MERGE-2bc5a20fe..cdf447605 decision 2), is made between two looks at this Mac's windows
# (security PT-01, RC-2026.1214.2606), and is the start of a verify copy unless the step is on
# the exceptions list (security/PRE-verify-bundle-identifier.md).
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
# It passes when all three of these hold.
#
# 1. One of the words is a mode (`--rearc-selftest`, `--rearc-launch-probe=PATH`,
#    `--rearc-bench` or `--rearc-bench=SUITES`: each gets a data folder of its own from
#    ShellDataLocation) or `REARC_DATA_DIR=<folder>` (as `env` and `open --env` take it). A
#    `REARC_DATA_DIR` only in this script's own environment does not count: `open` does not pass
#    it on. `--user-data-dir` alone does not count either: it names the engine's folder only.
#
# 2. DARNI_PROMPT_WATCH names a first look at this Mac's windows
#    (scripts/release/prompt-window-watch.py). A prompt a copy raises is on the person's screen,
#    and one raised by a copy with the product's identifier asks about their own Darni. With no
#    look from before the start, a prompt the copy raised cannot be told from one that was
#    already there, and "no prompt appeared" is not shown. The look comes from one of:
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
# 3. The copy is a verify copy (bundle identifier com.rearc.browser.verify,
#    scripts/release/verify-bundle.sh): what `release.sh --qa` builds. A release bundle in
#    verification mode that keeps the product's identifier, com.rearc.browser, shares the
#    person's defaults domain, reads their "ReArc Safe Storage" item, and any privacy prompt it
#    raises is answered for their own Darni (security QD-05, VB-01). Such a start passes only
#    when DARNI_REAL_ID_FOR names the step it is for, a name on
#    scripts/release/real-id-exceptions.txt (`release.sh --qa --real-id-for NAME` builds the
#    bundle; export the same name before the start). The name is one whole name of the list:
#    no part of one, no empty word, nothing that is not on it. The guard prints the name it
#    accepted on standard error, so the run's log says why such a copy ran. The bundle is the
#    first word that names an .app or a program inside one. Any identifier other than the
#    product's or the verify copy's is refused. A development bundle (no ReArcRelease in its
#    Info.plist) is not judged here. A start through `open` whose words name no .app
#    (`open -b com.rearc.browser`, `open -a Darni`) cannot be judged, so it is refused
#    (security S2, MERGE-main..d8f55741b).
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
  local bundle="" plist identifier
  for word in "$@"; do
    # Not an option, and not NAME=value (a data folder may end in .app).
    if [[ $word == -* || $word =~ ^[A-Za-z_][A-Za-z0-9_]*= ]]; then continue; fi
    case "$word" in
      *.app/Contents/MacOS/*) bundle="${word%%.app/Contents/MacOS/*}.app"; break ;;
      *.app|*.app/) bundle="${word%/}"; break ;;
    esac
  done
  local command_word=""
  for word in "$@"; do
    if [[ $word == env || $word =~ ^[A-Za-z_][A-Za-z0-9_]*= ]]; then continue; fi
    command_word="$word"
    break
  done
  if [[ -z $bundle && ${command_word##*/} == open ]]; then
    {
      echo "qa-start-guard: refused: this start goes through open and none of its words names an .app, so the copy it"
      echo "qa-start-guard: starts cannot be judged (a start by bundle identifier or by app name lets LaunchServices pick"
      echo "qa-start-guard: the app, the person's own Darni among them; security S2). Name the bundle's path:"
      echo "qa-start-guard:   $*"
    } >&2
    return 64
  fi
  plist="$bundle/Contents/Info.plist"
  if [[ -n $bundle && -f $plist && "$(plutil -extract ReArcRelease raw "$plist" 2>/dev/null || true)" == true ]]; then
    identifier="$(plutil -extract CFBundleIdentifier raw "$plist" 2>/dev/null || true)"
    # Whether it is a verify copy, and what a verify copy's identifier is, are verify-bundle.sh's to say.
    if "$QA_START_GUARD_DIR/verify-bundle.sh" is-verify "$bundle" 2>/dev/null; then
      :
    elif [[ $identifier == com.rearc.browser && -n ${DARNI_REAL_ID_FOR:-} ]] \
      && "$QA_START_GUARD_DIR/verify-bundle.sh" exception "$DARNI_REAL_ID_FOR" 2>/dev/null; then
      # Said in the run's log: which listed step a copy with the product's identifier ran for.
      echo "qa-start-guard: NOTE: $bundle keeps the product's identifier, com.rearc.browser, for the listed step '$DARNI_REAL_ID_FOR' (scripts/release/real-id-exceptions.txt)" >&2
    else
      {
        echo "qa-start-guard: refused: $bundle has the bundle identifier '$identifier', not a verify copy's"
        echo "qa-start-guard: ($("$QA_START_GUARD_DIR/verify-bundle.sh" id 2>/dev/null)). A copy with the product's identifier shares the person's defaults"
        echo "qa-start-guard: domain and Safe Storage item, and a privacy prompt it raises is answered for their own Darni"
        echo "qa-start-guard: (security QD-05). Build the copy with scripts/release.sh --qa, or, for a step on"
        echo "qa-start-guard: scripts/release/real-id-exceptions.txt, with --qa --real-id-for NAME and export"
        echo "qa-start-guard: DARNI_REAL_ID_FOR=NAME (now '${DARNI_REAL_ID_FOR:-}'):"
        echo "qa-start-guard:   $*"
      } >&2
      return 64
    fi
  fi
  return 0
}

# Run directly: `qa-start-guard.sh WORD…` checks the words and exits with the same status.
if [[ ${BASH_SOURCE[0]} == "$0" ]]; then
  qa_start_guard "$@"
  exit $?
fi
