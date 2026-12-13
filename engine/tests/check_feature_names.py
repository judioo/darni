#!/usr/bin/env python3
"""Every engine feature Darni names on a command line must still be defined in the pinned tree.

A feature renamed or removed upstream is not an error to Chromium: `--enable-features=Gone` and
`--disable-features=Gone` are accepted and do nothing, so a protection the shell relies on would
silently stop. This reads the names from the shell's launch arguments
(shell/Sources/ReArc/Engine/ChromiumLaunchArguments.swift, the self-test's among them) and from
the engine tests' runner (run_c_abi.py) and the bridge's own list in ReArcEngineRun, and fails unless each is a BASE_FEATURE in
engine/chromium/src or a Blink runtime feature that has a base feature of its name
(runtime_enabled_features.json5). A parameter given with a feature (`Name:param/value`) must be a string in the
file that defines the feature's parameters.

Usage: check_feature_names.py [--src DIR] [--min-names N] [--also NAME ...] [--markdown]
  --src        the engine tree (chromium/src); default engine/chromium/src. release.sh passes the
               tree of the out dir it bundles.
  --min-names  fail unless at least N names were read: a reader that stops matching the shell's
               lists (as the `: [String]` annotation once did, silently) finds fewer
  --also       more names to look up (features the shell relies on by their default)
  --markdown   print a table (name, where it is passed, where it is defined, default)
Reads files only: no build, no launch, nothing written. Run it at every pin move."""
import argparse
import re
import subprocess
import sys
from pathlib import Path

ENGINE = Path(__file__).resolve().parents[1]
SRC = ENGINE / "chromium/src"
SHELL_ARGUMENTS = ENGINE.parent / "shell/Sources/ReArc/Engine/ChromiumLaunchArguments.swift"
RUNNER = Path(__file__).with_name("run_c_abi.py")
# The bridge turns features on itself, for every launch (ReArcEngineRun).
BRIDGE_RUN = SRC / "chrome/browser/rearc_bridge/rearc_engine_abi.mm"
NAME = r"[A-Z][A-Za-z0-9]+"


def shell_names(text):
    """{name: [where]} from the Swift source: the *FeatureNames arrays and the self-test's switches."""
    found = {}
    for match in re.finditer(r"static let (\w*[Ff]eatureNames)(?::\s*\[String\])?\s*=\s*\[(.*?)\]", text, re.S):
        for name in re.findall(r'"(%s)"' % NAME, match.group(2)):
            found.setdefault(name, []).append(match.group(1))
    # Literals joined into a switch outside those arrays (the self-test's).
    for match in re.finditer(r'static let (selfTest\w+)\s*=\s*(.*?)(?=\n\s*(?:///|static |\}))', text, re.S):
        for literal in re.findall(r'"((?:[^"\\]|\\.)*)"', match.group(2)):
            if literal.startswith("--"):
                continue
            for part in literal.split(","):
                feature = re.match(r"(%s)(?::|$)" % NAME, part)
                if feature:
                    found.setdefault(feature.group(1), []).append(match.group(1))
    return found


def runner_names(text):
    found = {}
    for match in re.finditer(r"--(enable|disable)-features=([A-Za-z0-9_,:/]+)", text):
        for part in match.group(2).split(","):
            feature = re.match(r"(%s)(?::|$)" % NAME, part)
            if feature:
                found.setdefault(feature.group(1), []).append("run_c_abi.py (%s)" % match.group(1))
    return found


def bridge_names(text):
    found = {}
    for match in re.finditer(r'std::string (enabled|disabled)_features\s*=\s*"([A-Za-z0-9_,]+)"', text):
        for name in match.group(2).split(","):
            found.setdefault(name, []).append("the bridge's ReArcEngineRun (%s)" % match.group(1))
    return found


def parameters(texts):
    """{feature: {param}} for `Feature:param/value/param/value` in any of the texts."""
    found = {}
    for text in texts:
        for match in re.finditer(r"(%s):((?:[a-z_0-9]+/[A-Za-z0-9_.]+/?)+)" % NAME, text):
            parts = match.group(2).strip("/").split("/")
            found.setdefault(match.group(1), set()).update(parts[0::2])
    return found


def grep(pattern, *paths):
    result = subprocess.run(["git", "-C", str(SRC), "grep", "-n", "-E", pattern, "--", *(paths or ("*.cc", "*.mm", "*.h"))],
                            capture_output=True, text=True)
    return [line for line in result.stdout.splitlines() if "/test/" not in line and "_unittest" not in line and "_browsertest" not in line]


_FEATURES = None

# The macros that define a base::Feature. Chromium 160 adds the country form
# (`BASE_FEATURE_WITH_COUNTRY_RESTRICTIONS(kName, base::FEATURE_ENABLED_FOR_COUNTRIES, "us")`,
# kAutofillAmbientAutofill is one) and files wrap it in their own `DEFINE_…FEATURE…(kName)`
# macros (components/sync, components/autofill): a reader that knows only `BASE_FEATURE(` takes
# such a feature for gone.
DEFINING_MACRO = r"(?:BASE_FEATURE(?:_WITH_COUNTRY_RESTRICTIONS)?|DEFINE_[A-Z_]*FEATURE[A-Z_]*)\("
# The same for `git grep -E` (POSIX: no `(?:`).
DEFINING_MACRO_GREP = r"(BASE_FEATURE(_WITH_COUNTRY_RESTRICTIONS)?|DEFINE_[A-Z_]*FEATURE[A-Z_]*)\("


def parse_definition(statement):
    """(name, default) of the feature a defining macro's statement defines, or None.
    default: on, off, by country (the country form: no country is known without a variations
    seed, so "enabled for" is off and "disabled for" is on), by platform (anything else)."""
    start = re.search(DEFINING_MACRO, statement)
    if not start:
        return None
    statement = statement[start.start():]
    statement = statement[:statement.index(";")] if ";" in statement else statement
    identifier = re.match(DEFINING_MACRO + r"\s*(k[A-Za-z0-9_]+)", statement)
    if not identifier:
        return None
    literal = re.match(DEFINING_MACRO + r'\s*k[A-Za-z0-9_]+\s*,\s*"([A-Za-z0-9_]+)"', statement)
    name = literal.group(1) if literal else identifier.group(1)[1:]
    if "FEATURE_ENABLED_FOR_COUNTRIES" in statement or "FEATURE_DISABLED_FOR_COUNTRIES" in statement:
        both = "FEATURE_ENABLED_FOR_COUNTRIES" in statement and "FEATURE_DISABLED_FOR_COUNTRIES" in statement
        return name, ("by platform" if both else
                      "by country (off with no country known)" if "FEATURE_ENABLED_FOR_COUNTRIES" in statement
                      else "by country (on with no country known)")
    on, off = "FEATURE_ENABLED_BY_DEFAULT" in statement, "FEATURE_DISABLED_BY_DEFAULT" in statement
    return name, "on" if on and not off else "off" if off and not on else "by platform"


def features():
    """{name: (file, line, default)} for every feature a defining macro defines in the tree: one
    pass over it."""
    global _FEATURES
    if _FEATURES is not None:
        return _FEATURES
    _FEATURES = {}
    texts = {}
    for hit in grep(DEFINING_MACRO_GREP):
        path, line = hit.split(":")[:2]
        if path not in texts:
            texts[path] = (SRC / path).read_text(errors="replace").splitlines()
        lines = texts[path]
        if lines[int(line) - 1].lstrip().startswith(("#define", "//")):
            continue
        parsed = parse_definition(" ".join(lines[int(line) - 1:int(line) + 12]))
        if parsed:
            _FEATURES.setdefault(parsed[0], (path, int(line), parsed[1]))
    # Blink's runtime features: each entry of runtime_enabled_features.json5 is also a
    # base::Feature of the same name (generated, so no BASE_FEATURE is checked in), unless it
    # says base_feature: "none" or names another one.
    blink = "third_party/blink/renderer/platform/runtime_enabled_features.json5"
    lines = (SRC / blink).read_text(errors="replace").splitlines()
    starts = [i for i, text in enumerate(lines) if re.match(r'\s*name:\s*"[A-Za-z0-9_]+",', text)]
    for index, start in enumerate(starts):
        block = "\n".join(lines[start:starts[index + 1] if index + 1 < len(starts) else len(lines)])
        name = re.match(r'\s*name:\s*"([A-Za-z0-9_]+)"', lines[start]).group(1)
        base = re.search(r'base_feature:\s*"([A-Za-z0-9_]+)"', block)
        if base and base.group(1) == "none":
            continue
        status = re.search(r'status:\s*"([a-z]+)"', block)
        default = "on" if status and status.group(1) == "stable" else "by platform" if re.search(r"status:\s*\{", block) else "off"
        _FEATURES.setdefault(base.group(1) if base else name, (blink, start + 1, default))
    return _FEATURES


def definition(name):
    """(file, line, default) of the feature's BASE_FEATURE, or None."""
    return features().get(name)


def main():
    global SRC, BRIDGE_RUN
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--src", type=Path, default=SRC)
    parser.add_argument("--min-names", type=int, default=0)
    parser.add_argument("--also", nargs="*", default=[])
    parser.add_argument("--markdown", action="store_true")
    args = parser.parse_args()
    SRC = args.src.resolve()
    BRIDGE_RUN = SRC / "chrome/browser/rearc_bridge/rearc_engine_abi.mm"
    swift = SHELL_ARGUMENTS.read_text()
    runner = RUNNER.read_text()
    names = shell_names(swift)
    for name, where in runner_names(runner).items():
        names.setdefault(name, []).extend(where)
    bridge = bridge_names(BRIDGE_RUN.read_text(errors="replace"))
    assert bridge, f"no feature list found in {BRIDGE_RUN} (the bridge names at least UseSCContentSharingPicker)"
    for name, where in bridge.items():
        names.setdefault(name, []).extend(where)
    for name in args.also:
        names.setdefault(name, []).append("relied on by default")
    if len(names) < args.min_names:
        print(f"check_feature_names: FAIL: read {len(names)} feature names, fewer than {args.min_names}: "
              "the reader no longer matches the shell's or the runner's lists", file=sys.stderr)
        return 1
    params = parameters([swift, runner])
    missing = []
    rows = []
    for name in sorted(names):
        where = ", ".join(dict.fromkeys(names[name]))
        found = definition(name)
        if not found:
            missing.append(f"{name} (passed in {where}) is not a BASE_FEATURE in the tree")
            rows.append((name, where, "NOT DEFINED", ""))
            continue
        path, line, default = found
        rows.append((name, where, f"{path}:{line}", default))
        for param in sorted(params.get(name, ())):
            directory = str(Path(path).parent)
            if not grep(r"\"%s\"" % param, directory + "/*"):
                missing.append(f"{name}: parameter {param} is not a string near {path}")
            else:
                rows.append((f"{name}: {param}", where, "parameter found near " + path, ""))
    if args.markdown:
        print("| Feature | Passed in | Defined at the pin | Default |\n|---|---|---|---|")
        for row in rows:
            print("| `%s` | %s | `%s` | %s |" % row)
    else:
        for row in rows:
            print("%-48s %-28s %s" % (row[0], row[3] and "default " + row[3], row[2]))
    if missing:
        print("\ncheck_feature_names: FAIL\n  " + "\n  ".join(missing), file=sys.stderr)
        return 1
    print(f"check_feature_names: PASS: {len(names)} feature names are defined in the tree")
    return 0


if __name__ == "__main__":
    sys.exit(main())
