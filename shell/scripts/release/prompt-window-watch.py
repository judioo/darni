#!/usr/bin/env python3
"""The windows on this Mac before and after a test copy of Darni ran: did a prompt appear
(security PT-01, RC-2026.1214.2606)?

  prompt-window-watch.py snapshot --out FILE
  prompt-window-watch.py compare --before FILE [--own-app APP]… [--keep] [--twice FILE]
  prompt-window-watch.py run [--own-app APP]… -- COMMAND…
  prompt-window-watch.py list
  prompt-window-watch.py check-look FILE
  prompt-window-watch.py is-prompt-owner NAME…

A copy with the bundle identifier of the person's own Darni (the bundle that ships, the copies
of the upgrade checks) raises a privacy prompt (Local Network, Keychain, Touch ID, Accessibility)
or a Little Snitch alert that asks about their app, and an answer becomes theirs (security
QD-05). A verify copy's (an identifier of its own, verify-bundle.sh) asks about the copy, but it
is on their screen all the same. No run answers either; a run that raised one stops and says so
(security/RULING-verify-bundle-id-160-port.md). The checks before this one (`wl`, `ncalerts`, the app in front) did not
see the window that holds macOS's Local Network prompt: it belongs to UserNotificationCenter,
is not in front and is no notification. This reads the window server's own list of every
window: all layers, on screen and off, whoever owns it (CGWindowListCopyWindowInfo).

`snapshot` is the first look, taken before anything of the copy starts. `compare` is a later
look: it FAILS (status 77) and names each window that is new since the first look and

- belongs to a process that shows prompts (PROMPT_OWNERS: UserNotificationCenter,
  CoreServicesUIAgent, SecurityAgent, coreautha, universalAccessAuthWarn, Little Snitch Agent
  and any other Little Snitch process), by the owner's name or its program's name; or
- has Darni or ReArc in its title, in any case, unless the window belongs to a process of the
  run's own copy (`--own-app APP`: a program inside that bundle). The copy's own windows are
  no prompt; a prompt owner's window is never excused.

A window's program is the file its process runs as the system says it (proc_pidpath, through
running_program.py), read again up to 3 times 50 ms apart while it is empty. `ps`'s name for the
process (argv[0], the process's own choice, "(name)" when its arguments cannot be read) is kept
apart. It can name a prompt owner (that is stricter) and never excuses a window (security,
GATE-FIX-BRIEF.md of the 2819 nightly). The copy's process is excused when:

- its program's path, every link in it followed, is inside an own app; or
- its program's path is another name of an own app's main program file, with the CDHash the
  kernel holds for the process being that file's. Chromium's code-sign clone gives the main
  program of every running Darni a second name, a hard link in
  .../X/com.rearc.browser.code_sign_clone/, and the system may give that name.

An own app is a bundle (its Contents/MacOS/<CFBundleExecutable>), or a folder such as the
guard's attempt folder. In a folder, the bundles found in it count (FOLDER_DEPTH folders down,
no link followed, at most FOLDER_LIMIT folders). The same build anywhere else, the person's
Darni in /Applications or on its own clone included, has the same CDHash and another file, and
is not excused. A program that cannot be read is never excused.

A prompt window that was there at the first look (the person's, or an earlier run's left for
them) is "known": listed at every look and not failed. A known prompt owner's window that was
off screen and is now on screen, or has another size, fails too: it is not the window that
was looked at. One that is gone, moved or now off screen is said (NOTE) and does not fail.

`run` does both around COMMAND: the first look, COMMAND with DARNI_PROMPT_WATCH naming the look
(scripts/release/qa-start-guard.sh starts no copy without it), then the last look once COMMAND
has ended. Its status is COMMAND's, or 77 when a prompt window appeared. `compare --keep`
leaves the first look in place, for a look before every take of a long run. `list` is a look
now: it prints what a first look would keep, and writes nothing.

A NEW ALERT IN NOTIFICATION CENTRE fails too (status 77, at the first sight, `--twice` or not;
security N2, the on-screen run of 2026-12-21). macOS shows a permission request such as
"“Darni” Notifications" (Allow / Don't Allow) as a row inside Notification Centre's own window,
which was there at the first look, so the window rules above never see it. Each look counts
Notification Centre's alert-style rows (accessibility subrole AXNotificationCenterAlert) by
their identifiers; a row that was there at the first look is known, one that is gone is no
failure. They are read with the Accessibility permission of the app this runs in
(AXIsProcessTrusted, which raises no prompt); without it a look fails (status 4) rather than
pass unread.

Read-only. It reads the window list, the process list and Notification Centre's alert rows and
nothing else: no window or alert is clicked, closed, moved, answered or pictured. Of
Notification Centre it reads only the elements' subroles and children and an alert's
identifier, never its text. Of a window it keeps the number, the owner's process number and
name and, only for a window one of the rules names, its title, layer, place and size. No other
window's title is kept or printed.

Titles of other apps' windows are readable only with the Screen Recording permission of the app
this runs in (asked about with CGPreflightScreenCaptureAccess, which raises no prompt). Without
it the title rule checks nothing, so a look fails (status 3) rather than pass unread;
`--allow-unread-titles` runs the owner rule alone and says so in every line it prints.

The first look is written as owner-data-watch.py writes its own (private_file.py): a new
file only its owner can read, with a link or an older file at that name removed first.

`compare --twice FILE` is for a look that is repeated every few seconds while a copy runs
(scripts/release/screen-run-guard.sh, and nothing else): a NEW window of a prompt owner fails
only when it was also there at the look before this one. macOS shows a window of
CoreServicesUIAgent for a fraction of a second when a newly signed copy is first started (seen
twice in the trial run of 2026-12-14, docs/releases/next/guard-trial-1214.md); a prompt stays.
FILE remembers which such windows the look before saw (their numbers and owners' process
numbers, nothing else). A window seen for the first time is said (ONCE) and the look passes; the
same window at the next look fails as any prompt does. Only that one rule waits a look: a new
window that names Darni or ReArc, a known prompt owner's window that came on screen or changed
size, and a look that cannot be taken all fail at once, and no owner is excused. A FILE that
cannot be read is no memory: the look is then as strict as one without `--twice`. A look
without `--twice` (release.sh's after every step, every launcher's) fails at the first sight,
as before (security MERGE-eae75a852..4dbef5db2-pt-01-prompt-window-guard.md, addendum 2 (c)).

`DARNI_WINDOW_LIST_FILE` names a JSON file read in place of the window server and of Notification
Centre (tests: "nc_alerts" [{"id": …}…] and "alerts_readable"); every look then says FAKE, so
its lines cannot pass for a check. A window there gives "exe" for the
program's path, "ps_name" for `ps`'s name and "cdhash" for the kernel's CDHash: no process of
this Mac is read for it.

Two questions other scripts ask, so each rule is written once, here. Neither reads a window.
`check-look FILE`: is FILE a first look of this check (status 0) or not (2)?
scripts/release/qa-start-guard.sh asks it before a start. `is-prompt-owner NAME…`: is one of
the names a process that shows prompts, by the owner rule above (status 0, and the owner is
printed) or none of them (1)? scripts/release/screen-run-guard.sh asks it about the app in
front, with the app's name and its program's.

A Python check that starts a copy loads this file by path and calls `reexec_under_watch()`:
with no first look in the environment the check runs again under `run`, both under `python3 -I`.

Exit status: 0 no new prompt window; 77 a new prompt window (or a known one that changed);
2 the window list or the first look could not be read; 3 titles could not be read; 4 Notification
Centre's alerts could not be read; 64 wrong usage. `run`: COMMAND's status when it is not one of those.
"""
import argparse
import ctypes
import importlib.util
import json
import os
from pathlib import Path
import signal
import subprocess
import sys
import tempfile
import time

# The look file is written by private_file.py, as every watch's is. Loaded by path: this script
# runs under `python3 -I`, which keeps its folder off sys.path.
_spec = importlib.util.spec_from_file_location("darni_private_file", Path(__file__).resolve().with_name("private_file.py"))
private_file = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(private_file)
# What a process runs, as the kernel says it: shared with owner-data-watch.py.
_spec = importlib.util.spec_from_file_location("darni_running_program", Path(__file__).resolve().with_name("running_program.py"))
running_program = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(running_program)

PREFIX = "prompt windows:"
MARK = "darni prompt window look"
MARK_ONCE = "darni prompt windows seen once"
# The processes that show macOS's permission, Keychain and sign-in prompts, and Little Snitch's
# connection alert; compared without case, with the window owner's name and its program's name.
PROMPT_OWNERS = ("UserNotificationCenter", "CoreServicesUIAgent", "SecurityAgent", "coreautha",
                 "universalAccessAuthWarn", "Little Snitch Agent")
# Any Little Snitch process: the alert's owner has had more than one name.
PROMPT_OWNER_PREFIXES = ("Little Snitch",)
TITLE_WORDS = ("Darni", "ReArc")
TITLE_LIMIT = 120
STATUS_PROMPT = 77
# A window whose program cannot be read is looked at again this many times, this far apart (security
# fc8968773, RC 2926 attempt 2): it passes only when its process answers ESRCH and no window of it remains.
RE_LOOKS = 2
RE_LOOK_PAUSE = 0.25
STATUS_UNREAD = 2
STATUS_TITLES = 3
STATUS_ALERTS = 4
# Notification Centre's alert-style rows (security N1/N2, the on-screen run of 2026-12-21): a
# permission request such as "“Darni” Notifications" (Allow / Don't Allow) is a row inside
# Notification Centre's own window, which was there at the first look, so no window is new.
NOTIFICATION_CENTRE = "/System/Library/CoreServices/NotificationCenter.app/Contents/MacOS/NotificationCenter"
ALERT_SUBROLE = "AXNotificationCenterAlert"
ALERT_DEPTH = 12
ALERT_LIMIT = 5000
ENVIRONMENT_LOOK = "DARNI_PROMPT_WATCH"
ENVIRONMENT_FAKE = "DARNI_WINDOW_LIST_FILE"
# How far into a folder given as an own app its bundles are looked for (running_program.py's).
FOLDER_DEPTH = running_program.FOLDER_DEPTH
FOLDER_LIMIT = running_program.FOLDER_LIMIT

program_path = running_program.program_path
running_cdhash = running_program.running_cdhash
cdhashes_on_disk = running_program.cdhashes_on_disk
file_identity = running_program.file_identity
# The run's own apps: one rule, running_program.py's, for this watch and screen-run-guard.sh.
inside = running_program.inside
own_programs = running_program.own_programs


class Unreadable(Exception):
    pass


# --- the window server's list -------------------------------------------------------------

class _Rect(ctypes.Structure):
    _fields_ = [("x", ctypes.c_double), ("y", ctypes.c_double), ("width", ctypes.c_double), ("height", ctypes.c_double)]


def _frameworks():
    cf = ctypes.CDLL("/System/Library/Frameworks/CoreFoundation.framework/CoreFoundation")
    cg = ctypes.CDLL("/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics")
    pointer, index = ctypes.c_void_p, ctypes.c_long
    cg.CGWindowListCopyWindowInfo.restype = pointer
    cg.CGWindowListCopyWindowInfo.argtypes = [ctypes.c_uint32, ctypes.c_uint32]
    cg.CGRectMakeWithDictionaryRepresentation.restype = ctypes.c_bool
    cg.CGRectMakeWithDictionaryRepresentation.argtypes = [pointer, ctypes.POINTER(_Rect)]
    cg.CGPreflightScreenCaptureAccess.restype = ctypes.c_bool
    cg.CGPreflightScreenCaptureAccess.argtypes = []
    cf.CFArrayGetCount.restype = index
    cf.CFArrayGetCount.argtypes = [pointer]
    cf.CFArrayGetValueAtIndex.restype = pointer
    cf.CFArrayGetValueAtIndex.argtypes = [pointer, index]
    cf.CFDictionaryGetValue.restype = pointer
    cf.CFDictionaryGetValue.argtypes = [pointer, pointer]
    cf.CFGetTypeID.restype = ctypes.c_ulong
    cf.CFGetTypeID.argtypes = [pointer]
    for name in ("CFStringGetTypeID", "CFNumberGetTypeID", "CFBooleanGetTypeID", "CFDictionaryGetTypeID", "CFArrayGetTypeID"):
        getattr(cf, name).restype = ctypes.c_ulong
        getattr(cf, name).argtypes = []
    cf.CFStringGetLength.restype = index
    cf.CFStringGetLength.argtypes = [pointer]
    cf.CFStringGetMaximumSizeForEncoding.restype = index
    cf.CFStringGetMaximumSizeForEncoding.argtypes = [index, ctypes.c_uint32]
    cf.CFStringGetCString.restype = ctypes.c_bool
    cf.CFStringGetCString.argtypes = [pointer, ctypes.c_char_p, index, ctypes.c_uint32]
    cf.CFNumberGetValue.restype = ctypes.c_bool
    cf.CFNumberGetValue.argtypes = [pointer, index, ctypes.c_void_p]
    cf.CFBooleanGetValue.restype = ctypes.c_bool
    cf.CFBooleanGetValue.argtypes = [pointer]
    cf.CFRelease.restype = None
    cf.CFRelease.argtypes = [pointer]
    return cf, cg


def read_window_server():
    """Every window the window server knows, as dictionaries, and whether titles can be read.

    kCGWindowListOptionAll (0) from no window (kCGNullWindowID, 0): on screen and off, every
    layer, every owner. Only this call, the permission question and CoreFoundation's getters."""
    cf, cg = _frameworks()
    utf8, sint64 = 0x08000100, 4
    string_type, number_type, boolean_type = cf.CFStringGetTypeID(), cf.CFNumberGetTypeID(), cf.CFBooleanGetTypeID()
    dictionary_type, array_type = cf.CFDictionaryGetTypeID(), cf.CFArrayGetTypeID()

    def key(name):
        return ctypes.c_void_p.in_dll(cg, name)

    def text(value):
        if not value or cf.CFGetTypeID(value) != string_type:
            return ""
        size = cf.CFStringGetMaximumSizeForEncoding(cf.CFStringGetLength(value), utf8) + 1
        buffer = ctypes.create_string_buffer(size)
        if not cf.CFStringGetCString(value, buffer, size, utf8):
            return ""
        return buffer.value.decode("utf-8", "replace")

    def whole(value):
        if not value or cf.CFGetTypeID(value) != number_type:
            return None
        number = ctypes.c_int64()
        if not cf.CFNumberGetValue(value, sint64, ctypes.byref(number)):
            return None
        return number.value

    keys = {name: key(name) for name in ("kCGWindowNumber", "kCGWindowOwnerPID", "kCGWindowOwnerName", "kCGWindowName",
                                         "kCGWindowLayer", "kCGWindowBounds", "kCGWindowIsOnscreen")}
    array = cg.CGWindowListCopyWindowInfo(0, 0)
    if not array:
        raise Unreadable("the window server gave no window list (no window session here?)")
    try:
        if cf.CFGetTypeID(array) != array_type:
            raise Unreadable("the window list is not a list")
        windows = []
        for position in range(cf.CFArrayGetCount(array)):
            entry = cf.CFArrayGetValueAtIndex(array, position)
            if not entry or cf.CFGetTypeID(entry) != dictionary_type:
                raise Unreadable(f"entry {position} of the window list is not a dictionary")
            number = whole(cf.CFDictionaryGetValue(entry, keys["kCGWindowNumber"]))
            pid = whole(cf.CFDictionaryGetValue(entry, keys["kCGWindowOwnerPID"]))
            if number is None or pid is None:
                raise Unreadable(f"entry {position} of the window list has no window number or no owner")
            bounds = [0, 0, 0, 0]
            rect, rect_entry = _Rect(), cf.CFDictionaryGetValue(entry, keys["kCGWindowBounds"])
            if rect_entry and cf.CFGetTypeID(rect_entry) == dictionary_type \
                    and cg.CGRectMakeWithDictionaryRepresentation(rect_entry, ctypes.byref(rect)):
                bounds = [round(rect.x), round(rect.y), round(rect.width), round(rect.height)]
            shown = cf.CFDictionaryGetValue(entry, keys["kCGWindowIsOnscreen"])
            windows.append({
                "id": number, "pid": pid,
                "owner": text(cf.CFDictionaryGetValue(entry, keys["kCGWindowOwnerName"])),
                "title": text(cf.CFDictionaryGetValue(entry, keys["kCGWindowName"])),
                "layer": whole(cf.CFDictionaryGetValue(entry, keys["kCGWindowLayer"])) or 0,
                "bounds": bounds,
                "onscreen": bool(shown and cf.CFGetTypeID(shown) == boolean_type and cf.CFBooleanGetValue(shown)),
            })
    finally:
        cf.CFRelease(array)
    return windows, bool(cg.CGPreflightScreenCaptureAccess())


def _cf_text(cf, value):
    if not value or cf.CFGetTypeID(value) != cf.CFStringGetTypeID():
        return ""
    size = cf.CFStringGetMaximumSizeForEncoding(cf.CFStringGetLength(value), 0x08000100) + 1
    buffer = ctypes.create_string_buffer(size)
    if not cf.CFStringGetCString(value, buffer, size, 0x08000100):
        return ""
    return buffer.value.decode("utf-8", "replace")


def read_notification_alerts(names):
    """The alert-style rows Notification Centre shows now: (identities, readable). An identity is
    the row's AXIdentifier ("" when it has none). Only two attributes are read of any element,
    AXSubrole and AXChildren, and AXIdentifier of an alert: never its text, and nothing is
    pressed. Not readable without the Accessibility permission of the app this runs in
    (AXIsProcessTrusted, which raises no prompt). `names` is programs()'s list: Notification
    Centre is the process whose program, as the system says it, is NOTIFICATION_CENTRE."""
    cf, _ = _frameworks()
    ax = ctypes.CDLL("/System/Library/Frameworks/ApplicationServices.framework/ApplicationServices")
    pointer = ctypes.c_void_p
    ax.AXIsProcessTrusted.restype = ctypes.c_bool
    ax.AXIsProcessTrusted.argtypes = []
    ax.AXUIElementCreateApplication.restype = pointer
    ax.AXUIElementCreateApplication.argtypes = [ctypes.c_int]
    ax.AXUIElementCopyAttributeValue.restype = ctypes.c_int32
    ax.AXUIElementCopyAttributeValue.argtypes = [pointer, pointer, ctypes.POINTER(pointer)]
    ax.AXUIElementSetMessagingTimeout.restype = ctypes.c_int32
    ax.AXUIElementSetMessagingTimeout.argtypes = [pointer, ctypes.c_float]
    cf.CFStringCreateWithCString.restype = pointer
    cf.CFStringCreateWithCString.argtypes = [pointer, ctypes.c_char_p, ctypes.c_uint32]
    if not ax.AXIsProcessTrusted():
        return [], False
    keys = {name: cf.CFStringCreateWithCString(None, name.encode(), 0x08000100) for name in ("AXSubrole", "AXChildren", "AXIdentifier")}
    array_type = cf.CFArrayGetTypeID()
    found, visited = [], [0]

    def copy(element, name):
        value = pointer()
        return value.value if ax.AXUIElementCopyAttributeValue(element, keys[name], ctypes.byref(value)) == 0 else None

    def walk(element, depth):
        visited[0] += 1
        if visited[0] > ALERT_LIMIT:
            raise Unreadable(f"Notification Centre has more than {ALERT_LIMIT} elements: its alerts were not all read")
        subrole = copy(element, "AXSubrole")
        if subrole:
            is_alert = _cf_text(cf, subrole) == ALERT_SUBROLE
            cf.CFRelease(subrole)
            if is_alert:
                identifier = copy(element, "AXIdentifier")
                found.append(_cf_text(cf, identifier))
                if identifier:
                    cf.CFRelease(identifier)
                return
        if depth >= ALERT_DEPTH:
            return
        children = copy(element, "AXChildren")
        if not children:
            return
        try:
            if cf.CFGetTypeID(children) == array_type:
                for position in range(cf.CFArrayGetCount(children)):
                    child = cf.CFArrayGetValueAtIndex(children, position)
                    if child:
                        walk(child, depth + 1)
        finally:
            cf.CFRelease(children)

    try:
        for pid in sorted(pid for pid, name in names.items() if name.endswith("NotificationCenter")):
            if program_path(pid) != NOTIFICATION_CENTRE:
                continue
            application = ax.AXUIElementCreateApplication(pid)
            if not application:
                continue
            try:
                ax.AXUIElementSetMessagingTimeout(application, ctypes.c_float(2.0))
                walk(application, 0)
            finally:
                cf.CFRelease(application)
    finally:
        for key in keys.values():
            cf.CFRelease(key)
    return found, True


def programs():
    """{process number: `ps`'s name for it}, from one `ps`: the name it was started under
    (argv[0]), or "(name)" when its arguments cannot be read. A name, not a verified program."""
    listing = subprocess.run(["/bin/ps", "-axo", "pid=,comm="], capture_output=True, text=True, timeout=30)
    if listing.returncode != 0:
        raise Unreadable("the process list could not be read")
    found = {}
    for line in listing.stdout.splitlines():
        parts = line.strip().split(None, 1)
        if len(parts) == 2 and parts[0].isdigit():
            found[int(parts[0])] = parts[1]
    return found


def look():
    """One look: {"fake": path or None, "titles_readable": bool, "windows": [window…], "alerts":
    [identity…] (read_notification_alerts), "alerts_readable": bool}, each window
    with "id", "pid", "owner", "exe" (its program as the system says it, "" when it cannot be
    read), "ps_name" (`ps`'s name for its process), "title", "layer", "bounds" [x, y, width,
    height], "onscreen". A window of a made-up list also has "cdhash"."""
    fake = os.environ.get(ENVIRONMENT_FAKE)
    if fake:
        try:
            global _FAKE_LOOKS
            with open(fake, encoding="utf-8") as handle:
                first = json.load(handle)
            # A made-up list may hold later looks ("then", window_fakes.then): the n-th look of this run
            # of the watch takes the n-th state, and the last one stays.
            states = [first] + list(first.get("then", []))
            data = {**first, **states[min(_FAKE_LOOKS, len(states) - 1)]}
            _FAKE_LOOKS += 1
            gone_pids = [int(pid) for pid in data.get("gone_pids", [])]
            windows = [{"id": int(w["id"]), "pid": int(w.get("pid", 0)), "owner": str(w.get("owner", "")),
                        "exe": str(w.get("exe", "")), "ps_name": str(w.get("ps_name", "")),
                        "cdhash": str(w["cdhash"]) if w.get("cdhash") else None,
                        "title": str(w.get("title", "")), "layer": int(w.get("layer", 0)),
                        "bounds": [int(n) for n in w.get("bounds", [0, 0, 0, 0])], "onscreen": bool(w.get("onscreen", True))}
                       for w in data["windows"]]
            readable = bool(data.get("titles_readable", True))
            # A made-up Notification Centre: "nc_alerts" [{"id": identifier}…], "alerts_readable".
            alerts = [str(alert.get("id", "")) for alert in data.get("nc_alerts", [])]
            alerts_readable = bool(data.get("alerts_readable", True))
        except (OSError, ValueError, KeyError, TypeError, AttributeError) as error:
            raise Unreadable(f"the window list file {fake} could not be read: {error}") from None
    else:
        windows, readable = read_window_server()
        names = programs()
        paths = {}
        for window in windows:
            pid = window["pid"]
            if pid not in paths:
                paths[pid] = running_program.program_path_read_again(pid, read=program_path, sleep=time.sleep) or ""
            window["exe"] = paths[pid]
            window["ps_name"] = names.get(pid, "")
        alerts, alerts_readable = read_notification_alerts(names)
    if not windows:
        # A session with a screen always has windows (the Dock's, the menu bar's): none is no look.
        raise Unreadable("the window list is empty: nothing was looked at")
    return {"fake": fake or None, "titles_readable": readable, "windows": windows,
            "alerts": alerts, "alerts_readable": alerts_readable, "gone_pids": gone_pids if fake else None}


_FAKE_LOOKS = 0


def process_gone(pid, seen=None):
    """True only when the process answers ESRCH: it has ended and been reaped. EPERM (another
    user's) or a live process is there. A made-up look says which of its pids answer ESRCH."""
    if seen is not None and seen.get("fake"):
        return pid in (seen.get("gone_pids") or [])
    try:
        os.kill(pid, 0)
    except ProcessLookupError:
        return True
    except PermissionError:
        return False
    return False


# --- the rules ----------------------------------------------------------------------------

def prompt_owner_named(names):
    """The prompt owner one of these names is (as the rule names it), or None. A name is an app's
    name as macOS shows it or a program's file name; the whole of it is compared, without case."""
    for name in names:
        folded = name.casefold()
        for owner in PROMPT_OWNERS:
            if folded == owner.casefold():
                return owner
        for prefix in PROMPT_OWNER_PREFIXES:
            if folded.startswith(prefix.casefold()):
                return name
    return None


def ps_program(name):
    """The program's file name in `ps`'s name for a process: "(SecurityAgent)" or a path."""
    if name.startswith("(") and name.endswith(")"):
        return name[1:-1]
    return os.path.basename(name)


def prompt_owner(window):
    """The prompt owner this window belongs to (as the rule names it), or None. By the owner's
    name, its program's name, or `ps`'s name: any of them names it."""
    return prompt_owner_named([window["owner"], os.path.basename(window["exe"]), ps_program(window.get("ps_name", ""))])


def runs_an_own_program(window, apps):
    """The window's process runs one of the run's own apps (running_program.runs_own): its
    program, as the system names it, is inside one, or is another name of an own app's main
    program file (the code-sign clone's hard link) with the kernel's CDHash being that file's. A
    made-up list gives the CDHash, and then no process of this Mac is read."""
    cdhash = (lambda pid: window["cdhash"]) if "cdhash" in window else running_cdhash
    return running_program.runs_own(window["pid"], window["exe"], apps, running_cdhash=cdhash, cdhashes_on_disk=cdhashes_on_disk,
                                    file_identity=file_identity)


def why(window, own_apps=()):
    """Why this window is one the rules name, or None. `own_apps`: real paths of the run's own
    bundles (or folders of them). Only the program the system names excuses, never `ps`'s name."""
    owner = prompt_owner(window)
    if owner:
        return f"owned by {owner}"
    folded = window["title"].casefold()
    for word in TITLE_WORDS:
        if word.casefold() in folded:
            if runs_an_own_program(window, own_apps):
                return None
            return f"its title names {word}"
    return None


def identity(window):
    return (window["id"], window["pid"])


def describe(window):
    title = window["title"]
    if len(title) > TITLE_LIMIT:
        title = title[:TITLE_LIMIT] + "…"
    x, y, width, height = window["bounds"]
    program = os.path.basename(window["exe"])
    owner = window["owner"] or "?"
    if program and program != owner:
        owner += f" (program {program})"
    elif not program:
        named = window.get("ps_name", "")
        owner += f" (program unread{f', ps says {json.dumps(named, ensure_ascii=False)}' if named else ''})"
    return (f"{owner} {json.dumps(title, ensure_ascii=False)} layer {window['layer']} at {x},{y} {width}x{height} "
            f"id {window['id']} pid {window['pid']} ({'on screen' if window['onscreen'] else 'off screen'})")


def record(window, reason):
    return {**{name: window[name] for name in ("id", "pid", "owner", "exe", "title", "layer", "bounds", "onscreen")},
            "ps_name": window.get("ps_name", ""), "why": reason}


def first_look(seen):
    """What a first look keeps: every window's number and owner, and the windows the rules name
    (with no bundle excused: a copy's window that is already there is no window of this run)."""
    named = [record(window, reason) for window in seen["windows"] for reason in [why(window)] if reason]
    return {"what": MARK, "version": 1, "time": time.time(), "fake": seen["fake"], "titles_readable": seen["titles_readable"],
            "windows": [[window["id"], window["pid"], window["owner"]] for window in seen["windows"]], "named": named,
            "alerts": list(seen.get("alerts", []))}


def judge(before, seen, own_apps=(), twice=None, unread=None):
    """(failures, notes, known): lists of lines. `before` is a first look, `seen` a later look.

    `twice` is None for a look that fails at the first sight of a new prompt owner's window
    (every look but the guard's repeated one). Otherwise it is a dictionary this fills, for
    `compare --twice`: "before" holds the identities of the new prompt owners' windows the look
    before this one saw, and the seconds since it ("apart"). Such a window that is not in it is
    no failure at this look: its line goes to "once". "now" gets the identities of every new
    prompt owner's window at this look, for the next one. Nothing else waits a look."""
    was = {(entry[0], entry[1]) for entry in before["windows"]}
    known_before = {(entry["id"], entry["pid"]): entry for entry in before["named"]}
    now = {identity(window): window for window in seen["windows"]}
    failures, notes, known = [], [], []
    if twice is not None:
        twice.setdefault("before", set())
        twice["now"], twice["once"] = [], []
    for key, window in now.items():
        if key in was:
            continue
        reason = why(window, own_apps)
        if reason and twice is not None and prompt_owner(window):
            twice["now"].append(key)
            if key not in twice["before"]:
                twice["once"].append(f"new window: {describe(window)}: {reason}")
                continue
            reason += f", seen at two looks in a row ({twice.get('apart', 0):.0f} s apart)"
        if reason and unread is not None and not window["exe"] and not prompt_owner(window) and reason.startswith("its title names"):
            # Its program could not be read: owed another look (compare), not yet a failure.
            unread.append((window, reason))
            continue
        if reason:
            failures.append(f"new window: {describe(window)}: {reason}")
    for key, entry in known_before.items():
        window = now.get(key)
        if window is None:
            notes.append(f"a known window is gone (closed or answered since the first look, not by this check): {describe(entry)}")
            continue
        if prompt_owner(window) or prompt_owner(entry):
            if window["onscreen"] and not entry["onscreen"]:
                failures.append(f"a known window that was off screen is on screen: {describe(window)}: {entry['why']}")
                continue
            if window["onscreen"] and window["bounds"][2:] != entry["bounds"][2:]:
                failures.append(f"a known window has another size (was {entry['bounds'][2]}x{entry['bounds'][3]}): "
                                f"{describe(window)}: {entry['why']}")
                continue
            if window["bounds"][:2] != entry["bounds"][:2] or window["onscreen"] != entry["onscreen"]:
                notes.append(f"a known window moved or left the screen (was at {entry['bounds'][0]},{entry['bounds'][1]}, "
                             f"{'on' if entry['onscreen'] else 'off'} screen): {describe(window)}")
        known.append(f"known: {describe(window)}: {entry['why']}")
    failures += alert_failures(before.get("alerts", []), seen.get("alerts", []))
    return failures, notes, known


def alert_failures(before, now):
    """A row of Notification Centre's that was not there at the first look is a prompt: it fails
    at the first sight, `--twice` or not (an alert stays until it is answered or closed). Rows
    are told apart by their identifiers, counted: two rows with one identifier (or none) are
    two. A row that is gone is no failure."""
    left = {}
    for identifier in before:
        left[identifier] = left.get(identifier, 0) + 1
    new = []
    for identifier in now:
        if left.get(identifier, 0) > 0:
            left[identifier] -= 1
        else:
            new.append(identifier)
    return [f"new alert in Notification Centre's window (identifier {identifier or 'none'}): a permission request "
            "such as \u201cDarni\u201d Notifications (Allow / Don't Allow), or another app's alert" for identifier in new]


# --- the commands -------------------------------------------------------------------------

def say(line, file=None):
    print(f"{PREFIX} {line}", file=file or sys.stdout, flush=True)


def take(allow_unread_titles):
    """A look, or an exit with the status that says why there is none."""
    try:
        seen = look()
    except Unreadable as error:
        say(f"FAIL: {error}", sys.stderr)
        sys.exit(STATUS_UNREAD)
    if seen["fake"]:
        say(f"FAKE window list from {seen['fake']} ({ENVIRONMENT_FAKE}): a test, not a check")
    if not seen["titles_readable"]:
        if not allow_unread_titles:
            say("FAIL: the titles of other apps' windows cannot be read (the app this runs in has no Screen Recording "
                "permission), so the title rule would check nothing; nothing was started. Give the permission, or pass "
                "--allow-unread-titles to check by owner alone", sys.stderr)
            sys.exit(STATUS_TITLES)
        say("NOTE: titles cannot be read: checked by OWNER ONLY, the title rule (Darni, ReArc) was NOT checked")
    if not seen.get("alerts_readable", True):
        say("FAIL: Notification Centre's alerts cannot be read (the app this runs in has no Accessibility permission), "
            "so a permission request shown there would go unseen; nothing was started", sys.stderr)
        sys.exit(STATUS_ALERTS)
    return seen


def alerts_line(seen):
    return f"{len(seen.get('alerts', []))} Notification Centre alert(s), none new"


def titles(seen):
    return "titles read" if seen["titles_readable"] else "titles NOT read"


def write_first_look(seen, path):
    """The look holds the titles of prompt windows, which can name an app or a site: a new file
    its owner alone can read, never an older file's mode, never through a link. It is moved into
    place whole, so a reader (screen-run-guard.sh, which compares the windows with a run's first
    look every few seconds) finds a whole look or none."""
    kept = first_look(seen)
    private_file.write_private(path, json.dumps(kept))
    return kept


def say_first_look(kept, seen, where=None, name="first look"):
    say(f"{name}: {len(seen['windows'])} window(s), every layer, on screen and off, {titles(seen)}; "
        f"{len(kept['named'])} known prompt or Darni-titled window(s); {len(seen.get('alerts', []))} Notification Centre "
        "alert(s)" + (f" (kept in {where})" if where else ""))
    for entry in kept["named"]:
        say(f"known: {describe(entry)}: {entry['why']}")


def load_first_look(path):
    """The first look in `path`; ValueError or OSError when it is none."""
    with open(path, encoding="utf-8") as handle:
        before = json.load(handle)
    if not isinstance(before, dict) or before.get("what") != MARK \
            or not isinstance(before.get("windows"), list) or not isinstance(before.get("named"), list):
        raise ValueError("not a first look of this check")
    return before


def read_first_look(path):
    try:
        return load_first_look(path)
    except (OSError, ValueError) as error:
        say(f"FAIL: the first look {path} could not be read: {error}", sys.stderr)
        sys.exit(STATUS_UNREAD)


def read_seen_once(path, fake):
    """What the look before this one remembers in `path` (`compare --twice`): (identities, the
    seconds since that look), or (None, why) when the file is there and is no such memory. No
    file is the first of the repeated looks: nothing was seen before it. A link is not followed,
    and a memory of a made-up list is none for a look at the window server (`fake`: this look's)."""
    try:
        descriptor = os.open(path, os.O_RDONLY | os.O_NOFOLLOW)
        with os.fdopen(descriptor, encoding="utf-8") as handle:
            kept = json.load(handle)
    except FileNotFoundError:
        return set(), 0.0
    except (OSError, ValueError) as error:
        return None, str(error)
    try:
        if not isinstance(kept, dict) or kept.get("what") != MARK_ONCE:
            raise ValueError("not this check's memory of the look before")
        if bool(kept.get("fake")) != bool(fake):
            raise ValueError("one look read the window server and the other a file")
        return {(int(number), int(pid)) for number, pid in kept["windows"]}, max(0.0, time.time() - float(kept["time"]))
    except (KeyError, TypeError, ValueError) as error:
        return None, str(error)


def write_seen_once(path, identities, fake):
    """Numbers only (a window's and its owner's process), written as a first look is."""
    private_file.write_private(path, json.dumps({"what": MARK_ONCE, "version": 1, "time": time.time(), "fake": fake,
                                                 "windows": [list(key) for key in identities]}))


def reexec_under_watch():
    """For a Python check that starts a copy (it loads this file by path): returns when a first
    look is in the environment (release.sh's, or `run`'s). Otherwise the check runs again under
    `run`, which takes the first look, runs it and takes the last look (status 77 when a prompt
    window appeared), and this call does not return. Both run under `python3 -I`, as every start
    in scripts/release does."""
    if os.environ.get(ENVIRONMENT_LOOK):
        return
    os.execv(sys.executable, [sys.executable, "-I", os.path.abspath(__file__), "run", "--", sys.executable, "-I", *sys.argv])


def look_again(unread, notes, allow_unread_titles):
    """The failures among `unread` [(window, reason)]: new windows that name Darni or ReArc whose
    program could not be read. Each is looked at again, at most RE_LOOKS times, RE_LOOK_PAUSE apart.
    One passes only when its process answers ESRCH and no window of that process is left; then a NOTE
    says so. Anything else, a live process included, fails as it would have. No name, path or log
    line excuses a window here, and prompt owners and Notification Centre alerts never come here."""
    waiting = {window["pid"]: [] for window, _ in unread}
    for window, reason in unread:
        waiting[window["pid"]].append((window, reason))
    for _ in range(RE_LOOKS):
        if not waiting:
            break
        time.sleep(RE_LOOK_PAUSE)
        again = take(allow_unread_titles)
        left = {window["pid"] for window in again["windows"]}
        for pid in [pid for pid in waiting if pid not in left and process_gone(pid, again)]:
            for window, reason in waiting.pop(pid):
                notes.append(f"a window of a process that has ended (it answers ESRCH, and no window of it is left), "
                             f"its program unread, left with it: {describe(window)}: {reason}")
    return [f"new window: {describe(window)}: {reason}" for entries in waiting.values() for window, reason in entries]


def compare(before, own_apps, twice_file, allow_unread_titles):
    """A later look. `twice_file` is None but for the guard's repeated look (`compare --twice`)."""
    seen = take(allow_unread_titles)
    apps = [os.path.realpath(app) for app in own_apps]
    twice = None
    if twice_file:
        remembered, apart = read_seen_once(twice_file, seen["fake"])
        if remembered is None:
            say(f"NOTE: {twice_file} is no memory of the look before ({apart}): this look fails at the first sight of a "
                "prompt owner's window, as a look without --twice")
        else:
            twice = {"before": remembered, "apart": apart}
    unread = []
    failures, notes, known = judge(before, seen, apps, twice, unread)
    failures += look_again(unread, notes, allow_unread_titles)
    for line in known:
        say(line)
    for line in notes:
        say(f"NOTE: {line}")
    if bool(before.get("fake")) != bool(seen["fake"]):
        failures.append("one look read the window server and the other a file: they cannot be compared")
    once = twice["once"] if twice else []
    for line in once:
        say(f"ONCE {line}: seen at this look and not at the one before; it fails if it is still there at the next look")
    for line in failures:
        say(f"FAIL {line}")
    if twice_file:
        # What the next look is told. When it cannot be written the next look would know nothing
        # of this one, and a prompt would be seen "once" at every look: that fails this look.
        try:
            write_seen_once(twice_file, twice["now"] if twice else [], seen["fake"])
        except OSError as error:
            failures.append(f"what this look saw could not be kept for the next look in {twice_file}: {error}")
            say(f"FAIL {failures[-1]}")
    if failures:
        say(f"FAIL: {len(failures)} prompt window(s) appeared or changed since the first look. Answer none of them, close "
            "none (security QD-05, PT-01): stop the run and tell the owner", sys.stderr)
        return STATUS_PROMPT
    if once:
        say(f"PASS for now: {len(once)} new window(s) of a prompt owner seen at this look only (ONCE, above), none at two "
            f"looks in a row, and no new window that names Darni or ReArc among {len(seen['windows'])} window(s), "
            f"{titles(seen)}; {len(known)} known since the first look")
        return 0
    say(f"PASS: no new prompt window and no new window that names Darni or ReArc among {len(seen['windows'])} window(s), "
        f"{titles(seen)}; {len(known)} known since the first look; {alerts_line(seen)}")
    return 0


def command_run(arguments):
    if not arguments.command:
        say("usage: run [--own-app APP]… -- COMMAND…", sys.stderr)
        return 64
    seen = take(arguments.allow_unread_titles)
    descriptor, path = tempfile.mkstemp(prefix="darni-prompt-watch.", suffix=".json")
    os.close(descriptor)
    try:
        kept = write_first_look(seen, path)
        say_first_look(kept, seen)
        child = subprocess.Popen(arguments.command, env={**os.environ, ENVIRONMENT_LOOK: path})
        # A stop meant for the run goes to the command; the last look is taken all the same.
        for number in (signal.SIGTERM, signal.SIGINT, signal.SIGHUP):
            signal.signal(number, lambda received, frame: child.send_signal(received))
        status = child.wait()
        if status < 0:
            status = 128 - status
        result = compare(kept, arguments.own_app, None, arguments.allow_unread_titles)
        if result != 0:
            say(f"the command ended with status {status}; this run's status is {result}", sys.stderr)
            return result
        return status
    except OSError as error:
        say(f"FAIL: the command could not be started: {error}", sys.stderr)
        return 64
    finally:
        try:
            os.unlink(path)
        except OSError:
            pass


def main():
    parser = argparse.ArgumentParser(description=__doc__.split("\n\n")[0], add_help=True)
    commands = parser.add_subparsers(dest="mode", required=True)
    snapshot = commands.add_parser("snapshot")
    snapshot.add_argument("--out", required=True)
    comparison = commands.add_parser("compare")
    comparison.add_argument("--before", required=True)
    comparison.add_argument("--keep", action="store_true")
    comparison.add_argument("--twice", metavar="FILE")
    running = commands.add_parser("run")
    running.add_argument("command", nargs=argparse.REMAINDER)
    listing = commands.add_parser("list")
    checking = commands.add_parser("check-look")
    checking.add_argument("file")
    asking = commands.add_parser("is-prompt-owner")
    asking.add_argument("names", nargs="+")
    for sub in (snapshot, comparison, running, listing):
        sub.add_argument("--allow-unread-titles", action="store_true")
    for sub in (comparison, running):
        sub.add_argument("--own-app", action="append", default=[])
    try:
        arguments = parser.parse_args()
    except SystemExit as stop:
        sys.exit(64 if stop.code not in (0, None) else 0)

    if arguments.mode == "check-look":
        try:
            load_first_look(arguments.file)
        except (OSError, ValueError) as error:
            say(f"{arguments.file} is no first look: {error}", sys.stderr)
            return STATUS_UNREAD
        return 0
    if arguments.mode == "is-prompt-owner":
        owner = prompt_owner_named(arguments.names)
        if owner:
            print(owner)
            return 0
        return 1
    if arguments.mode == "snapshot":
        seen = take(arguments.allow_unread_titles)
        try:
            kept = write_first_look(seen, arguments.out)
        except OSError as error:
            say(f"FAIL: the first look could not be written to {arguments.out}: {error}", sys.stderr)
            return STATUS_UNREAD
        say_first_look(kept, seen, arguments.out)
        return 0
    if arguments.mode == "list":
        seen = take(arguments.allow_unread_titles)
        say_first_look(first_look(seen), seen, name="a look now")
        return 0
    if arguments.mode == "compare":
        before = read_first_look(arguments.before)
        status = compare(before, arguments.own_app, arguments.twice, arguments.allow_unread_titles)
        if not arguments.keep:
            try:
                os.unlink(arguments.before)
            except OSError:
                pass
        return status
    if arguments.command and arguments.command[0] == "--":
        arguments.command = arguments.command[1:]
    return command_run(arguments)


if __name__ == "__main__":
    sys.exit(main())
