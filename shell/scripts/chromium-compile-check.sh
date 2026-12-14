#!/usr/bin/env bash
# The REARC_CHROMIUM compile check: the shell's files under `#if REARC_CHROMIUM` (the engine
# bridge, the self-test, …), which `swift test` never compiles, built against the main checkout's
# engine. Nothing is launched and nothing is written to the engine checkout.
#
# Usage: scripts/chromium-compile-check.sh [log]
#
# It copies rearc_engine_abi.h, rearc_engine_entry_mac.h and module.modulemap from the main
# checkout's engine/chromium/src/chrome/browser/rearc_bridge into shell/.build-chromium/include and
# runs `swift build --scratch-path shell/.build-chromium --target ReArc` with REARC_CHROMIUM_OUT
# (default: the main checkout's out/ReArc-codecs-arm64, the release engine). The check passes when
# no `<file>.swift:<line>:<col>: error` line is printed; a link error (`ld: framework 'Chromium
# Framework' not found` with a dev engine) is not a Swift error. Package.resolved is put back if
# the build changed it. Take the heavy-job lock around it (it is a build).
#
# Environment: DARNI_MAIN_CHECKOUT  the checkout whose engine is used (default: this repository's
#                                   main working tree, from `git worktree list`)
#              DARNI_SHELL_DIR      another checkout's shell/ to compile (the train's)
#              REARC_CHROMIUM_OUT   another engine out dir
# Exit status: 0 no Swift error; 1 Swift errors (counted and listed); 2 no engine to check against.
set -uo pipefail
SHELL_DIR="${DARNI_SHELL_DIR:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
REPO="$(cd "$SHELL_DIR/.." && pwd)"
LOG="${1:-$SHELL_DIR/.build-chromium/compile-check.log}"
MAIN="${DARNI_MAIN_CHECKOUT:-$(git -C "$REPO" worktree list --porcelain | sed -n '1s/^worktree //p')}"
SRC="$MAIN/engine/chromium/src"
BRIDGE="$SRC/chrome/browser/rearc_bridge"
OUT="${REARC_CHROMIUM_OUT:-$SRC/out/ReArc-codecs-arm64}"
for file in "$BRIDGE/rearc_engine_abi.h" "$BRIDGE/rearc_engine_entry_mac.h" "$BRIDGE/module.modulemap"; do
  [[ -f $file ]] || { echo "compile check: no $file" >&2; exit 2; }
done
[[ -d $OUT/Chromium.app ]] || { echo "compile check: no engine at $OUT" >&2; exit 2; }
INCLUDE="$SHELL_DIR/.build-chromium/include"
mkdir -p "$INCLUDE" "$(dirname "$LOG")"
cp "$BRIDGE/rearc_engine_abi.h" "$BRIDGE/rearc_engine_entry_mac.h" "$BRIDGE/module.modulemap" "$INCLUDE/"
resolved_clean=0
git -C "$REPO" diff --quiet -- shell/Package.resolved && resolved_clean=1
echo "compile check: $(git -C "$SRC" rev-parse --short HEAD 2>/dev/null || echo '?') headers, engine $OUT"
began=$(date +%s)
(cd "$SHELL_DIR" && REARC_CHROMIUM_OUT="$OUT" REARC_ENGINE_INCLUDE="$INCLUDE" \
  swift build --scratch-path "$SHELL_DIR/.build-chromium" --target ReArc) >"$LOG" 2>&1
build=$?
[[ $resolved_clean == 0 ]] || git -C "$REPO" checkout -- shell/Package.resolved 2>/dev/null
errors="$(grep -E '\.swift:[0-9]+:[0-9]+: error' "$LOG" | sort -u)"
count=0
[[ -z $errors ]] || count="$(printf '%s\n' "$errors" | wc -l | tr -d ' ')"
echo "compile check: $count Swift errors, swift build exit $build, $(( $(date +%s) - began )) s; log $LOG"
if (( count > 0 )); then
  printf '%s\n' "$errors" | head -20
  exit 1
fi
exit 0
