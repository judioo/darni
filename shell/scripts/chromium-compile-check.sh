#!/usr/bin/env bash
# The REARC_CHROMIUM compile check: the shell's files under `#if REARC_CHROMIUM` (the engine
# bridge, the self-test, …), which `swift test` never compiles, built against the main checkout's
# engine. Nothing is launched and nothing is written to the engine checkout.
#
# Usage: scripts/chromium-compile-check.sh [log]
#
# The same setup as bundle-chromium.sh (engine-build-env.sh: the bridge headers from the main
# checkout's engine/chromium/src/chrome/browser/rearc_bridge into shell/.build-chromium/include,
# REARC_CHROMIUM_OUT and REARC_ENGINE_INCLUDE), then `swift build --scratch-path
# shell/.build-chromium --target ReArc`. The check passes when no `<file>.swift:<line>:<col>:
# error` line is printed; a link error (`ld: framework 'Chromium Framework' not found` with a dev
# engine) is not a Swift error. Package.resolved is kept as it was (package-resolved.sh).
# It builds in bundle-chromium.sh's scratch folder: run it under the heavy-job lock.
#
# The engine is the release engine, out/ReArc-codecs-arm64, where bundle-chromium.sh's default is
# the dev engine (out/ReArc-dev-arm64): the release engine is the one built for every pinned
# Chromium (the shipped one), while a dev engine is built only now and then (none at 160, 2026-12-13),
# and a check against an older engine's headers says nothing about main.
#
# Environment: DARNI_MAIN_CHECKOUT  the checkout whose engine is used (default: this repository's
#                                   main working tree)
#              DARNI_SHELL_DIR      another checkout's shell/ to compile (the train's)
#              REARC_CHROMIUM_OUT   another engine out dir
# Exit status: 0 no Swift error; 1 Swift errors (counted and listed); 2 no engine to check against.
set -uo pipefail
SCRIPTS="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=engine-build-env.sh
. "$SCRIPTS/engine-build-env.sh"
# shellcheck source=package-resolved.sh
. "$SCRIPTS/package-resolved.sh"
SHELL_DIR="${DARNI_SHELL_DIR:-$(cd "$SCRIPTS/.." && pwd)}"
REPO="$(cd "$SHELL_DIR/.." && pwd)"
SCRATCH="$SHELL_DIR/.build-chromium"
LOG="${1:-$SCRATCH/compile-check.log}"
MAIN="${DARNI_MAIN_CHECKOUT:-$(darni_main_checkout "$REPO")}"
SRC="$MAIN/engine/chromium/src"
OUT="${REARC_CHROMIUM_OUT:-$SRC/out/ReArc-codecs-arm64}"
[[ -d $OUT/Chromium.app ]] || { echo "compile check: no engine at $OUT" >&2; exit 2; }
mkdir -p "$SCRATCH" "$(dirname "$LOG")"
engine_build_env "$SRC/chrome/browser/rearc_bridge" "$OUT" "$SCRATCH" || { echo "compile check: no engine headers" >&2; exit 2; }
keep_package_resolved "$REPO" "$SCRATCH"
echo "compile check: $(git -C "$SRC" rev-parse --short HEAD 2>/dev/null || echo '?') headers, engine $OUT"
began=$(date +%s)
(cd "$SHELL_DIR" && swift build --scratch-path "$SCRATCH" --target ReArc) >"$LOG" 2>&1
build=$?
put_back_package_resolved
errors="$(grep -E '\.swift:[0-9]+:[0-9]+: error' "$LOG" | sort -u)"
count=0
[[ -z $errors ]] || count="$(printf '%s\n' "$errors" | wc -l | tr -d ' ')"
echo "compile check: $count Swift errors, swift build exit $build, $(( $(date +%s) - began )) s; log $LOG"
if (( count > 0 )); then
  printf '%s\n' "$errors" | head -20
  exit 1
fi
exit 0
