#!/usr/bin/env python3
"""Every engine feature whose default depends on the country, and its state in Darni.

Since Chromium 160 a feature can be defined with a default by country:
`BASE_FEATURE_WITH_COUNTRY_RESTRICTIONS(kName, base::FEATURE_ENABLED_FOR_COUNTRIES, "us")` is on
only in the countries named, `FEATURE_DISABLED_FOR_COUNTRIES` is on everywhere else. The country
is the variations service's (`FeatureList::SetVariationCountry`, from the variations seed). Darni
has no seed, so there is no country: an "enabled for" feature is off and a "disabled for" feature
is ON, whatever the person's country. `--disable-features` and `--enable-features` still win
(`FeatureList::IsFeatureEnabledForOverrideState` reads the country only when nothing overrides).

Security's condition at the 160 pin (security/RULING-BUMP-160-first-inputs.md): every such
feature that is on in the Mac build and is AI, personal-context, wallet or sync goes on Darni's
off list, and each release candidate's record holds this list.

Usage: list_country_features.py --src <chromium src> [--framework <Chromium Framework binary>]
                                [--fail-on-new FILE]
  --src        the engine tree at the pin
  --framework  the release framework binary: says whether each name is in it (compiled in)
  --fail-on-new  a previous run's output: exit 1 if a feature that is on for the Mac with no
                 country and not on Darni's off lists is not in it (a new one to rule on)
Reads files only. The tree is read with the Mac's preprocessor conditions (`BUILDFLAG(IS_MAC)`
and the like); a condition this cannot decide is reported, both branches listed.

Columns: feature, default kind, countries, state with no country (Mac), Darni (off, named on, or
empty), in the binary, defined at."""
import argparse
import re
import subprocess
import sys
from pathlib import Path

ENGINE = Path(__file__).resolve().parents[1]
SHELL_ARGUMENTS = ENGINE.parent / "shell/Sources/ReArc/Engine/ChromiumLaunchArguments.swift"
OFF_LISTS = ("disabledEngineFeatureNames", "unshippedDisabledEngineFeatureNames", "noAIEngineFeatureNames")
ON_LISTS = ("persistedProfileFeatureNames", "enabledEngineFeatureNames")
# The platform of the release engine: an Apple silicon Mac.
BUILDFLAGS = {"IS_MAC": True, "IS_APPLE": True, "IS_POSIX": True, "IS_WIN": False, "IS_ANDROID": False,
              "IS_IOS": False, "IS_IOS_TVOS": False, "IS_CHROMEOS": False, "IS_LINUX": False, "IS_FUCHSIA": False,
              "IS_OZONE": False, "IS_BSD": False, "IS_DESKTOP_ANDROID": False}
NOT_ON_MAC = ("ios/", "ash/", "chromeos/", "android_webview/", "chrome/browser/android/",
              "chrome/browser/flags/android/", "components/autofill/ios/")
MACRO = "BASE_FEATURE_WITH_COUNTRY_RESTRICTIONS"


def shell_lists(text, lists):
    names = set()
    for list_name in lists:
        match = re.search(r"static let %s(?::\s*\[String\])?\s*=\s*\[(.*?)\]" % list_name, text, re.S)
        if match:
            names.update(re.findall(r'"([A-Za-z0-9_]+)"', match.group(1)))
    return names


def condition(expression):
    """True, False or None (cannot tell) for a preprocessor condition, on the Mac."""
    expression = re.sub(r"/\*.*?\*/|//.*", "", expression).strip()
    unknown = False

    def flag(match):
        nonlocal unknown
        value = BUILDFLAGS.get(match.group(1))
        if value is None:
            unknown = True
            return "False"
        return str(value)

    python = re.sub(r"BUILDFLAG\(\s*(\w+)\s*\)", flag, expression)
    python = python.replace("&&", " and ").replace("||", " or ")
    python = re.sub(r"!(?!=)", " not ", python)
    if unknown or not re.fullmatch(r"[\sA-Za-z()]*", python) or re.search(r"\b(?!True\b|False\b|and\b|or\b|not\b)[A-Za-z]+", python):
        return None
    try:
        return bool(eval(python, {"__builtins__": {}}))
    except Exception:
        return None


def mac_lines(text):
    """[(line number, line, certain)] of the lines a Mac build compiles; `certain` is False under
    a condition that could not be decided (the line is kept)."""
    out, stack = [], []   # stack of [taken so far, active now, certain]
    for number, line in enumerate(text.split("\n"), 1):
        stripped = line.strip()
        directive = re.match(r"#\s*(if|ifdef|ifndef|elif|else|endif)\b(.*)", stripped)
        if directive:
            kind, rest = directive.group(1), directive.group(2)
            if kind in ("if", "ifdef", "ifndef"):
                value = condition(rest) if kind == "if" else None
                stack.append([value is True, value is not False, value is not None])
            elif kind == "elif" and stack:
                value = condition(rest)
                top = stack[-1]
                top[1] = (not top[0]) and value is not False
                top[2] = top[2] and value is not None
                top[0] = top[0] or value is True
            elif kind == "else" and stack:
                top = stack[-1]
                top[1] = not top[0]
            elif kind == "endif" and stack:
                stack.pop()
            continue
        if all(level[1] for level in stack):
            out.append((number, line, all(level[2] for level in stack)))
    return out


def definitions(src):
    """[(name, kind, countries, path, line, certain)] for the Mac."""
    files = subprocess.run(["git", "-C", str(src), "grep", "-l", MACRO, "--", "*.cc", "*.mm", "*.h"],
                           capture_output=True, text=True).stdout.split()
    found = []
    for path in sorted(files):
        if path.startswith(NOT_ON_MAC) or "_unittest" in path or "/test/" in path or path.startswith("base/"):
            continue
        lines = mac_lines((src / path).read_text(errors="replace"))
        text = "\n".join(line for _, line, _ in lines)
        numbers = [number for number, _, _ in lines]
        certain = {number: ok for number, _, ok in lines}

        def where(offset):
            return numbers[text.count("\n", 0, offset)]

        # A file's own macro that wraps the country form: #define NAME(feature_name) MACRO(feature_name, STATE, countries)
        wrappers = {}
        for match in re.finditer(r"#\s*define\s+(\w+)\((\w+)\)((?:[^\n]*\\\n)*[^\n]*)", text):
            body = match.group(3).replace("\\\n", " ")
            inner = re.search(MACRO + r"\(\s*" + re.escape(match.group(2)) + r"\s*,\s*base::(FEATURE_\w+_FOR_COUNTRIES)\s*,(.*)\)", body, re.S)
            if inner:
                wrappers[match.group(1)] = (inner.group(1), " ".join(inner.group(2).split()))
        for match in re.finditer(MACRO + r"\(\s*(k\w+)\s*,\s*base::(FEATURE_\w+_FOR_COUNTRIES)\s*,([^;]*?)\)\s*;", text, re.S):
            line = where(match.start())
            found.append((match.group(1)[1:], match.group(2), " ".join(match.group(3).split()), path, line, certain[line]))
        for wrapper, (kind, countries) in wrappers.items():
            for match in re.finditer(r"(?m)^" + re.escape(wrapper) + r"\(\s*(k\w+)\s*\)\s*;", text):
                line = where(match.start())
                found.append((match.group(1)[1:], kind, countries + f" (through {wrapper})", path, line, certain[line]))
    return found


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--src", type=Path, required=True)
    parser.add_argument("--framework", type=Path)
    parser.add_argument("--fail-on-new", type=Path)
    args = parser.parse_args()
    shell = SHELL_ARGUMENTS.read_text()
    off, on = shell_lists(shell, OFF_LISTS), shell_lists(shell, ON_LISTS)
    binary = args.framework.read_bytes() if args.framework else None
    known = set()
    if args.fail_on_new:
        known = {line.split("\t")[0] for line in args.fail_on_new.read_text().splitlines() if line and not line.startswith("#")}
    rows, new = [], []
    for name, kind, countries, path, line, certain in definitions(args.src):
        state = "off" if kind == "FEATURE_ENABLED_FOR_COUNTRIES" else "ON"
        if not certain:
            state += " (under a condition this script cannot decide)"
        darni = "off (off list)" if name in off else "named on" if name in on else ""
        in_binary = "" if binary is None else ("yes" if name.encode() + b"\0" in binary else "no")
        rows.append((name, "enabled for" if kind == "FEATURE_ENABLED_FOR_COUNTRIES" else "disabled for", countries, state, darni, in_binary,
                     f"{path}:{line}"))
        if state.startswith("ON") and name not in off and name not in known:
            new.append(name)
    print("# feature\tdefault\tcountries\twith no country (Mac)\tDarni\tin the binary\tdefined at")
    for row in sorted(rows):
        print("\t".join(row))
    running = sorted(row[0] for row in rows if row[3].startswith("ON") and not row[4].startswith("off"))
    print(f"# {len(rows)} features with a default by country in the Mac build; on with no country and not off in Darni: "
          f"{', '.join(running) or 'none'}")
    if args.fail_on_new is not None and new:
        print(f"list_country_features: FAIL: on with no country, not on Darni's off lists and not in {args.fail_on_new.name}: "
              f"{', '.join(sorted(new))} (security rules on each)", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
