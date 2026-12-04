#!/usr/bin/env python3
"""The person's Darni data folder before and after a test copy ran (security QD-01).

  owner-data-watch.py snapshot --out FILE [--folder DIR]
  owner-data-watch.py compare --before FILE [--gone APP] [--timeout SECONDS] [--keep]

A test copy (the release self-test, a launch probe, the bench) keeps its files in a folder of
its own and never touches `~/Library/Application Support/ReArc`. `snapshot` takes that folder
as it is: the names at its top level and, for each plain file there, its size, modification
time, file number and SHA-256. `compare` takes it again and judges what differs. With `--gone
APP` it first waits until no process of that bundle is left, so the last look is after the
copy: a write after it cannot be the copy's. This is the look that decides; the self-test's
own (`SelfTestOwnerDataWatch`) is the early one, by the same rules.

What a change means (security MERGE-2bc5a20fe..cdf447605, decision 1):

- `window-session.json` and `sync-state.json` are saved by a running Darni of the person's by
  itself (the first whenever one of its windows is covered or uncovered or the desktop changes,
  which a test copy on the same screen causes). A change to one of them, while the process that
  holds the person's engine profile ran from before the first look to after the last, is
  reported (name, sizes, time) and does not fail.
- Every other change fails, and so does a change to either file when no such process ran
  throughout.

Read-only. Only the plain files directly in the folder are opened, for reading, never through
a link. Folders are listed by name and never looked into: nothing under `Chromium/`, the engine
profile, is opened. The one thing read there is where the link `SingletonLock` points (the
engine's own note of the process that holds the profile), which opens no file. Nothing in the
folder is written, moved, deleted or put back.

The snapshot file holds the files' digests, so it is made readable by its owner only, and
`compare` removes it (`--keep` leaves it). Contents are never printed.

`DARNI_OWNER_DATA_FOLDER` names another folder (tests never read the real one).

Exit status: 0 nothing failed; 1 a change that fails, or processes of the copy still running;
2 the first look cannot be read; 64 wrong usage.
"""
import argparse
import hashlib
import json
import os
from pathlib import Path
import stat
import subprocess
import sys
import time

ENGINE_FOLDER = "Chromium"
PROFILE_LOCK = "SingletonLock"
# The files a running Darni saves by itself while another app's windows come and go.
FILES_OF_A_RUNNING_DARNI = ("sync-state.json", "window-session.json")
# A file over this size is compared by size, time and file number only.
DIGEST_LIMIT = 256 * 1024 * 1024
PREFIX = "owner data:"


def default_folder():
    return os.environ.get("DARNI_OWNER_DATA_FOLDER") or str(Path.home() / "Library" / "Application Support" / "ReArc")


def digest(path):
    """SHA-256 of a plain file, read through a descriptor that follows no link; None if it cannot be read."""
    try:
        descriptor = os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_CLOEXEC)
    except OSError:
        return None
    sha = hashlib.sha256()
    try:
        with os.fdopen(descriptor, "rb") as handle:
            while True:
                chunk = handle.read(1 << 20)
                if not chunk:
                    break
                sha.update(chunk)
    except OSError:
        return None
    return sha.hexdigest()


def entries(folder):
    """The folder's top level by name, or None when there is no such folder. Only a plain file
    directly in the folder is opened, and never the engine profile's name."""
    try:
        names = os.listdir(folder)
    except OSError:
        return None
    found = {}
    for name in names:
        path = os.path.join(folder, name)
        try:
            info = os.lstat(path)
        except OSError:
            found[name] = {"file": False, "size": 0, "mtime_ns": 0, "ino": 0, "sha256": None}
            continue
        is_file = stat.S_ISREG(info.st_mode)
        entry = {"file": is_file, "size": info.st_size, "mtime_ns": info.st_mtime_ns, "ino": info.st_ino, "sha256": None}
        if is_file and name != ENGINE_FOLDER and info.st_size <= DIGEST_LIMIT:
            entry["sha256"] = digest(path)
        found[name] = entry
    return found


def lock_holder(target):
    """The process number at the end of the engine's lock target, "<host>-<pid>"."""
    digits = target.rsplit("-", 1)[-1] if "-" in target else ""
    if not digits.isascii() or not digits.isdigit() or len(digits) > 9 or int(digits) <= 1:
        return None
    return int(digits)


def started(pid):
    """When a process started, as ps says it; None when there is none with that number."""
    result = subprocess.run(["/bin/ps", "-o", "lstart=", "-p", str(pid)], capture_output=True, text=True, env={"LC_ALL": "C", "PATH": "/bin:/usr/bin"})
    text = " ".join(result.stdout.split())
    return text or None


def owner_process(folder, started=started):
    """The process that holds the engine profile in `folder`, from where the engine's own link
    there points. The link is read, never followed, and no file is opened."""
    try:
        target = os.readlink(os.path.join(folder, ENGINE_FOLDER, PROFILE_LOCK))
    except OSError:
        return None
    pid = lock_holder(target)
    if pid is None or pid == os.getpid():
        return None
    began = started(pid)
    return {"pid": pid, "started": began} if began else None


def clock(mtime_ns):
    return time.strftime("%H:%M:%S", time.localtime(mtime_ns / 1e9))


def printable(name):
    return "".join("?" if ord(c) < 32 or ord(c) == 127 else c for c in name)[:120]


def changes(before, after):
    """What differs: (name or None for the folder itself, text), sorted by name."""
    if before is None and after is None:
        return []
    if before is None:
        return [(None, "the folder itself was made")]
    if after is None:
        return [(None, "the folder itself is gone")]
    found = []
    for name in sorted(set(before) | set(after)):
        label = f'"{printable(name)}"'
        old, new = before.get(name), after.get(name)
        if old is None:
            detail = f" ({new['size']} bytes, written at {clock(new['mtime_ns'])})" if new["file"] else ""
            found.append((name, f"{label} is new{detail}"))
        elif new is None:
            found.append((name, f"{label} is gone"))
        elif not old["file"] and not new["file"]:
            continue
        elif old["file"] != new["file"]:
            found.append((name, f"{label} is no longer the kind of thing it was"))
        elif old["size"] != new["size"] or old["sha256"] != new["sha256"]:
            found.append((name, f"{label} has other contents ({old['size']} → {new['size']} bytes, written at {clock(new['mtime_ns'])})"))
        elif old["mtime_ns"] != new["mtime_ns"] or old["ino"] != new["ino"]:
            found.append((name, f"{label} was written again with the same contents ({new['size']} bytes, at {clock(new['mtime_ns'])})"))
    return found


def ran_throughout(owner_before, owner_after):
    return owner_before is not None and owner_before == owner_after


def judge(before, after, owner_before, owner_after):
    """(failures, reported). One of FILES_OF_A_RUNNING_DARNI that is a plain file in every look
    that has it, changed while the person's Darni ran throughout, is reported; all else fails."""
    failures, reported = [], []
    darni_ran = ran_throughout(owner_before, owner_after)
    for name, text in changes(before, after):
        looks = [look[name] for look in (before or {}, after or {}) if name in look] if name is not None else []
        plain = bool(looks) and all(entry["file"] for entry in looks)
        if darni_ran and plain and name in FILES_OF_A_RUNNING_DARNI:
            reported.append(text)
        else:
            failures.append(text)
    return failures, reported


def owner_line(owner_before, owner_after):
    if owner_before is None and owner_after is None:
        return "no Darni of the person's was running, before or after"
    if owner_before == owner_after:
        return f"the person's Darni (pid {owner_before['pid']}) ran from before the run to after it"
    if owner_after is None:
        return f"the person's Darni (pid {owner_before['pid']}) ended during the run"
    if owner_before is None:
        return f"a Darni of the person's (pid {owner_after['pid']}) started during the run"
    return f"the person's Darni was started again during the run (pid {owner_before['pid']}, then {owner_after['pid']})"


def processes():
    """(pid, parent pid, command) of every process."""
    result = subprocess.run(["/bin/ps", "-axo", "pid=,ppid=,command="], capture_output=True, text=True, env={"LC_ALL": "C", "PATH": "/bin:/usr/bin"})
    found = []
    for line in result.stdout.splitlines():
        parts = line.split(None, 2)
        if len(parts) == 3 and parts[0].isdigit() and parts[1].isdigit():
            found.append((int(parts[0]), int(parts[1]), parts[2]))
    return found


def copy_processes(app, owner, processes=processes):
    """The processes that run from inside the bundle `app`, without the person's own Darni and
    its helpers (when the person's copy is that very bundle)."""
    inside = app.rstrip("/") + "/Contents/"
    owner_pid = owner["pid"] if owner else None
    return sorted(pid for pid, parent, command in processes()
                  if command.startswith(inside) and pid != owner_pid and parent != owner_pid and pid != os.getpid())


def wait_until_gone(app, owner, timeout, processes=processes, sleep=time.sleep):
    """The copy's processes still alive after `timeout` seconds; empty when they have all gone."""
    deadline = time.monotonic() + timeout
    while True:
        left = copy_processes(app, owner, processes)
        if not left or time.monotonic() >= deadline:
            return left
        sleep(0.5)


def write_private(path, text):
    """A new file its owner alone can read; an older one of that name is replaced."""
    try:
        os.unlink(path)
    except FileNotFoundError:
        pass
    descriptor = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW, 0o600)
    with os.fdopen(descriptor, "w") as handle:
        handle.write(text)


def snapshot(arguments):
    look = {"version": 1, "folder": arguments.folder, "taken": time.time(), "entries": entries(arguments.folder),
            "owner": owner_process(arguments.folder)}
    write_private(arguments.out, json.dumps(look))
    names = look["entries"]
    count = "no such folder" if names is None else f"{len(names)} name(s), {sum(1 for e in names.values() if e['file'])} file(s)"
    print(f"{PREFIX} first look at {arguments.folder}: {count}; {owner_line(look['owner'], look['owner'])}")
    return 0


def compare(arguments):
    try:
        look = json.loads(Path(arguments.before).read_text())
        folder, before, owner_before = look["folder"], look["entries"], look["owner"]
        if look.get("version") != 1:
            raise ValueError("another version")
    except (OSError, ValueError, KeyError, TypeError) as error:
        print(f"{PREFIX} FAIL the first look {arguments.before} cannot be read ({error}): nothing can be said of the run", file=sys.stderr)
        return 2
    status = 0
    if arguments.gone:
        left = wait_until_gone(arguments.gone, owner_before, arguments.timeout)
        if left:
            print(f"{PREFIX} FAIL processes of {arguments.gone} are still running {arguments.timeout:g} s after the run "
                  f"(pid {', '.join(map(str, left))}): the last look would not be after the copy")
            status = 1
    after = entries(folder)
    owner_after = owner_process(folder)
    if not arguments.keep:
        try:
            os.unlink(arguments.before)
        except OSError:
            pass
    failures, reported = judge(before, after, owner_before, owner_after)
    who = owner_line(owner_before, owner_after)
    for text in reported:
        print(f"{PREFIX} NOTE {text}: {who}, which saves that file by itself")
    if failures:
        allowed = " and ".join(FILES_OF_A_RUNNING_DARNI)
        print(f"{PREFIX} FAIL the person's data folder {folder} changed during the run ({'; '.join(failures)}): a test copy writes "
              f"only to its own data folder (security QD-01). Only {allowed} may change, and only while the person's own Darni "
              f"runs throughout; {who}. Nothing was put back")
        return 1
    if status == 0:
        if before is None:
            print(f"{PREFIX} PASS there is no {folder}, before or after; {who}")
        else:
            files = sum(1 for entry in before.values() if entry["file"])
            same = "all" if not reported else f"{files - len(reported)} of them"
            print(f"{PREFIX} PASS {folder}: {len(before)} name(s) at its top level, {files} file(s), {same} with the same contents, "
                  f"size and time before and after{' the copy had gone' if arguments.gone else ''}; {who}")
    return status


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    commands = parser.add_subparsers(dest="command", required=True)
    first = commands.add_parser("snapshot")
    first.add_argument("--out", required=True)
    first.add_argument("--folder", default=default_folder())
    last = commands.add_parser("compare")
    last.add_argument("--before", required=True)
    last.add_argument("--gone", metavar="APP")
    last.add_argument("--timeout", type=float, default=60)
    last.add_argument("--keep", action="store_true")
    try:
        arguments = parser.parse_args(argv)
    except SystemExit as stop:
        return 64 if stop.code else 0
    return snapshot(arguments) if arguments.command == "snapshot" else compare(arguments)


if __name__ == "__main__":
    sys.exit(main())
