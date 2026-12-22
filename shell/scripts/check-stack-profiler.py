#!/usr/bin/env python3
"""Does the engine start its stack sampling profiler? In a Darni it must not.

Chromium turns its sampling profiler on for every start of a build that has no Chrome branding
("a local/CQ build", chrome/common/profiler/thread_profiler_platform_configuration.cc). It stops
the main, graphics and network threads ten times a second for the first 30 seconds of each start,
and again for 30 seconds in every 25 minutes. Darni sends its reports to nobody, so the shell
passes --disable-stack-profiler (`everyLaunchSwitches` in ChromiumLaunchArguments.swift). A pin can
rename that switch, and Chromium says nothing about a switch it does not know: run this at each one.

The browser process hands --start-stack-profiler to every child it wants sampled, always to the
graphics and network processes, so their command lines show it. Nothing is timed, so a busy Mac
cannot change the answer.

  1. "darni":   the engine out dir's Chromium (a QA copy, through engine_probe.py), headless, on a
                scratch profile, with the switches every Darni launch carries, which the launcher
                reads from the source. No child may have --start-stack-profiler.
  2. "control": the same launch without --disable-stack-profiler. The graphics and network processes must have it.
                Without this the first result would not show that the switch is what stops it.

Both launches must also still have the engine's crash and hang reporting: a page that crashes on
purpose (chrome://crash) leaves a crash report, and the browser process runs its hang watcher.

Only loopback names resolve, and the page is about:blank. See check-closed-tab-process.py for what
the shared launcher does to keep a run away from the person's own Darni.

Usage: python3 scripts/check-stack-profiler.py [--out-dir DIR]
  --out-dir DIR   default: <main checkout>/engine/chromium/src/out/ReArc-codecs-arm64, the
                  release engine. REARC_ENGINE_OUT names another.
Exit status: 0 both as expected; 1 the profiler runs in a Darni, or crash or hang reporting is
             missing; 2 no engine; 3 not launched (a
             route to the resolver's IPv6 probe address exists); 4 the control has no profiler
             either (Chromium changed: this check and the switch can be looked at again).
"""
import argparse
import importlib.util
import os
import re
import signal
import subprocess
import sys
import time
import urllib.parse
import urllib.request
from pathlib import Path

HERE = Path(__file__).resolve().parent
_spec = importlib.util.spec_from_file_location("engine_probe", HERE / "engine_probe.py")
engine_probe = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(engine_probe)

NAME = "check-stack-profiler"
START = "--start-stack-profiler"
SWITCH = "--disable-stack-profiler"
SAMPLED = ("gpu-process", "network.mojom.NetworkService")


def children(listing, parent):
    """The command lines of `parent`'s children in a `ps -axo pid=,ppid=,command=` listing."""
    rows = [line.split(None, 2) for line in listing.splitlines()]
    return [row[2] for row in rows if len(row) == 3 and row[1] == str(parent)]


def sampled(commands):
    """{process kind: whether the browser asked for it to be sampled} for the kinds always sampled."""
    found = {}
    for command in commands:
        words = command.split()
        for kind in SAMPLED:
            if "--type=" + kind in words or "--utility-sub-type=" + kind in words:
                found[kind] = any(word.split("=", 1)[0] == START for word in words)
    return found


def threads(sample):
    """The thread names in a `sample` report."""
    return {match.group(1).strip() for match in re.finditer(r"Thread_\d+: ([^\n(]+)", sample)}


def reporting(engine, folder):
    """What is missing of the engine's crash and hang reporting, in words."""
    missing = []
    report = subprocess.run(["/usr/bin/sample", str(engine.pid), "1", "50"], capture_output=True, text=True).stdout
    if "HangWatcher" not in threads(report):
        missing.append("the browser process runs no hang watcher")
    port = (folder / "profile/DevToolsActivePort").read_text().split()[0]
    crash = f"http://127.0.0.1:{port}/json/new?" + urllib.parse.quote("chrome://crash", safe="")
    urllib.request.urlopen(urllib.request.Request(crash, method="PUT"), timeout=30).read()
    deadline = time.time() + 30
    while not list(folder.rglob("*.dmp")):
        if time.time() > deadline:
            missing.append("a page that crashed left no crash report")
            break
        time.sleep(0.2)
    return missing


def launch(name, copy, scratch, drop):
    """({kind: sampled}, what is missing of crash and hang reporting) for one launch."""
    engine_probe.route_guard(NAME, name)
    folder = scratch / name
    (folder / "profile").mkdir(parents=True)
    (folder / "profile/Local State").write_text('{"dns_over_https":{"mode":"off"}}')
    engine = subprocess.Popen(
        engine_probe.command(copy, folder / "profile", [
            "--headless=new", "--no-first-run", "--host-resolver-rules=MAP * ~NOTFOUND, EXCLUDE 127.0.0.1",
            "--remote-debugging-port=0", "about:blank"], drop_switches=drop),
        env=engine_probe.environment(folder), stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    try:
        deadline = time.time() + 60
        while time.time() < deadline and engine.poll() is None:
            listing = subprocess.run(["ps", "-axwwo", "pid=,ppid=,command="], capture_output=True, text=True).stdout
            found = sampled(children(listing, engine.pid))
            if len(found) == len(SAMPLED) and (folder / "profile/DevToolsActivePort").exists():
                return found, reporting(engine, folder)
            time.sleep(0.2)
        sys.exit(f"{NAME}: FAIL ({name}): the graphics and network processes did not start")
    finally:
        if engine.poll() is None:
            engine.terminate()
            try:
                engine.wait(20)
            except subprocess.TimeoutExpired:
                engine.kill()


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--out-dir", default=os.environ.get("REARC_ENGINE_OUT"))
    app = Path(parser.parse_args().out_dir or engine_probe.default_out_dir()) / "Chromium.app"
    if not (app / "Contents/Info.plist").is_file():
        print(f"{NAME}: no Chromium in {app.parent}", file=sys.stderr)
        return 2
    signal.signal(signal.SIGTERM, lambda *_: sys.exit(143))
    scratch = engine_probe.scratch("stack-profiler")
    try:
        copy = engine_probe.qa_copy(app, scratch, "stack-profiler")
        darni, missing = launch("darni", copy, scratch, [])
        if any(darni.values()):
            print(f"darni: FAIL: the engine still samples {', '.join(kind for kind, on in darni.items() if on)}")
            return 1
        if missing:
            print(f"darni: FAIL: {'; '.join(missing)}")
            return 1
        print("darni: PASS: no process is sampled; a crash leaves a report and the hang watcher runs")
        control, missing = launch("control", copy, scratch, [SWITCH])
        if not all(control.values()):
            print(f"control: without {SWITCH} the engine does not sample every process either: Chromium changed at this pin")
            return 4
        print(f"control: PASS: without {SWITCH} the graphics and network processes are sampled"
              + (f"; {'; '.join(missing)}" if missing else "; crash and hang reporting are the same"))
        return 0
    finally:
        engine_probe.cleanup(scratch)


if __name__ == "__main__":
    sys.exit(main())
