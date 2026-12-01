#!/usr/bin/env python3
"""Every engine feature Darni turns off must be defined in the engine tree it ships with.

Chromium accepts `--disable-features=NoSuchName` without a word, so a misspelt or renamed name in
the shell's off list stops nothing and nobody notices. That list is the only lock on several
things Darni must not do: the AI features of security NA-01 (security/NA-01-no-ai-engine-features.md),
the AI Mode eligibility fetch, the download-history purge, the network-data move. This reads the
off lists from shell/Sources/ReArc/Engine/ChromiumLaunchArguments.swift
(`disabledEngineFeatureNames`, `unshippedDisabledEngineFeatureNames`, `noAIEngineFeatureNames`)
and fails unless each name is a BASE_FEATURE of the tree (its explicit name string, or the
identifier without its `k`) or a Blink runtime feature with a base feature of that name. The
lookup is check_feature_names.py's.

Usage: check_disabled_features_exist.py [--src DIR]
  --src  the engine tree (chromium/src) to read; default engine/chromium/src. release.sh passes
         the tree of the out dir it bundles.
Reads files only: no build, no launch, nothing written. Run it at every pin move (exit 1 on a
missing name); a name an older tree lacks is reported, so the list can be checked against 156.
"""
import argparse
import importlib.util
import re
import sys
from pathlib import Path

ENGINE = Path(__file__).resolve().parents[1]
SHELL_ARGUMENTS = ENGINE.parent / "shell/Sources/ReArc/Engine/ChromiumLaunchArguments.swift"
LISTS = ("disabledEngineFeatureNames", "unshippedDisabledEngineFeatureNames", "noAIEngineFeatureNames")


def off_names(text):
    """{name: [list]} for the off lists; fails if one of them is missing from the source."""
    found = {}
    for list_name in LISTS:
        match = re.search(r"static let %s(?::\s*\[String\])?\s*=\s*\[(.*?)\]" % list_name, text, re.S)
        assert match, f"{list_name} not found in {SHELL_ARGUMENTS}"
        names = re.findall(r'"([A-Za-z0-9_]+)"', match.group(1))
        assert names, f"{list_name} is empty"
        for name in names:
            found.setdefault(name, []).append(list_name)
    return found


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--src", type=Path, default=ENGINE / "chromium/src")
    args = parser.parse_args()
    src = args.src.resolve()
    if not (src / "third_party/blink/renderer/platform/runtime_enabled_features.json5").is_file():
        print(f"check_disabled_features_exist: {src} is not a Chromium tree", file=sys.stderr)
        return 2
    spec = importlib.util.spec_from_file_location("check_feature_names", ENGINE / "tests/check_feature_names.py")
    lookup = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(lookup)
    lookup.SRC = src
    names = off_names(SHELL_ARGUMENTS.read_text())
    missing = []
    for name in sorted(names):
        found = lookup.definition(name)
        where = ", ".join(names[name])
        if found:
            path, line, default = found
            print(f"{name:52} default {default:12} {path}:{line}")
        else:
            print(f"{name:52} NOT DEFINED  ({where})")
            missing.append(name)
    version = (src / "chrome/VERSION").read_text().split() if (src / "chrome/VERSION").is_file() else []
    tree = ".".join(part.split("=")[1] for part in version) or str(src)
    if missing:
        print(f"\ncheck_disabled_features_exist: FAIL at {tree}: {len(missing)} of {len(names)} names "
              f"turned off are not defined: {', '.join(missing)}", file=sys.stderr)
        return 1
    print(f"check_disabled_features_exist: PASS at {tree}: all {len(names)} names turned off are defined")
    return 0


if __name__ == "__main__":
    sys.exit(main())
