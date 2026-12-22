#!/usr/bin/env bash
# The verify copy: a Darni made only to be checked, under its own bundle identifier,
# com.rearc.browser.verify (security/PRE-verify-bundle-identifier.md).
#
# macOS keys an app's defaults domain, caches, saved state and privacy grants by its bundle
# identifier. A copy with the product's identifier, com.rearc.browser, therefore writes the
# person's own defaults (Sparkle and AppKit do, whatever its data directory is) and reads their
# "ReArc Safe Storage" Keychain item. A verify copy has its own of each, and the shell runs it
# on Chromium's mock keychain (ChromiumLaunchArguments.keychainMode). Only the app's
# CFBundleIdentifier differs: the engine framework and the helpers keep com.rearc.browser.*.
#
# Usage:
#   verify-bundle.sh id                   prints com.rearc.browser.verify
#   verify-bundle.sh is-verify APP        exit 0 when APP is a verify copy, 1 when it is not
#   verify-bundle.sh stamp APP            makes APP a verify copy, in place: its identifier, and
#                                         no provisioning profile or iCloud container (they are
#                                         the App ID's, and macOS refuses a copy whose identifier
#                                         its profile does not name). APP must be in release
#                                         verification mode (ReArcReleaseVerification) and
#                                         outside /Applications. Sign it afterwards
#                                         (sign-release.sh), which seals the Info.plist.
#   verify-bundle.sh copy SRC DIR         clones SRC into DIR/<its file name>, stamps the clone
#                                         and prints its path. SRC is not changed.
#   verify-bundle.sh check APP            check-verify-bundle.py: the identifier, no profile, the
#                                         exact entitlements, the framework's and helpers' ids
#   verify-bundle.sh cleanup APP          after every run of a verify copy: unregisters it from
#                                         LaunchServices (so `open` and links never pick a stale
#                                         copy) and removes the com.rearc.browser.verify defaults
#                                         domain, caches, saved state, HTTP storage, WebKit folder,
#                                         default data folder and the engine's code-sign clone
#                                         folder. Nothing for another identifier.
#   verify-bundle.sh require-real APP WHO exit 1, with the reason, when APP is a verify copy: WHO
#                                         is a step on the exceptions list
#   verify-bundle.sh exceptions           prints the names on the exceptions list
#   verify-bundle.sh exception NAME       exit 0 when NAME is on it
#
# The exceptions list, real-id-exceptions.txt, names the copies that keep com.rearc.browser.
# Environment: REARC_LSREGISTER  another lsregister (tests)
#              REARC_CODE_SIGN_CLONE_DIR  the folder the engine keeps its code-sign clones in,
#                                         in place of this user's (tests)
set -euo pipefail

VERIFY_ID="com.rearc.browser.verify"
PRODUCT_ID="com.rearc.browser"
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
EXCEPTIONS="$HERE/real-id-exceptions.txt"
LSREGISTER="${REARC_LSREGISTER:-/System/Library/Frameworks/CoreServices.framework/Versions/A/Frameworks/LaunchServices.framework/Versions/A/Support/lsregister}"
usage="usage: verify-bundle.sh id | is-verify APP | stamp APP | copy SRC DIR | check APP | cleanup APP | require-real APP WHO | exceptions | exception NAME"

die() { echo "verify-bundle: $*" >&2; exit 1; }
key() { plutil -extract "$2" raw "$1/Contents/Info.plist" 2>/dev/null || true; }
bundle() { [[ -n ${1:-} && -f "$1/Contents/Info.plist" ]] || die "no app bundle at '${1:-}' ($usage)"; }
names() { awk '!/^[[:space:]]*(#|$)/ {print $1}' "$EXCEPTIONS"; }

stamp() {
  local app="$1" plist="$1/Contents/Info.plist" id resolved
  id="$(key "$app" CFBundleIdentifier)"
  [[ $id == "$PRODUCT_ID" || $id == "$VERIFY_ID" ]] \
    || die "$app has the identifier '$id', not $PRODUCT_ID: not a Darni bundle"
  # Only a bundle that is never distributed: the release gates refuse this key in what ships.
  [[ "$(key "$app" ReArcReleaseVerification)" == true ]] \
    || die "$app is not in release verification mode (ReArcReleaseVerification); a bundle that may ship keeps $PRODUCT_ID"
  resolved="$(cd "$app" && pwd -P)"
  case "$resolved" in
    /Applications/*|"$HOME"/Applications/*) die "refusing $resolved: an installed Darni is never made a verify copy" ;;
  esac
  plutil -replace CFBundleIdentifier -string "$VERIFY_ID" "$plist"
  # The profile and the container belong to the App ID $PRODUCT_ID (condition 1).
  rm -f "$app/Contents/embedded.provisionprofile"
  plutil -remove ReArcICloudContainer "$plist" 2>/dev/null || true
}

case "${1:-}" in
  id)
    echo "$VERIFY_ID"
    ;;
  is-verify)
    [[ $# == 2 ]] || die "$usage"
    bundle "$2"
    [[ "$(key "$2" CFBundleIdentifier)" == "$VERIFY_ID" ]]
    ;;
  stamp)
    [[ $# == 2 ]] || die "$usage"
    bundle "$2"
    stamp "$2"
    echo "verify-bundle: $2 is now $VERIFY_ID (its own defaults domain, the mock keychain, no profile); sign it again" >&2
    ;;
  copy)
    [[ $# == 3 ]] || die "$usage"
    bundle "$2"
    src="$(cd "$2" && pwd)"
    mkdir -p "$3"
    dest="$(cd "$3" && pwd)/$(basename "$src")"
    [[ $dest != "$src" ]] || die "the copy would replace $src"
    rm -rf "$dest"
    cp -Rc "$src" "$dest" 2>/dev/null || cp -R "$src" "$dest"
    stamp "$dest"
    echo "$dest"
    ;;
  check)
    [[ $# == 2 ]] || die "$usage"
    exec python3 -I "$HERE/check-verify-bundle.py" "$2"
    ;;
  cleanup)
    [[ $# == 2 ]] || die "$usage"
    app="$2"
    if [[ -e $app ]]; then
      # Anything there that is not a verify copy: nothing is unregistered and nothing removed.
      [[ -f "$app/Contents/Info.plist" && "$(key "$app" CFBundleIdentifier)" == "$VERIFY_ID" ]] || exit 0
      # Found by its path, never by its identifier (condition 6).
      "$LSREGISTER" -u "$(cd "$app" && pwd)" >/dev/null 2>&1 \
        || echo "verify-bundle: NOTE: lsregister -u $app found nothing to unregister (a copy that was never opened), or failed" >&2
    fi
    # A bundle that is already gone still leaves its domain and folders behind. The names
    # are spelled from VERIFY_ID alone, and the product's are never touched.
    domain="$VERIFY_ID"
    # The identifier is spelled a second time here on purpose, and not read from VERIFY_ID: what
    # follows removes a defaults domain and folders by this name, so an edit of the constant
    # above (to the product's identifier, or to nothing) stops here and removes nothing.
    [[ $domain == com.rearc.browser.verify && $domain != "$PRODUCT_ID" ]] || die "refusing to remove the domain '$domain'"
    # The whole domain goes through the one defaults guard (security QD-06), which allows this
    # copy's domain and refuses the product's and every other com.rearc.browser… name. Loaded
    # here only, so the other subcommands still run from a tree that has this file alone.
    [[ -f "$HERE/defaults_guard.sh" ]] || die "no defaults_guard.sh beside verify-bundle.sh: nothing is removed"
    # shellcheck source=defaults_guard.sh
    . "$HERE/defaults_guard.sh"
    defaults_guard_delete_domain "$domain" || die "the defaults guard refused to remove the domain '$domain'"
    library="$HOME/Library"
    rm -f "$library/Preferences/$domain.plist" "$library/HTTPStorages/$domain.binarycookies"
    # "Application Support/$domain": the data folder of a verify copy started without one
    # (ShellDataLocation.defaultRoot); it never uses the person's "Application Support/ReArc".
    rm -rf "$library/Caches/$domain" "$library/Saved Application State/$domain.savedState" \
      "$library/HTTPStorages/$domain" "$library/WebKit/$domain" "$library/Application Support/$domain"
    # The engine's code-sign clones (chrome/browser/mac/code_sign_clone_manager.mm): one folder,
    # "<the app's identifier>.code_sign_clone", in this user's cleanup-on-boot temporary folder
    # (the "X" beside the temporary folder "T"). This exact name and no other: nothing is
    # matched by its beginning, so com.rearc.browser's and com.rearc.browser.preview's stay
    # (security/RULING-verify-bundle-id-160-port.md, condition 3). A link there is removed and
    # not followed.
    clones="${REARC_CODE_SIGN_CLONE_DIR:-}"
    if [[ -z $clones ]]; then
      user_temp="$(getconf DARWIN_USER_TEMP_DIR 2>/dev/null || true)"
      [[ -z $user_temp ]] || clones="$(dirname "$user_temp")/X"
    fi
    [[ -z $clones || ! -d $clones ]] || rm -rf "$clones/$domain.code_sign_clone"
    echo "verify-bundle: cleaned up after $domain (LaunchServices, defaults domain, caches, saved state, default data folder, code-sign clones)"
    ;;
  require-real)
    [[ $# == 3 ]] || die "$usage"
    bundle "$2"
    if [[ "$(key "$2" CFBundleIdentifier)" == "$VERIFY_ID" ]]; then
      die "$3 needs a copy with the product's identifier, $PRODUCT_ID, and $2 is a verify copy ($VERIFY_ID). It is on the exceptions list (scripts/release/real-id-exceptions.txt): use the bundle release.sh is verifying, or release.sh --qa --real-id-for NAME"
    fi
    ;;
  exceptions)
    names
    ;;
  exception)
    [[ $# == 2 ]] || die "$usage"
    # One whole name, as the list writes them. grep reads a pattern with a line break in it as
    # several patterns, so "shipped<newline>anything" would have matched.
    [[ $2 =~ ^[a-z][a-z0-9-]*$ ]] || exit 1
    names | grep -qxF -- "$2"
    ;;
  -h|--help)
    sed -n '2,40p' "${BASH_SOURCE[0]}"
    ;;
  *) die "$usage" ;;
esac
