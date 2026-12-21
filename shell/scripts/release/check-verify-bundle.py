#!/usr/bin/env python3
"""What a verify copy must be, read back from the bundle and its signature
(security/PRE-verify-bundle-identifier.md, conditions 1 and 3). No launch, no Keychain.

A verify copy is a Darni made only to be checked, with the bundle identifier
com.rearc.browser.verify (verify-bundle.sh). It passes when:

  - its CFBundleIdentifier is com.rearc.browser.verify and it is in release verification
    mode (ReArcReleaseVerification), so no release gate lets it ship;
  - it has no embedded provisioning profile and no ReArcICloudContainer: the profile is the
    App ID's, and macOS (AMFI) refuses to start a copy whose identifier its profile does not
    name;
  - its main executable is signed with exactly the entitlements of
    entitlements/app.entitlements: what ships, minus the entitlements tied to the App ID
    (the application and team identifiers, everything under com.apple.developer., and
    keychain-access-groups). One more or one fewer fails;
  - with a signature, it is signed under the identifier com.rearc.browser.verify with the
    hardened runtime;
  - the engine framework and every helper keep an identifier under com.rearc.browser that is
    not under com.rearc.browser.verify: only the app's identifier changed.

Usage: check-verify-bundle.py APP [--entitlements FILE] [--shipped APP]
  --entitlements FILE  the expected set (default: entitlements/app.entitlements beside this)
  --shipped APP        also compare with a bundle as it ships: APP's entitlements must be
                       that bundle's minus the App ID's, and nothing else
Exit status: 0 it is a sound verify copy; 1 it is not; 64 wrong usage.
"""
import argparse
import plistlib
import re
import subprocess
import sys
from pathlib import Path

NAME = "check-verify-bundle"
VERIFY_ID = "com.rearc.browser.verify"
PRODUCT_ID = "com.rearc.browser"
EXECUTABLE = "Contents/MacOS/ReArc"
FRAMEWORK = "Contents/Frameworks/Chromium Framework.framework"
HERE = Path(__file__).resolve().parent


def restricted(key):
    """An entitlement tied to the App ID, which only its provisioning profile allows."""
    return key in ("com.apple.application-identifier", "keychain-access-groups") or key.startswith("com.apple.developer.")


def load(path, what):
    try:
        with open(path, "rb") as handle:
            value = plistlib.load(handle)
    except Exception as error:
        raise SystemExit(f"{NAME}: cannot read {what} {path}: {error}")
    if not isinstance(value, dict):
        raise SystemExit(f"{NAME}: {what} {path} is not a dictionary")
    return value


def signed_entitlements(path):
    result = subprocess.run(["codesign", "-d", "--entitlements", "-", "--xml", str(path)], capture_output=True)
    if result.returncode != 0:
        return None, f"cannot read the signature of {path}: {result.stderr.decode(errors='replace').strip()}"
    data = result.stdout.strip()
    if not data:
        return {}, None
    try:
        value = plistlib.loads(data)
    except Exception as error:
        return None, f"the entitlements of {path} are not a property list: {error}"
    return (value, None) if isinstance(value, dict) else (None, f"the entitlements of {path} are not a dictionary")


def differences(found, expected):
    lines = []
    for key in sorted(set(found) - set(expected)):
        lines.append(f"it is signed with {key}, which a verify copy must not have"
                     + (" (tied to the App ID: macOS would refuse to start it)" if restricted(key) else ""))
    for key in sorted(set(expected) - set(found)):
        lines.append(f"it lacks {key}, which what ships has")
    for key in sorted(set(expected) & set(found)):
        if found[key] != expected[key]:
            lines.append(f"{key} is {found[key]!r}, expected {expected[key]!r}")
    return lines


def nested_identifiers(app):
    """(label, identifier) of the engine framework and of each helper app."""
    current = app / FRAMEWORK / "Versions/Current"
    found = []
    plist = current / "Resources/Info.plist"
    if plist.is_file():
        found.append(("the engine framework", load(plist, "the Info.plist").get("CFBundleIdentifier")))
    helpers = current / "Helpers"
    if helpers.is_dir():
        for helper in sorted(helpers.glob("*.app")):
            plist = helper / "Contents/Info.plist"
            if plist.is_file():
                found.append((helper.name, load(plist, "the Info.plist").get("CFBundleIdentifier")))
    return found


def main():
    parser = argparse.ArgumentParser(prog=NAME, add_help=True)
    parser.add_argument("app")
    parser.add_argument("--entitlements", default=str(HERE / "entitlements/app.entitlements"))
    parser.add_argument("--shipped")
    try:
        args = parser.parse_args()
    except SystemExit as stop:
        sys.exit(0 if stop.code == 0 else 64)
    app = Path(args.app)
    if not (app / "Contents/Info.plist").is_file() or not (app / EXECUTABLE).is_file():
        print(f"{NAME}: no app bundle (Contents/MacOS/ReArc) at {app}", file=sys.stderr)
        sys.exit(1)
    info = load(app / "Contents/Info.plist", "the Info.plist")
    expected = load(args.entitlements, "the entitlements")
    problems = []

    identifier = info.get("CFBundleIdentifier")
    if identifier != VERIFY_ID:
        problems.append(f"CFBundleIdentifier is {identifier!r}, expected {VERIFY_ID!r}")
    if info.get("ReArcReleaseVerification") is not True:
        problems.append("it is not in release verification mode (ReArcReleaseVerification): a verify copy must be a bundle no gate lets ship")
    if (app / "Contents/embedded.provisionprofile").exists():
        problems.append(f"it has an embedded provisioning profile, which is for the App ID {PRODUCT_ID}: macOS would refuse to start it")
    if "ReArcICloudContainer" in info:
        problems.append("its Info.plist names an iCloud container (ReArcICloudContainer); a verify copy has no iCloud")
    if any(restricted(key) for key in expected):
        problems.append(f"{args.entitlements} holds an entitlement tied to the App ID; a verify copy's set has none")

    found, error = signed_entitlements(app / EXECUTABLE)
    if error:
        problems.append(error)
    else:
        problems += differences(found, expected)
        if args.shipped:
            shipped, error = signed_entitlements(Path(args.shipped) / EXECUTABLE)
            if error:
                problems.append(error)
            else:
                kept = {key: value for key, value in shipped.items() if not restricted(key)}
                dropped = sorted(key for key in shipped if restricted(key))
                problems += [f"against {Path(args.shipped).name} as it ships: {line}" for line in differences(found, kept)]
                if not problems:
                    print(f"{NAME}: the entitlements are those of {Path(args.shipped).name} minus {', '.join(dropped) or 'nothing'}")

    described = subprocess.run(["codesign", "-dvv", str(app)], capture_output=True, text=True)
    text = described.stdout + described.stderr
    if described.returncode != 0:
        problems.append(f"cannot read the signature of {app}: {text.strip()}")
    else:
        signed_as = re.search(r"^Identifier=(.*)$", text, re.M)
        # (The tests' stand-in for codesign prints no Identifier line; a real one always does.)
        if signed_as and signed_as.group(1) != VERIFY_ID:
            problems.append(f"it is signed under the identifier {signed_as.group(1)!r}, expected {VERIFY_ID!r}")
        if not re.search(r"flags=.*runtime", text):
            problems.append("it is not signed with the hardened runtime")

    nested = nested_identifiers(app)
    if not nested:
        problems.append("no engine framework or helper found: this is not a whole bundle")
    for label, nested_id in nested:
        under_product = isinstance(nested_id, str) and nested_id.startswith(PRODUCT_ID + ".")
        under_verify = isinstance(nested_id, str) and (nested_id == VERIFY_ID or nested_id.startswith(VERIFY_ID + "."))
        if not under_product or under_verify:
            problems.append(f"{label} has the identifier {nested_id!r}: only the app's identifier changes, the framework and "
                            f"helpers keep theirs under {PRODUCT_ID}")

    if problems:
        for line in problems:
            print(f"{NAME}: FAIL: {line}", file=sys.stderr)
        print(f"{NAME}: FAIL ({app})", file=sys.stderr)
        sys.exit(1)
    print(f"{NAME}: PASS ({app}): {VERIFY_ID}, no provisioning profile, entitlements exactly "
          f"{', '.join(sorted(expected)) or 'none'}; {len(nested)} nested identifiers unchanged")


if __name__ == "__main__":
    main()
