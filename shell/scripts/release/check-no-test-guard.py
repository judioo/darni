#!/usr/bin/env python3
"""Release gate: no test-only pasteboard guard code in the bundle (security MERGE-c2519635d..fb43ed80b, Should 2).

shell/Sources/PasteboardTestGuard is linked into the test targets only. It replaces the general
pasteboard and fails or exits on a touch; in a shipped Darni it would break Copy and Paste or
quit the app. A link change could pull it into the app without any test noticing, so every
executable file in APP's Contents/MacOS and Contents/Frameworks (the Darni binary, the engine
framework, helpers, Sparkle) is read for the guard's names: its symbols, class names and
messages all contain MARKER. The app's own stand-in (PasteboardStandIn, used in runs that are
not the person's) is expected there and is not looked for.

Usage: check-no-test-guard.py APP
Reads files only: no launch, no network. Exit 0 clean, 1 found, 2 usage or unreadable bundle.
"""
import mmap
import sys
from pathlib import Path

MARKER = b"PasteboardTestGuard"
MACHO = {b"\xcf\xfa\xed\xfe", b"\xce\xfa\xed\xfe", b"\xca\xfe\xba\xbe", b"\xbe\xba\xfe\xca"}


def binaries(app):
    for folder in ("Contents/MacOS", "Contents/Frameworks"):
        root = app / folder
        if not root.is_dir():
            continue
        for path in sorted(root.rglob("*")):
            if path.is_symlink() or not path.is_file():
                continue
            with path.open("rb") as handle:
                if handle.read(4) in MACHO:
                    yield path


def holds(path):
    with path.open("rb") as handle:
        if path.stat().st_size == 0:
            return False
        with mmap.mmap(handle.fileno(), 0, access=mmap.ACCESS_READ) as data:
            return data.find(MARKER) >= 0


def main(argv):
    if len(argv) != 2:
        print(__doc__.strip().splitlines()[-3], file=sys.stderr)
        return 2
    app = Path(argv[1])
    if not (app / "Contents/MacOS").is_dir():
        print(f"check-no-test-guard: {app} is not an app bundle", file=sys.stderr)
        return 2
    read, found = 0, []
    for path in binaries(app):
        read += 1
        if holds(path):
            found.append(path.relative_to(app))
    if read == 0:
        print(f"check-no-test-guard: no executable file in {app}", file=sys.stderr)
        return 2
    if found:
        for path in found:
            print(f"check-no-test-guard: {path} holds {MARKER.decode()} (test-only code)", file=sys.stderr)
        return 1
    print(f"check-no-test-guard: {read} executable files, none with {MARKER.decode()}")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
