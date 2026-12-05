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

It also fails unless `noAIEngineFeatureNames` holds every feature of the tree that gates a
private extension API of Chrome's AI (`AI_PRIVATE_API`: a name `Api…Private…` with Glic,
ContextualTasks, Gemini or Actor in it). Such a feature loads a component extension by itself:
`ApiGlicPrivate` (on by default) loaded "Gemini in Chrome" and `ApiContextualTasksPrivate` (on in
the testing config) loaded "Contextual Tasks" on every profile until 12-05, with `Glic` and
`ContextualTasks` already off (security NA-01 addendum, 2026-12-05). A new one at a pin fails here
until security rules on it.

Wider guard (same addendum, 12-05): every feature of the tree whose name has Glic, Gemini,
ContextualTasks, Skills, AiMode or Actor in it (`AI_WORDS_WIDE`) must be in
`noAIEngineFeatureNames`, in security's `KEPT` list (names security has ruled may stay on; empty),
or in the reviewed baseline `docs/engine/NA-01/ai-feature-baseline.tsv`: the names present at the pin
it was written for, each with the parent kill switch that keeps it from running in Darni (security
reviews the parents at each pin). A new such name at a pin fails until security rules on it; the
baseline only shrinks (an entry the tree no longer has, or one now off, fails until removed).
`--write-baseline` rewrites the file from the tree (for security's review; never to silence a fail).
"""
import argparse
import importlib.util
import re
import sys
from pathlib import Path

ENGINE = Path(__file__).resolve().parents[1]
SHELL_ARGUMENTS = ENGINE.parent / "shell/Sources/ReArc/Engine/ChromiumLaunchArguments.swift"
LISTS = ("disabledEngineFeatureNames", "unshippedDisabledEngineFeatureNames", "noAIEngineFeatureNames")
AI_PRIVATE_API = re.compile(r"^Api[A-Za-z0-9]*Private[A-Za-z0-9]*$")
AI_WORDS = ("Glic", "ContextualTasks", "Gemini", "Actor")
AI_WORDS_WIDE = ("Glic", "Gemini", "ContextualTasks", "Skills", "AiMode", "Actor")
# Names security has ruled may stay on (with the ruling's file). Empty on 2026-12-05.
KEPT = {}
BASELINE = ENGINE.parent / "docs/engine/NA-01/ai-feature-baseline.tsv"
# The parent kill switch of a baselined name, first match wins: (test, parent).
# Names no prefix rule places, read one by one at 159.0.8154.59.
PARENT_OVERRIDES = {
    "DevToolsGeminiRebranding": "none needed: off by default, not in the Mac testing config (DevTools' AI assistance name)",
    "FirstRunFeatureShowcaseGeminiStep": "Glic, ApiGlicPrivate (Gemini provider's kFirstRunShowcase; on in the testing config)",
    "GeminiAntiscamProtectionForMetricsCollection": "ClientSideDetectionServerModelForScamDetectionDesktop (off by default, not in the Mac testing config)",
    "GeminiAntiscamProtectionMqlsLogging": "OptimizationGuideModelExecution, ModelQualityLogging",
    "GeminiInChromeUsageReporting": "Glic, ApiGlicPrivate (enterprise report of Gemini in Chrome use; nothing to report with Glic off)",
    "SyncGeminiThread": "none needed: off by default, not in the Mac testing config (and Darni's sync is off unless turned on)",
}
NOT_ON_MAC = ("ios/", "ash/", "chromeos/", "chrome/browser/flags/android/", "chrome/browser/android/")
PARENT_RULES = (
    (lambda n, p: p.startswith(NOT_ON_MAC), "not built for the Mac ({path})"),
    (lambda n, p: n.startswith("RemoteActorCredentialSharing"), "RemoteActorCredentialSharing"),
    (lambda n, p: "Actor" in n, "GlicActor (the actor framework runs only for Gemini's actor tasks)"),
    (lambda n, p: "Skills" in n, "SkillsEnabled"),
    (lambda n, p: "ContextualTasks" in n, "ContextualTasks, ContextualTasksRearchitecture, ApiContextualTasksPrivate"),
    (lambda n, p: "AiMode" in n, "AimEnabled"),
    (lambda n, p: "Glic" in n, "Glic, ApiGlicPrivate"),
    (lambda n, p: "Gemini" in n and "feature_engagement" in p, "Glic (in-product help for Gemini entry points)"),
    (lambda n, p: "Gemini" in n, "UNASSIGNED: review"),
)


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


def ai_private_apis(tree_names):
    """The tree's features that gate a private extension API of Chrome's AI, sorted."""
    return sorted(name for name in tree_names
                  if AI_PRIVATE_API.match(name) and any(word in name for word in AI_WORDS))


def wide_ai_names(tree_names):
    return sorted(name for name in tree_names if any(word in name for word in AI_WORDS_WIDE))


def parent_of(name, path):
    if name in PARENT_OVERRIDES:
        return PARENT_OVERRIDES[name]
    for test, parent in PARENT_RULES:
        if test(name, path):
            return parent.format(path=path)
    return "UNASSIGNED: review"


def read_baseline(path=BASELINE):
    """{name: parent} from the baseline TSV (lines starting with # are comments)."""
    if not path.is_file():
        return {}
    rows = [line.split("\t") for line in path.read_text().splitlines() if line and not line.startswith("#")]
    return {row[0]: row[3] if len(row) > 3 else "" for row in rows[1:]}


def wide_check(tree, no_ai, baseline):
    """(new names, stale baseline entries) for the wider guard. `tree` is {name: (path, line, default)}."""
    wide = wide_ai_names(tree)
    new = [name for name in wide if name not in no_ai and name not in KEPT and name not in baseline]
    stale = sorted(name for name in baseline if name not in tree or name in no_ai)
    return new, stale


def write_baseline(tree, no_ai, tree_version, path=BASELINE):
    lines = [f"# NA-01 wide AI-name baseline at {tree_version}: names with {', '.join(AI_WORDS_WIDE)} that Darni",
             "# does not turn off itself, each with the kill switch Darni turns off that keeps it from running.",
             "# Written by check_disabled_features_exist.py --write-baseline; security reviews it at each pin.",
             "name\tdefault\tdefined at\tparent kill switch"]
    for name in wide_ai_names(tree):
        if name in no_ai or name in KEPT:
            continue
        where, line, default = tree[name]
        lines.append(f"{name}\t{default}\t{where}:{line}\t{parent_of(name, where)}")
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text("\n".join(lines) + "\n")
    return len(lines) - 4


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--src", type=Path, default=ENGINE / "chromium/src")
    parser.add_argument("--write-baseline", action="store_true", help="rewrite docs/engine/NA-01/ai-feature-baseline.tsv")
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
    no_ai = {name for name, lists in names.items() if "noAIEngineFeatureNames" in lists}
    apis = ai_private_apis(lookup.features())
    not_off = [name for name in apis if name not in no_ai]
    for name in apis:
        print(f"AI private API {name:37} {'off (noAIEngineFeatureNames)' if name in no_ai else 'NOT OFF'}")
    version = (src / "chrome/VERSION").read_text().split() if (src / "chrome/VERSION").is_file() else []
    tree = ".".join(part.split("=")[1] for part in version) or str(src)
    if args.write_baseline:
        count = write_baseline(lookup.features(), no_ai, tree)
        print(f"check_disabled_features_exist: wrote {count} names to {BASELINE}")
    new, stale = wide_check(lookup.features(), no_ai, read_baseline())
    for name in new:
        print(f"AI name {name:45} NEW: not off, not kept, not in the baseline")
    for name in stale:
        print(f"AI name {name:45} STALE baseline entry (gone from the tree, or now off): remove it")
    if missing:
        print(f"\ncheck_disabled_features_exist: FAIL at {tree}: {len(missing)} of {len(names)} names "
              f"turned off are not defined: {', '.join(missing)}", file=sys.stderr)
    if not_off:
        print(f"\ncheck_disabled_features_exist: FAIL at {tree}: {len(not_off)} feature(s) gating a private "
              f"extension API of Chrome's AI are not in noAIEngineFeatureNames: {', '.join(not_off)} "
              "(security NA-01: each can load a component extension by itself)", file=sys.stderr)
    if new or stale:
        print(f"\ncheck_disabled_features_exist: FAIL at {tree}: {len(new)} new AI name(s) need security's ruling "
              f"(off, KEPT, or a reviewed baseline entry): {', '.join(new) or '-'}; {len(stale)} stale baseline "
              f"entr(ies): {', '.join(stale) or '-'}", file=sys.stderr)
    if missing or not_off or new or stale:
        return 1
    print(f"check_disabled_features_exist: PASS at {tree}: all {len(names)} names turned off are defined, "
          f"all {len(apis)} AI private API features are off, and every AI name is off, kept or baselined")
    return 0


if __name__ == "__main__":
    sys.exit(main())
