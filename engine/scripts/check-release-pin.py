#!/usr/bin/env python3
"""Fail closed unless the pin is current on a supported Mac release channel (rule 1), or is
ahead of them with a checked-in fix check (rule 2, security PIN-159 Addendum 11 and 12).

Rule 1: the pin is the newest release of its milestone on Mac Stable or Extended.
Rule 2: all three hold
  a. the pin's milestone is newer than every Mac Stable and Extended milestone;
  b. the pin is the newest release of its milestone on any Mac channel;
  c. engine/pin-fix-check/<pin>.txt names the pin, covers every newest Stable and Extended
     release (written after each), and gives every change of those releases a location:
       in the pin                      evidence named
       overlay patch <file>            in engine/patches/series, its header's Upstream-Commit
                                       is the change's upstream commit
       not in the Mac build            per path: a path the Mac build never compiles, or a
                                       source with no object in the release out dir (--obj)
       not shipped code                per path: tests, bots, docs
       no code                         per path: translations, version files, build profiles;
                                       or a sub-project's version commit
       reviewed by hand                only with "approved: <security reference>"
     and the count of each range matches its lines. Anything else fails."""
import argparse
from datetime import datetime, timezone
import json
import os
from pathlib import Path
import re
import sys
import urllib.request

ENGINE = Path(__file__).resolve().parents[1]
CHANNELS = ("Stable", "Extended", "Beta", "Dev", "Canary")
MAC_NEVER = re.compile(r"(^|/)(win|fuchsia|chromeos|android|ios|ash|ios_internal|android_webview|lacros)(/|$)"
                       r"|^(internal|ios_internal|chromeos|ash|android_webview|ios)/"
                       r"|_(win|android|chromeos|fuchsia|ios|linux|ozone|wayland|x11|cros|ash)(_[a-z]+)?\.(cc|h|mm|java|kt)$"
                       r"|\.(java|kt|aidl)$|^chrome/credential_provider/|^ui/ozone/")
NOT_SHIPPED = re.compile(r"(_|/)(unit|browser|ui|interactive_ui|api|integration|perf|fuzz)?tests?(_[a-z]+)?\.(cc|h|mm|js|ts|py|html)$"
                         r"|_test(_util|_utils|_helper|_support|_base|_api)?\.(cc|h|mm|ts|js|py)$|_unittest\.|_browsertest\.|_uitest\.|_fuzzer\."
                         r"|(^|/)(test|tests|testing|test_data|testdata|web_tests|wpt|fuzzers?|tools|infra|docs|e2e_test|perf)(/|$)"
                         r"|(^|/)(OWNERS|DIR_METADATA|PRESUBMIT\.py|README(\.md)?|\.gitignore|COMMON_METADATA)$"
                         r"|\.(md|pyl|star|cfg|textpb|txtpb)$|^infra/config/|^\.?gn$|^tools/|^testing/|TestExpectations|\.filter$")
NO_CODE = re.compile(r"\.xtb$|^chrome/VERSION$|^chrome/android/profiles/|^chromeos/profiles/|^chrome/build/")


def version(value):
    if not isinstance(value, str) or not re.fullmatch(r"\d+\.\d+\.\d+\.\d+", value):
        raise ValueError("invalid Chromium version")
    return tuple(map(int, value.split(".")))


def text(v):
    return ".".join(map(str, v))


def newest(releases, channel):
    """The channel's entries released last (several builds can share one release)."""
    entries = releases.get(channel) or []
    if any(e.get("platform") != "Mac" or e.get("channel") != channel for e in entries):
        raise ValueError(f"invalid Mac {channel} release data")
    if not entries:
        return []
    last = max(e.get("time", 0) for e in entries)
    return [e for e in entries if e.get("time", 0) == last]


def check(pin, releases):
    """Rule 1. Raises unless the pin is the newest of its milestone on Mac Stable or Extended."""
    pinned = version(pin)
    current = []
    for channel in ("Stable", "Extended"):
        entries = releases[channel]
        if not entries or any(e.get("platform") != "Mac" or e.get("channel") != channel for e in entries):
            raise ValueError(f"missing or invalid Mac {channel} release data")
        current.append(max(version(e["version"]) for e in entries))
    supported = [v for v in current if v[0] == pinned[0]]
    if not supported or pinned < max(supported):
        raise ValueError(f"Chromium pin {pin} is behind a supported Mac security release "
                         f"(Stable / Extended: {', '.join(text(v) for v in current)})")


def read_fix_check(path):
    fields, changes = {"covers": [], "range": [], "sub-range": []}, []
    for line in path.read_text().splitlines():
        if not line.strip() or line.startswith("#"):
            continue
        key, _, value = line.partition(": ")
        if key in ("change", "sub"):
            parts = value.split(" | ")
            if len(parts) != 4:
                raise ValueError(f"malformed line: {line[:120]}")
            head = parts[0].split()
            changes.append({"kind": key, "range": " ".join(head[:-1]), "commit": head[-1],
                            "location": parts[1].strip(), "evidence": parts[2].strip(), "subject": parts[3].strip()})
        elif key in fields:
            fields[key].append(value)
        else:
            fields[key] = value
    return fields, changes


def object_stems(obj):
    stems, dirs = set(), []
    for root, _, files in os.walk(obj):
        for f in files:
            if f.endswith(".o"):
                stems.add(f[:-2])
                dirs.append(os.path.relpath(root, obj))
    return stems, dirs


def path_evidence(evidence):
    """[(path, note)] from 'path (note); path (note)'."""
    items = []
    for part in evidence.split("; "):
        m = re.fullmatch(r"(.+?) \(([^()]*)\)(:.*)?", part.strip())
        if not m:
            raise ValueError(f"evidence without a path: {part[:100]}")
        items.append((m.group(1), m.group(2)))
    return items


def check_location(change, series, engine, obj_index):
    loc, ev = change["location"], change["evidence"]
    where = f"{change['kind']} {change['range']} {change['commit'][:12]}"
    if loc == "in the pin":
        if not ev:
            raise ValueError(f"{where}: in the pin without evidence")
    elif loc.startswith("overlay patch "):
        name = loc[len("overlay patch "):]
        if name not in series:
            raise ValueError(f"{where}: {name} is not in engine/patches/series")
        header = (engine / "patches" / name).read_text().split("\n---\n", 1)[0]
        m = re.search(r"^Upstream-Commit: ([0-9a-f]{40})$", header, re.M)
        expected = re.search(r"\b([0-9a-f]{40})\b", ev)
        if not m or not expected or m.group(1) != expected.group(1):
            raise ValueError(f"{where}: {name}'s Upstream-Commit does not name the change's upstream commit")
    elif loc == "not in the Mac build":
        for path, note in path_evidence(ev):
            if note == "path the Mac build never compiles":
                if not MAC_NEVER.search(path):
                    raise ValueError(f"{where}: {path} is not a path the Mac build never compiles")
            elif note.startswith("no .o in obj/"):
                if obj_index is None:
                    raise ValueError(f"{where}: no-object evidence needs --obj (the release out dir's obj/)")
                stems, dirs = obj_index
                stem = os.path.splitext(os.path.basename(path))[0]
                if "." in os.path.basename(path):
                    if stem in stems:
                        raise ValueError(f"{where}: {path} has an object in the release out dir")
                elif any(d == path or d.startswith(path + "/") for d in dirs):
                    raise ValueError(f"{where}: {path} has objects in the release out dir")
            elif note == "no code" and NO_CODE.search(path):
                continue
            elif note != "not shipped" or not NOT_SHIPPED.search(path):
                raise ValueError(f"{where}: {path} ({note}) is no Mac-build evidence")
    elif loc == "not shipped code":
        for path, note in path_evidence(ev):
            if not NOT_SHIPPED.search(path):
                raise ValueError(f"{where}: {path} is not test, bot or doc code")
    elif loc == "no code":
        if change["kind"] == "sub" and ev.startswith("version number commit"):
            # Only a sub-project's own version commit (V8's "Version 15.9.130.12"), by its subject.
            if not re.fullmatch(r"Version \d+(\.\d+){3}", change["subject"]):
                raise ValueError(f"{where}: {change['subject']!r} is not a version number commit")
            return
        for path, note in path_evidence(ev):
            if not (NO_CODE.search(path) or (note == "not shipped" and NOT_SHIPPED.search(path))):
                raise ValueError(f"{where}: {path} is code")
    elif loc == "reviewed by hand":
        m = re.search(r"approved: (\S.*)$", ev)
        if not m or m.group(1).startswith("NONE"):
            raise ValueError(f"{where}: reviewed by hand without security's approval")
    else:
        raise ValueError(f"{where}: unknown location {loc!r}")


def check_ahead(pin, releases, fix_check, engine=ENGINE, obj=None):
    """Rule 2. Raises unless the pin is ahead of Stable and Extended with a complete fix check."""
    pinned = version(pin)
    current = {c: newest(releases, c) for c in ("Stable", "Extended")}
    if not all(current.values()):
        raise ValueError("missing Mac Stable or Extended release data")
    for channel, entries in current.items():
        for e in entries:
            if version(e["version"])[0] >= pinned[0]:
                raise ValueError(f"Mac {channel} carries milestone {version(e['version'])[0]}; rule 2 needs the pin ahead")
    for channel in CHANNELS:
        for e in releases.get(channel) or []:
            v = version(e["version"])
            if v[0] == pinned[0] and v > pinned:
                raise ValueError(f"{text(v)} on Mac {channel} is newer than the pin in its milestone")
    if not fix_check.is_file():
        raise ValueError(f"no fix check {fix_check}")
    fields, changes = read_fix_check(fix_check)
    if fields.get("pin") != pin:
        raise ValueError(f"{fix_check.name} is for {fields.get('pin')}, not {pin}")
    written = datetime.strptime(fields.get("written", ""), "%Y-%m-%dT%H:%M:%SZ").replace(tzinfo=timezone.utc)
    covered = {c.split()[1] for c in fields["covers"]}
    for channel, entries in current.items():
        for e in entries:
            if e["version"] not in covered:
                raise ValueError(f"the fix check does not cover Mac {channel} {e['version']} (stale)")
            released = datetime.fromtimestamp(e["time"] / 1000, timezone.utc)
            if written <= released:
                raise ValueError(f"the fix check was written before Mac {channel} {e['version']} was released (stale)")
    counts = {}
    for c in changes:
        counts[(c["kind"], c["range"])] = counts.get((c["kind"], c["range"]), 0) + 1
    declared = {}
    for r in fields["range"]:
        declared[("change", r.split()[0])] = int(r.rsplit(" count ", 1)[1])
    for r in fields["sub-range"]:
        name, rng = r.split()[:2]
        declared[("sub", f"{name} {rng}")] = int(r.rsplit(" count ", 1)[1])
    if not declared or declared != counts:
        missing = {k: (declared.get(k), counts.get(k)) for k in set(declared) | set(counts) if declared.get(k) != counts.get(k)}
        raise ValueError(f"fix check line counts differ from its ranges (declared, listed): {missing}")
    series = {line.split("#", 1)[0].strip() for line in (engine / "patches/series").read_text().splitlines()} - {""}
    obj_index = object_stems(obj) if obj else None
    for change in changes:
        check_location(change, series, engine, obj_index)


def fetch(num):
    releases = {}
    for channel in CHANNELS:
        url = f"https://chromiumdash.appspot.com/fetch_releases?channel={channel}&platform=Mac&num={num}"
        with urllib.request.urlopen(url, timeout=30) as response:
            releases[channel] = json.load(response)
    return releases


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--pin", type=Path, default=ENGINE / "CHROMIUM_PIN")
    parser.add_argument("--obj", type=Path, help="the release out dir's obj/ (for no-object evidence)")
    parser.add_argument("--allow-outdated-engine", action="store_true")
    args = parser.parse_args()
    try:
        pin = [s.strip() for s in args.pin.read_text().splitlines() if s.strip() and not s.lstrip().startswith("#")][-1]
        releases = fetch(20)
        try:
            check(pin, {c: newest(releases, c) for c in ("Stable", "Extended")})
            print(f"release pin gate: rule 1: Chromium {pin} is current on its supported Mac channel")
            return 0
        except ValueError as behind:
            fix_check = args.pin.parent / "pin-fix-check" / f"{pin}.txt"
            try:
                check_ahead(pin, releases, fix_check, obj=args.obj)
            except ValueError as rule2:
                raise ValueError(f"{behind}; rule 2: {rule2}")
            print(f"release pin gate: rule 2: Chromium {pin} is ahead of Mac Stable and Extended, the newest of its "
                  f"milestone, and {fix_check.name} locates every change of the newer releases")
            return 0
    except (OSError, ValueError, KeyError, IndexError, TypeError) as error:
        if args.allow_outdated_engine:
            print(f"\n*** WARNING: ENGINE SECURITY RELEASE GATE OVERRIDDEN: {error} ***\n", file=sys.stderr)
            return 0
        print(f"release pin gate: {error}; update the engine or explicitly pass --allow-outdated-engine", file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main())
