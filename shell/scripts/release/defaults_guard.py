"""The one guard for scripts that delete or import a defaults domain (security QD-06, 2026-12-19).

`defaults import <domain> <file>` replaces the whole live domain and `defaults delete <domain>`
empties it. Aimed at the person's `com.rearc.browser`, either loses every setting their Darni
holds (QD-06: 28 keys gone and a new sync device ID). So every script goes through here:

- `delete_domain(domain)` and `import_domain(domain, file)` run only for a domain on the
  allowlist: the verify copy's own ID, a QA copy's `com.rearc.qa.*` ID, or a scratch name
  (`darni-…`, `rearc-…`, `darni.…`, `rearc.…`). They refuse `com.rearc.browser`, any other name
  that starts with it (Darni Preview's `com.rearc.browser.preview` too: it holds the owner's own
  settings, security's QD-06 must), an empty name, and anything with a slash, `..`, a space or a
  leading dash.
- A script that must change the person's domain changes ONE listed key (`PERSONS_KEYS`):
  `write_key`, `delete_key`, and `restore_key` (puts back the value an export held, or removes the
  key when it had none). Nothing here takes a whole domain of the person's, nor any other key of it.
- Every name and the answer expected from each side of the rule (these scripts, and Swift's
  `ScratchDefaults` with its own reasons to differ) is in tests/fixtures/defaults-domains.tsv.

`defaults_guard.sh` is the same guard for bash; `test_defaults_guard.py` holds the two to the same
answers and fails on any raw `defaults delete` or `defaults import` outside these two files.

Command line, for scripts that would rather not import this:
    defaults_guard.py check <domain>              exit 0 when a domain delete/import is allowed
    defaults_guard.py delete-domain <domain>
    defaults_guard.py delete-key <domain> <key>
"""
import pathlib
import plistlib
import re
import subprocess
import sys

PERSONS_DOMAIN = "com.rearc.browser"
# Exact IDs of copies that are never the person's (memory verify-copies). Not Darni Preview's
# com.rearc.browser.preview: it holds the owner's own settings (security QD-06 must).
ALLOWED_DOMAINS = ("com.rearc.browser.verify",)
# A QA copy's own ID (engine_probe.QA_ID and its sub-IDs; PersonalResource.qaBundleIDPrefix).
QA_PREFIX = "com.rearc.qa."
# Test and self-test scratch domains.
SCRATCH_PREFIXES = ("darni-", "rearc-", "darni.", "rearc.")
# The only keys of the person's domain a script may change, each with its script (security QD-06
# should 1): perf's link destination for a measuring session, onscreen-check's consent switch.
PERSONS_KEYS = {
    "ReArcExternalLinkDestination": "perf/darni_perf/session.py darni_defaults",
    "ReArcAllowOtherAppsControl": "shell/scripts/applescript/onscreen-check.sh",
}
NAME = re.compile(r"[A-Za-z0-9][A-Za-z0-9._-]*")
KEY = re.compile(r"[^\s-][^\n]*")


class Refused(RuntimeError):
    """The guard refused a defaults command."""


def refusal(domain):
    """Why a whole-domain delete or import of `domain` is refused, or None when it is allowed."""
    if not isinstance(domain, str) or not domain:
        return "an empty domain name"
    if not NAME.fullmatch(domain) or ".." in domain:
        return f"{domain!r} is not a plain domain name"
    if domain == PERSONS_DOMAIN:
        return f"{domain} is the person's own Darni settings"
    if domain in ALLOWED_DOMAINS:
        return None
    if domain.startswith(PERSONS_DOMAIN):
        return f"{domain} starts with the person's {PERSONS_DOMAIN} and is not on the allowlist"
    if domain.startswith(QA_PREFIX) and len(domain) > len(QA_PREFIX):
        return None
    if domain.startswith(SCRATCH_PREFIXES):
        return None
    return f"{domain} is not on the allowlist of scratch, QA and test domains"


def check_domain(domain):
    problem = refusal(domain)
    if problem:
        raise Refused(f"defaults guard: refused: {problem}")
    return domain


def _check_key_target(domain, key):
    """A one-key change: a listed key of the person's domain, or a plain key of an allowed one."""
    if domain != PERSONS_DOMAIN:
        check_domain(domain)
    if not isinstance(key, str) or not KEY.fullmatch(key):
        raise Refused(f"defaults guard: refused: {key!r} is not a key name")
    if domain == PERSONS_DOMAIN and key not in PERSONS_KEYS:
        raise Refused(f"defaults guard: refused: {key!r} is not a key scripts may change in the person's {PERSONS_DOMAIN}")


def delete_domain(domain, run=subprocess.run, preferences=None):
    """`defaults delete <domain>` for an allowed domain, then the emptied file it leaves."""
    check_domain(domain)
    run(["defaults", "delete", domain], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    leftover = pathlib.Path(preferences or pathlib.Path.home() / "Library/Preferences") / f"{domain}.plist"
    if leftover.is_file():
        leftover.unlink()


def import_domain(domain, path, run=subprocess.run):
    """`defaults import <domain> <file>` for an allowed domain only; never the person's."""
    check_domain(domain)
    run(["defaults", "import", domain, str(path)], check=True)


def write_key(domain, key, value, run=subprocess.run):
    """One key, `defaults write <domain> <key> -<type> <value>`."""
    _check_key_target(domain, key)
    run(["defaults", "write", domain, key] + typed(value), check=True)


def delete_key(domain, key, run=subprocess.run):
    """One key, `defaults delete <domain> <key>`; a key that is not there is not an error."""
    _check_key_target(domain, key)
    run(["defaults", "delete", domain, key], check=False, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)


def restore_key(domain, key, export, run=subprocess.run):
    """Puts back one key as the export at `export` (a `defaults export` plist) held it: its old
    value, or no key when it had none. Every other key stays as it is now."""
    with open(export, "rb") as handle:
        saved = plistlib.load(handle)
    if key in saved:
        write_key(domain, key, saved[key], run=run)
    else:
        delete_key(domain, key, run=run)


def typed(value):
    """`defaults write` arguments for a plain value."""
    if isinstance(value, bool):
        return ["-bool", "true" if value else "false"]
    if isinstance(value, int):
        return ["-int", str(value)]
    if isinstance(value, float):
        return ["-float", repr(value)]
    if isinstance(value, str):
        return ["-string", value]
    raise Refused(f"defaults guard: refused: a {type(value).__name__} value is not written back by key")


def main(argv):
    try:
        if len(argv) == 2 and argv[0] == "check":
            check_domain(argv[1])
        elif len(argv) == 2 and argv[0] == "delete-domain":
            delete_domain(argv[1])
        elif len(argv) == 3 and argv[0] == "delete-key":
            delete_key(argv[1], argv[2])
        else:
            print(__doc__.split("Command line, ")[1], file=sys.stderr)
            return 2
    except Refused as refused:
        print(refused, file=sys.stderr)
        return 3
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
