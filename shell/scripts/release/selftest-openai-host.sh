#!/usr/bin/env bash
# Builds the self-test's step 15b fixture host (OpenAI's native host behind its switch, security
# PRE-openai-native-host.md) outside Darni, before the self-test starts. A file Darni writes is
# quarantined (LSFileQuarantineEnabled), and Gatekeeper then asks a person when the engine launches
# it (2026-12-01); a file this script writes is not, and Darni compiles nothing.
#
# Usage: scripts/release/selftest-openai-host.sh DIR
#   Makes DIR/home/.codex/plugins/chatgpt/1.0.0/extension-host (ad hoc signed, hardened runtime)
#   with DIR/home/.codex/plugins/chatgpt/latest -> 1.0.0, as an install lays it out, and prints
#   "<home folder><TAB><cdhash>" (the cdhash for the log). DIR belongs inside the run's throwaway
#   folder, beside the self-test's data folder. The self-test takes only the home folder
#   (REARC_SELFTEST_OPENAI_HOST_HOME, read by an unshipped bundle alone), checks the file (regular,
#   the person's, not group- or other-writable, inside the run's folder, not quarantined) and reads
#   its cdhash itself for the test requirement (security MERGE-openai-native-host.md). The caller
#   removes DIR.
set -euo pipefail
die() { echo "selftest-openai-host: $*" >&2; exit 1; }
[[ $# == 1 && -d $1 ]] || die "usage: $0 DIR (an existing folder)"
DIR="$(cd "$1" && pwd -P)"
HERE="$(cd "$(dirname "$0")" && pwd)"
FIXTURE_HOME="$DIR/home"
VERSION="$FIXTURE_HOME/.codex/plugins/chatgpt/1.0.0"
HOST="$VERSION/extension-host"
mkdir -p "$VERSION"
ln -sfn 1.0.0 "$FIXTURE_HOME/.codex/plugins/chatgpt/latest"
# Every folder from the host up to DIR as an install has it: 0755.
folder="$VERSION"
while :; do chmod 755 "$folder"; [[ $folder == "$DIR" ]] && break; folder="$(dirname "$folder")"; done
xcrun --find clang >/dev/null 2>&1 || die "no compiler on this Mac (xcrun clang)"
xcrun clang -o "$HOST" "$HERE/selftest-openai-host/host.c" || die "the fixture host did not compile"
codesign --force --sign - --options runtime "$HOST" 2>/dev/null || die "the fixture host could not be signed ad hoc"
chmod 755 "$HOST"
! xattr -p com.apple.quarantine "$HOST" >/dev/null 2>&1 || die "the fixture host is quarantined"
cdhash="$(codesign -dvvv "$HOST" 2>&1 | sed -n 's/^CDHash=//p' | head -n 1)"
[[ $cdhash =~ ^[0-9a-f]{40}$ ]] || die "no cdhash for the fixture host"
printf '%s\t%s\n' "$FIXTURE_HOME" "$cdhash"
