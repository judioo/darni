#!/usr/bin/env bash
# Builds the optimized, non-component ReArc engine used by release bundles, in its own
# output dir (default engine/chromium/src/out/ReArc-release-<cpu>). Never touches the dev
# output dir or any engine source. Same preflight as engine/scripts/build.sh, plus the
# release-only GN arguments that script's fixed argument set cannot carry (docs:
# engine/docs/RELEASE.md, "Engine build"):
#   dcheck_always_on=false   non-official Chromium builds default DCHECKs on
#   enable_dsyms=true        Chromium Framework.dSYM etc. for symbolicating crash reports
#   enable_stripping=true    strip the shipped binaries (symbols live in the dSYMs)
#   branding_file_path       shell/scripts/release/BRANDING (the dev BRANDING) plus your
#                            MAC_TEAM_ID (PACKAGING-MAC.md requires it for production),
#                            written to .build-release/BRANDING at build time
# The Team ID is never committed: REARC_TEAM_ID comes from the environment or the
# git-ignored shell/signing.local.env.
# Not is_official_build: see RELEASE.md (ThinLTO/PGO cost, no Google-only behavior needed).
#
# Usage: scripts/build-engine-release.sh [--target-cpu=arm64|x64] [--jobs=N] [--gen-only]
#   REARC_RELEASE_OUT  output dir relative to engine/chromium/src (default out/ReArc-release-<cpu>)
#   REARC_TEAM_ID      your ten-character Apple Team ID (or set it in shell/signing.local.env)
#   REARC_ENGINE_CODECS  0: without H.264/AAC (default 1, see GN_ARGS)
#   REARC_RELEASE_BRANDING_FILE  the generated BRANDING of another checkout to name in args.gn
#                      (branding_file_path), instead of writing this checkout's .build-release/
#                      BRANDING. args.gn holds that path, and a changed path rebuilds much of the
#                      engine, so a worktree that builds the engine the main checkout will go on
#                      building names the main checkout's file: <main>/shell/.build-release/BRANDING.
#                      The file must be exactly what this script would write; it is only read.
set -euo pipefail

SHELL_DIR="$(cd "$(dirname "$0")/.." && pwd)"
REPO="$(cd "$SHELL_DIR/.." && pwd)"
ENGINE_DIR="$REPO/engine"
CHROMIUM_SRC="$ENGINE_DIR/chromium/src"
BRANDING="$SHELL_DIR/scripts/release/BRANDING"
export PATH="${REARC_DEPOT_TOOLS:-$ENGINE_DIR/depot_tools}:$PATH"
export DEPOT_TOOLS_UPDATE=0
unset FORCE_MAC_TOOLCHAIN
TARGET_CPU="$(uname -m)"
[[ "$TARGET_CPU" != x86_64 ]] || TARGET_CPU=x64
BUILD_COMMAND=(autoninja)
GEN_ONLY=0

die() { printf 'build-engine-release: error: %s\n' "$*" >&2; exit 1; }
while [[ $# -gt 0 ]]; do
  case "$1" in
    --target-cpu=arm64|--target-cpu=x64) TARGET_CPU="${1#*=}" ;;
    --jobs=*) jobs="${1#*=}"; [[ "$jobs" =~ ^[1-9][0-9]*$ ]] || die 'invalid jobs'; BUILD_COMMAND+=("-j" "$jobs") ;;
    --gen-only) GEN_ONLY=1 ;;
    -h|--help) sed -n '2,26p' "$0"; exit 0 ;;
    *) die "unknown argument: $1" ;;
  esac
  shift
done
OUT_DIR="${REARC_RELEASE_OUT:-out/ReArc-release-$TARGET_CPU}"
[[ "$OUT_DIR" != out/ReArc-dev-* ]] || die "refusing to write the dev output dir $OUT_DIR"

[[ "$(uname -s)" == Darwin ]] || die 'requires macOS'
[[ -f "$ENGINE_DIR/chromium/.rearc-hooks-complete" ]] || die 'run engine/scripts/fetch.sh, then fetch.sh --runhooks first'
[[ -f "$BRANDING" ]] || die "missing $BRANDING"
team="${REARC_TEAM_ID:-}"
if [[ -z "$team" && -f "$SHELL_DIR/signing.local.env" ]]; then
  team="$(sed -n 's/^REARC_TEAM_ID="\{0,1\}\([A-Z0-9]*\)"\{0,1\}$/\1/p' "$SHELL_DIR/signing.local.env" | tail -1)"
fi
[[ "$team" =~ ^[A-Z0-9]{10}$ ]] || die "set REARC_TEAM_ID (environment or shell/signing.local.env) to your ten-character Team ID"
! grep -q '^MAC_TEAM_ID=' "$BRANDING" || die "$BRANDING must not carry a MAC_TEAM_ID; set REARC_TEAM_ID instead"
if [[ -n "${REARC_RELEASE_BRANDING_FILE:-}" ]]; then
  # Another checkout's generated file, named in args.gn as it is: nothing is written there.
  GENERATED_BRANDING="$REARC_RELEASE_BRANDING_FILE"
  [[ "$GENERATED_BRANDING" == /* && -f "$GENERATED_BRANDING" ]] || die "REARC_RELEASE_BRANDING_FILE must be an existing file, by its absolute path"
  # Compared through a file, not a process substitution (see release.sh, the fixture host).
  expected_branding="$(mktemp "${TMPDIR:-/tmp}/rearc-release-branding.XXXXXX")"
  { cat "$BRANDING"; printf 'MAC_TEAM_ID=%s\n' "$team"; } > "$expected_branding"
  same=0; cmp -s "$expected_branding" "$GENERATED_BRANDING" && same=1
  rm -f "$expected_branding"
  [[ $same == 1 ]] \
    || die "$GENERATED_BRANDING is not what this script would write (scripts/release/BRANDING plus the Team ID)"
else
  GENERATED_BRANDING="$SHELL_DIR/.build-release/BRANDING"
  mkdir -p "$(dirname "$GENERATED_BRANDING")"
  { cat "$BRANDING"; printf 'MAC_TEAM_ID=%s\n' "$team"; } > "$GENERATED_BRANDING"
fi
bundle_id="$(sed -n 's/^MAC_BUNDLE_ID=//p' "$BRANDING")"
dev_bundle_id="$(sed -n 's/^MAC_BUNDLE_ID=//p' "$CHROMIUM_SRC/chrome/app/theme/chromium/BRANDING")"
[[ "$bundle_id" == "$dev_bundle_id" ]] || die "release MAC_BUNDLE_ID $bundle_id differs from the overlay's $dev_bundle_id"
xcodebuild -checkFirstLaunchStatus || die 'complete Xcode setup/agreements'
xcrun --sdk macosx --show-sdk-path >/dev/null || die 'macOS SDK missing'

cd "$CHROMIUM_SRC"
PIN="$(awk '!/^[[:space:]]*(#|$)/ {v=$0} END {gsub(/[[:space:]]/, "", v); print v}' "$ENGINE_DIR/CHROMIUM_PIN")"
BASE="$(git rev-parse "refs/tags/$PIN^{commit}")"
[[ "$(cat ../.rearc-hooks-complete)" == "$BASE" ]] || die 'hooks marker does not match pin'
git merge-base --is-ancestor "$BASE" HEAD || die 'HEAD does not descend from pin'
SOURCE_VERSION="$(git show "$BASE:chrome/VERSION" | awk -F= '{v=v sep $2; sep="."} END {print v}')"
[[ "$SOURCE_VERSION" == "$PIN" ]] || die 'unexpected chrome/VERSION'
# Sub-project patches (security fixes in ffmpeg, ANGLE, ...): gclient sync and a pin bump
# drop them, so a release engine refuses a checkout that lacks one.
# shellcheck source=../../engine/scripts/subprojects.sh
source "$ENGINE_DIR/scripts/subprojects.sh"
SUBPROJECTS="$(subproject_entries "$ENGINE_DIR/patches/series-subprojects")" || die 'invalid engine/patches/series-subprojects'
# What compiles is exactly the overlay and the listed patches: no loose change in src or a
# listed checkout, and each checkout is its pinned revision plus its listed patches, in order.
SUBPROJECT_EXCLUDES=()
# Captured, not read through a process substitution (see release.sh, the fixture host); its status
# is ignored, as the substitution's was.
excludes="$(subproject_excludes "$SUBPROJECTS")" || true
while IFS= read -r spec; do [[ -n "$spec" ]] && SUBPROJECT_EXCLUDES+=("$spec"); done <<<"$excludes"
# --ignore-submodules=none: src sets diff.ignoreSubmodules=dirty, which hides an edit left
# in an unlisted checkout (Skia, Dawn, PDFium, ...).
git diff --quiet --ignore-submodules=none -- . ${SUBPROJECT_EXCLUDES[@]+"${SUBPROJECT_EXCLUDES[@]}"} \
  && git diff --cached --quiet --ignore-submodules=none -- . ${SUBPROJECT_EXCLUDES[@]+"${SUBPROJECT_EXCLUDES[@]}"} \
  || die 'chromium/src has uncommitted changes; the release engine is built from commits only'
SUBPROJECT_HEADS=''
# Captured, not read through a process substitution (see release.sh, the fixture host); its status
# is ignored, as the substitution's was.
checkouts="$(subproject_checkouts "$SUBPROJECTS")" || true
while IFS= read -r checkout; do
  [[ -n "$checkout" ]] || continue
  why="$(subproject_verify "$CHROMIUM_SRC" "$checkout" "$ENGINE_DIR/patches/subprojects" exact "$SUBPROJECTS")" \
    || die "$why; run engine/scripts/fetch.sh --apply-subprojects (it says how to reset a checkout)"
  SUBPROJECT_HEADS+=" $checkout $(git -C "$CHROMIUM_SRC/$checkout" rev-parse --short=10 HEAD)"
done <<<"$checkouts"

GN_ARGS=(
  'target_os="mac"' "target_cpu=\"$TARGET_CPU\""
  'is_chrome_branded=false' 'is_official_build=false'
  'use_system_xcode=true' 'use_remoteexec=false' 'use_siso=true'
  'chrome_pgo_phase=0' 'symbol_level=1' 'treat_warnings_as_errors=false'
  'generate_about_credits=true'
  'is_debug=false' 'is_component_build=false' 'dcheck_always_on=false'
  'enable_dsyms=true' 'enable_stripping=true'
  # The engine keeps Chromium's field-trial testing config (no disable_fieldtrial_testing_config).
  # Builds 500 to 564 ran it, and features leave marks in profiles: with it off, 602 aborted on
  # the keyword database and 605 switched local storage and IndexedDB back to an older format,
  # which emptied both for existing profiles. The shell turns off the one feature that breaks
  # ReArc (Safe Browsing v5 lists). Do not change the engine's feature set without the
  # upgrade check reading stored site data back (RELEASE.md, "Upgrade check").
  "branding_file_path=\"$GENERATED_BRANDING\""
)
# H.264 and AAC in MP4 (proprietary_codecs; also HEVC, the HLS player and the MSE MPEG-2 TS
# parser) since 2026-11-16 (security/PRE-drm-widevine.md, addendum). FFmpeg stays "Chromium"
# (no H.264 or AAC decoder in it): VideoToolbox decodes H.264 and AudioToolbox AAC (overlay
# media/001). REARC_ENGINE_CODECS=0 builds without them. Widevine is not built for release:
# release.sh refuses an engine with it until the CDM helper ships.
if [[ "${REARC_ENGINE_CODECS:-1}" == 1 ]]; then
  GN_ARGS+=('proprietary_codecs=true' 'ffmpeg_branding="Chromium"')
fi
printf '=== gn gen %s (overlay %s; sub-projects:%s) ===\nargs: %s\n' "$OUT_DIR" "$(git rev-parse --short=10 HEAD)" "${SUBPROJECT_HEADS:- none}" "${GN_ARGS[*]}"
mkdir -p "$OUT_DIR"
printf '%s\n' "${GN_ARGS[@]}" > "$OUT_DIR/args.gn"
chmod 600 "$OUT_DIR/args.gn"
python3 "$ENGINE_DIR/scripts/google-api-keys.py" append "$OUT_DIR/args.gn"
gn gen "$OUT_DIR" --fail-on-unused-args
[[ $GEN_ONLY == 0 ]] || exit 0
# The build is a heavy job: one at a time on this Mac (shell/scripts/heavy-job.sh).
# The overlay this engine is built from, for release.sh to check its stamp against: removed before
# the build so a failed one leaves none, written after it only if the tree did not move meanwhile.
BUILT_FROM="$(git rev-parse HEAD)"
rm -f "$OUT_DIR/rearc-engine-overlay"
"$SHELL_DIR/scripts/heavy-job.sh" engine-build -- "${BUILD_COMMAND[@]}" -C "$OUT_DIR" chrome_framework chrome
[[ "$(git rev-parse HEAD)" == "$BUILT_FROM" ]] || die "chromium/src moved from $BUILT_FROM during the build; build again"
git diff --quiet --ignore-submodules=none -- . ${SUBPROJECT_EXCLUDES[@]+"${SUBPROJECT_EXCLUDES[@]}"} \
  || die "chromium/src changed during the build; build again"
FRAMEWORK="$CHROMIUM_SRC/$OUT_DIR/Chromium Framework.framework"
[[ -d "$FRAMEWORK/Versions/$PIN/Helpers" ]] || die 'expected pinned framework layout missing'
[[ ! -e "$CHROMIUM_SRC/$OUT_DIR/libchrome_dll.dylib" ]] || die 'component output found; expected a monolithic framework'
# A monolithic framework exports only chrome/app/framework.exports; every ABI function the
# headers declare must be in it (tab/060), or the shell fails to link.
# The two lists go through files, not process substitutions (see release.sh, the fixture host);
# their statuses are ignored, as the substitutions' were.
abi_lists="$(mktemp -d "${TMPDIR:-/tmp}/rearc-release-abi.XXXXXX")"
{ grep -ohE '\bReArc[A-Za-z0-9_]+[[:space:]]*\(' chrome/browser/rearc_bridge/rearc_engine_abi.h \
    chrome/browser/rearc_bridge/rearc_engine_entry_mac.h | sed -E 's/[[:space:](]//g; s/^/_/' | sort -u; } > "$abi_lists/declared" || true
{ nm -gU "$FRAMEWORK/Versions/$PIN/Chromium Framework" | awk '{print $3}' | sort -u; } > "$abi_lists/exported" || true
missing="$(comm -23 "$abi_lists/declared" "$abi_lists/exported")"
rm -rf "$abi_lists"
[[ -z "$missing" ]] || die "framework does not export these ABI functions (add them to chrome/app/framework.exports and framework.order): $(tr '\n' ' ' <<<"$missing")"
printf '%s\n' "$BUILT_FROM" > "$OUT_DIR/rearc-engine-overlay"
printf '\nRelease engine built: %s/%s (overlay %s; sub-projects:%s)\n' "$CHROMIUM_SRC" "$OUT_DIR" "$BUILT_FROM" "${SUBPROJECT_HEADS:- none}"
