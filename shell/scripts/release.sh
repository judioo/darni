#!/usr/bin/env bash
# Builds a release Darni.app end to end from an already-built release engine
# (scripts/build-engine-release.sh): release shell build, bundle, version stamp, nested
# hardened-runtime signing (scripts/sign-release.sh), dSYMs, then verification: a
# LaunchServices launch to ready (scripts/check-launch.sh) and the self-test.
# Optionally a signed DMG (scripts/make-dmg.sh). Notarization is opt-in (--notarize).
# The gates run on a bundle signed with ReArcReleaseVerification in its Info.plist, the only
# release bundle that takes a throwaway data dir, self-test or launch probe; the key is then
# removed and the bundle signed again, so what ships has none of those (RC-0.1.0-602 T-04, F-03).
# The launch check, the self-test and the Safe Browsing list check run on a verify copy,
# <dist>/verify/Darni.app: the same code under the bundle identifier com.rearc.browser.verify,
# with its own defaults domain and the mock keychain, so they never write the person's
# com.rearc.browser defaults or read their Safe Storage item (scripts/release/verify-bundle.sh,
# security/PRE-verify-bundle-identifier.md). The copies in scripts/release/real-id-exceptions.txt
# keep com.rearc.browser: the bundle that ships and the launch probe of its signature, and the
# upgrade checks, which open a profile of the previous release under the real key.
# Docs: engine/docs/RELEASE.md.
#
# Usage: scripts/release.sh [--engine-out DIR] [--dist DIR] [--worktree] [--no-verify] [--dmg]
#   --engine-out DIR  release engine output (default engine/chromium/src/out/ReArc-release-arm64)
#   --dist DIR        output (default shell/dist/release): Darni.app, symbols/, logs, the DMG
#   --worktree        build the shell from the working tree instead of the committed HEAD;
#                     the version is then marked "-dirty" when shell/ has local changes
#   --no-verify       skip the launch check and self-test
#   --appcast DIR     make DMG and generate signed appcast locally in DIR (no upload)
#   --channel beta    tag new appcast entries beta (requires --appcast)
#   --critical        mark the new appcast entry a critical update (requires --appcast)
#   --required-below N  mark it required for builds below N, at most this build (requires
#                     --appcast). Both: engine/docs/RELEASE.md, "Critical and required updates"
#   --notarize        notarize app before DMG and DMG before appcast (opt-in)
#   --dmg             also make the signed DMG
#   --blocklists DIR  also copy the blocklist mirror files (blocklists-<version>.tar.gz and
#                     latest.json, always written to <dist>/blocklists) to DIR, outside the dist
#   --allow-outdated-engine  override the Mac Stable/Extended security release gate
#   --previous-app PATH  the app of the release now on the feed (ReArc.app up to build 1053,
#                     Darni.app after); a DMG needs it for the upgrade check
#                     (scripts/release/check-upgrade.sh). Also REARC_PREVIOUS_RELEASE_APP.
#                     It must be the release people have: a shipped bundle whose signature
#                     verifies and, with --appcast, the newest build of that directory's
#                     signed feed, which is compared with the live feed when that can be
#                     reached (scripts/release/check-previous-release.py).
#   --allow-no-upgrade-check  make a DMG without the upgrade check (recorded as an override)
#   --allow-no-safe-browsing  make a DMG from an engine without a real Google API key, and
#                     skip the live list-download check (Safe Browsing may not work; warns
#                     loudly). See RELEASE.md.
#   --selftest-timeout SECONDS  watchdog for the self-test (default 660)
#   --private-return-loop N  the self-test repeats its step "Return in a new private window's
#                     address field" N times (1 to 100), each in a new private window, counts
#                     every time and fails if one did; 8 s a time is added to both watchdogs
#                     (security RC-2026.1206.2299; docs/releases/next/private-return-focus.md)
#   --screen-check CMD  run CMD just before the launch probe of the signature that ships, just
#                     before the launch check and just before the self-test, the steps that start
#                     Darni; when it fails, stop with status 76 before that step starts anything
#                     (scripts/release/screen-run-guard.sh: the owner is still away)
#   --qa              keep the verification mode in the bundle, for test launches on a throwaway
#                     REARC_DATA_DIR (a shipped bundle refuses them); never distributed, so no
#                     --dmg, --appcast or --notarize. The bundle is a verify copy: bundle
#                     identifier com.rearc.browser.verify, no provisioning profile, no iCloud.
#                     After each run of it: scripts/release/verify-bundle.sh cleanup APP
#   --real-id-for NAME  with --qa: keep com.rearc.browser, for the step NAME of
#                     scripts/release/real-id-exceptions.txt (onscreen-check, cloudkit-dev;
#                     the other names are of copies other scripts make).
#                     Such a bundle shares the person's defaults domain and reads the real
#                     Safe Storage item
#   --no-probe        with --qa --no-verify: do not start the bundle at all (a build made
#                     while the screen is not ours); run scripts/check-launch.sh on it later.
#                     Refused for any bundle that ships or could (no --qa, --dmg, --appcast,
#                     --notarize)
# Signing settings: see sign-release.sh (REARC_RELEASE_IDENTITY, REARC_TEAM_ID, iCloud, and the
# keychain access group of "this Mac" passkeys, which no release may lose once it has shipped).
set -euo pipefail

SHELL_DIR="$(cd "$(dirname "$0")/.." && pwd)"
REPO="$(cd "$SHELL_DIR/.." && pwd)"
LIVE_SHELL="$SHELL_DIR"
OUT="$REPO/engine/chromium/src/out/ReArc-release-arm64"
DIST="$SHELL_DIR/dist/release"
FROM_HEAD=1
VERIFY=1
DMG=0
ALLOW_OUTDATED_ENGINE=0
ALLOW_NO_SAFE_BROWSING=0
ALLOW_NO_UPGRADE_CHECK=0
PREVIOUS_APP="${REARC_PREVIOUS_RELEASE_APP:-}"
APPCAST=""
BLOCKLISTS_COPY=""
CHANNEL=""
CRITICAL=0
REQUIRED_BELOW=""
NOTARIZE=0
# The full self-test took 290 s at 1741 and about 310 s with the 12-03 steps (PK-01, live video);
# 480 leaves room for the steps that post input, and still catches a Keychain prompt that waits.
SELFTEST_TIMEOUT=660
PRIVATE_RETURN_LOOP=1
SCREEN_CHECK=""
LAUNCH_RETRIED=0
QA=0
REAL_ID_FOR=""
PROBE=1
# The verify copy the launch check, the self-test and the list check run on ("" when none).
VERIFY_APP=""
VERIFY_APP_IS_COPY=0
# The copy the group of starts now running is made on: the one the watches wait for.
RUN_APP=""
PROMPT_WATCH_LOOK=""
die() { echo "release: $*" >&2; [[ -z $PROMPT_WATCH_LOOK ]] || rm -f "$PROMPT_WATCH_LOOK"; exit 1; }
# --screen-check: the step named in $1 starts only when the check passes (status 76 otherwise).
screen_check() {
  [[ -n $SCREEN_CHECK ]] || return 0
  local status=0
  "$SCREEN_CHECK" "$1" || status=$?
  [[ $status == 0 ]] && return 0
  echo "release: the screen check refused the $1 (status $status); nothing was started" >&2
  [[ -z $PROMPT_WATCH_LOOK ]] || rm -f "$PROMPT_WATCH_LOOK"
  exit 76
}
while [[ $# -gt 0 ]]; do
  case "$1" in
    --engine-out) OUT="$(cd "$2" && pwd)"; shift ;;
    --dist) mkdir -p "$2"; DIST="$(cd "$2" && pwd)"; shift ;;
    --worktree) FROM_HEAD=0 ;;
    --no-verify) VERIFY=0 ;;
    --dmg) DMG=1 ;;
    --allow-outdated-engine) ALLOW_OUTDATED_ENGINE=1 ;;
    --allow-no-safe-browsing) ALLOW_NO_SAFE_BROWSING=1 ;;
    --allow-no-upgrade-check) ALLOW_NO_UPGRADE_CHECK=1 ;;
    --previous-app) PREVIOUS_APP="$(cd "$2" && pwd)"; shift ;;
    --appcast) mkdir -p "$2"; APPCAST="$(cd "$2" && pwd)"; DMG=1; shift ;;
    --channel) CHANNEL="$2"; [[ $CHANNEL == beta ]] || die "only --channel beta is supported"; shift ;;
    --critical) CRITICAL=1 ;;
    --required-below) REQUIRED_BELOW="$2"; [[ $REQUIRED_BELOW =~ ^[1-9][0-9]{0,8}$ ]] || die "--required-below needs a build number"; shift ;;
    --notarize) NOTARIZE=1 ;;
    --blocklists) mkdir -p "$2"; BLOCKLISTS_COPY="$(cd "$2" && pwd)"; shift ;;
    --selftest-timeout) SELFTEST_TIMEOUT="$2"; shift ;;
    --private-return-loop) PRIVATE_RETURN_LOOP="$2"
      [[ $PRIVATE_RETURN_LOOP =~ ^[1-9][0-9]{0,2}$ ]] && (( PRIVATE_RETURN_LOOP <= 100 )) || die "--private-return-loop needs a number from 1 to 100"
      shift ;;
    --screen-check) SCREEN_CHECK="$2"; shift ;;
    --qa) QA=1 ;;
    --real-id-for) REAL_ID_FOR="${2:?--real-id-for needs a name from scripts/release/real-id-exceptions.txt}"; shift ;;
    --no-probe) PROBE=0 ;;
    -h|--help) sed -n '2,70p' "$0"; exit 0 ;;
    *) die "unknown option: $1" ;;
  esac
  shift
done
# --private-return-loop: each time more than one adds 8 s to the watchdog; the self-test adds the
# same to its own limit (SelfTestPrivateReturnLoop.secondsPerRun), which so stays below this one.
SELFTEST_TIMEOUT=$(( SELFTEST_TIMEOUT + (PRIVATE_RETURN_LOOP - 1) * 8 ))
# --no-probe makes a bundle that was never started. Never one that ships or may ship: said
# outright here, whatever the rules for --qa below become (security/MERGE-verify-bundle-id.md).
[[ $PROBE == 1 || ( $DMG == 0 && $NOTARIZE == 0 && -z $APPCAST ) ]] \
  || die "--no-probe is refused with --dmg, --appcast or --notarize: a bundle to ship is always started before it is distributed"
[[ $PROBE == 1 || $QA == 1 ]] \
  || die "--no-probe is refused for a bundle that could ship: only a --qa bundle (--qa --no-verify), which is never distributed, may go unstarted"
[[ $PROBE == 1 || $VERIFY == 0 ]] || die "--no-probe is for --qa --no-verify"
[[ -z $CHANNEL || -n $APPCAST ]] || die "--channel requires --appcast DIR"
[[ $CRITICAL == 0 && -z $REQUIRED_BELOW || -n $APPCAST ]] || die "--critical and --required-below require --appcast DIR"
[[ $QA == 0 || ( $DMG == 0 && $NOTARIZE == 0 ) ]] || die "--qa makes a test bundle that is never distributed: no --dmg, --appcast or --notarize"
[[ -z $REAL_ID_FOR || $QA == 1 ]] || die "--real-id-for is for a --qa bundle; every other bundle already keeps com.rearc.browser"
# Every start of that bundle in this run is for the step named: the start guard asks
# (scripts/release/qa-start-guard.sh, rule 3). Only the option says so, never the caller's environment.
unset DARNI_REAL_ID_FOR
[[ -z $REAL_ID_FOR ]] || export DARNI_REAL_ID_FOR="$REAL_ID_FOR"
[[ -z $REAL_ID_FOR ]] || "$SHELL_DIR/scripts/release/verify-bundle.sh" exception "$REAL_ID_FOR" \
  || die "--real-id-for $REAL_ID_FOR: not on the exceptions list (scripts/release/real-id-exceptions.txt: $("$SHELL_DIR/scripts/release/verify-bundle.sh" exceptions | tr '\n' ' '))"
# A feed is published only from a fully gated run (security RC-0.1.0-544 N-04).
OVERRIDES=()
[[ $ALLOW_OUTDATED_ENGINE == 0 ]] || OVERRIDES+=(allow-outdated-engine)
[[ $ALLOW_NO_SAFE_BROWSING == 0 ]] || OVERRIDES+=(allow-no-safe-browsing)
[[ $ALLOW_NO_UPGRADE_CHECK == 0 ]] || OVERRIDES+=(allow-no-upgrade-check)
[[ $VERIFY == 1 ]] || OVERRIDES+=(no-verify)
[[ -z $APPCAST || ${#OVERRIDES[@]} == 0 ]] || die "--appcast refuses a build with gate overrides (${OVERRIDES[*]}); make it without them"
[[ -z $APPCAST || $APPCAST != "$DIST" && $APPCAST != "$DIST/"* ]] || die "appcast archives must live outside the dist directory (which is replaced)"
[[ -z $BLOCKLISTS_COPY || $BLOCKLISTS_COPY != "$DIST" && $BLOCKLISTS_COPY != "$DIST/"* ]] || die "--blocklists must name a directory outside the dist directory (which is replaced)"
# generate_appcast reads every archive in the appcast directory, and the mirror file is a tar.gz.
[[ -z $BLOCKLISTS_COPY || -z $APPCAST || $BLOCKLISTS_COPY != "$APPCAST" ]] || die "--blocklists must not be the appcast directory"
[[ $DIST != "$SHELL_DIR/dist/icloud"* && $DIST != "$SHELL_DIR/dist/chromium"* ]] \
  || die "refusing to write $DIST (development bundles live there)"
[[ -d "$OUT/Chromium.app" ]] || die "no release engine at $OUT (scripts/build-engine-release.sh)"
[[ ! -e "$OUT/libchrome_dll.dylib" ]] || die "$OUT is a component (dev) build"
# The engine's source tree is the one its out dir was built from (out/<dir> under src), not
# whatever engine/chromium points at: with --engine-out naming another checkout (a clone with a
# patched engine), the overlay stamped below, the testing config, the gates' trees and the bridge
# headers the shell is built against all come from that checkout (consistency should 1,
# REVIEW-561c4c611-3b4e4cb09-engine-1216.md). For the default out dir it is engine/chromium/src.
ENGINE_SRC="$(cd "$OUT/../.." && pwd)"
# The overlay that tree is at must be the one the engine was built from: build-engine-release.sh
# writes it into the out dir after a build, and a tree moved since (another checkout, a patch
# applied or dropped without a build) would stamp a ReArcEngineRevision the engine does not have
# (security's should, MERGE-561c4c611..3b4e4cb09-engine-1216-integration.md).
ENGINE_OVERLAY="$(git -C "$ENGINE_SRC" rev-parse HEAD)" || die "cannot read the engine source tree $ENGINE_SRC"
BUILT_OVERLAY="$(cat "$OUT/rearc-engine-overlay" 2>/dev/null)" \
  || die "$OUT has no rearc-engine-overlay, so which overlay it was built from is not known; build it with scripts/build-engine-release.sh"
[[ "$BUILT_OVERLAY" == "$ENGINE_OVERLAY" ]] \
  || die "the engine at $OUT was built from overlay ${BUILT_OVERLAY:0:10}, but its source tree $ENGINE_SRC is at ${ENGINE_OVERLAY:0:10}; build it again or check out the overlay it was built from"
# Widevine needs the CDM helper and its signing checks first (security/PRE-drm-widevine.md,
# conditions 1-8); until then no distributable bundle carries an engine built with it.
if [[ $QA == 0 ]] && { grep -Eq '^[[:space:]]*enable_widevine[[:space:]]*=[[:space:]]*true' "$OUT/args.gn" 2>/dev/null \
  || grep -q 'BUILDFLAG_INTERNAL_ENABLE_WIDEVINE() (1)' "$OUT/gen/third_party/widevine/cdm/buildflags.h" 2>/dev/null; }; then
  die "the engine at $OUT is built with Widevine, which no release ships yet (security/PRE-drm-widevine.md)"
fi
if [[ $DMG == 1 ]]; then
  # ${a[@]+...}: an empty array is "unbound" under set -u in macOS bash 3.2.
  pin_gate=()
  [[ $ALLOW_OUTDATED_ENGINE == 0 ]] || pin_gate+=(--allow-outdated-engine)
  # Rule 2 (a pin ahead of Mac Stable and Extended, security PIN-159 Addendum 11/12) reads this
  # engine's objects for its "not in the Mac build" evidence.
  python3 "$REPO/engine/scripts/check-release-pin.py" --obj "$OUT/obj" ${pin_gate[@]+"${pin_gate[@]}"}
  # Every feature the shell turns off must exist in this engine's tree: Chromium ignores an
  # unknown name in --disable-features, so a renamed AI feature would quietly come back on
  # (security NA-01). The tree is the one the out dir was built from.
  python3 -I "$REPO/engine/scripts/check_disabled_features_exist.py" --src "$ENGINE_SRC" \
    || die "a feature the shell turns off is not defined in the engine's tree, or a Gemini/Glic/contextual-tasks/skills/AI Mode/actor feature is neither off nor reviewed (security NA-01); fix the list in ChromiumLaunchArguments.swift or ask security for a ruling"
  # The engine itself, headless with the shell's lists on a scratch profile: no AI component
  # extension, no "AI in Chrome" page or chrome://skills, no contextual-tasks capability header
  # to Google (security NA-01 addendum, 2026-12-05). Off-screen and loopback only.
  python3 -I "$SHELL_DIR/scripts/release/check-no-ai-components.py" --engine-app "$OUT/Chromium.app" \
    --swift "$SHELL_DIR/Sources/ReArc/Engine/ChromiumLaunchArguments.swift" \
    || die "the release engine runs an AI component extension, shows Chrome's AI settings or skills page, or sends the contextual-tasks capability header (security NA-01); see the output above"
  # Typing in the command bar makes the engine ask no search engine (security MS-01, MS-02 and
  # MS-06, 2026-12-05). The engine's own suggest sends the profile's cookies and Chrome's client
  # codes, so the shell asks for suggestions itself and never starts it. The harness's kind makes
  # the engine calls the command bar makes for each keystroke on this engine, with a loopback
  # stand-in for the suggest address, and reads its record and the net log. Then it makes the
  # one call the shell no longer makes, to show that a request would have been seen. Off-screen
  # and loopback only (engine/tests/c_abi_no_suggest_host.mm).
  REARC_CHROMIUM_OUT="$OUT" python3 -I -B "$REPO/engine/tests/run_c_abi.py" no_suggest \
    || die "the release engine asked a search engine's suggest address while the command bar was typed in, or the check could not run (security MS-01, MS-02, MS-06); see the output above"
  # Autofill asks Google's server nothing (security EG-02, 2026-12-13). Chromium's Autofill sends
  # the signature of every form a page shows to content-autofill.googleapis.com, and its votes
  # after a submit; the shell turns that off with one feature, AutofillServerCommunication. The
  # check starts this engine headless twice on a loopback page with two forms and reads the net
  # logs: with the shell's lists there must be no such request, and in the control, the same
  # launch with that feature left on, there must be one (failed at the name lookup), so a check
  # that sees nothing fails too. Its other exits stop the release as well: the page did not
  # load, something reached outside this Mac, or it was not launched. Off-screen and loopback
  # only; it takes no option here, so neither launch can be skipped.
  python3 -I -B "$SHELL_DIR/scripts/check-autofill-server-egress.py" --out-dir "$OUT" \
    || die "the release engine asked Google's Autofill server about a page's forms, or the check could not show that it does not (security EG-02); see the output above"
  # Nothing connects to the search engine before the person searches (security EG-04, 2026-12-14).
  # Chromium's SearchEnginePreconnector opens a connection to the default search engine's origin
  # about 5 s after a profile starts; the shell turns that off with one feature,
  # PreconnectToSearch. The check starts this engine headless twice on a loopback page, 30 s
  # each, and reads the net logs: with the shell's lists there must be no preconnect job to the
  # search engine or to any origin outside this Mac, and no event that names the search engine's
  # host; in the control, the same launch with that feature left on, there must be one (failed
  # at the name lookup), so a check that sees nothing fails too. Its other exits stop the
  # release as well: the page did not load, something reached outside this Mac, or it was not
  # launched. Off-screen and loopback only; it takes no option here, so neither launch can be
  # skipped.
  python3 -I -B "$SHELL_DIR/scripts/check-search-preconnect-egress.py" --out-dir "$OUT" \
    || die "the release engine connected to the search engine before a search, or the check could not show that it does not (security EG-04); see the output above"
  # The component updater names no component Darni refuses (security NA-02 and NA-05,
  # 2026-12-14). A registered component is named to Google in every update check and fetched
  # when one is offered: 2565 and 2606 registered, named and fetched the on-device models
  # manifest, and registered Actor Safety Lists and the WASM TTS Engine. Engine patch tab/124
  # stops the three. The check starts this engine headless with the update server's name mapped
  # to a stand-in on loopback, waits for the updater's own check (a minute after the start) and
  # reads the ids its requests name, chrome://components, and whether the folders an earlier
  # build downloaded are gone. A launch that shows no update check, or one without CRLSet in
  # it, fails too. Off-screen and loopback only; it takes no option here.
  python3 -I -B "$SHELL_DIR/scripts/check-component-update-egress.py" --out-dir "$OUT" \
    || die "the release engine's component updater names, lists or keeps a component Darni refuses (the on-device models manifest, Actor Safety Lists, the WASM TTS Engine), or the check could not show that it does not (security NA-02, NA-05); see the output above"
  # Every feature named on a command line (the shell's, the test runner's, the bridge's) and its
  # parameters, on the same tree. The floor stops a reader that quietly reads fewer names
  # (engine/tests/test_check_feature_names.py keeps it honest).
  python3 -I "$REPO/engine/tests/check_feature_names.py" --src "$ENGINE_SRC" --min-names 60 \
    || die "a feature name the engine is given is not defined in its tree, or the check read too few names"
  # A feature whose default depends on the country (new in Chromium 160). Darni has no variations
  # seed, so there is no country: a feature that is "disabled for" some countries is ON. Security
  # rules on each at a pin (security/RULING-BUMP-160-first-inputs.md): the AI, personal-context,
  # wallet and sync ones are on the off lists. The list is printed for the release's record, and
  # a feature that is on, not off in Darni and not in the reviewed list stops the release.
  python3 -I "$REPO/engine/scripts/list_country_features.py" --src "$ENGINE_SRC" \
    --framework "$OUT/Chromium.app/Contents/Frameworks/Chromium Framework.framework/Chromium Framework" \
    --fail-on-new "$REPO/docs/engine/NA-01/country-features.tsv" \
    || die "the engine has a feature that is on by its country default and that security has not ruled on (engine/scripts/list_country_features.py)"
  # Safe Browsing needs a real Google API key in the engine (RELEASE.md, "Safe Browsing key").
  key_gate=()
  [[ $ALLOW_NO_SAFE_BROWSING == 0 ]] || key_gate+=(--allow-no-safe-browsing)
  python3 "$REPO/engine/scripts/google-api-keys.py" check "$OUT" ${key_gate[@]+"${key_gate[@]}"} \
    || die "the release engine has no real Google API key, so Safe Browsing cannot work; rebuild it with the key (RELEASE.md) or pass --allow-no-safe-browsing"
  # The engine must run with the feature set existing profiles were written under: Chromium's
  # field-trial testing config, as builds 500 to 564 and 608 had (RELEASE.md, "Engine build").
  grep -q 'BUILDFLAG_INTERNAL_FIELDTRIAL_TESTING_ENABLED() (1)' "$OUT/gen/components/variations/service/buildflags.h" 2>/dev/null \
    || die "the release engine was built without Chromium's field-trial testing config, which changes storage formats under existing profiles; rebuild it (scripts/build-engine-release.sh)"
  # The header is what the build asked for; the framework is what ships (RC-0.1.0-602 T-11).
  python3 -I "$SHELL_DIR/scripts/release/check-fieldtrial-binary.py" \
    "$OUT/Chromium.app/Contents/Frameworks/Chromium Framework.framework/Chromium Framework" \
    "$ENGINE_SRC/testing/variations/fieldtrial_testing_config.json" \
    || die "the release engine binary lacks Chromium's field-trial testing config, which changes storage formats under existing profiles; rebuild it (scripts/build-engine-release.sh)"
  pinned="$(awk '!/^[[:space:]]*(#|$)/ {v=$0} END {print v}' "$REPO/engine/CHROMIUM_PIN")"
  built="$(plutil -extract CFBundleShortVersionString raw "$OUT/Chromium.app/Contents/Info.plist")"
  [[ "$built" == "$pinned" ]] || die "engine output $built does not match CHROMIUM_PIN $pinned; rebuild the release engine"
fi

# shellcheck source=release/signing-env.sh
source "$SHELL_DIR/scripts/release/signing-env.sh"
load_signing_env "$SHELL_DIR"
[[ -n "$(release_identity)" ]] || die "no signing identity (REARC_RELEASE_IDENTITY or REARC_SIGN_IDENTITY)"

if [[ $DMG == 1 ]]; then
  # The record of shipped keychain access groups at HEAD is well formed and append-only in
  # git: no line of an earlier version is gone, changed or moved (security review PK-01).
  KEYCHAIN_RECORD_PATH=shell/scripts/release/shipped-keychain-groups.txt
  KEYCHAIN_RECORD="$(mktemp "${TMPDIR:-/tmp}/rearc-keychain-record.XXXXXX")"
  git -C "$REPO" show "HEAD:$KEYCHAIN_RECORD_PATH" >"$KEYCHAIN_RECORD" \
    || { rm -f "$KEYCHAIN_RECORD"; die "HEAD has no $KEYCHAIN_RECORD_PATH"; }
  python3 -I "$SHELL_DIR/scripts/release/check-keychain-groups.py" record "$KEYCHAIN_RECORD" \
    --repo "$REPO" --path "$KEYCHAIN_RECORD_PATH" \
    || { rm -f "$KEYCHAIN_RECORD"; die "the record of shipped keychain access groups was edited; it is append-only"; }
  rm -f "$KEYCHAIN_RECORD"
  # The previous release is the one people have, checked before anything is built and before
  # this run adds its own item to the feed.
  if [[ $ALLOW_NO_UPGRADE_CHECK == 0 ]]; then
    [[ -n $PREVIOUS_APP && -d $PREVIOUS_APP ]] \
      || die "a DMG needs --previous-app PATH (the app of the release now on the feed, ReArc.app or Darni.app) for the upgrade check, or --allow-no-upgrade-check for a build that is not distributed"
    previous_check=(python3 -I "$SHELL_DIR/scripts/release/check-previous-release.py" "$PREVIOUS_APP")
    [[ -z ${REARC_TEAM_ID:-} ]] || previous_check+=(--team "$REARC_TEAM_ID")
    if [[ -n $APPCAST && -f $APPCAST/appcast.xml ]]; then
      previous_check+=(--feed "$APPCAST/appcast.xml")
    elif [[ -n $APPCAST ]]; then
      echo "==> NOTE: $APPCAST has no appcast.xml yet, so --previous-app is not compared with a feed" >&2
    fi
    "${previous_check[@]}" || die "--previous-app is not the release people have"
  fi
fi

# 1. Source: the committed shell/ at HEAD, so uncommitted work never ships. The stage keeps
#    unchanged files' timestamps (rsync --checksum), so the release build stays incremental.
REVISION="$(git -C "$REPO" rev-parse HEAD)"
# The version (RELEASE.md, "Versioning"): YYYY.MMDD.<build>. A distributable build is dated by
# its entry in the committed RELEASES.md, which it needs (RELEASE.md, "Release notes"); any
# other build by its commit, in Dubai time.
if [[ $DMG == 1 ]]; then
  stamp="$(python3 -I "$LIVE_SHELL/scripts/release/version.py" release --repo "$REPO" --revision "$REVISION")" \
    || die "RELEASES.md at HEAD needs the heading for this build (above); commit the release notes first"
else
  stamp="$(python3 -I "$LIVE_SHELL/scripts/release/version.py" commit --repo "$REPO" --revision "$REVISION")" \
    || die "no version for $REVISION"
fi
read -r DISPLAY_VERSION BUILD_NUMBER <<<"$stamp"
DMG_NAME="$(python3 -I "$LIVE_SHELL/scripts/release/version.py" dmg-name "$DISPLAY_VERSION" "$BUILD_NUMBER")"
SUFFIX=""
if [[ $FROM_HEAD == 1 ]]; then
  STAGE="${REARC_RELEASE_STAGE:-$SHELL_DIR/dist/.release-src}"
  EXPORT="$(mktemp -d "${TMPDIR:-/tmp}/rearc-release-export.XXXXXX")"
  git -C "$REPO" archive HEAD shell | tar -x -C "$EXPORT"
  mkdir -p "$STAGE/shell"
  rsync -rlp --checksum --delete --exclude /.build-chromium/ "$EXPORT/shell/" "$STAGE/shell/"
  rm -rf "$EXPORT"
  ln -sfn "$REPO/engine" "$STAGE/engine"
  SHELL_DIR="$STAGE/shell"
  echo "==> shell source: HEAD ${REVISION:0:10} (staged in $STAGE)"
else
  [[ -z "$(git -C "$REPO" status --porcelain -- shell)" ]] || SUFFIX="-dirty"
  echo "==> shell source: working tree at ${REVISION:0:10}${SUFFIX}"
fi

# 2. Release shell build + bundle. iCloud entitlements are added by sign-release.sh, which
#    signs every code object again; the bundle step only signs the executable and, ad hoc,
#    the helpers it renames (rebrand-bundle.py).
# The build and the checks are a heavy job, one at a time on this Mac (scripts/heavy-job.sh):
# the lock is held from here to the end of step 5c, and freed if the run stops before that.
source "$LIVE_SHELL/scripts/heavy-job.sh"
# Every start of the copy names a mode or a data folder, and the person's own data folder is
# looked at before and after each group of starts (security QD-01).
source "$LIVE_SHELL/scripts/release/qa-start-guard.sh"
OWNER_WATCH_DIR=""
owner_watch() { python3 -I "$LIVE_SHELL/scripts/release/owner-data-watch.py" "$@"; }
# owner_watch_begin WHAT: the first look, before anything of the copy runs.
owner_watch_begin() {
  local status
  OWNER_WATCH_DIR="$(mktemp -d "${TMPDIR:-/tmp}/rearc-owner-watch.XXXXXX")"
  set +e
  owner_watch snapshot --out "$OWNER_WATCH_DIR/before.json" 2>&1 | sed "s/^/[$1] /" | tee -a "$DIST/owner-data-watch.log"
  status=${PIPESTATUS[0]}
  set -e
  [[ $status == 0 ]] || die "the person's data folder could not be looked at before the $1 (log $DIST/owner-data-watch.log)"
}
# owner_watch_end WHAT: the last look, once no process of the copy is left; its status is the
# watch's. Any change but the two files a running Darni of the person's saves by itself fails.
owner_watch_end() {
  local status
  set +e
  owner_watch compare --before "$OWNER_WATCH_DIR/before.json" --gone "${RUN_APP:-$APP}" 2>&1 | sed "s/^/[$1] /" | tee -a "$DIST/owner-data-watch.log"
  status=${PIPESTATUS[0]}
  set -e
  rm -rf "$OWNER_WATCH_DIR"
  return "$status"
}
owner_watch_failed() { die "the person's data folder changed during the $1, or the copy did not quit (log $DIST/owner-data-watch.log)"; }
# This Mac's windows are looked at before the first start of a copy and after each group of
# starts (security PT-01). The bundle that ships and the copies of the upgrade checks have the
# bundle identifier of the person's own Darni, so a privacy prompt or a Little Snitch alert one
# of them raises asks about their app. A verify copy's prompt asks about com.rearc.browser.verify
# and decides nothing of theirs, but it is on their screen all the same, and no run answers one.
# The checks before this one did not see the window of macOS's Local Network prompt. A new prompt
# window stops the run and is named; nothing here answers, closes or pictures a window
# (scripts/release/prompt-window-watch.py).
prompt_watch() { python3 -I "$LIVE_SHELL/scripts/release/prompt-window-watch.py" "$@"; }
# prompt_watch_begin WHAT: the first look, once, before anything of the copy runs. Every script
# this run starts finds it in DARNI_PROMPT_WATCH; qa_start_guard starts no copy without it.
prompt_watch_begin() {
  [[ -z $PROMPT_WATCH_LOOK ]] || return 0
  local look status
  # Under scripts/release/screen-run-guard.sh the look goes where the guard reads it
  # (SCREEN_RUN_PROMPT_LOOK): while the file is there the guard compares the windows with it
  # every few seconds and stops the whole run at once on a new prompt window, so no copy stays
  # on top of a prompt until this script's next look.
  if [[ -n ${SCREEN_RUN_PROMPT_LOOK:-} ]]; then
    look="$SCREEN_RUN_PROMPT_LOOK"
  else
    look="$(mktemp "${TMPDIR:-/tmp}/rearc-prompt-watch.XXXXXX")"
  fi
  set +e
  prompt_watch snapshot --out "$look" 2>&1 | sed "s/^/[$1] /" | tee -a "$DIST/prompt-window-watch.log"
  status=${PIPESTATUS[0]}
  set -e
  if [[ $status != 0 ]]; then
    rm -f "$look"
    die "this Mac's windows could not be looked at before the $1 (status $status, log $DIST/prompt-window-watch.log); nothing was started"
  fi
  PROMPT_WATCH_LOOK="$look"
  export DARNI_PROMPT_WATCH="$look"
}
# prompt_watch_check WHAT: a later look, after a group of starts; its status is the watch's (77:
# a new prompt window). The windows of this run's own bundles, the one that ships and its verify
# copy, are no prompt (--own-app); a prompt owner's are.
prompt_watch_check() {
  local status own
  set +e
  own=(--own-app "$APP")
  [[ -z $VERIFY_APP ]] || own+=(--own-app "$VERIFY_APP")
  prompt_watch compare --before "$PROMPT_WATCH_LOOK" --keep "${own[@]}" 2>&1 | sed "s/^/[$1] /" | tee -a "$DIST/prompt-window-watch.log"
  status=${PIPESTATUS[0]}
  set -e
  return "$status"
}
prompt_watch_failed() { die "a prompt window appeared during the $1, or the windows could not be looked at (named above, log $DIST/prompt-window-watch.log); answer none of them: tell the owner (security PT-01, QD-05)"; }
# die_after_look WHAT MESSAGE: a check that started the copy failed. The windows are looked at
# first, so a prompt that caused it is named.
die_after_look() { prompt_watch_check "$1" || prompt_watch_failed "$1"; die "$2"; }
# The last look is done: the first is removed, and nothing after this starts the copy.
prompt_watch_end() {
  [[ -n $PROMPT_WATCH_LOOK ]] || return 0
  rm -f "$PROMPT_WATCH_LOOK"
  PROMPT_WATCH_LOOK=""
  unset DARNI_PROMPT_WATCH
}
# A run that will start the copy must be able to look at the windows: said now, before the build,
# and not after it. The look that counts is taken just before the first start.
if [[ $VERIFY == 1 || $QA == 1 || $DMG == 1 ]]; then
  prompt_watch list || die "this Mac's windows cannot be looked at (scripts/release/prompt-window-watch.py, security PT-01); nothing was built"
fi
VERIFY_BUNDLE="$LIVE_SHELL/scripts/release/verify-bundle.sh"
# After every run of a verify copy, however the run ends: unregister it from LaunchServices
# and remove the com.rearc.browser.verify defaults domain and folders (conditions 6 and 8).
# The copy this run made for its own checks goes too; a --qa bundle stays.
verify_cleanup() {
  [[ -n $VERIFY_APP ]] || return 0
  "$VERIFY_BUNDLE" cleanup "$VERIFY_APP" || true
  [[ $VERIFY_APP_IS_COPY == 0 ]] || rm -rf "$(dirname "$VERIFY_APP")"
  VERIFY_APP=""
}
# The run's own status goes into the heavy-job record (its .done file and history, which
# `heavy-job.sh --await` reads): taken before the cleanup, whose own status is always 0
# (security R1, MERGE-main..d8f55741b).
trap 'rc=$?; verify_cleanup; heavy_job_end "$rc"' EXIT
heavy_job_begin release
START=$SECONDS
REARC_ENGINE_BRIDGE="${REARC_ENGINE_BRIDGE:-$ENGINE_SRC/chrome/browser/rearc_bridge}" \
  REARC_ICLOUD_CONTAINER="" "$SHELL_DIR/scripts/bundle-chromium.sh" --release --engine-out "$OUT" --dist "$DIST"
APP="$DIST/Darni.app"
PLIST="$APP/Contents/Info.plist"

# 2b. The rename gate, for every build: the names people see are Darni, every identifier an
#     existing install depends on is unchanged, and the engine still reads its Safe Storage key
#     from the "ReArc Safe Storage" Keychain item (scripts/release/check-rename.sh). A build
#     that fails here would sign every existing user out, or stop their updates.
rename_gate=("$SHELL_DIR/scripts/release/check-rename.sh" "$APP" --engine-out "$OUT")
[[ $QA == 0 ]] || rename_gate+=(--qa)
"${rename_gate[@]}" 2>&1 | tee "$DIST/check-rename.log" \
  || die "the rename gate failed (log $DIST/check-rename.log)"

# 2c. No test-only code: the test bundles' pasteboard guard (shell/Sources/PasteboardTestGuard)
#     replaces the general pasteboard and fails or exits on a touch. It must never be in a bundle
#     (security MERGE-c2519635d..fb43ed80b, Should 2).
python3 -I -B "$SHELL_DIR/scripts/release/check-no-test-guard.py" "$APP" \
  || die "the bundle holds the test-only PasteboardTestGuard; it is linked into the test targets only (Package.swift)"

# 3. Version stamp (RELEASE.md, "Versioning"). The engine framework keeps its own version.
# Checked before the build: builds from this one on must not count as required.
[[ -z $REQUIRED_BELOW ]] || (( REQUIRED_BELOW <= BUILD_NUMBER )) \
  || die "--required-below $REQUIRED_BELOW is above this build ($BUILD_NUMBER)"
ENGINE_VERSION="$(plutil -extract CFBundleShortVersionString raw "$OUT/Chromium.app/Contents/Info.plist")"
OVERLAY="$ENGINE_OVERLAY"
plutil -replace CFBundleShortVersionString -string "$DISPLAY_VERSION" "$PLIST"
plutil -replace CFBundleVersion -string "$BUILD_NUMBER" "$PLIST"
plutil -replace ReArcEngineVersion -string "$ENGINE_VERSION" "$PLIST"
plutil -replace ReArcSourceRevision -string "$REVISION$SUFFIX" "$PLIST"
plutil -replace ReArcEngineRevision -string "$OVERLAY" "$PLIST"
# Verification mode for the gates below only; step 5c removes it before anything ships.
plutil -remove ReArcReleaseVerification "$PLIST" 2>/dev/null || true
VERIFICATION_BUNDLE=0
if [[ $VERIFY == 1 || $DMG == 1 || $QA == 1 ]]; then
  plutil -insert ReArcReleaseVerification -bool true "$PLIST"
  VERIFICATION_BUNDLE=1
fi
# The gates this build skipped, inside the signed bundle, so a DMG made with an override can
# be told from a gated one (N-04). Absent when nothing was skipped.
plutil -remove ReArcReleaseGateOverrides "$PLIST" 2>/dev/null || true
if [[ ${#OVERRIDES[@]} -gt 0 ]]; then
  plutil -insert ReArcReleaseGateOverrides -array "$PLIST"
  for override in "${OVERRIDES[@]}"; do plutil -insert ReArcReleaseGateOverrides -string "$override" -append "$PLIST"; done
  echo "==> WARNING: gate overrides recorded in Info.plist ReArcReleaseGateOverrides: ${OVERRIDES[*]}" >&2
fi
echo "==> version $DISPLAY_VERSION (build $BUILD_NUMBER), engine Chromium $ENGINE_VERSION overlay ${OVERLAY:0:10}"
# 3b. A --qa bundle is a verify copy itself: com.rearc.browser.verify, signed below without
#     the profile and the entitlements tied to the App ID. --real-id-for keeps the product's
#     identifier for a step on the exceptions list.
if [[ $QA == 1 && -z $REAL_ID_FOR ]]; then
  "$VERIFY_BUNDLE" stamp "$APP"
  VERIFY_APP="$APP"
elif [[ $QA == 1 ]]; then
  echo "==> WARNING: --real-id-for $REAL_ID_FOR: this --qa bundle keeps com.rearc.browser; it shares the person's defaults domain and reads the real Safe Storage item. Only for that step." >&2
fi

# 4. Sign (inside-out, hardened runtime, timestamps), then keep the symbols.
"$SHELL_DIR/scripts/sign-release.sh" "$APP" 2>&1 | tee "$DIST/sign-release.log"
# Only the dSYMs of code that ships (the out dir also has host build tools'), plus the shell's.
mkdir -p "$DIST/symbols"
FW_DIR="$APP/Contents/Frameworks/Chromium Framework.framework/Versions/$ENGINE_VERSION"
for shipped in "$FW_DIR/Chromium Framework" "$FW_DIR/Libraries/"*.dylib "$FW_DIR/Helpers/"*; do
  dsym="$OUT/$(basename "$shipped" .app).dSYM"
  [[ -e $dsym ]] && cp -cR "$dsym" "$DIST/symbols/"
done
SHELL_DSYM="$(swift build --package-path "$SHELL_DIR" --scratch-path "${REARC_SHELL_SCRATCH:-$SHELL_DIR/.build-chromium}" -c release --show-bin-path)/rearc.dSYM"
[[ -e $SHELL_DSYM ]] && cp -cR "$SHELL_DSYM" "$DIST/symbols/ReArc.dSYM"
echo "==> $(find "$DIST/symbols" -maxdepth 1 -name '*.dSYM' | wc -l | tr -d ' ') dSYMs in $DIST/symbols"
echo "==> bundle ready in $((SECONDS - START))s: $APP ($(du -sh "$APP" | cut -f1))"

# launch_probe LOG LABEL WHAT [ready-only]: macOS refuses a signature its profile does not allow
# (968's QA bundle, signed for Development under the Developer ID profile, never launched).
# Exec the bundle once on a throwaway data dir; a refusal kills it before main. With
# ready-only the probe passes once the engine is ready, whatever its shutdown did: the launch
# check of step 5 judges the shutdown, with its retry.
launch_probe() {
  local log="$1" label="$2" what="$3" ready_only="${4:-}" probe_dir probe_status=0 probe_result start
  probe_dir="$(mktemp -d "${TMPDIR:-/tmp}/rearc-qa-probe.XXXXXX")"
  # check-launch.sh's probe mode: no window, it quits by itself once the engine is ready.
  # Output to a file, never a pipe (security AG-02).
  start=(env REARC_RELEASE_VERIFICATION=1 timeout 60 "$APP/Contents/MacOS/ReArc" --rearc-launch-probe="$probe_dir/result"
         --user-data-dir="$probe_dir/profile")
  RUN_APP="$APP"
  prompt_watch_begin "$label"
  qa_start_guard "${start[@]}" || die "$what: the launch probe was not started"
  owner_watch_begin "$label"
  "${start[@]}" >"$log" 2>&1 || probe_status=$?
  probe_result="$(cat "$probe_dir/result" 2>/dev/null || true)"
  # The engine's after-exit processes (its crash handler, the code-sign clone cleanup) can still
  # write in the profile for a moment after the app returns; an early rm -rf then failed with
  # "Directory not empty" and stopped the script (build 1675, 2026-12-01). Wait up to 10 s for
  # every process naming the probe folder to end, then remove it, retrying a few times.
  for _ in $(seq 1 100); do pgrep -f "$probe_dir" >/dev/null || break; sleep 0.1; done
  for _ in 1 2 3 4 5; do rm -rf "$probe_dir" 2>/dev/null && break; sleep 1; done
  [[ ! -e $probe_dir ]] || echo "==> NOTE: could not remove the probe folder $probe_dir" >&2
  owner_watch_end "$label" || owner_watch_failed "$label"
  prompt_watch_check "$label" || prompt_watch_failed "$label"
  if [[ -n $ready_only && $probe_status != 0 && $probe_result == *"ready=1"* ]]; then
    echo "==> NOTE: the launch probe reached ready and then ended with status $probe_status (log $log); the launch check judges the shutdown" >&2
    probe_status=0
  fi
  [[ $probe_status == 0 && $probe_result == *"ready=1"* ]] \
    || die "$what does not start (status $probe_status, result '${probe_result}', log $log); check REARC_ICLOUD_ENVIRONMENT against the profile"
  echo "==> $what starts (launch probe passed)"
}
# A --qa bundle without the verification below still has to start.
if [[ $QA == 1 && $VERIFY == 0 ]]; then
  if [[ $PROBE == 1 ]]; then
    launch_probe "$DIST/qa-launch-probe.log" "qa launch probe" "the --qa bundle"
  else
    echo "==> NOTE: --no-probe: the --qa bundle was NOT started; run scripts/check-launch.sh on it" >&2
  fi
fi
# The signature that ships, the product's identifier under its profile, is started once
# too: every other launch below is the verify copy's, which has no profile to be refused.
# The exception "shipped": real Keychain, the person's defaults domain, a throwaway profile.
# It starts Darni, so --screen-check is asked first, as before the launch check and the self-test.
if [[ $QA == 0 && $VERIFY == 1 ]]; then
  screen_check "launch probe"
  # The one start here of a copy with the product's identifier: said to the start guard.
  DARNI_REAL_ID_FOR=shipped
  launch_probe "$DIST/launch-probe.log" "launch probe" "the bundle signed as it ships (com.rearc.browser, with its profile)" ready-only
  unset DARNI_REAL_ID_FOR
fi

# 4b. The verify copy for the checks of steps 5 and 5b: a clone of the signed bundle with the
#     identifier com.rearc.browser.verify, signed again without the profile. The bundle that
#     ships is not touched by it.
if [[ $QA == 0 ]] && [[ $VERIFY == 1 || ( $DMG == 1 && $ALLOW_NO_SAFE_BROWSING == 0 ) ]]; then
  VERIFY_APP="$("$VERIFY_BUNDLE" copy "$APP" "$DIST/verify")"
  VERIFY_APP_IS_COPY=1
  "$SHELL_DIR/scripts/sign-release.sh" "$VERIFY_APP" 2>&1 | tee "$DIST/sign-release-verify.log"
  echo "==> verify copy: $VERIFY_APP ($("$VERIFY_BUNDLE" id); removed when the checks end)"
fi
# The bundle the launch check and the self-test run on: the verify copy, or a --qa bundle
# that keeps the product's identifier for a step on the exceptions list.
CHECK_APP="${VERIFY_APP:-$APP}"

# 5. Verification: LaunchServices launch to ready, then the self-test, both on the verify
#    copy. The shell puts a verify copy on Chromium's mock keychain, so the person's Safe
#    Storage item is never read; the real Keychain path is covered by the launch probe above,
#    the upgrade checks and the keychain gate (5e), and by the update check on a fresh account.
if [[ $VERIFY == 1 ]]; then
  # The first launch of a freshly signed copy can outlast the teardown watchdog while the
  # system assesses the new code; one retry tells that apart from a real failure. Only that
  # failure (status 2: both probes ready, then the watchdog) is retried, and the crash-report
  # baseline is taken once, so a crash in the first attempt still fails (RC-0.1.0-564 S-10).
  CRASH_BASELINE="$DIST/crash-baseline.txt"
  rm -f "$CRASH_BASELINE"
  launch_check() {
    set +e
    "$SHELL_DIR/scripts/check-launch.sh" --crash-baseline "$CRASH_BASELINE" "$CHECK_APP" 2>&1 | tee -a "$DIST/check-launch.log"
    local status=${PIPESTATUS[0]}
    set -e
    return "$status"
  }
  : >"$DIST/check-launch.log"
  screen_check "launch check"
  RUN_APP="$CHECK_APP"
  prompt_watch_begin "launch check"
  owner_watch_begin "launch check"
  launch_status=0
  launch_check || launch_status=$?
  if [[ $launch_status == 2 ]]; then
    echo "==> launch check: teardown watchdog only; RETRYING once" | tee -a "$DIST/check-launch.log"
    LAUNCH_RETRIED=1
    screen_check "launch check retry"
    launch_status=0
    launch_check || launch_status=$?
  fi
  owner_status=0
  owner_watch_end "launch check" || owner_status=$?
  # The windows, once the probes have gone and before the launch check's own result: a prompt
  # is the likelier cause of a probe that failed, and the owner must hear of it.
  prompt_watch_check "launch check" || prompt_watch_failed "launch check"
  [[ $launch_status == 0 ]] || die "launch check failed (log $DIST/check-launch.log)"
  [[ $owner_status == 0 ]] || owner_watch_failed "launch check"
  LOG="$DIST/selftest-release.log"
  # One throwaway folder for the run: the self-test's data folder and step 15b's fixture host.
  RUN_DIR="$(mktemp -d "${TMPDIR:-/tmp}/rearc-release-selftest.XXXXXX")"
  PROFILE="$RUN_DIR/profile"
  mkdir "$PROFILE" "$RUN_DIR/fixture"
  if [[ -n $VERIFY_APP ]]; then
    echo "==> self-test on the verify copy, mock keychain (log: $LOG, watchdog ${SELFTEST_TIMEOUT}s)"
  else
    echo "==> self-test, real Keychain: --real-id-for $REAL_ID_FOR (log: $LOG, watchdog ${SELFTEST_TIMEOUT}s)"
  fi
  t0=$SECONDS
  # Step 15b's fixture host, built and signed here and not by Darni (whose files are quarantined,
  # so Gatekeeper would ask a person). The self-test gets only its folder; it reads the cdhash
  # from the file itself (security MERGE-openai-native-host.md).
  # Its output is captured, not read through a process substitution (`< <(…)`): that child ends
  # by itself some time after its line is read, and its end can interrupt one of this script's
  # next writes to a pipe ("echo: write error: Interrupted system call", status 1 under set -e,
  # seen once on 2026-12-14 on the echo below). With `$(…)` the shell has waited for the child
  # before it goes on, and the child's own status counts as well.
  fixture="$("$LIVE_SHELL/scripts/release/selftest-openai-host.sh" "$RUN_DIR/fixture")" \
    || die "the self-test's OpenAI host fixture did not build (scripts/release/selftest-openai-host.sh)"
  IFS=$'\t' read -r FIXTURE_HOME FIXTURE_CDHASH <<<"$fixture"
  [[ -n $FIXTURE_HOME && -n $FIXTURE_CDHASH ]] \
    || die "the self-test's OpenAI host fixture printed no home folder and cdhash (scripts/release/selftest-openai-host.sh)"
  echo "==> self-test fixture host: cdhash $FIXTURE_CDHASH"
  screen_check "self-test"
  # --private-return-loop N: the step N times, said to the self-test by its own flag; no flag for one time.
  loop_times=""
  if (( PRIVATE_RETURN_LOOP > 1 )); then
    loop_times=$PRIVATE_RETURN_LOOP
    echo "==> self-test: the private-window Return step $loop_times times"
  fi
  start=(env REARC_SELFTEST_OPENAI_HOST_HOME="$FIXTURE_HOME" REARC_RELEASE_VERIFICATION=1 MallocNanoZone=0
         "$CHECK_APP/Contents/MacOS/ReArc" ${loop_times:+"--rearc-selftest-private-return-loop=$loop_times"}
         --rearc-selftest --user-data-dir="$PROFILE" --rearc-selftest-clear-of-notifications)
  RUN_APP="$CHECK_APP"
  qa_start_guard "${start[@]}" || die "the self-test was not started"
  owner_watch_begin "self-test"
  t0=$SECONDS
  "${start[@]}" >"$LOG" 2>&1 &
  pid=$!
  while kill -0 "$pid" 2>/dev/null && (( SECONDS - t0 < SELFTEST_TIMEOUT )); do sleep 1; done
  if kill -0 "$pid" 2>/dev/null; then
    # On a copy with the product's identifier a stall is most likely a Keychain authorization
    # prompt for "ReArc Safe Storage"; a verify copy never asks for it.
    sample "$pid" 5 -file "$DIST/selftest-stall-sample.txt" >/dev/null 2>&1 || true
    kill "$pid" 2>/dev/null || true
    wait "$pid" 2>/dev/null || true
    die_after_look "self-test" "self-test still running after ${SELFTEST_TIMEOUT}s (no new prompt window was found); sample in $DIST/selftest-stall-sample.txt"
  fi
  set +e; wait "$pid"; status=$?; set -e
  echo "exit status: $status (${SECONDS}s total, $((SECONDS - t0))s self-test)" >>"$LOG"
  # The look that decides: after the self-test and every process of the copy have gone. Taken
  # whatever the self-test's own result, which is judged first below.
  owner_status=0
  owner_watch_end "self-test" || owner_status=$?
  prompt_status=0
  prompt_watch_check "self-test" || prompt_status=$?
  rm -rf "$RUN_DIR/fixture"
  # Which copy ran, on which keychain, with or without an updater, and what it skipped: the
  # log's first lines.
  grep -E "^\[selftest[^]]*\] (bundle|keychain|updater|TCC steps skipped):" "$LOG" | head -n 4 || true
  grep -E "^\[selftest|SELFTEST|ABI-GAP" "$LOG" | tail -n 20 || true
  # A prompt window is judged before the self-test's own result: it explains a step that was
  # refused or stalled, and it is the owner's to answer.
  [[ $prompt_status == 0 ]] || prompt_watch_failed "self-test"
  # --private-return-loop: the count the self-test printed, said whatever the run's result. A run
  # that printed none did not reach the step, and a run that passed without the whole count did
  # not run the loop it was asked for (a bundle that does not know the flag).
  if (( PRIVATE_RETURN_LOOP > 1 )); then
    loop_line="$(grep -Eo "private Return loop: [0-9]+/[0-9]+ passed" "$LOG" | tail -n 1 || true)"
    echo "==> ${loop_line:-private Return loop: 0/$PRIVATE_RETURN_LOOP passed (the step was not reached)}"
    [[ $status != 0 || $loop_line == "private Return loop: $PRIVATE_RETURN_LOOP/$PRIVATE_RETURN_LOOP passed" ]] \
      || die "the self-test passed without the private Return loop's count of $PRIVATE_RETURN_LOOP/$PRIVATE_RETURN_LOOP (log $LOG)"
  fi
  # 75: the self-test refused to start on a locked screen (SelfTestScreenGate); nothing ran.
  [[ $status != 75 ]] || die "self-test not run: the screen is locked; unlock it and run release.sh again (log $LOG)"
  [[ $status == 0 ]] || die "self-test failed with status $status (log $LOG)"
  echo "==> self-test passed in $((SECONDS - t0))s"
  [[ $owner_status == 0 ]] || owner_watch_failed "self-test"
fi

# 5b. Safe Browsing must actually download its lists (security RC-0.1.0-544 F-02): a key that
#     is present but refused, or a list protocol Google does not serve, ships silent otherwise.
#     Runs for every DMG, --no-verify included; only --allow-no-safe-browsing skips it. It checks
#     that the phishing and malware lists are stored, not that a warning page shows (T-11).
if [[ $DMG == 1 ]]; then
  if [[ $ALLOW_NO_SAFE_BROWSING == 1 ]]; then
    echo "==> WARNING: --allow-no-safe-browsing: Safe Browsing list downloads were NOT checked" >&2
  else
    # On the verify copy: the lists need the engine's API key, not the Keychain.
    prompt_watch_begin "Safe Browsing lists check"
    "$SHELL_DIR/scripts/release/check-safe-browsing-lists.sh" "$VERIFY_APP" 2>&1 | tee "$DIST/check-safe-browsing-lists.log" \
      || die_after_look "Safe Browsing lists check" "Safe Browsing stored no phishing and malware lists (log $DIST/check-safe-browsing-lists.log); pass --allow-no-safe-browsing only for a build that is not distributed"
    prompt_watch_check "Safe Browsing lists check" || prompt_watch_failed "Safe Browsing lists check"
  fi
fi

# The verify copy has done its work: unregister it, remove its defaults domain and delete it.
[[ $QA == 1 ]] || verify_cleanup

# 5c. Upgrade check: a profile made by the previous release must open in this build. Build 602
#     passed everything above and aborted at launch on every existing profile. On the bundle
#     with the product's identifier (the exception "upgrade"): the previous release's cookies
#     are under the real Safe Storage key, and a verify copy could not read them.
if [[ $DMG == 1 ]]; then
  if [[ $ALLOW_NO_UPGRADE_CHECK == 1 ]]; then
    echo "==> WARNING: --allow-no-upgrade-check: opening a previous release's profile was NOT checked" >&2
  else
    [[ -n $PREVIOUS_APP && -d $PREVIOUS_APP ]] \
      || die "a DMG needs --previous-app PATH (the app of the release now on the feed, ReArc.app or Darni.app) for the upgrade check, or --allow-no-upgrade-check for a build that is not distributed"
    # REARC_UPGRADE_PROFILES: extra saved data directories of older builds, colon-separated.
    IFS=: read -r -a upgrade_profiles <<<"${REARC_UPGRADE_PROFILES:-}"
    prompt_watch_begin "upgrade check"
    # Under scripts/release/screen-run-guard.sh the upgrade checks write the path of each copy of
    # the previous release they make to the guard's file (upgrade-bundles.sh,
    # REARC_UPGRADE_COPY_LIST). The guard's looks while the checks run excuse exactly those
    # copies' own windows from the title rule, and no other program in the temporary folder.
    # The checks make their copies in the folder the guard made for this attempt
    # (SCREEN_RUN_UPGRADE_TMP, as their TMPDIR): the guard takes a named copy only inside it.
    upgrade_check=(env)
    [[ -z ${SCREEN_RUN_PROMPT_OWN_APPS:-} ]] || upgrade_check+=(REARC_UPGRADE_COPY_LIST="$SCREEN_RUN_PROMPT_OWN_APPS")
    [[ -z ${SCREEN_RUN_UPGRADE_TMP:-} ]] || upgrade_check+=(TMPDIR="$SCREEN_RUN_UPGRADE_TMP")
    "${upgrade_check[@]}" "$SHELL_DIR/scripts/release/check-upgrade.sh" "$APP" "$PREVIOUS_APP" ${upgrade_profiles[@]+"${upgrade_profiles[@]}"} 2>&1 \
      | tee "$DIST/check-upgrade.log" || die_after_look "upgrade check" "the upgrade check failed (log $DIST/check-upgrade.log)"
    # Opening is not enough: 605 opened every older profile and read its site data as empty.
    "${upgrade_check[@]}" "$SHELL_DIR/scripts/release/check-upgrade-data.py" "$PREVIOUS_APP" "$APP" 2>&1 \
      | tee "$DIST/check-upgrade-data.log" || die_after_look "upgrade check" "stored site data did not survive the upgrade (log $DIST/check-upgrade-data.log)"
    # REARC_UPGRADE_DATA_PROFILES: data directories saved with check-upgrade-data.py --keep
    # (for example a chain that ran 605), colon-separated; this build must read back what each
    # chain stored last.
    IFS=: read -r -a data_profiles <<<"${REARC_UPGRADE_DATA_PROFILES:-}"
    n=0
    for profile in ${data_profiles[@]+"${data_profiles[@]}"}; do
      n=$((n + 1))
      "${upgrade_check[@]}" "$SHELL_DIR/scripts/release/check-upgrade-data.py" --profile "$profile" "$APP" 2>&1 \
        | tee "$DIST/check-upgrade-data-$n.log" || die_after_look "upgrade check" "stored site data in $profile did not survive the upgrade (log $DIST/check-upgrade-data-$n.log)"
    done
    prompt_watch_check "upgrade check" || prompt_watch_failed "upgrade check"
  fi
fi
# The last start of the copy is behind: no look is owed any more.
prompt_watch_end
heavy_job_end

# 5d. The shipped bundle: without the verification key, signed again (Info.plist is sealed by
#     the signature). Its code is the code the gates ran; it takes no REARC_DATA_DIR,
#     --user-data-dir, self-test or launch probe (RC-0.1.0-602 T-04, F-03).
if [[ $QA == 1 ]]; then
  echo "==> --qa: the bundle keeps its verification mode; it takes REARC_DATA_DIR and must never be distributed" >&2
  if [[ -n $VERIFY_APP ]]; then
    "$VERIFY_BUNDLE" check "$APP" || die "the --qa bundle is not a sound verify copy"
    verify_cleanup
    echo "==> --qa: a verify copy ($("$VERIFY_BUNDLE" id)). After each run of it: scripts/release/verify-bundle.sh cleanup \"$APP\"" >&2
  fi
elif [[ $VERIFICATION_BUNDLE == 1 ]]; then
  plutil -remove ReArcReleaseVerification "$PLIST"
  echo "==> removing verification mode and signing the shipped bundle again"
  "$SHELL_DIR/scripts/sign-release.sh" "$APP" 2>&1 | tee "$DIST/sign-release-shipped.log"
fi
if [[ $QA == 0 ]] && plutil -extract ReArcReleaseVerification raw "$PLIST" >/dev/null 2>&1; then
  die "the bundle still has ReArcReleaseVerification; it must never ship"
fi

# 5e. The keychain access groups of the bundle as it ships (security review PK-01). The gates
#     above ran on the verification bundle, which is signed without any group on purpose (a
#     test copy must never reach a real passkey), so this is the first look at what people
#     get: every group the record names and every group the previous release was shipped
#     with, on the app only. sign-release.sh has already checked the record and the profile;
#     this adds the previous release, read as it was shipped. Not skipped by
#     --allow-no-upgrade-check when a previous app is given.
if [[ $QA == 0 ]]; then
  if [[ -n $PREVIOUS_APP && -d $PREVIOUS_APP ]]; then
    "$SHELL_DIR/scripts/release/check-upgrade.sh" --keychain-groups "$APP" "$PREVIOUS_APP" 2>&1 \
      | tee "$DIST/check-keychain-groups.log" \
      || die "the shipped bundle would lose a keychain access group (log $DIST/check-keychain-groups.log)"
  else
    python3 -I "$SHELL_DIR/scripts/release/check-keychain-groups.py" gate "$APP" \
      --record "$SHELL_DIR/scripts/release/shipped-keychain-groups.txt" --build "$BUILD_NUMBER" 2>&1 \
      | tee "$DIST/check-keychain-groups.log" \
      || die "the shipped bundle's keychain access groups are not those that have shipped (log $DIST/check-keychain-groups.log)"
  fi
fi

# The rename gate again, on the bundle as it ships (signed, with its iCloud container).
"${rename_gate[@]}" 2>&1 | tee "$DIST/check-rename-shipped.log" \
  || die "the rename gate failed on the shipped bundle (log $DIST/check-rename-shipped.log)"

# 6. Optional notarization, DMG and local appcast. Never uploads.
if [[ $NOTARIZE == 1 ]]; then "$SHELL_DIR/scripts/notarize.sh" "$APP"; fi
if [[ $DMG == 1 ]]; then
  "$SHELL_DIR/scripts/make-dmg.sh" "$APP"
fi

if [[ $NOTARIZE == 1 && $DMG == 1 ]]; then
  "$SHELL_DIR/scripts/notarize.sh" "$DIST/$DMG_NAME"
fi
if [[ -n $APPCAST ]]; then
  cp "$DIST/$DMG_NAME" "$APPCAST/$DMG_NAME"
  levels=(--version "$BUILD_NUMBER" --display-version "$DISPLAY_VERSION")
  [[ $CRITICAL == 0 ]] || levels+=(--critical)
  [[ -z $REQUIRED_BELOW ]] || levels+=(--required-below "$REQUIRED_BELOW")
  "$SHELL_DIR/scripts/release/generate-appcast.sh" "$APPCAST" "$CHANNEL" "${levels[@]}"
fi

# 7. The blocklist mirror files (docs/FEATURE-SPECS/CONTENT-BLOCKING.md, section 4): the bundle
#    inside the app, checked against the lists key again, as blocklists-<version>.tar.gz and
#    latest.json for https://rearc.imara.ae/blocklists/. Nothing is fetched and nothing uploads;
#    the site thread publishes them with the appcast.
python3 -I "$SHELL_DIR/scripts/blocklists/build-blocklists.py" pack "$APP/Contents/Resources/Blocklists" \
  --out "$DIST/blocklists" >"$DIST/blocklists.log" \
  || die "the app's blocklists do not verify or could not be packed (log $DIST/blocklists.log)"
echo "==> blocklists for the mirror in $DIST/blocklists: $(cat "$DIST/blocklists.log")"
if [[ -n $BLOCKLISTS_COPY ]]; then
  cp "$DIST/blocklists/"*.tar.gz "$DIST/blocklists/latest.json" "$BLOCKLISTS_COPY/"
  echo "==> blocklists copied to $BLOCKLISTS_COPY"
fi

# Summary: what this run did not check in full (overrides are also in Info.plist).
[[ ${#OVERRIDES[@]} == 0 ]] || echo "==> NOTE: gate overrides: ${OVERRIDES[*]} (Info.plist ReArcReleaseGateOverrides)"
[[ $LAUNCH_RETRIED == 0 ]] || echo "==> NOTE: the launch check was RETRIED after a teardown-watchdog failure"
