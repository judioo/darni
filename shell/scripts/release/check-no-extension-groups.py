#!/usr/bin/env python3
"""tab/116 (security MERGE-tab-116-shell-glue.md, must-fix): an extension's tab group is never
written to disk as a group, so an older build never reads it as the person's own and syncs it.

Usage: check-no-extension-groups.py DATA_DIR
  Reads DATA_DIR/sidebar.json and every DATA_DIR/Backups/sidebar-*.json, and fails when any holds
  an "extensionOwnerID" key. With --group-ids ID,..., it also fails when a file names one of those
  group IDs (the groups an extension made in the run that wrote the files). Reads only; launches
  nothing. Meant for throwaway data directories (the downgrade step), never the owner's."""
import json
import sys
from pathlib import Path


def walk(value, found):
    if isinstance(value, dict):
        if "extensionOwnerID" in value:
            found.append(value.get("id", "?"))
        for v in value.values():
            walk(v, found)
    elif isinstance(value, list):
        for v in value:
            walk(v, found)


def main():
    args = sys.argv[1:]
    ids = set()
    if "--group-ids" in args:
        at = args.index("--group-ids")
        ids = {x.strip().upper() for x in args[at + 1].split(",") if x.strip()}
        del args[at:at + 2]
    if len(args) != 1:
        sys.exit(__doc__)
    data = Path(args[0])
    files = [data / "sidebar.json", *sorted((data / "Backups").glob("sidebar-*.json"))]
    files = [f for f in files if f.exists()]
    if not files:
        sys.exit(f"check-no-extension-groups: no sidebar.json under {data}")
    failed = False
    for f in files:
        text = f.read_text(errors="replace")
        marked = []
        walk(json.loads(text), marked)
        named = sorted(i for i in ids if f"\"{i}\"" in text.upper())
        if marked or named:
            failed = True
            print(f"check-no-extension-groups: FAIL: {f}: marked {marked} named {named}", file=sys.stderr)
        else:
            print(f"check-no-extension-groups: PASS: {f.name}: no extension group, no mark")
    sys.exit(1 if failed else 0)


if __name__ == "__main__":
    main()
