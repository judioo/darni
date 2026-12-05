#!/usr/bin/env bash
# The reader on live pages, with nothing on screen: what it shows before and after it asks a
# page to load its own lazy article pictures (docs/FEATURE-SPECS/READER-VIEW.md §6). No window,
# no input, no screenshot. It visits the named public sites from this Mac with an empty profile.
#
#   1. `swift test` writes the real scripts to a scratch folder.
#   2. probe-reader-live.mjs opens each page in the engine out dir's Chromium, headless, reads
#      the article, does the reader's lazy pictures step, and reads the article again. The engine
#      starts through the shared launcher (engine_probe.py, security 12-05): a QA copy with its
#      one QA identifier (engine_probe.QA_ID) under ~/Library/Caches/rearc-qa/, mock keychain, basic password
#      store, a scratch profile and home folder, and the shipped feature lists.
#   3. `swift test` puts both answers through ReaderExtraction and prints, for each page, how
#      many pictures the reader shows and how many it says are not shown, before and after.
#
# Usage: scripts/probe-reader-live.sh [--out-dir <engine out dir>] [--skip-build] [--count <n>]
#                                     [guardian|npr|hakai|https://…]...
#   sites       default: guardian npr hakai (the first --count articles on each front page, default 2)
#   --out-dir   default: <main checkout>/engine/chromium/src/out/ReArc-codecs-arm64, the
#               release engine. REARC_ENGINE_OUT names another.
#   -h, --help  this text
set -euo pipefail

SHELL_DIR="$(cd "$(dirname "$0")/.." && pwd)"
MAIN="$(cd "$SHELL_DIR" && git rev-parse --path-format=absolute --git-common-dir)"
MAIN="$(dirname "$MAIN")"
OUT_DIR="${REARC_ENGINE_OUT:-$MAIN/engine/chromium/src/out/ReArc-codecs-arm64}"
SKIP_BUILD=""
COUNT=2
SITES=()
while [[ $# -gt 0 ]]; do
  case "$1" in
    --out-dir) OUT_DIR="$2"; shift 2 ;;
    --skip-build) SKIP_BUILD="--skip-build"; shift ;;
    --count) COUNT="$2"; shift 2 ;;
    -h|--help) sed -n '2,20p' "$0"; exit 0 ;;
    --*) echo "probe-reader-live: unknown argument $1" >&2; exit 2 ;;
    *) SITES+=("$1"); shift ;;
  esac
done
[[ ${#SITES[@]} -gt 0 ]] || SITES=(guardian npr hakai)
ENGINE_APP="$OUT_DIR/Chromium.app"
ENGINE_PROBE="$SHELL_DIR/scripts/engine_probe.py"
[[ -f $ENGINE_APP/Contents/Info.plist ]] || { echo "probe-reader-live: no Chromium in $OUT_DIR" >&2; exit 2; }
command -v node >/dev/null || { echo "probe-reader-live: node is needed" >&2; exit 2; }

# Scratch under ~/Library/Caches/rearc-qa/ (the launcher's), outside the repository; removed on exit.
SCRATCH="$(python3 -I "$ENGINE_PROBE" scratch --name reader-live)"
# `swift test` rewrites Package.resolved without the Sparkle pin. Put it back on every exit,
# a failed one too, unless it already had changes of its own (check-webkit.sh's rule).
resolved_was_clean=0
if git -C "$SHELL_DIR" diff --quiet -- Package.resolved 2>/dev/null; then resolved_was_clean=1; fi
finish() {
  python3 -I "$ENGINE_PROBE" cleanup "$SCRATCH" || true
  if [[ $resolved_was_clean == 1 ]] && ! git -C "$SHELL_DIR" diff --quiet -- Package.resolved 2>/dev/null; then
    git -C "$SHELL_DIR" checkout -- Package.resolved
  fi
}
trap finish EXIT

cd "$SHELL_DIR"
echo "==> writing the scripts"
DARNI_READER_DUMP_DIR="$SCRATCH/scripts" swift test $SKIP_BUILD \
  --filter 'ReaderEngineAnswerTests/testWriteTheScriptsAndFixturesForTheEngineCheck' >"$SCRATCH/dump.log" 2>&1 \
  || { tail -30 "$SCRATCH/dump.log"; exit 1; }
[[ -s $SCRATCH/scripts/lazy-pictures.js ]] || { echo "probe-reader-live: the scripts were not written" >&2; tail -30 "$SCRATCH/dump.log"; exit 1; }

echo "==> opening the pages in a QA copy of $OUT_DIR's engine"
COPY="$(python3 -I "$ENGINE_PROBE" copy --app "$ENGINE_APP" --name reader-live --into "$SCRATCH")" || exit 2
node "$SHELL_DIR/scripts/probe-reader-live.mjs" --engine-probe "$ENGINE_PROBE" --app "$COPY" --scripts "$SCRATCH/scripts" \
  --profile "$SCRATCH/profile" --out "$SCRATCH/answers" --count "$COUNT" "${SITES[@]}"

echo "==> what the reader shows, before and after"
DARNI_READER_LIVE_ANSWERS="$SCRATCH/answers" swift test --skip-build \
  --filter 'ReaderEngineAnswerTests/testPrintWhatTheReaderShowsOfLivePages' >"$SCRATCH/answers.log" 2>&1 \
  || { grep -E "error:|failed" "$SCRATCH/answers.log" | head -20; exit 1; }
grep -E "^reader: " "$SCRATCH/answers.log" | sed 's/^reader: //'
