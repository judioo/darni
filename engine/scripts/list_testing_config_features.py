#!/usr/bin/env python3
"""Every feature Chromium's testing config turns on for the Mac, with where it is defined and
which non-test sources read it (security NA-04: run at every pin, for security's review).

Darni's release engines apply testing/variations/fieldtrial_testing_config.json (an unbranded
build with no variations seed), so a study listing "mac" turns its first experiment's
enable_features on in every launch unless the shell's --disable-features names them
(shell/Sources/ReArc/Engine/ChromiumLaunchArguments.swift). NA-04 found two that way
(OmniboxEverywhere, Dictation); this lists all of them so none is found by chance again.

Usage: list_testing_config_features.py --src <chromium src> [--markdown] [--only-new-since FILE]
  --src             the engine tree (a checkout at the pin, with the overlay)
  --markdown        a Markdown table instead of TSV
  --only-new-since  a previous run's TSV: print only the features it did not list
The config's Mac disable_features are listed too (security NA-04 review, 12-02): a feature the
config turns off that is on by default in Chromium changes what Darni runs compared with Chrome
(CompressionDictionaryTransportRequireKnownRootCert was one); those rows say "FLAG default on".

Columns: feature, config (enables/disables), default in Chromium, study, off in Darni (yes/no),
named on in Darni (yes/no), defined at, readers (count), first readers.
Readers are non-test files that name the feature's k-symbol; a same-named symbol in another
namespace counts too (Dictation's kDictation in ash), so read the files, not only the count."""
import argparse
import json
import re
import subprocess
import sys
from pathlib import Path

ENGINE = Path(__file__).resolve().parents[1]
SHELL_ARGUMENTS = ENGINE.parent / "shell/Sources/ReArc/Engine/ChromiumLaunchArguments.swift"
LISTS = ("disabledEngineFeatureNames", "unshippedDisabledEngineFeatureNames", "noAIEngineFeatureNames")
TEST = re.compile(r"(_test|_unittest|_browsertest|_uitest|_fuzzer|_perftest|test_util|testing)(\.|_|/)|/test/|/tests/|/testing/|_test_[a-z]+\.")


def darni_off(text):
    names = set()
    for list_name in LISTS:
        match = re.search(r"static let %s(?::\s*\[String\])?\s*=\s*\[(.*?)\]" % list_name, text, re.S)
        if match:
            names.update(re.findall(r'"([A-Za-z0-9_]+)"', match.group(1)))
    return names


def mac_features(src, key="enable_features"):
    config = json.loads((src / "testing/variations/fieldtrial_testing_config.json").read_text())
    features = {}
    for study, configs in config.items():
        for entry in configs:
            if "mac" not in entry.get("platforms", []) or not entry.get("experiments"):
                continue
            for name in entry["experiments"][0].get(key, []):
                features.setdefault(name.split("<")[0], study)
    return features


def darni_on(text):
    names = set()
    for list_name in ("persistedProfileFeatureNames", "enabledEngineFeatureNames"):
        match = re.search(r"static let %s(?::\s*\[String\])?\s*=\s*\[(.*?)\]" % list_name, text, re.S)
        if match:
            names.update(re.findall(r'"([A-Za-z0-9_]+)"', match.group(1)))
    return names


def default_state(src, where):
    """on, off or by platform, from the BASE_FEATURE at path:line (it may span a few lines)."""
    path, _, number = where.rpartition(":")
    try:
        lines = (src / path).read_text(errors="replace").splitlines()
    except OSError:
        return "?"
    text = " ".join(lines[int(number) - 1:int(number) + 3])
    text = text[:text.find(";") + 1] if ";" in text else text
    if "FEATURE_ENABLED_FOR_COUNTRIES" in text:
        return "by country (off with no country known)"
    if "FEATURE_DISABLED_FOR_COUNTRIES" in text:
        return "by country (on with no country known)"
    if re.search(r"FEATURE_ENABLED_BY_DEFAULT|,\s*ENABLED\s*\)", text):
        return "on"
    if re.search(r"FEATURE_DISABLED_BY_DEFAULT|,\s*DISABLED\s*\)", text):
        return "off"
    return "by platform"


def git(src, *args):
    return subprocess.run(["git", "-C", str(src), *args], capture_output=True, text=True).stdout


def definitions(src):
    """name -> (symbol, file:line) for every BASE_FEATURE in the tree (both macro forms)."""
    found = {}
    # Chromium 160 adds BASE_FEATURE_WITH_COUNTRY_RESTRICTIONS (kAutofillAmbientAutofill is one).
    macro = r"BASE_FEATURE(_WITH_COUNTRY_RESTRICTIONS)?\("
    out = git(src, "grep", "-n", "-E", macro, "--", "*.cc", "*.mm", "*.h")
    for line in out.splitlines():
        path, number, code = line.split(":", 2)
        if code.lstrip().startswith(("#define", "//")):
            continue
        m = re.search(r'BASE_FEATURE(?:_WITH_COUNTRY_RESTRICTIONS)?\(\s*(k\w+)\s*,\s*(?:"(\w+)"\s*,)?', code)
        if not m:
            continue
        symbol, name = m.group(1), m.group(2) or m.group(1)[1:]
        found.setdefault(name, (symbol, f"{path}:{number}"))
    return found


def readers(src, symbols):
    """symbol -> sorted non-test files that name it, besides its definition."""
    patterns = Path("/dev/stdin")
    out = subprocess.run(["git", "-C", str(src), "grep", "-l", "-w", "-F", "-f", "-", "--", "*.cc", "*.mm", "*.h"],
                         input="\n".join(sorted(set(symbols))) + "\n", capture_output=True, text=True).stdout
    files = [f for f in out.splitlines() if not TEST.search(f)]
    by_symbol = {s: set() for s in symbols}
    wanted = set(symbols)
    for path in files:
        try:
            text = (src / path).read_text(errors="replace")
        except OSError:
            continue
        for token in set(re.findall(r"\bk[A-Z]\w+\b", text)) & wanted:
            by_symbol[token].add(path)
    return by_symbol


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--src", type=Path, required=True)
    parser.add_argument("--markdown", action="store_true")
    parser.add_argument("--only-new-since", type=Path)
    args = parser.parse_args()
    shell = SHELL_ARGUMENTS.read_text()
    enabled, disabled = mac_features(args.src), mac_features(args.src, "disable_features")
    off, on = darni_off(shell), darni_on(shell)
    defs = definitions(args.src)
    symbols = [defs[n][0] for n in {**enabled, **disabled} if n in defs]
    who = readers(args.src, symbols)
    seen = set()
    if args.only_new_since:
        old = [l.split("\t") for l in args.only_new_since.read_text().splitlines()[1:] if l and not l.startswith("#")]
        seen = {(c[1], c[0]) if len(c) > 6 and c[1] in ("enables", "disables") else c[0] for c in old}
    rows = []
    for kind, features in (("enables", enabled), ("disables", disabled)):
        for name in sorted(features):
            if (kind, name) in seen or name in seen:
                continue
            symbol, where = defs.get(name, ("", "not defined in this tree"))
            files = sorted(who.get(symbol, set()) - {where.split(":")[0]}) if symbol else []
            files = [f for f in files if not f.endswith(".h") or f.replace(".h", ".cc") not in files]
            default = default_state(args.src, where) if symbol else "-"
            if kind == "disables" and default == "on" and name not in on:
                default = "FLAG default on"
            rows.append((name, kind, default, features[name], "yes" if name in off else "no", "yes" if name in on else "no",
                         where, str(len(files)), ", ".join(files[:4])))
    head = ("feature", "config", "default in Chromium", "study", "off in Darni", "named on in Darni", "defined at", "readers",
            "first readers")
    if args.markdown:
        print("| " + " | ".join(head) + " |\n|" + "---|" * len(head))
        for r in rows:
            print("| " + " | ".join(c.replace("|", "/") for c in r) + " |")
    else:
        print("\t".join(head))
        for r in rows:
            print("\t".join(r))
    ons = [r for r in rows if r[1] == "enables"]
    offs = [r for r in rows if r[1] == "disables"]
    print(f"# {len(ons)} features the testing config turns on for Mac ({sum(r[4] == 'yes' for r in ons)} off in Darni);"
          f" {len(offs)} it turns off ({sum(r[2] == 'FLAG default on' for r in offs)} on by default in Chromium and not"
          f" named on by Darni); {sum(r[6] == 'not defined in this tree' for r in rows)} not defined in this tree",
          file=sys.stderr)


if __name__ == "__main__":
    sys.exit(main())
