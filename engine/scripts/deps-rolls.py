#!/usr/bin/env python3
"""Every sub-project revision a Chromium DEPS diff changes, from the diff itself (security PIN-159
addendum 15, 2026-12-03: the .56..59 record named the Dawn roll only and missed devtools-frontend
and WebRTC, read by hand). Reads `git diff OLD NEW -- DEPS` in the given src checkout and prints
one TSV line per changed revision: name, old revision, new revision. A revision is a 40-hex value
on a removed line paired with one on an added line under the same name: a `'<name>_revision'`
variable, or an inline `'<path>': Var(...) + '@' + '<rev>'` / `'<url>@<rev>'` entry.

usage: deps-rolls.py SRC OLD NEW   (exit 1 when a changed revision line cannot be paired)"""
import re
import subprocess
import sys

REV = re.compile(r"[0-9a-f]{40}")


def name_of(line, previous):
    """The name a revision line belongs to: its variable, its URL's repository, or the DEPS path
    of the entry it sits in (the nearest `'path': {` above it)."""
    if m := re.search(r"'([\w.-]+)_revision'\s*:", line):
        return m.group(1)
    m = re.search(r"'([^']+)'\s*:\s*Var\(", line) or re.search(r"'([^']+)'\s*:\s*'[^']*@", line)
    if m and m.group(1) != "url":
        return m.group(1)
    if m := re.search(r"Var\('(\w+)_git'\)\s*\+\s*'([^'@]+)", line):
        return f"{m.group(1)}{m.group(2).removesuffix('.git')}"
    if m := re.search(r"/([\w.-]+?)(?:\.git)?@", line):
        return m.group(1)
    return previous or "?"


def rolls(diff):
    removed, added, context = {}, {}, None
    for line in diff.splitlines():
        if line.startswith(("---", "+++", "@@")):
            continue
        body = line[1:]
        if m := re.search(r"^\s*'([^']+)'\s*:\s*\{", body):
            context = m.group(1)
        rev = REV.search(body)
        if not rev or line[:1] not in "+-":
            continue
        name = name_of(body, context)
        (added if line[0] == "+" else removed)[name] = rev.group(0)
    unpaired = sorted(set(removed) ^ set(added))
    return [(n, removed[n], added[n]) for n in sorted(set(removed) & set(added)) if removed[n] != added[n]], unpaired


def main():
    src, old, new = sys.argv[1:4]
    diff = subprocess.run(["git", "-C", src, "diff", old, new, "--", "DEPS"], capture_output=True, text=True, check=True).stdout
    found, unpaired = rolls(diff)
    for name, a, b in found:
        print(f"{name}\t{a}\t{b}")
    print(f"# {len(found)} sub-project roll(s) in DEPS {old}..{new}", file=sys.stderr)
    for name in unpaired:
        print(f"# UNPAIRED revision line for {name}: read the DEPS diff by hand", file=sys.stderr)
    sys.exit(1 if unpaired else 0)


if __name__ == "__main__":
    main()
