# The one guard for bash scripts that delete or import a defaults domain (security QD-06,
# 2026-12-19). Source it; the same rules as defaults_guard.py, which test_defaults_guard.py holds
# this file to:
#   defaults_guard_refusal <domain>        prints why a whole-domain delete/import is refused
#                                          (status 1), or nothing (status 0) when it is allowed
#   defaults_guard_delete_domain <domain>  `defaults delete <domain>` plus its emptied file
#   defaults_guard_import_domain <domain> <file>
#   defaults_guard_write_key <domain> <key> <defaults write type flag> <value>
#   defaults_guard_delete_key <domain> <key>
# Whole domains: only com.rearc.browser.verify, com.rearc.qa.* and the scratch names darni-*,
# rearc-*, darni.* and rearc.*. Never com.rearc.browser or another name starting with it (Darni
# Preview's com.rearc.browser.preview too: it holds the owner's own settings), an empty name, or
# one with a slash, "..", a space or a leading dash. The person's own domain is changed one listed
# key at a time only (DEFAULTS_GUARD_PERSONS_KEYS, the same list as PERSONS_KEYS in the .py).
# Every name and each side's expected answer: tests/fixtures/defaults-domains.tsv.
# shellcheck shell=bash

DEFAULTS_GUARD_PERSONS_DOMAIN=com.rearc.browser
DEFAULTS_GUARD_PERSONS_KEYS="ReArcExternalLinkDestination ReArcAllowOtherAppsControl"
: "${DEFAULTS_GUARD_DEFAULTS:=defaults}"

defaults_guard_refusal() {
  local domain="${1-}"
  if [ -z "$domain" ]; then echo "an empty domain name"; return 1; fi
  if ! [[ "$domain" =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]] || [[ "$domain" == *..* ]]; then
    echo "'$domain' is not a plain domain name"; return 1
  fi
  if [ "$domain" = "$DEFAULTS_GUARD_PERSONS_DOMAIN" ]; then
    echo "$domain is the person's own Darni settings"; return 1
  fi
  case "$domain" in
    com.rearc.browser.verify) return 0 ;;
    com.rearc.browser*) echo "$domain starts with the person's $DEFAULTS_GUARD_PERSONS_DOMAIN and is not on the allowlist"; return 1 ;;
    com.rearc.qa.?*|darni-*|rearc-*|darni.*|rearc.*) return 0 ;;
  esac
  echo "$domain is not on the allowlist of scratch, QA and test domains"
  return 1
}

_defaults_guard_check_domain() {
  local why
  if ! why="$(defaults_guard_refusal "${1-}")"; then
    echo "defaults guard: refused: $why" >&2
    return 3
  fi
}

_defaults_guard_check_key() {
  local domain="${1-}" key="${2-}"
  if [ "$domain" != "$DEFAULTS_GUARD_PERSONS_DOMAIN" ]; then _defaults_guard_check_domain "$domain" || return 3; fi
  if [ -z "$key" ] || [[ "$key" == -* ]] || [[ "$key" =~ ^[[:space:]] ]]; then
    echo "defaults guard: refused: '$key' is not a key name" >&2
    return 3
  fi
  if [ "$domain" = "$DEFAULTS_GUARD_PERSONS_DOMAIN" ]; then
    local listed
    for listed in $DEFAULTS_GUARD_PERSONS_KEYS; do
      if [ "$key" = "$listed" ]; then return 0; fi
    done
    echo "defaults guard: refused: '$key' is not a key scripts may change in the person's $domain" >&2
    return 3
  fi
}

defaults_guard_delete_domain() {
  _defaults_guard_check_domain "${1-}" || return 3
  "$DEFAULTS_GUARD_DEFAULTS" delete "$1" >/dev/null 2>&1 || true
  local leftover="${DEFAULTS_GUARD_PREFERENCES:-$HOME/Library/Preferences}/$1.plist"
  if [ -f "$leftover" ]; then rm -f -- "$leftover"; fi
}

defaults_guard_import_domain() {
  _defaults_guard_check_domain "${1-}" || return 3
  "$DEFAULTS_GUARD_DEFAULTS" import "$1" "$2"
}

defaults_guard_write_key() {
  _defaults_guard_check_key "${1-}" "${2-}" || return 3
  "$DEFAULTS_GUARD_DEFAULTS" write "$1" "$2" "$3" "$4"
}

defaults_guard_delete_key() {
  _defaults_guard_check_key "${1-}" "${2-}" || return 3
  "$DEFAULTS_GUARD_DEFAULTS" delete "$1" "$2" >/dev/null 2>&1 || true
}
