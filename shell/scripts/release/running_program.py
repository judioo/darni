#!/usr/bin/env python3
"""What a running process runs, as the kernel says it. For the release watches
(owner-data-watch.py, prompt-window-watch.py), which load this file by path.

- `program_path(pid)`: proc_pidpath, the path of the file the process runs. This is not the name
  it was started under (argv[0], which `ps -o comm` prints and which the process chooses). A file
  with two names (a hard link) is named by whichever name the system looked up last. Chromium's
  code-sign clone (chrome/browser/mac/code_sign_clone_manager.mm) gives the main program of every
  running Darni a second name: a hard link in
  `$(dirname "$(getconf DARWIN_USER_TEMP_DIR)")/X/<bundle id>.code_sign_clone/code_sign_clone.XXXXXX/<name>.app.bundle/Contents/MacOS/`.
  So the path of one process can read differently from one moment to the next, and it can lie
  outside the bundle the process was started from (seen in the 2819 nightly,
  docs/releases/2819/rc/GATE-FIX-BRIEF.md).
- `program_path_read_again(pid)`: the same, read up to RE_READS more times, RE_READ_PAUSE
  apart, while it gives nothing (`read_again`, the one loop that reads again).
- `running_cdhash(pid)`: csops(CS_OPS_CDHASH), the hash of the code directory that the kernel
  checks the process's pages against. Given only for a process whose signature is valid
  (CS_VALID).
- `cdhashes_on_disk(path)`: the CDHash of every code directory signed into a file, every slice
  of a universal file included (`codesign -dvvv` prints one, of the slice it picks, which need not
  be the slice the kernel runs: /bin/sleep's arm64e.x1 and arm64e).
- `file_identity(path)`: (device, file number) of the plain file at a path. A link there is not
  followed.
- `main_executable(bundle)`: the bundle's Contents/MacOS/<CFBundleExecutable>.
- `runs_the_file(pid, path, executable)`: the process's path is another name of that very file
  (the same device and file number), and the process runs that file's code (the same CDHash).
  Both are facts of the process and the file, never a name the process chose.
- `runs_own(pid, path, apps)`: the rule for "the run's own app" (the prompt watch's excuse, the
  screen guard's): `path`, the system's, is inside one of `apps` with every link followed, or it
  runs_the_file of an own app's main program. An own app is a bundle, or a folder of bundles
  (FOLDER_DEPTH folders down, no link followed, at most FOLDER_LIMIT folders). A path that is
  not absolute ("(ReArc)", a bare name, nothing) is never own.

Command line, for the shell scripts (one reader of a process's program):
  running_program.py program PID         prints program_path_read_again(PID); status 1, nothing
                                         printed, when it cannot be read
  running_program.py runs-own PID APP…   status 0 only when runs_own(PID, the program read
                                         again, the APPs' real paths); 1 otherwise
  Wrong usage: status 64. A name `ps` prints is never asked for, and never passes.

Read-only: no process is signalled (gone's kill(pid, 0) only asks whether it exists), and no file is written or opened for writing.
"""
import ctypes
import hashlib
import os
import plistlib
import re
import struct
import sys
import time

RE_READS = 3
RE_READ_PAUSE = 0.05
FOLDER_DEPTH = 6
FOLDER_LIMIT = 5000
STATUS_USAGE = 64
CS_OPS_STATUS = 0
CS_OPS_CDHASH = 5
CS_VALID = 0x1
CDHASH_BYTES = 20


def program_path(pid):
    """The path of the file a process runs (proc_pidpath), or None when there is no such process
    or it cannot be read."""
    try:
        buffer = ctypes.create_string_buffer(4 * 1024)
        length = ctypes.CDLL("/usr/lib/libproc.dylib", use_errno=True).proc_pidpath(int(pid), buffer, len(buffer))
        return os.fsdecode(buffer.raw[:length]) if length > 0 else None
    except (OSError, AttributeError, ValueError):
        return None


def read_again(read, done, sleep=time.sleep, times=RE_READS, pause=RE_READ_PAUSE):
    """read() again up to `times` times (RE_READS), `pause` (RE_READ_PAUSE) before each, until
    done(value): that value, or None when no read would do. The one read-again loop of the release
    watches; the prompt watch's second looks are 2, 0.25 s apart."""
    for _ in range(times):
        sleep(pause)
        value = read()
        if done(value):
            return value
    return None


def gone(pid):
    """True only when no process has this number: os.kill(pid, 0) answers ESRCH (security
    fc8968773). Signal 0 is the kernel's check that the process exists and sends nothing. EPERM
    (another user's process) is there, and so is anything that is not one process number."""
    if not isinstance(pid, int) or isinstance(pid, bool) or pid <= 0:
        return False
    try:
        os.kill(pid, 0)
    except ProcessLookupError:
        return True
    except (PermissionError, OverflowError):
        return False
    return False


def program_path_read_again(pid, read=program_path, sleep=time.sleep):
    """program_path, read again up to RE_READS times, RE_READ_PAUSE apart, while it is empty."""
    return read(pid) or read_again(lambda: read(pid), bool, sleep=sleep)


def running_cdhash(pid):
    """The CDHash the kernel holds for a running process, as hex. None when there is no such
    process, or its signature is not valid."""
    try:
        libc = ctypes.CDLL("/usr/lib/libSystem.B.dylib", use_errno=True)
        status = ctypes.c_uint32(0)
        if libc.csops(int(pid), CS_OPS_STATUS, ctypes.byref(status), ctypes.sizeof(status)) != 0 or not status.value & CS_VALID:
            return None
        buffer = ctypes.create_string_buffer(CDHASH_BYTES)
        if libc.csops(int(pid), CS_OPS_CDHASH, buffer, CDHASH_BYTES) != 0:
            return None
    except (OSError, AttributeError, ValueError):
        return None
    value = buffer.raw.hex()
    return None if value == "00" * CDHASH_BYTES else value


# Mach-O and code-signature layout (<mach-o/loader.h>, <mach-o/fat.h>, the kernel's cs_blobs.h).
FAT_MAGIC, FAT_MAGIC_64 = 0xCAFEBABE, 0xCAFEBABF
MH_MAGIC, MH_MAGIC_64 = 0xFEEDFACE, 0xFEEDFACF
LC_CODE_SIGNATURE = 0x1D
CSMAGIC_EMBEDDED_SIGNATURE, CSMAGIC_CODEDIRECTORY = 0xFADE0CC0, 0xFADE0C02
CSSLOT_CODEDIRECTORY, CSSLOT_ALTERNATE_CODEDIRECTORIES, CSSLOT_ALTERNATE_LIMIT = 0, 0x1000, 0x1005
HASH_TYPES = {1: "sha1", 2: "sha256", 3: "sha256", 4: "sha384"}
SIGNATURE_LIMIT = 64 * 1024 * 1024


def _slices(handle, size):
    """(offset, size) of each Mach-O in a file: the file itself, or every slice of a universal one."""
    handle.seek(0)
    head = handle.read(8)
    if len(head) < 8:
        return []
    magic, count = struct.unpack(">II", head)
    if magic not in (FAT_MAGIC, FAT_MAGIC_64):
        return [(0, size)]
    if count > 64:
        return []
    entry = 32 if magic == FAT_MAGIC_64 else 20
    found = []
    for index in range(count):
        handle.seek(8 + index * entry)
        data = handle.read(entry)
        if len(data) < entry:
            return []
        if magic == FAT_MAGIC_64:
            offset, length = struct.unpack(">QQ", data[8:24])
        else:
            offset, length = struct.unpack(">II", data[8:16])
        found.append((offset, length))
    return found


def _signature(handle, offset):
    """The embedded signature of the Mach-O at `offset`, as bytes, or None."""
    handle.seek(offset)
    header = handle.read(32)
    if len(header) < 28:
        return None
    magic = struct.unpack("<I", header[:4])[0]
    if magic not in (MH_MAGIC, MH_MAGIC_64):
        return None
    commands, commands_size = struct.unpack("<II", header[16:24])
    handle.seek(offset + (32 if magic == MH_MAGIC_64 else 28))
    table = handle.read(commands_size)
    position = 0
    for _ in range(commands):
        if position + 8 > len(table):
            return None
        command, size = struct.unpack("<II", table[position:position + 8])
        if command == LC_CODE_SIGNATURE and size >= 16 and position + 16 <= len(table):
            data_offset, data_size = struct.unpack("<II", table[position + 8:position + 16])
            if data_size > SIGNATURE_LIMIT:
                return None
            handle.seek(offset + data_offset)
            blob = handle.read(data_size)
            return blob if len(blob) == data_size else None
        if size < 8:
            return None
        position += size
    return None


def _code_directory_hashes(signature):
    """The CDHash of every code directory in an embedded signature (the first and the alternates)."""
    if len(signature) < 12:
        return set()
    magic, length, count = struct.unpack(">III", signature[:12])
    if magic != CSMAGIC_EMBEDDED_SIGNATURE or length > len(signature) or count > 64:
        return set()
    found = set()
    for index in range(count):
        at = 12 + index * 8
        if at + 8 > len(signature):
            return set()
        slot, offset = struct.unpack(">II", signature[at:at + 8])
        if slot != CSSLOT_CODEDIRECTORY and not CSSLOT_ALTERNATE_CODEDIRECTORIES <= slot < CSSLOT_ALTERNATE_LIMIT:
            continue
        if offset + 40 > len(signature):
            continue
        blob_magic, blob_length = struct.unpack(">II", signature[offset:offset + 8])
        if blob_magic != CSMAGIC_CODEDIRECTORY or offset + blob_length > len(signature):
            continue
        algorithm = HASH_TYPES.get(signature[offset + 37])
        if algorithm:
            found.add(hashlib.new(algorithm, signature[offset:offset + blob_length]).digest()[:CDHASH_BYTES].hex())
    return found


def cdhashes_on_disk(path):
    """The CDHash of every code directory signed into the file at `path`, in every slice of a
    universal file, as hex. The kernel holds one of them for a process that runs the file (the
    slice it runs and its best hash). Empty when the file has no signature. The file is read,
    never through a link, and the signature is not checked here: the kernel checked it for the
    running process, and the CDHash names exactly what it checked."""
    try:
        descriptor = os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_CLOEXEC)
    except (OSError, TypeError, ValueError):
        return frozenset()
    found = set()
    try:
        with os.fdopen(descriptor, "rb") as handle:
            info = os.fstat(handle.fileno())
            if not info.st_mode & 0o170000 == 0o100000:
                return frozenset()
            for offset, _ in _slices(handle, info.st_size):
                signature = _signature(handle, offset)
                if signature:
                    found |= _code_directory_hashes(signature)
    except (OSError, struct.error, ValueError):
        return frozenset()
    return frozenset(found)


def file_identity(path):
    """(device, file number) of the plain file at `path`; None for a link, anything that is not a
    plain file, or nothing."""
    try:
        info = os.lstat(path)
    except (OSError, TypeError, ValueError):
        return None
    if not (info.st_mode & 0o170000 == 0o100000):
        return None
    return (info.st_dev, info.st_ino)


def main_executable(bundle):
    """`bundle`/Contents/MacOS/<CFBundleExecutable>, from its Info.plist; None when it has none
    that is a plain name."""
    try:
        with open(os.path.join(bundle, "Contents", "Info.plist"), "rb") as handle:
            name = plistlib.load(handle).get("CFBundleExecutable")
    except Exception:
        return None
    if not isinstance(name, str) or not name or "/" in name or name in (".", ".."):
        return None
    return os.path.join(bundle, "Contents", "MacOS", name)


def runs_the_file(pid, path, executable, running_cdhash=running_cdhash, cdhashes_on_disk=cdhashes_on_disk, file_identity=file_identity):
    """Whether process `pid`, whose program the system names `path`, runs the file `executable`:
    `path` is that very file (another name of it, such as the code-sign clone's hard link), and
    the code the kernel runs is that file's (CDHash). `path` must be program_path(pid), the
    system's: a copy of the same build runs the same code, and only the file tells it apart."""
    if not path or not executable:
        return False
    here = file_identity(path)
    if here is None or here != file_identity(executable):
        return False
    running = running_cdhash(pid)
    return bool(running) and running in cdhashes_on_disk(executable)


def inside(program, apps):
    """`program`, every link in it followed, is inside one of `apps` (real paths)."""
    if not program:
        return False
    real = os.path.realpath(program)
    return any(real.startswith(app + os.sep) for app in apps)


def bundles_in(folder):
    """The main programs of the bundles in `folder` (a .app folder, FOLDER_DEPTH folders down at
    most, no link followed, no bundle looked into, at most FOLDER_LIMIT folders seen)."""
    found, seen, waiting = [], 0, [(folder, 0)]
    while waiting:
        path, depth = waiting.pop()
        try:
            with os.scandir(path) as listing:
                folders = [entry for entry in listing if entry.is_dir(follow_symlinks=False)]
        except OSError:
            continue
        for entry in sorted(folders, key=lambda entry: entry.name):
            seen += 1
            if seen > FOLDER_LIMIT:
                return found
            if entry.name.endswith(".app"):
                program = main_executable(entry.path)
                if program:
                    found.append(program)
            elif depth < FOLDER_DEPTH:
                waiting.append((entry.path, depth + 1))
    return found


def own_programs(apps):
    """The main program of each own app: of the bundle, or of each bundle in a folder."""
    found = []
    for app in apps:
        program = main_executable(app)
        found.extend([program] if program else bundles_in(app))
    return found


def runs_own(pid, path, apps, running_cdhash=running_cdhash, cdhashes_on_disk=cdhashes_on_disk, file_identity=file_identity):
    """Whether process `pid`, whose program the system names `path` (program_path, never a name
    `ps` prints), runs one of the run's own apps (`apps`: real paths of bundles or folders of
    them): `path` inside one, or another name of an own main program's file with its code."""
    if not path or not os.path.isabs(path) or not apps:
        return False
    if inside(path, apps):
        return True
    return any(runs_the_file(pid, path, program, running_cdhash=running_cdhash, cdhashes_on_disk=cdhashes_on_disk,
                             file_identity=file_identity)
               for program in own_programs(apps))


def short(cdhash):
    return f"{cdhash[:8]}…" if cdhash else "unread"


USAGE = "usage: running_program.py program PID | running_program.py runs-own PID APP…"


def _pid(text):
    return int(text) if re.fullmatch(r"[1-9][0-9]{0,9}", text) else None


def main(arguments):
    mode, rest = (arguments[0], arguments[1:]) if arguments else (None, [])
    pid = _pid(rest[0]) if rest else None
    if mode == "program" and len(rest) == 1 and pid:
        path = program_path_read_again(pid)
        if not path:
            print(f"running_program: the program of process {pid} could not be read", file=sys.stderr)
            return 1
        print(path)
        return 0
    if mode == "runs-own" and len(rest) >= 2 and pid and all(os.path.isabs(app) for app in rest[1:]):
        apps = [os.path.realpath(app) for app in rest[1:]]
        return 0 if runs_own(pid, program_path_read_again(pid), apps) else 1
    print(USAGE, file=sys.stderr)
    return STATUS_USAGE


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
