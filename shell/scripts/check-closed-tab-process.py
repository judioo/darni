#!/usr/bin/env python3
"""Does a closed tab's renderer process end when the tab closes?

Chromium's testing config, which the engine applies, can turn on studies that keep a renderer
after its last page went. At 159.0.8154.59 it turns on TransientKeepAlivePolicy: every renderer
stays for 23 seconds, with all of its memory, in case a page of the same site opens in that time.
Closing heavy tabs then freed nothing for half a minute (owner, 2026-12-03), so Darni turns it
off (`disabledEngineFeatureNames` in ChromiumLaunchArguments.swift). The testing config changes
at every pin: run this at each one, with nothing on screen and nothing leaving this Mac.

  1. "darni":   the engine out dir's Chromium, headless, on an empty scratch profile, with the
                --enable-features and --disable-features of ChromiumLaunchArguments.swift (read
                from the source, so the check follows the list). A local page fills --megabytes
                of memory; its tab is closed; the page's renderer must be gone within --within
                seconds.
  2. "control": the same launch with TransientKeepAlivePolicy taken out of --disable-features.
                The renderer must still run 10 seconds after the close. Without this the first
                result would not show that the off-list entry is what ends the process.

Only loopback is reached: the launch carries --host-resolver-rules="MAP * ~NOTFOUND, EXCLUDE
127.0.0.1", which no option removes; the scratch profile starts with Secure DNS off; there is no
launch when this Mac has a route to the resolver's IPv6 probe address (security
PRE-tab-117-no-ipv6-probe.md); the launch is stopped if the engine says it dropped a switch. The
engine runs with a scratch home folder, so it reads and writes no preferences of the person's own
Darni (the out dir's Chromium has Darni's bundle identifier). The tab is opened and closed over
the engine's own debugging port on 127.0.0.1, which only this out-dir launcher accepts
(ReArcEngineRun drops it in every release engine).

Usage: scripts/heavy-job.sh closed-tab -- python3 scripts/check-closed-tab-process.py [options]
  --out-dir DIR     default: <main checkout>/engine/chromium/src/out/ReArc-codecs-arm64, the
                    release engine. REARC_ENGINE_OUT names another.
  --megabytes N     what the page holds (default 200)
  --within S        "darni": seconds the renderer may take to end (default 5)
  --only RUN        darni or control: one launch only
  --scratch DIR     keep the profiles and logs there (default: a folder in ~/Library/Caches,
                    removed on exit)
Exit status: 0 both verdicts as expected; 1 "darni" failed (a closed tab's renderer stayed);
             2 wrong usage or no engine; 3 not launched (a route to the probe address exists) or
             stopped (a switch was dropped); 4 the control did not keep the renderer (the study
             is gone at this pin: the off-list entry and this check can be looked at again).
"""
import argparse
import ctypes
import http.server
import json
import os
import re
import shutil
import signal
import subprocess
import sys
import tempfile
import threading
import time
import urllib.parse
import urllib.request

NAME = "check-closed-tab-process"
SHELL_DIR = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
KEEP_ALIVE_FEATURES = ["TransientKeepAlivePolicy"]
PROBE_ADDRESS = "2001:4860:4860::8888"
CONTROL_SECONDS = 10

PAGE = b"""<!doctype html><meta charset=utf-8><title>loading</title><body><script>
const megabytes = +(new URLSearchParams(location.search).get('mb') || 200), keep = [];
// Every page of it is written, so it counts in the process's footprint.
for (let i = 0; i < megabytes; i++) { const a = new Uint8Array(1 << 20); for (let j = 0; j < a.length; j += 4096) a[j] = (i + j) & 255; keep.push(a); }
document.title = 'ready';
</script></body>
"""


def main_checkout():
    common = subprocess.check_output(["git", "rev-parse", "--path-format=absolute", "--git-common-dir"], cwd=SHELL_DIR, text=True).strip()
    return os.path.dirname(common)


def swift_list(source, name):
    match = re.search(r"static let %s(?::\s*\[String\])?\s*=\s*\[(.*?)\]" % re.escape(name), source, re.S)
    if not match:
        sys.exit("%s: no %s in the launch arguments source" % (NAME, name))
    return re.findall(r'"([^"]+)"', match.group(1))


def feature_lists():
    """(enabled, disabled) as the shell passes them; the engine's own launch adds two to the first."""
    source = open(os.path.join(SHELL_DIR, "Sources/ReArc/Engine/ChromiumLaunchArguments.swift"), encoding="utf-8").read()
    enabled = swift_list(source, "persistedProfileFeatureNames") + swift_list(source, "enabledEngineFeatureNames")
    disabled = swift_list(source, "disabledEngineFeatureNames") + swift_list(source, "noAIEngineFeatureNames")
    return enabled + ["WebContentsDiscard", "UseSCContentSharingPicker"], disabled


def footprint(pid):
    """phys_footprint in MB (Activity Monitor's Memory), None when the process is gone."""
    info = (ctypes.c_uint64 * 64)()
    if ctypes.CDLL("/usr/lib/libproc.dylib").proc_pid_rusage(pid, 4, ctypes.byref(info)) != 0:
        return None
    return info[9] / 2**20  # after the uuid: user, system, two wakeup counts, pageins, wired, resident, footprint


class Fixture(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        self.send_response(200)
        self.send_header("Content-Type", "text/html")
        self.send_header("Content-Length", str(len(PAGE)))
        self.send_header("Cache-Control", "no-store")
        self.end_headers()
        self.wfile.write(PAGE)

    def log_message(self, *arguments):
        pass


class Engine:
    def __init__(self, chromium, folder, enabled, disabled):
        for name in ("profile", "home", "crashes"):
            os.makedirs(os.path.join(folder, name))
        with open(os.path.join(folder, "profile", "Local State"), "w") as state:
            state.write('{"dns_over_https":{"mode":"off"}}')  # Secure DNS off before the first start
        self.log_path = os.path.join(folder, "engine.log")
        environment = dict(os.environ, CFFIXED_USER_HOME=os.path.join(folder, "home"), BREAKPAD_DUMP_LOCATION=os.path.join(folder, "crashes"))
        self.log = open(self.log_path, "w")
        self.process = subprocess.Popen(
            [chromium, "--headless=new", "--user-data-dir=" + os.path.join(folder, "profile"), "--no-first-run", "--use-mock-keychain",
             "--enable-logging=stderr", "--host-resolver-rules=MAP * ~NOTFOUND, EXCLUDE 127.0.0.1", "--remote-debugging-port=0",
             "--enable-features=" + ",".join(enabled), "--disable-features=" + ",".join(disabled), "about:blank"],
            env=environment, stdout=self.log, stderr=subprocess.STDOUT)
        port_file = os.path.join(folder, "profile", "DevToolsActivePort")
        deadline = time.time() + 30
        while not os.path.exists(port_file):
            if time.time() > deadline or self.process.poll() is not None:
                self.stop()
                sys.exit("%s: FAIL: the engine did not start (%s)" % (NAME, self.log_path))
            time.sleep(0.2)
        time.sleep(0.5)
        self.port = int(open(port_file).read().split()[0])
        self.check_switches()

    def check_switches(self):
        if "ignoring launch switch" in open(self.log_path, errors="replace").read():
            self.stop()
            print("%s: STOPPED: the engine dropped a launch switch" % NAME, file=sys.stderr)
            sys.exit(3)

    def http(self, path, method="GET"):
        request = urllib.request.Request("http://127.0.0.1:%d%s" % (self.port, path), method=method)
        return urllib.request.urlopen(request, timeout=10).read().decode()

    def open_tab(self, url):
        tab = json.loads(self.http("/json/new?" + urllib.parse.quote(url, safe=""), "PUT"))["id"]
        deadline = time.time() + 60
        while time.time() < deadline:
            if any(entry["id"] == tab and entry["title"] == "ready" for entry in json.loads(self.http("/json/list"))):
                return tab
            time.sleep(0.2)
        self.stop()
        sys.exit("%s: FAIL: the fixture page did not load (%s)" % (NAME, self.log_path))

    def renderers(self):
        """{pid: footprint MB} of the engine's renderer processes."""
        listing = subprocess.run(["ps", "-axo", "pid=,ppid=,command="], capture_output=True, text=True).stdout
        result = {}
        for line in listing.splitlines():
            parts = line.split(None, 2)
            if len(parts) == 3 and int(parts[1]) == self.process.pid and "--type=renderer" in parts[2]:
                size = footprint(int(parts[0]))
                if size is not None:
                    result[int(parts[0])] = size
        return result

    def stop(self):
        if self.process.poll() is None:
            self.process.terminate()
            try:
                self.process.wait(20)
            except subprocess.TimeoutExpired:
                self.process.kill()
        self.log.close()


def route_guard(run):
    answer = subprocess.run(["route", "-n", "get", "-inet6", PROBE_ADDRESS], capture_output=True, text=True)
    text = answer.stdout + answer.stderr  # `route` exits 0 either way: only "not in table" allows the launch
    if "not in table" not in text:
        print("%s: NOT LAUNCHED (%s): this Mac has a route to %s, so the engine's IPv6 probe would reach the network" % (NAME, run, PROBE_ADDRESS),
              file=sys.stderr)
        sys.exit(3)
    print('route guard (%s): no route to %s ("not in table")' % (run, PROBE_ADDRESS))


def run(name, chromium, scratch, fixture_port, megabytes, within, enabled, disabled):
    """One launch: (seconds the page's renderer took to end, or None if it still ran when the watch ended)."""
    folder = os.path.join(scratch, name)
    shutil.rmtree(folder, ignore_errors=True)
    route_guard(name)
    engine = Engine(chromium, folder, enabled, disabled)
    try:
        time.sleep(2)
        before = engine.renderers()
        tab = engine.open_tab("http://127.0.0.1:%d/page.html?mb=%d" % (fixture_port, megabytes))
        time.sleep(1.5)
        loaded = engine.renderers()
        # The page's renderer: the one the load filled (Chromium takes its spare for it and starts another).
        mine = [pid for pid, size in loaded.items() if size - before.get(pid, 0) >= megabytes / 2]
        if not mine:
            sys.exit("%s: FAIL (%s): no renderer grew by the page's %d MB" % (NAME, name, megabytes))
        print("%s: the page's renderer holds %.0f MB" % (name, sum(loaded[pid] for pid in mine)))
        engine.http("/json/close/" + tab)
        closed = time.time()
        watch = within if name == "darni" else CONTROL_SECONDS
        ended = None
        while time.time() - closed < watch:
            if not any(pid in engine.renderers() for pid in mine):
                ended = time.time() - closed
                break
            time.sleep(0.1)
        engine.check_switches()
        return ended
    finally:
        engine.stop()


def main():
    parser = argparse.ArgumentParser(add_help=False)
    parser.add_argument("--out-dir", default=os.environ.get("REARC_ENGINE_OUT"))
    parser.add_argument("--megabytes", type=int, default=200)
    parser.add_argument("--within", type=float, default=5)
    parser.add_argument("--only", choices=["darni", "control"])
    parser.add_argument("--scratch")
    parser.add_argument("-h", "--help", action="store_true")
    options = parser.parse_args()
    if options.help:
        print(__doc__)
        return 0
    out_dir = options.out_dir or os.path.join(main_checkout(), "engine/chromium/src/out/ReArc-codecs-arm64")
    chromium = os.path.join(out_dir, "Chromium.app/Contents/MacOS/Chromium")
    if not os.access(chromium, os.X_OK):
        print("%s: no Chromium in %s" % (NAME, out_dir), file=sys.stderr)
        return 2
    enabled, disabled = feature_lists()
    missing = [feature for feature in KEEP_ALIVE_FEATURES if feature not in disabled]
    if missing:
        print("%s: FAIL: ChromiumLaunchArguments.swift does not turn %s off" % (NAME, ", ".join(missing)), file=sys.stderr)
        return 1

    remove_scratch = options.scratch is None
    scratch = options.scratch or tempfile.mkdtemp(prefix="darni-closed-tab.", dir=os.path.expanduser("~/Library/Caches"))
    os.makedirs(scratch, exist_ok=True)
    signal.signal(signal.SIGTERM, lambda *_: sys.exit(143))
    server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Fixture)
    threading.Thread(target=server.serve_forever, daemon=True).start()
    versions = os.path.join(out_dir, "Chromium.app/Contents/Frameworks/Chromium Framework.framework/Versions")
    print("engine: %s (%s)" % (" ".join(v for v in sorted(os.listdir(versions)) if v != "Current"), os.path.basename(out_dir)))
    status = 0
    try:
        if options.only != "control":
            ended = run("darni", chromium, scratch, server.server_address[1], options.megabytes, options.within, enabled, disabled)
            if ended is None:
                print("darni: FAIL: the closed tab's renderer still ran %.0f s after the close" % options.within)
                status = 1
            else:
                print("darni: PASS: the closed tab's renderer ended %.1f s after the close" % ended)
        if options.only != "darni" and status == 0:
            control = [feature for feature in disabled if feature not in KEEP_ALIVE_FEATURES]
            ended = run("control", chromium, scratch, server.server_address[1], options.megabytes, options.within, enabled, control)
            if ended is None:
                print("control: PASS: without %s in the off list the renderer still ran %d s after the close"
                      % (", ".join(KEEP_ALIVE_FEATURES), CONTROL_SECONDS))
            else:
                print("control: the renderer ended %.1f s after the close with %s on: the engine no longer keeps it at this pin"
                      % (ended, ", ".join(KEEP_ALIVE_FEATURES)))
                status = 4
    finally:
        server.shutdown()
        if remove_scratch:
            shutil.rmtree(scratch, ignore_errors=True)
    return status


if __name__ == "__main__":
    sys.exit(main())
