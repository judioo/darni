#!/usr/bin/env python3
"""Takes the self-test's lines out of the person's debugger.log (security QD-01).

  clean-selftest-debugger-log.py                       count only (the default); changes nothing
  clean-selftest-debugger-log.py --apply --owner-agreed  remove the lines
  clean-selftest-debugger-log.py --apply --owner-agreed --include-partial-fixtures
                                                       remove the partial runs' lines as well

Until 2026-12-04 every whole self-test appended thirteen lines to the person's
`~/Library/Application Support/ReArc/debugger.log`: the debugger sessions of its fixture
extension. This removes those lines and no others.

Which lines. A line of the log reads `<time> debugger <what> extension=<id> tab=<id> …`. The
fixture extension has no fixed id: the self-test writes it to a new folder each run,
`rearc-selftest-extensions-<UUID>/debugger` in the temporary directory, and Chromium names an
unpacked extension by its folder (the first 32 hex digits of the SHA-256 of the folder's real
path, written with a to p). So the ids are worked out here from the fixture folders that are
still in the temporary directory, by that rule, and never taken from the log. A line is
removed only when both hold:

- its extension id is the id of a fixture folder found on this Mac, and
- that id has exactly thirteen lines in the log, which is one whole self-test.

Everything else stays: an id with no fixture folder (it may be an extension of the person's
own), and any line this does not understand. A fixture folder macOS has already cleared away
leaves its lines in place. No switch reaches those lines.

Partial runs. A fixture id with another number of lines (a self-test that stopped early) is
attributed as surely as a whole run: its folder is on disk. Its lines stay unless
`--include-partial-fixtures` is given, and that switch is honoured only together with
`--apply --owner-agreed` (security MERGE-2bc5a20fe..cdf447605, addendum). The count lists each
such id with its number of lines, since an id named from a fixture folder is the self-test's,
not the person's.

When. Only with `--apply --owner-agreed`, which says the person was offered this and said yes,
and only while no Darni of theirs is running (the process the engine's `SingletonLock` names in
their profile folder is gone): a running Darni appends to the file. The file is replaced in one
step by a new one with the same mode, and the old one is first copied, readable by the person
only, to `~/Library/Caches/rearc-qa/qd01/` (`--backup-dir`).

Only counts are printed, and the ids of the partial runs' fixtures: no line, no tab, and no id
that is not a fixture's.

Exit status: 0 done, or counted; 1 refused (a Darni is running, no agreement, not a plain file
of this user's); 64 wrong usage.
"""
import argparse
import hashlib
import os
from pathlib import Path
import re
import stat
import subprocess
import sys
import tempfile
import time

FIXTURE_ROOT = re.compile(r"^rearc-selftest-extensions-[0-9A-Fa-f]{8}(-[0-9A-Fa-f]{4}){3}-[0-9A-Fa-f]{12}$")
# SelfTestExtensionFixture.write(): the debugger fixture's folder in the fixture root.
FIXTURE_FOLDER = "debugger"
# One whole self-test: the debugger step's attaches, stops, turn-off and detaches.
LINES_OF_A_WHOLE_RUN = 13
LINE = re.compile(r"^\S+ debugger \S+ extension=([a-p]{32})(?: |$)")
ENGINE_FOLDER = "Chromium"
PROFILE_LOCK = "SingletonLock"


def extension_id(folder):
    """Chromium's id of an unpacked extension in `folder` (crx_file::id_util::GenerateIdForPath):
    the first 32 hex digits of the SHA-256 of its real path, with a to p for 0 to f."""
    digest = hashlib.sha256(os.path.realpath(folder).encode()).hexdigest()[:32]
    return "".join(chr(ord("a") + int(digit, 16)) for digit in digest)


def fixture_ids(temporary):
    """The ids of the self-test's debugger fixtures whose folders are in `temporary`."""
    try:
        names = os.listdir(temporary)
    except OSError:
        return set()
    found = set()
    for name in names:
        folder = os.path.join(temporary, name, FIXTURE_FOLDER)
        if FIXTURE_ROOT.match(name) and os.path.isdir(folder) and not os.path.islink(os.path.join(temporary, name)):
            found.add(extension_id(folder))
    return found


def line_id(line):
    match = LINE.match(line)
    return match.group(1) if match else None


def plan(lines, fixtures, include_partial=False):
    """Which lines go. Returns (keep, counts): `keep` is one flag for each line. Only ids of
    fixture folders found on disk ever go: whole runs, and partial ones with `include_partial`."""
    per_id = {}
    for line in lines:
        found = line_id(line)
        if found is not None:
            per_id[found] = per_id.get(found, 0) + 1
    whole = {found for found, count in per_id.items() if found in fixtures and count == LINES_OF_A_WHOLE_RUN}
    partial = {found for found in per_id if found in fixtures and found not in whole}
    other = {found for found in per_id if found not in fixtures}
    going = whole | partial if include_partial else whole
    keep = [line_id(line) not in going for line in lines]
    counts = {
        "lines": len(lines),
        "whole_ids": len(whole), "whole_lines": sum(per_id[found] for found in whole),
        "partial_ids": len(partial), "partial_lines": sum(per_id[found] for found in partial),
        "other_ids": len(other), "other_lines": sum(per_id[found] for found in other),
        "unread_lines": sum(1 for line in lines if line_id(line) is None),
        "partial": sorted((found, per_id[found]) for found in partial),
        "going_lines": sum(per_id[found] for found in going),
    }
    return keep, counts


def running_darni(data_folder):
    """The process that holds the engine profile in `data_folder`, if it is alive; else None.
    The engine's link is read, never followed."""
    try:
        target = os.readlink(os.path.join(data_folder, ENGINE_FOLDER, PROFILE_LOCK))
    except OSError:
        return None
    digits = target.rsplit("-", 1)[-1] if "-" in target else ""
    if not digits.isascii() or not digits.isdigit() or len(digits) > 9 or int(digits) <= 1:
        return None
    result = subprocess.run(["/bin/ps", "-o", "pid=", "-p", digits], capture_output=True, text=True, env={"LC_ALL": "C", "PATH": "/bin:/usr/bin"})
    return int(digits) if result.stdout.strip() else None


def say(counts, fixtures_found, include_partial):
    print(f"fixture folders found in the temporary directory: {fixtures_found}")
    print(f"lines in the log: {counts['lines']}")
    print(f"  the self-test's, whole runs: {counts['whole_lines']} lines of {counts['whole_ids']} fixture ids "
          f"({LINES_OF_A_WHOLE_RUN} lines each)")
    partial_head = "the self-test's, partial runs" if include_partial else "kept unless --include-partial-fixtures"
    print(f"  {partial_head}: {counts['partial_lines']} lines of {counts['partial_ids']} fixture ids with another number of lines")
    for found, count in counts["partial"]:
        print(f"    fixture {found}: {count} lines")
    print(f"  kept: {counts['other_lines']} lines of {counts['other_ids']} ids that are no fixture found on this Mac")
    print(f"  kept: {counts['unread_lines']} lines that are not debugger session lines")


def main(argv=None):
    home = Path.home()
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--log", default=str(home / "Library" / "Application Support" / "ReArc" / "debugger.log"))
    parser.add_argument("--fixtures", default=tempfile.gettempdir(), help="where the self-test's fixture folders are (the temporary directory)")
    parser.add_argument("--backup-dir", default=str(home / "Library" / "Caches" / "rearc-qa" / "qd01"))
    parser.add_argument("--apply", action="store_true", help="remove the lines (the default only counts)")
    parser.add_argument("--owner-agreed", action="store_true", help="the person was offered this clean-up and agreed")
    parser.add_argument("--include-partial-fixtures", action="store_true",
                        help="with --apply --owner-agreed: remove the lines of fixture ids with another number of lines as well")
    try:
        arguments = parser.parse_args(argv)
    except SystemExit as stop:
        return 64 if stop.code else 0

    log = arguments.log
    try:
        info = os.lstat(log)
    except FileNotFoundError:
        print(f"there is no {log}: nothing to do")
        return 0
    if not stat.S_ISREG(info.st_mode) or info.st_uid != os.getuid():
        print(f"refused: {log} is not a plain file of this user's", file=sys.stderr)
        return 1
    with open(log, "rb") as handle:
        original = handle.read()
    lines = original.decode("utf-8", errors="surrogateescape").splitlines(keepends=True)
    fixtures = fixture_ids(arguments.fixtures)
    # Honoured only together with --apply --owner-agreed; a dry run with it only says what it would add.
    partial = arguments.include_partial_fixtures and arguments.apply and arguments.owner_agreed
    keep, counts = plan(lines, fixtures, include_partial=partial)
    say(counts, len(fixtures), partial)

    if not arguments.apply:
        print(f"dry run: nothing was changed. {counts['whole_lines']} lines would be removed with --apply --owner-agreed, "
              f"{counts['whole_lines'] + counts['partial_lines']} with --include-partial-fixtures as well, "
              "at a quit of the person's Darni.")
        return 0
    if not arguments.owner_agreed:
        print("refused: --apply needs --owner-agreed (the person is offered this clean-up; it is theirs to accept)", file=sys.stderr)
        return 1
    holder = running_darni(os.path.dirname(log))
    if holder is not None:
        print(f"refused: the person's Darni is running (pid {holder}) and appends to this file; run this at its quit", file=sys.stderr)
        return 1
    if counts["going_lines"] == 0:
        print("nothing to remove")
        return 0

    backup_dir = Path(arguments.backup_dir)
    backup_dir.mkdir(parents=True, exist_ok=True, mode=0o700)
    backup = backup_dir / f"debugger.log.{time.strftime('%Y%m%dT%H%M%S')}.{os.getpid()}"
    descriptor = os.open(backup, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW, 0o600)
    with os.fdopen(descriptor, "wb") as handle:
        handle.write(original)
    # The file must be what was read: a Darni started in between would have appended.
    after = os.lstat(log)
    if (after.st_size, after.st_mtime_ns, after.st_ino) != (info.st_size, info.st_mtime_ns, info.st_ino) or running_darni(os.path.dirname(log)) is not None:
        print("refused: the file changed, or a Darni started, while this ran; nothing was changed", file=sys.stderr)
        return 1
    kept = "".join(line for line, stays in zip(lines, keep) if stays).encode("utf-8", errors="surrogateescape")
    descriptor, temporary = tempfile.mkstemp(prefix=".debugger.log.", dir=os.path.dirname(log))
    try:
        with os.fdopen(descriptor, "wb") as handle:
            handle.write(kept)
            handle.flush()
            os.fsync(handle.fileno())
        os.chmod(temporary, stat.S_IMODE(info.st_mode))
        os.replace(temporary, log)
    except OSError:
        try:
            os.unlink(temporary)
        except OSError:
            pass
        raise
    print(f"removed {counts['going_lines']} lines; {counts['lines'] - counts['going_lines']} left. The file as it was: {backup}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
