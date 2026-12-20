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

"Ran throughout" (security, GATE-FIX-BRIEF.md of the 2819 nightly): the same process number
and the same start time (`ps` lstart) at both looks, neither missing. A process keeps both
through an exec of another program, so the program counts as well. Each look keeps the path the
system gives for the program (proc_pidpath) and the CDHash the kernel holds for it
(running_program.py). That path is not fixed: Chromium's code-sign clone gives the running
program a second name (a hard link), and the system names whichever was looked up last. When the
two looks have the same number and start time:

- a CDHash at either look that differs from the other look's (or is missing there) fails: another
  program;
- the same path is the same process;
- another path is read again, up to 3 times 50 ms apart. A read that gives the first look's path
  again, while the start time is still the same, is the same process. Otherwise the CDHash the
  kernel holds now must equal the first look's: the same code, whatever its path says. Without a
  CDHash at the first look it fails.

Nothing is excused by a bundle identifier or a process name.

The journal save (security ruling 2026-12-07, RC-2026.1207-nightly.md). The person's Darni also
saves `sidebar.json` and `History.json` by itself, every few minutes, when it journals a change
that changed nothing. That save is reported and does not fail, only when all of this holds:

- `sidebar.json`, parsed as JSON at both looks, differs in `lastFlushedSequence` and
  `journalPersistedTail[].sequence` and `.timestamp` and in nothing else. Those three are taken
  out and must be numbers (the sequences whole, not negative); everything left must be the same
  data: every key, every value, the order of every list. The one thing that is no order: the
  sidebar's top-level dictionaries keyed by an id (DICTIONARY_KEYS) are written as flat lists
  `[key, value, key, value, …]` in the order of the dictionary's storage, which changes from
  save to save with no change to the data; those are compared as the same keys with the same
  values. Spaces and line breaks between JSON's tokens are not data. A number is compared as it
  is written (`1` is not `1.0`). A file with a key twice in one object, an escaped half of a
  UTF-16 pair, or nesting past DEPTH_LIMIT is not read at all. The self-test's look
  (`OwnerJournalSave`) does the same in each of these, and one set of cases holds both to it
  (`tests/fixtures/owner-journal`).
- No sequence fell, at least one rose, and an entry whose sequence rose carries a time within
  the run (from the first look to the last, SLACK seconds either side).
- `History.json` has the same bytes (it may have been written again).
- The process that holds the person's engine profile ran from before the first look to after
  the last, runs from PERSONS_APP (which calls itself PERSONS_BUNDLE_ID), and is no process of
  the copy (`--gone APP`). It runs from PERSONS_APP when the system's path for its program is
  inside PERSONS_APP/Contents/MacOS/, or when that path is another name of PERSONS_APP's main
  program file (the same device and file number: the code-sign clone's hard link) and the
  CDHash the kernel holds for the process is that file's on disk. The NOTE then says so. A copy
  of the same build elsewhere has the same CDHash and another file, and is not accepted.

The report names the fields with their numbers before and after, and no contents. Anything else
in either file fails as before. Of `sidebar.json` the first look keeps two digests and the
three fields' numbers, never its contents.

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
import importlib.util
import json
import math
import os
from pathlib import Path
import plistlib
import re
import stat
import subprocess
import sys
import time

# The look file is written by private_file.py, as every watch's is. Loaded by path: this script
# runs under `python3 -I`, which keeps its folder off sys.path.
_spec = importlib.util.spec_from_file_location("darni_private_file", Path(__file__).resolve().with_name("private_file.py"))
private_file = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(private_file)
# What a process runs, as the kernel says it: shared with prompt-window-watch.py.
_spec = importlib.util.spec_from_file_location("darni_running_program", Path(__file__).resolve().with_name("running_program.py"))
running_program = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(running_program)

ENGINE_FOLDER = "Chromium"
PROFILE_LOCK = "SingletonLock"
# The files a running Darni saves by itself while another app's windows come and go.
FILES_OF_A_RUNNING_DARNI = ("sync-state.json", "window-session.json")
# A file over this size is compared by size, time and file number only.
DIGEST_LIMIT = 256 * 1024 * 1024
PREFIX = "owner data:"

# The journal save.
SIDEBAR_FILE = "sidebar.json"
HISTORY_FILE = "History.json"
LAST_FLUSHED_KEY = "lastFlushedSequence"
TAIL_KEY = "journalPersistedTail"
SEQUENCE_KEY = "sequence"
TIMESTAMP_KEY = "timestamp"
# The top-level keys SidebarSnapshot declares as dictionaries keyed by a UUID: JSONEncoder writes
# each as a flat list of keys and values, in the dictionary's own order.
DICTIONARY_KEYS = frozenset((
    "autoArchiveThresholdByProfile", "boostLibrariesByProfileID", "capturesByID", "easelRefsByID", "foldersByID",
    "lastActiveSpaceByProfile", "selectionBySpace", "spaceContainers", "splitsByID", "tabsByID",
    "topAppsContainersByProfileID",
))
# A sidebar.json over this size is not parsed: a change to it is then no known save.
PARSE_LIMIT = 64 * 1024 * 1024
# Nor is one with lists and objects inside one another deeper than this.
DEPTH_LIMIT = 512
# Seconds a journal entry's time may lie outside the run: an entry is stamped when the change is
# made, and the file is written a moment later.
SLACK = 5.0
# Swift's Date is saved as seconds since 2001-01-01.
TIMESTAMP_EPOCH = 978307200.0
# Where the person's own Darni is installed, and what it calls itself (the bundle kept its first
# name and identifier through the rename).
PERSONS_APP = "/Applications/ReArc.app"
PERSONS_BUNDLE_ID = "com.rearc.browser"
WHOLE_NUMBER = re.compile(r"(0|[1-9][0-9]*)\Z")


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


# The journal save: one look at sidebar.json

class Number(str):
    """A JSON number, kept as it is written."""


class NotTheSidebar(ValueError):
    """Why a file is not the sidebar file the journal save's rule knows. Never a value from it."""


def _object(pairs):
    found = {}
    for key, value in pairs:
        if key in found:
            raise NotTheSidebar("it has a key twice in one object")
        found[key] = value
    return found


def _no_constant(name):
    raise ValueError(f"{name} is not JSON")      # NaN, Infinity: json reads them unless told not to


def _text(update, text):
    try:
        data = text.encode("utf-8")
    except UnicodeEncodeError:
        # An escaped half of a UTF-16 pair: json reads it, and it is no text.
        raise NotTheSidebar("it holds text that is not Unicode")
    update(b"s%d:" % len(data))
    update(data)


def _feed(update, value, depth=1):
    """One value in a fixed form: its kind and length, an object's keys in order, a list as it is.
    `depth` is how many lists and objects the value is inside, itself counted."""
    if isinstance(value, (list, dict)) and depth > DEPTH_LIMIT:
        raise NotTheSidebar("it cannot be read as JSON")
    if value is None:
        update(b"z")
    elif value is True:
        update(b"t")
    elif value is False:
        update(b"f")
    elif isinstance(value, Number):
        update(b"n" + value.encode("ascii") + b";")
    elif isinstance(value, str):
        _text(update, value)
    elif isinstance(value, list):
        update(b"[%d:" % len(value))
        for element in value:
            _feed(update, element, depth + 1)
        update(b"]")
    elif isinstance(value, dict):
        update(b"{%d:" % len(value))
        for key in sorted(value):
            _text(update, key)
            _feed(update, value[key], depth + 1)
        update(b"}")
    else:
        raise NotTheSidebar("it holds a value that is not JSON")


def _feed_dictionary_list(update, name, value):
    """A dictionary keyed by an id, written as [key, value, key, value, …]: its pairs in key order."""
    if not isinstance(value, list) or len(value) % 2:
        raise NotTheSidebar(f"{name} is no list of keys and values")
    keys = value[0::2]
    if any(type(key) is not str for key in keys) or len(set(keys)) != len(keys):
        raise NotTheSidebar(f"{name} is no list of keys and values, each key once")
    update(b"<%d:" % len(keys))
    for key, element in sorted(zip(keys, value[1::2]), key=lambda pair: pair[0]):
        _text(update, key)
        _feed(update, element, 3)     # inside the file's object and this list
    update(b">")


def _sequence(value):
    """A whole number that is not negative, written with no sign, fraction or exponent, and no
    more than 64 bits hold; else None."""
    if not isinstance(value, Number) or not WHOLE_NUMBER.match(value) or len(value) > 20:
        return None
    number = int(value)
    return number if number <= 0xFFFFFFFFFFFFFFFF else None


def _number(value):
    if not isinstance(value, Number):
        return None
    number = float(value)
    return number if math.isfinite(number) else None


def journal_look(data):
    """What a look keeps of sidebar.json's bytes: {"file_sha256", "rest_sha256", "last_flushed",
    "tail": [[sequence, timestamp], …]}, or {"unreadable": why}. `rest_sha256` is of the file's
    data without the three fields. The contents are not kept."""
    try:
        if len(data) > PARSE_LIMIT:
            raise NotTheSidebar(f"it is over {PARSE_LIMIT} bytes")
        try:
            root = json.loads(data.decode("utf-8"), parse_int=Number, parse_float=Number, parse_constant=_no_constant,
                              object_pairs_hook=_object)
        except NotTheSidebar:
            raise
        except (ValueError, RecursionError):
            raise NotTheSidebar("it cannot be read as JSON")
        if not isinstance(root, dict):
            raise NotTheSidebar("its JSON is not an object")
        flushed = _sequence(root.get(LAST_FLUSHED_KEY))
        if flushed is None:
            raise NotTheSidebar(f"it has no {LAST_FLUSHED_KEY} that is a whole number")
        entries = root.get(TAIL_KEY)
        if not isinstance(entries, list):
            raise NotTheSidebar(f"it has no {TAIL_KEY} list")
        tail = []
        for index, entry in enumerate(entries):
            sequence = _sequence(entry.get(SEQUENCE_KEY)) if isinstance(entry, dict) else None
            timestamp = _number(entry.get(TIMESTAMP_KEY)) if isinstance(entry, dict) else None
            if sequence is None or timestamp is None:
                raise NotTheSidebar(f"{TAIL_KEY}[{index}] has no {SEQUENCE_KEY} and {TIMESTAMP_KEY} that are numbers")
            tail.append([sequence, timestamp])
        rest = hashlib.sha256()
        update = rest.update
        keys = sorted(key for key in root if key != LAST_FLUSHED_KEY)
        update(b"{%d:" % len(keys))
        for key in keys:
            _text(update, key)
            if key == TAIL_KEY:
                update(b"[%d:" % len(entries))
                for entry in entries:
                    _feed(update, {name: value for name, value in entry.items() if name not in (SEQUENCE_KEY, TIMESTAMP_KEY)}, 3)
                update(b"]")
            elif key in DICTIONARY_KEYS:
                _feed_dictionary_list(update, key, root[key])
            else:
                _feed(update, root[key], 2)
        update(b"}")
        return {"file_sha256": hashlib.sha256(data).hexdigest(), "rest_sha256": rest.hexdigest(), "last_flushed": flushed, "tail": tail}
    except NotTheSidebar as problem:
        return {"unreadable": str(problem)}
    except RecursionError:
        return {"unreadable": "it cannot be read as JSON"}


def read_journal_look(folder, found):
    """sidebar.json in `folder` as the journal save's rule reads it; None when the look `found`
    no such plain file with a digest."""
    entry = (found or {}).get(SIDEBAR_FILE)
    if not entry or not entry["file"] or not entry["sha256"]:
        return None
    try:
        descriptor = os.open(os.path.join(folder, SIDEBAR_FILE), os.O_RDONLY | os.O_NOFOLLOW | os.O_CLOEXEC)
    except OSError:
        return {"unreadable": "it cannot be opened"}
    try:
        with os.fdopen(descriptor, "rb") as handle:
            if not stat.S_ISREG(os.fstat(handle.fileno()).st_mode):
                return {"unreadable": "it is no plain file"}
            data = handle.read(PARSE_LIMIT + 1)
    except OSError:
        return {"unreadable": "it cannot be read"}
    return journal_look(data)


def journal_verdict(was, now, began, ended):
    """(fields, None) when two looks differ in the three fields only, `fields` naming each one
    that moved with its number before and after; else (None, why). `began` and `ended` are the
    run, in seconds since 1970."""
    for look, when in ((was, "first"), (now, "last")):
        if look is None:
            return None, f"the {when} look did not read it"
        if "unreadable" in look:
            return None, f"at the {when} look {look['unreadable']}"
    if was["rest_sha256"] != now["rest_sha256"] or len(was["tail"]) != len(now["tail"]):
        return None, f"more than {LAST_FLUSHED_KEY} and {TAIL_KEY}'s {SEQUENCE_KEY} and {TIMESTAMP_KEY} differs in its data"
    moved = []
    if now["last_flushed"] < was["last_flushed"]:
        return None, f"{LAST_FLUSHED_KEY} fell ({was['last_flushed']} → {now['last_flushed']})"
    if now["last_flushed"] > was["last_flushed"]:
        moved.append(f"{LAST_FLUSHED_KEY} {was['last_flushed']} → {now['last_flushed']}")
    for index, (old, new) in enumerate(zip(was["tail"], now["tail"])):
        if old == new:
            continue
        name = f"{TAIL_KEY}[{index}]"
        if new[0] < old[0]:
            return None, f"{name}.{SEQUENCE_KEY} fell ({old[0]} → {new[0]})"
        if new[0] == old[0]:
            return None, f"{name}.{TIMESTAMP_KEY} moved ({old[1]!r} → {new[1]!r}) under the same {SEQUENCE_KEY} ({old[0]})"
        stamped = new[1] + TIMESTAMP_EPOCH
        if stamped < began - SLACK:
            return None, f"{name}.{TIMESTAMP_KEY} ({new[1]!r}) is {began - stamped:.1f} s before the run began"
        if stamped > ended + SLACK:
            return None, f"{name}.{TIMESTAMP_KEY} ({new[1]!r}) is {stamped - ended:.1f} s after the run ended"
        moved.append(f"{name}.{SEQUENCE_KEY} {old[0]} → {new[0]}")
        moved.append(f"{name}.{TIMESTAMP_KEY} {old[1]!r} → {new[1]!r}")
    if not moved:
        return None, "its bytes differ and no sequence rose: not a journal save"
    return ", ".join(moved), None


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


# The path of the file a process runs, as the system says it (proc_pidpath: the file itself, not
# the name the process was started under); None when there is none with that number.
executable = running_program.program_path
# The CDHash the kernel holds for a running process; None when there is none, or it is not valid.
cdhash = running_program.running_cdhash
cdhashes_on_disk = running_program.cdhashes_on_disk
file_identity = running_program.file_identity
main_executable = running_program.main_executable


def owner_process(folder, started=started, executable=executable, cdhash=cdhash):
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
    return {"pid": pid, "started": began, "executable": executable(pid), "cdhash": cdhash(pid)} if began else None


def bundle_identifier(app):
    """CFBundleIdentifier of the app at `app`, from its Info.plist; None when it cannot be read."""
    try:
        with open(os.path.join(app, "Contents", "Info.plist"), "rb") as handle:
            return plistlib.load(handle).get("CFBundleIdentifier")
    except Exception:
        return None


def persons_app(owner, copy=None, app=PERSONS_APP, identifier=PERSONS_BUNDLE_ID, bundle_identifier=bundle_identifier,
                cdhashes_on_disk=cdhashes_on_disk, file_identity=file_identity, main_executable=main_executable):
    """(why, note). `why` says why `owner` is not the person's own Darni, and is None when it is:
    it runs from `app`, that bundle calls itself `identifier`, and it is no process of the copy
    (the bundle `copy`). It runs from `app` when its program's path is in `app`/Contents/MacOS/,
    or another name of `app`'s main program file (the same file) while the CDHash the kernel
    holds for it (`owner["cdhash"]`) is that file's on disk; `note` then says so."""
    if owner is None:
        return "no process holds the person's engine profile", None
    path = owner.get("executable")
    who = f"the process that holds the person's engine profile (pid {owner['pid']})"
    if not path:
        return f"{who} does not say what it runs", None
    note = None
    if not path.startswith(app + "/Contents/MacOS/"):
        program = main_executable(app)
        if not running_program.runs_the_file(owner["pid"], path, program, running_cdhash=lambda pid: owner.get("cdhash"),
                                             cdhashes_on_disk=cdhashes_on_disk, file_identity=file_identity):
            return (f"{who} does not run from {app} (its program is {path}, which is not {app}'s program file with the "
                    f"CDHash on disk)"), None
        note = (f"running {app}'s program under another name ({path}: the same file, and the CDHash "
                f"{running_program.short(owner.get('cdhash'))} of that file on disk)")
    if copy and path.startswith(copy.rstrip("/") + "/"):
        return f"{who} is one of the copy's", None
    if bundle_identifier(app) != identifier:
        return f"{app} does not call itself {identifier}", None
    return None, note


def why_not_the_persons_app(owner, copy=None, **more):
    """persons_app's `why` alone."""
    return persons_app(owner, copy, **more)[0]


def clock(mtime_ns):
    return time.strftime("%H:%M:%S", time.localtime(mtime_ns / 1e9))


def printable(name):
    return "".join("?" if ord(c) < 32 or ord(c) == 127 else c for c in name)[:120]


OTHER_CONTENTS = "other contents"
WRITTEN_AGAIN = "written again"


def changes(before, after):
    """What differs: (name or None for the folder itself, text, kind), sorted by name. The kind
    is OTHER_CONTENTS or WRITTEN_AGAIN for a plain file read at both looks, else None."""
    if before is None and after is None:
        return []
    if before is None:
        return [(None, "the folder itself was made", None)]
    if after is None:
        return [(None, "the folder itself is gone", None)]
    found = []
    for name in sorted(set(before) | set(after)):
        label = f'"{printable(name)}"'
        old, new = before.get(name), after.get(name)
        if old is None:
            detail = f" ({new['size']} bytes, written at {clock(new['mtime_ns'])})" if new["file"] else ""
            found.append((name, f"{label} is new{detail}", None))
        elif new is None:
            found.append((name, f"{label} is gone", None))
        elif not old["file"] and not new["file"]:
            continue
        elif old["file"] != new["file"]:
            found.append((name, f"{label} is no longer the kind of thing it was", None))
        elif old["size"] != new["size"] or old["sha256"] != new["sha256"]:
            found.append((name, f"{label} has other contents ({old['size']} → {new['size']} bytes, written at {clock(new['mtime_ns'])})",
                          OTHER_CONTENTS if old["sha256"] and new["sha256"] else None))
        elif old["mtime_ns"] != new["mtime_ns"] or old["ino"] != new["ino"]:
            found.append((name, f"{label} was written again with the same contents ({new['size']} bytes, at {clock(new['mtime_ns'])})",
                          WRITTEN_AGAIN if new["sha256"] else None))
    return found


def ran_throughout(owner_before, owner_after, started=started, executable=executable, cdhash=cdhash, sleep=time.sleep):
    """Whether the two looks saw one process (the rule in the notes above): the same number and
    start time, the same program by its CDHash, and its path the same or read again."""
    if owner_before is None or owner_after is None:
        return False
    pid, began = owner_before["pid"], owner_before.get("started")
    if pid != owner_after["pid"] or not began or began != owner_after.get("started"):
        return False
    was = owner_before.get("cdhash")
    if (was or owner_after.get("cdhash")) and was != owner_after.get("cdhash"):
        return False
    path = owner_before.get("executable")
    if path and path == owner_after.get("executable"):
        return True
    for _ in range(running_program.RE_READS):
        sleep(running_program.RE_READ_PAUSE)
        if path and executable(pid) == path:
            return started(pid) == began
    return bool(was) and cdhash(pid) == was and started(pid) == began


def journal_save(before, after, darni_ran, journal):
    """Whether a change to sidebar.json's bytes is the journal save and nothing else: (fields,
    None) or (None, why). `journal` is {"before", "after": the looks of journal_look, "began",
    "ended": the run, "not_the_persons_app": why, or None}."""
    if not darni_ran:
        return None, "no Darni of the person's ran from before the run to after it"
    if journal is None:
        return None, "the file was not read as JSON"
    if journal["not_the_persons_app"]:
        return None, journal["not_the_persons_app"]
    # The digests are of the bytes each look judged: a save between the watch's read and this
    # rule's read of the same look is another file than the one compared.
    for look, entries_then, when in ((journal["before"], before, "first"), (journal["after"], after, "last")):
        if look and "unreadable" not in look and look["file_sha256"] != entries_then[SIDEBAR_FILE]["sha256"]:
            return None, f"it changed while the {when} look read it"
    return journal_verdict(journal["before"], journal["after"], journal["began"], journal["ended"])


def judge(before, after, owner_before, owner_after, journal=None, darni_ran=None):
    """(failures, reported). Reported, while the person's Darni ran throughout: one of
    FILES_OF_A_RUNNING_DARNI that is a plain file in every look that has it; and, with `journal`
    and the person's own app, sidebar.json changed in its journal's three numbers alone and
    History.json written again with the same bytes. All else fails. `darni_ran` is
    ran_throughout's answer when the caller has it."""
    failures, reported = [], []
    if darni_ran is None:
        darni_ran = ran_throughout(owner_before, owner_after)
    for name, text, kind in changes(before, after):
        looks = [look[name] for look in (before or {}, after or {}) if name in look] if name is not None else []
        plain = bool(looks) and all(entry["file"] for entry in looks)
        if darni_ran and plain and name in FILES_OF_A_RUNNING_DARNI:
            reported.append(text)
        elif name == SIDEBAR_FILE and kind == OTHER_CONTENTS:
            fields, why = journal_save(before, after, darni_ran, journal)
            if fields:
                reported.append(f"{text}, in its journal's numbers only ({fields})")
            else:
                failures.append(f"{text}; not the journal save of the person's Darni: {why}")
        elif darni_ran and plain and name == HISTORY_FILE and kind == WRITTEN_AGAIN and journal and not journal["not_the_persons_app"]:
            reported.append(text)
        else:
            failures.append(text)
    return failures, reported


def owner_line(owner_before, owner_after, same=None):
    """What the two looks saw. `same` is ran_throughout's answer (a look compared with itself
    when it is not given)."""
    if same is None:
        same = owner_before is not None and owner_before == owner_after
    if owner_before is None and owner_after is None:
        return "no Darni of the person's was running, before or after"
    if same:
        return f"the person's Darni (pid {owner_before['pid']}) ran from before the run to after it"
    if owner_after is None:
        return f"the person's Darni (pid {owner_before['pid']}) ended during the run"
    if owner_before is None:
        return f"a Darni of the person's (pid {owner_after['pid']}) started during the run"
    pid = owner_before["pid"]
    if pid == owner_after["pid"] and not (owner_before.get("started") and owner_after.get("started")):
        return f"the person's Darni (pid {pid}) has no start time at one of the looks, so it cannot be told from one started again"
    if pid == owner_after["pid"] and owner_before["started"] == owner_after["started"]:
        return (f"the person's Darni (pid {pid}, the same start time) runs another program than at the first look, or one that "
                f"could not be checked (CDHash {running_program.short(owner_before.get('cdhash'))}, then "
                f"{running_program.short(owner_after.get('cdhash'))})")
    return f"the person's Darni was started again during the run (pid {pid}, then {owner_after['pid']})"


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


def snapshot(arguments):
    look = {"version": 2, "folder": arguments.folder, "taken": time.time(), "entries": entries(arguments.folder)}
    look["sidebar"] = read_journal_look(arguments.folder, look["entries"])
    look["owner"] = owner_process(arguments.folder, started=started, executable=executable, cdhash=cdhash)
    private_file.write_private(arguments.out, json.dumps(look))
    names = look["entries"]
    count = "no such folder" if names is None else f"{len(names)} name(s), {sum(1 for e in names.values() if e['file'])} file(s)"
    print(f"{PREFIX} first look at {arguments.folder}: {count}; {owner_line(look['owner'], look['owner'])}")
    return 0


def compare(arguments):
    try:
        look = json.loads(Path(arguments.before).read_text())
        folder, before, owner_before = look["folder"], look["entries"], look["owner"]
        sidebar_before, began = look["sidebar"], float(look["taken"])
        if look.get("version") != 2:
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
    sidebar_after = read_journal_look(folder, after)
    owner_after = owner_process(folder, started=started, executable=executable, cdhash=cdhash)
    same = ran_throughout(owner_before, owner_after, started=started, executable=executable, cdhash=cdhash, sleep=time.sleep)
    ended = time.time()
    if not arguments.keep:
        try:
            os.unlink(arguments.before)
        except OSError:
            pass
    why, note = persons_app(owner_after, copy=arguments.gone, bundle_identifier=bundle_identifier, cdhashes_on_disk=cdhashes_on_disk,
                            file_identity=file_identity, main_executable=main_executable)
    journal = {"before": sidebar_before, "after": sidebar_after, "began": began, "ended": max(began, ended), "not_the_persons_app": why}
    failures, reported = judge(before, after, owner_before, owner_after, journal, darni_ran=same)
    who = owner_line(owner_before, owner_after, same) + (f", {note}" if same and note else "")
    for text in reported:
        print(f"{PREFIX} NOTE {text}: {who}, which saves that file by itself")
    if failures:
        allowed = " and ".join(FILES_OF_A_RUNNING_DARNI)
        print(f"{PREFIX} FAIL the person's data folder {folder} changed during the run ({'; '.join(failures)}): a test copy writes "
              f"only to its own data folder (security QD-01). Only {allowed} may change, and the sidebar's journal numbers "
              f"({LAST_FLUSHED_KEY}, {TAIL_KEY} {SEQUENCE_KEY} and {TIMESTAMP_KEY}) with the history file written again unchanged, "
              f"and only while the person's own Darni runs throughout; {who}. Nothing was put back")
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
