#!/usr/bin/env python3
"""NA-03 (security RC-159-OPEN-CONDITIONS, ruling 12-01): is a teardown watchdog dump exactly the
known startup-metric wait, and nothing else?

Chromium's RecordStartupMetrics asks LaunchServices for the default browser in a SKIP_ON_SHUTDOWN
task; under load the quit waits for it past the teardown watchdog, which then records a dump. The
fix is engine patch tab/119; until it ships, release.sh's one teardown retry may accept such a dump.
THIS COMES OUT WITH tab/119.

A dump matches only when all of these hold (symbol names, never offsets):
  1. the main thread is in base::internal::TaskTracker::CompleteShutdown, called from
     content::BrowserMainLoop::ShutdownThreadsAndCleanUp, with no Darni shell frame (ReArc module)
     above ReArcEngineRun on that stack (the shell's own quit path is not involved);
  2. exactly one thread runs a started shutdown-blocking task (RunSkipOnShutdown or
     RunBlockShutdown), and it is (anonymous namespace)::RecordStartupMetrics calling
     shell_integration::GetDefaultBrowser.
Anything else, or a dump that does not symbolize, does not match (fail closed). The 60 s
process check is check-launch.sh's.

Usage: check-na03-dump.py --dsym "<Chromium Framework.dSYM>" --app <Darni.app> DUMP
       check-na03-dump.py --listing FILE    (match a listing already symbolized; for tests)
Exit: 0 match, 1 no match, 2 could not read or symbolize (fail closed). Prints the reason."""
import argparse
import re
import struct
import subprocess
import sys
from pathlib import Path

FRAMEWORK = "Chromium_Framework"
SHELL = "ReArc"


def walk(path, max_frames=48):
    """[(thread_name, [(module, address, base)])] from an arm64 Crashpad minidump."""
    data = Path(path).read_bytes()
    if data[:4] != b"MDMP":
        raise ValueError("not a minidump")
    u32 = lambda o: struct.unpack_from("<I", data, o)[0]
    u64 = lambda o: struct.unpack_from("<Q", data, o)[0]
    streams = {}
    for i in range(u32(8)):
        t, size, rva = struct.unpack_from("<III", data, u32(12) + 12 * i)
        streams.setdefault(t, []).append((size, rva))

    def mdstring(rva):
        return data[rva + 4: rva + 4 + u32(rva)].decode("utf-16-le", "replace")

    modules = []
    _, rva = streams[4][0]
    for i in range(u32(rva)):
        o = rva + 4 + 108 * i
        modules.append((u64(o), u64(o) + u32(o + 8), mdstring(u32(o + 20)).rsplit("/", 1)[-1].replace(" ", "_")))
    names = {}
    if 24 in streams:
        _, rva = streams[24][0]
        for i in range(u32(rva)):
            o = rva + 4 + 12 * i
            names[u32(o)] = mdstring(struct.unpack_from("<Q", data, o + 4)[0])
    threads = []
    _, rva = streams[3][0]
    for i in range(u32(rva)):
        o = rva + 4 + 48 * i
        tid = u32(o)
        start, size, srva = u64(o + 24), u32(o + 32), u32(o + 36)
        ctx = u32(o + 44)
        fp, lr = u64(ctx + 8 + 8 * 29), u64(ctx + 8 + 8 * 30)
        pc = u64(ctx + 264)

        def read(addr):
            return u64(srva + addr - start) if start <= addr and addr + 8 <= start + size else None

        frames, seen = [pc, lr & 0xFFFFFFFFFFFF], set()
        while fp and fp not in seen and len(frames) < max_frames:
            seen.add(fp)
            prev, ret = read(fp), read(fp + 8)
            if prev is None or ret is None:
                break
            frames.append(ret & 0xFFFFFFFFFFFF)
            if prev <= fp:
                break
            fp = prev
        located = []
        for addr in frames:
            module = next(((n, b) for b, e, n in modules if b <= addr < e), ("?", 0))
            located.append((module[0], addr, module[1]))
        threads.append((names.get(tid, ""), located))
    return threads


def symbolize(threads, dsym, app):
    """[(thread_name, [symbol])]: Chromium Framework frames through the dSYM, the shell's through
    its binary; other modules by name only. Raises if the framework frames do not symbolize."""
    dwarf = Path(dsym) / "Contents/Resources/DWARF/Chromium Framework"
    shell_binary = Path(app) / "Contents/MacOS/ReArc"

    def atos(binary, base, addresses):
        if not addresses:
            return {}
        out = subprocess.run(["atos", "-arch", "arm64", "-o", str(binary), "-l", hex(base)] + [hex(a) for a in addresses],
                             capture_output=True, text=True, timeout=300).stdout.splitlines()
        if len(out) != len(addresses):
            raise RuntimeError(f"atos gave {len(out)} lines for {len(addresses)} addresses")
        return dict(zip(addresses, out))

    by_module = {}
    for _, frames in threads:
        for module, addr, base in frames:
            if module in (FRAMEWORK, SHELL):
                by_module.setdefault((module, base), set()).add(addr)
    names = {}
    for (module, base), addresses in by_module.items():
        binary = dwarf if module == FRAMEWORK else shell_binary
        names.update(atos(binary, base, sorted(addresses)))
    framework = [n for (m, _), a in by_module.items() if m == FRAMEWORK for n in (names[x] for x in a)]
    if not framework or all(re.match(r"^0x[0-9a-f]+$", n.strip()) for n in framework):
        raise RuntimeError("the framework frames did not symbolize")
    return [(name, [f"{m}: {names.get(a, hex(a))}" for m, a, _ in frames]) for name, frames in threads]


def match(listing):
    """(matches, reason) for [(thread_name, [ 'module: symbol' ])]."""
    main = next((frames for name, frames in listing if name == "CrBrowserMain"), None)
    if main is None:
        return False, "no CrBrowserMain thread"
    text = [f for f in main]
    complete = next((i for i, f in enumerate(text) if "TaskTracker::CompleteShutdown" in f), None)
    if complete is None:
        return False, "the main thread is not in TaskTracker::CompleteShutdown"
    if not any("BrowserMainLoop::ShutdownThreadsAndCleanUp" in f for f in text[complete:]):
        return False, "CompleteShutdown is not called from ShutdownThreadsAndCleanUp"
    entry = next((i for i, f in enumerate(text) if "ReArcEngineRun" in f), None)
    if entry is None:
        return False, "no ReArcEngineRun on the main thread"
    shell_above = [f for f in text[:entry] if f.startswith(SHELL + ":")]
    if shell_above:
        return False, f"a shell frame above ReArcEngineRun: {shell_above[0]}"
    blocking = [(name, frames) for name, frames in listing
                if any(re.search(r"TaskTracker::Run(SkipOnShutdown|BlockShutdown)\b", f) for f in frames)]
    if len(blocking) != 1:
        return False, f"{len(blocking)} threads run a shutdown-blocking task (exactly 1 expected)"
    _, frames = blocking[0]
    metrics = next((i for i, f in enumerate(frames) if "RecordStartupMetrics" in f), None)
    browser = next((i for i, f in enumerate(frames) if "shell_integration::GetDefaultBrowser" in f), None)
    if metrics is None or browser is None or browser > metrics:
        return False, "the shutdown-blocking task is not RecordStartupMetrics -> GetDefaultBrowser"
    return True, "NA-03: CompleteShutdown waits on RecordStartupMetrics -> GetDefaultBrowser"


def read_listing(path):
    """The text form match() reads: 'thread <name>' lines, then '  <module: symbol>' lines."""
    listing, current = [], None
    for line in Path(path).read_text().splitlines():
        if line.startswith("thread "):
            current = (line[len("thread "):].strip(), [])
            listing.append(current)
        elif line.strip() and current is not None:
            current[1].append(line.strip())
    return listing


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--dsym")
    parser.add_argument("--app")
    parser.add_argument("--listing")
    parser.add_argument("dump", nargs="?")
    args = parser.parse_args()
    try:
        if args.listing:
            listing = read_listing(args.listing)
        else:
            if not (args.dsym and args.app and args.dump):
                print("check-na03-dump: --dsym, --app and a dump are needed")
                return 2
            listing = symbolize(walk(args.dump), args.dsym, args.app)
    except Exception as error:  # fail closed
        print(f"check-na03-dump: NO MATCH (could not read or symbolize: {error})")
        return 2
    ok, reason = match(listing)
    print(f"check-na03-dump: {'MATCH' if ok else 'NO MATCH'}: {reason}")
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main())
