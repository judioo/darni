#!/usr/bin/env python3
"""Does removing an extension create an apps folder in the home's Applications? (security WA-01)

Chromium's AppShortcutManager::OnExtensionUninstalled asks for the apps folder for every
extension that leaves a profile, and asking creates it: ~/Applications/Chromium Apps.localized,
with a strings file and an icon (the icon step leaves an IconServices ExcUserFault report).
Darni removes its blocker extension by itself, so a shipped Darni made that folder. Engine patch
tab/121 makes the apps folder path empty. Run this at every pin and for every engine build, with
nothing on screen and nothing leaving this Mac.

One launch: the engine out dir's Chromium, through the shared launcher (engine_probe.py, security
12-05: a QA copy with its one QA identifier (engine_probe.QA_ID) under ~/Library/Caches/rearc-qa/, mock keychain,
basic password store), headless, on an empty scratch profile and with an empty scratch home folder
(CFFIXED_USER_HOME and HOME), with the --enable-features and
--disable-features of ChromiumLaunchArguments.swift (read from the source) and one plain unpacked
extension (no app, no permissions). The extension is left alone, then removes itself with
chrome.management.uninstallSelf(). The scratch home's Applications folder is listed before the
removal and after it, and the names in ~/Library/Logs/DiagnosticReports are compared before and
after for a new ExcUserFault report of this launch's process.

  --expect none     (default) an engine with tab/121: the scratch home's Applications folder must
                    be absent or empty after the removal, and no new fault report of the process.
  --expect folder   the control, an engine without tab/121: "Chromium Apps.localized" must appear.

  --read-only-applications
                    The scratch home starts with an empty Applications folder that cannot be
                    written (mode 0555). Chromium's own code then gives the apps folder an empty
                    path (GetWritableApplicationsDirectory), which is the path tab/121 always
                    takes. On an engine WITHOUT the patch this shows what every caller does with
                    an empty path: the removal must finish, the engine must go on running with no
                    crash report, and nothing may be made. It does not replace the run on an
                    engine that has the patch.

The person's real ~/Applications is listed (names and birth times only) before and after, and any
difference fails the run. Nothing is ever deleted outside the scratch folder.

Only loopback is reached: --host-resolver-rules="MAP * ~NOTFOUND, EXCLUDE 127.0.0.1", which no
option removes; the scratch profile starts with Secure DNS off; there is no launch when this Mac
has a route to the resolver's IPv6 probe address (security PRE-tab-117-no-ipv6-probe.md); the
launch is stopped if the engine says it dropped a switch. The extension's page is opened over the
engine's own debugging port on 127.0.0.1, which only this out-dir launcher accepts.

Usage: scripts/heavy-job.sh apps-folder -- python3 scripts/check-no-apps-folder.py [options]
  --out-dir DIR     default: <main checkout>/engine/chromium/src/out/ReArc-codecs-arm64, the
                    release engine. REARC_ENGINE_OUT names another.
  --expect WHAT     none (default) or folder
  --read-only-applications   see above; implies --expect none
  --settle S        seconds to watch after the removal (default 30)
  --scratch DIR     keep the copy, profile, home and logs there; under ~/Library/Caches/rearc-qa/
                    (default: a new folder there, removed on exit)
Exit status: 0 as expected; 1 not as expected (with --expect none: the engine made the folder or
             left a fault report); 2 wrong usage or no engine; 3 not launched (a route to the probe
             address exists) or stopped (a switch was dropped); 5 the real ~/Applications changed.
"""
import argparse
import hashlib
import json
import os
import re
import shutil
import signal
import subprocess
import sys
import time
import urllib.parse
import urllib.request

import importlib.util as _importlib_util

# The one engine launcher (security 12-05) and, through it, the shell's feature lists (loaded by path for python3 -I).
_spec = _importlib_util.spec_from_file_location("engine_probe", os.path.join(os.path.dirname(os.path.abspath(__file__)), "engine_probe.py"))
engine_probe = _importlib_util.module_from_spec(_spec)
_spec.loader.exec_module(engine_probe)
launch_features = engine_probe.launch_features

NAME = "check-no-apps-folder"
QA_NAME = "apps-folder"
PROBE_ADDRESS = "2001:4860:4860::8888"
REPORTS = os.path.expanduser("~/Library/Logs/DiagnosticReports")
REAL_APPLICATIONS = os.path.expanduser("~/Applications")

MANIFEST = {"manifest_version": 3, "name": "WA-01 plain extension", "version": "1.0", "background": {"service_worker": "worker.js"}}
REMOVE_PAGE = "<!doctype html><meta charset=utf-8><title>wa01-loaded</title><script src=remove.js></script>\n"
REMOVE_SCRIPT = """document.title = 'wa01-removing';
setTimeout(() => chrome.management.uninstallSelf({showConfirmDialog: false}), 1500);
"""


def feature_lists():
    """(enabled, disabled) as a shipped Darni's engine starts: the shell's lists and the bridge's own."""
    try:
        return launch_features.shipped_feature_lists(launch_features.load())
    except ValueError as error:
        sys.exit("%s: %s" % (NAME, error))


def extension_id(folder):
    """Chromium's id of an unpacked extension: from the SHA-256 of its absolute path."""
    digest = hashlib.sha256(os.path.realpath(folder).encode()).hexdigest()[:32]
    return "".join(chr(ord("a") + int(character, 16)) for character in digest)


def listing(folder, depth=4):
    """Every entry under a folder to some depth, as (relative path, kind, bytes, birth time); names and stat only."""
    entries = []
    if not os.path.isdir(folder):
        return entries
    for root, directories, files in os.walk(folder):
        relative = os.path.relpath(root, folder)
        level = 0 if relative == "." else relative.count(os.sep) + 1
        for name in sorted(directories) + sorted(files):
            path = os.path.join(root, name)
            status = os.lstat(path)
            entries.append((os.path.normpath(os.path.join(relative, name)), "folder" if os.path.isdir(path) else "file",
                            status.st_size if not os.path.isdir(path) else 0,
                            time.strftime("%Y-%m-%d %H:%M:%S", time.localtime(status.st_birthtime))))
        if level + 1 >= depth:
            directories[:] = []
    return sorted(entries)


def real_applications():
    """Names and birth times of the person's own ~/Applications, top level only. No content is read."""
    if not os.path.isdir(REAL_APPLICATIONS):
        return None
    result = {}
    for name in sorted(os.listdir(REAL_APPLICATIONS)):
        result[name] = time.strftime("%Y-%m-%d %H:%M:%S", time.localtime(os.lstat(os.path.join(REAL_APPLICATIONS, name)).st_birthtime))
    return result


def fault_reports():
    try:
        return set(name for name in os.listdir(REPORTS) if name.startswith("ExcUserFault"))
    except OSError:
        return set()


def report_is_of(name, pid):
    """Whether a fault report is of this launch's process: the first line of an .ips file is a JSON header, the rest has the pid."""
    try:
        text = open(os.path.join(REPORTS, name), errors="replace").read(200000)
    except OSError:
        return False
    return re.search(r'"pid"\s*:\s*%d\b' % pid, text) is not None


class Engine:
    def __init__(self, copy, folder, extension, read_only_applications=False):
        for name in ("profile", "home", "crashes"):
            os.makedirs(os.path.join(folder, name))
        if read_only_applications:
            os.mkdir(os.path.join(folder, "home", "Applications"), 0o555)
        self.crashes = os.path.join(folder, "crashes")
        with open(os.path.join(folder, "profile", "Local State"), "w") as state:
            state.write('{"dns_over_https":{"mode":"off"}}')  # Secure DNS off before the first start
        self.home = os.path.join(folder, "home")
        self.log_path = os.path.join(folder, "engine.log")
        # The shared launcher: QA copy, mock keychain, basic password store, scratch profile, the
        # scratch home (CFFIXED_USER_HOME and HOME: folder/home) and the shipped feature lists.
        environment = engine_probe.environment(folder)
        self.log = open(self.log_path, "w")
        self.process = subprocess.Popen(
            engine_probe.command(copy, os.path.join(folder, "profile"), [
                "--headless=new", "--no-first-run", "--enable-logging=stderr",
                "--host-resolver-rules=MAP * ~NOTFOUND, EXCLUDE 127.0.0.1", "--remote-debugging-port=0",
                "--load-extension=" + extension, "about:blank"]),
            env=environment, stdout=self.log, stderr=subprocess.STDOUT)
        port_file = os.path.join(folder, "profile", "DevToolsActivePort")
        deadline = time.time() + 90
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
        return urllib.request.urlopen(request, timeout=20).read().decode()

    def targets(self):
        return json.loads(self.http("/json/list"))

    def open_tab(self, url):
        return json.loads(self.http("/json/new?" + urllib.parse.quote(url, safe=""), "PUT"))["id"]

    def stop(self):
        if self.process.poll() is None:
            self.process.terminate()
            try:
                self.process.wait(30)
            except subprocess.TimeoutExpired:
                self.process.kill()
        self.log.close()


def route_guard():
    answer = subprocess.run(["route", "-n", "get", "-inet6", PROBE_ADDRESS], capture_output=True, text=True)
    text = answer.stdout + answer.stderr  # `route` exits 0 either way: only "not in table" allows the launch
    if "not in table" not in text:
        print("%s: NOT LAUNCHED: this Mac has a route to %s, so the engine's IPv6 probe would reach the network" % (NAME, PROBE_ADDRESS),
              file=sys.stderr)
        sys.exit(3)
    print('route guard: no route to %s ("not in table")' % PROBE_ADDRESS)


def show(title, entries):
    print("%s: %s" % (title, "nothing" if not entries else ""))
    for path, kind, size, born in entries:
        print("    %-62s %-6s %6d bytes  born %s" % (path.replace("\r", "\\r"), kind, size, born))


def wait_for(condition, seconds, step=0.1):
    deadline = time.time() + seconds
    while time.time() < deadline:
        value = condition()
        if value:
            return value
        time.sleep(step)
    return None


def main():
    parser = argparse.ArgumentParser(add_help=False)
    parser.add_argument("--out-dir", default=os.environ.get("REARC_ENGINE_OUT"))
    parser.add_argument("--expect", choices=["none", "folder"], default="none")
    parser.add_argument("--read-only-applications", action="store_true")
    parser.add_argument("--settle", type=float, default=30)
    parser.add_argument("--scratch")
    parser.add_argument("-h", "--help", action="store_true")
    options = parser.parse_args()
    if options.help:
        print(__doc__)
        return 0
    if options.read_only_applications and options.expect == "folder":
        print("%s: --read-only-applications expects no folder" % NAME, file=sys.stderr)
        return 2
    out_dir = options.out_dir or str(engine_probe.default_out_dir())
    app = os.path.join(out_dir, "Chromium.app")
    if not os.path.isfile(os.path.join(app, "Contents/Info.plist")):
        print("%s: no Chromium in %s" % (NAME, out_dir), file=sys.stderr)
        return 2
    feature_lists()  # a missing list stops it here

    remove_scratch = options.scratch is None
    if options.scratch and not engine_probe.under_scratch_root(options.scratch):
        print("%s: --scratch must be under %s" % (NAME, engine_probe.SCRATCH_ROOT), file=sys.stderr)
        return 2
    scratch = options.scratch or str(engine_probe.scratch(QA_NAME))
    os.makedirs(scratch, exist_ok=True)
    scratch = os.path.realpath(scratch)
    folder = os.path.join(scratch, "run")
    shutil.rmtree(folder, ignore_errors=True)
    extension = os.path.join(folder, "extension")
    os.makedirs(extension)
    with open(os.path.join(extension, "manifest.json"), "w") as manifest:
        json.dump(MANIFEST, manifest)
    open(os.path.join(extension, "worker.js"), "w").write("// A plain extension: nothing to do.\n")
    open(os.path.join(extension, "remove.html"), "w").write(REMOVE_PAGE)
    open(os.path.join(extension, "remove.js"), "w").write(REMOVE_SCRIPT)
    identifier = extension_id(extension)
    origin = "chrome-extension://%s/" % identifier

    signal.signal(signal.SIGTERM, lambda *_: sys.exit(143))
    versions = os.path.join(out_dir, "Chromium.app/Contents/Frameworks/Chromium Framework.framework/Versions")
    print("engine: %s (%s), expecting: %s%s" % (" ".join(v for v in sorted(os.listdir(versions)) if v != "Current"), os.path.basename(out_dir),
                                                 "no apps folder" if options.expect == "none" else "the apps folder (control)",
                                                 "; the scratch home's Applications folder is there, empty and read-only"
                                                 if options.read_only_applications else ""))
    real_before = real_applications()
    reports_before = fault_reports()
    copy = os.path.join(scratch, "Chromium.app")
    if os.path.isdir(copy) and not engine_probe.is_qa_copy(copy):
        print("%s: %s is not a QA copy" % (NAME, copy), file=sys.stderr)
        return 2
    if not os.path.isdir(copy):
        copy = str(engine_probe.qa_copy(app, scratch, QA_NAME))
    route_guard()
    engine = Engine(copy, folder, extension, options.read_only_applications)
    status = 0
    try:
        pid = engine.process.pid
        home_applications = os.path.join(engine.home, "Applications")
        # 1. The extension is installed and left alone.
        installed = wait_for(lambda: [t for t in engine.targets() if t.get("url", "").startswith(origin)], 20)
        time.sleep(10)
        engine.check_switches()
        print("extension %s: %s" % (identifier, "loaded (its worker is a target)" if installed else "no worker target seen; its page decides"))
        before = listing(engine.home)
        show("scratch home before the removal (10 s after the load)", before)
        if options.read_only_applications:
            if os.listdir(home_applications) or os.access(home_applications, os.W_OK):
                print("FAIL: the read-only Applications folder is not empty and read-only before the removal")
                return 1
        elif os.path.exists(home_applications):
            print("FAIL: the scratch home has an Applications folder before any extension was removed")
            status = 1
        # 2. Its own page removes it.
        tab = engine.open_tab(origin + "remove.html")
        removing = wait_for(lambda: any(t["id"] == tab and t.get("title") == "wa01-removing" for t in engine.targets()), 20)
        if not removing:
            print("FAIL: the extension's page did not load, so nothing was removed (%s)" % engine.log_path)
            return 1
        asked = time.time()
        gone = wait_for(lambda: not any(t.get("url", "").startswith(origin) for t in engine.targets()), 20)
        if not gone:
            print("FAIL: the extension was not removed (its page is still open)")
            return 1
        removed = time.time()
        print("extension removed: its page and worker went %.2f s after the page loaded" % (removed - asked))
        # A page of a removed extension no longer loads.
        probe = engine.open_tab(origin + "remove.html")
        time.sleep(1.5)
        if any(t["id"] == probe and t.get("title", "").startswith("wa01-") for t in engine.targets()):
            print("FAIL: the extension's page still loads after the removal")
            return 1
        print("extension removed: its page no longer loads")
        # 3. What the removal made.
        def something_made():
            if options.read_only_applications:
                return bool(os.listdir(home_applications)) and time.time()
            return os.path.exists(home_applications) and time.time()
        appeared = wait_for(something_made, options.settle, 0.05)
        if appeared:
            # Seen when first looked for; when it was made is its birth time.
            born = os.lstat(home_applications).st_birthtime if not options.read_only_applications else appeared
            print("the scratch home's Applications folder %s %.2f s before the extension's page and worker were seen gone"
                  % ("got an entry" if options.read_only_applications else "was made", removed - born))
            time.sleep(min(10, options.settle))
        elif options.read_only_applications:
            print("the scratch home's read-only Applications folder is still empty %.0f s after the removal" % options.settle)
        else:
            print("no Applications folder in the scratch home %.0f s after the removal" % options.settle)
        after = listing(engine.home)
        show("scratch home after the removal", after)
        engine.check_switches()
        made = [entry for entry in after if entry[0].startswith("Applications" + os.sep)
                or (entry[0] == "Applications" and not options.read_only_applications)]
        apps_folder = [entry for entry in made if "Apps.localized" in entry[0]]
        # 4. Fault reports of this process (macOS writes them a few seconds late).
        time.sleep(8)
        new_reports = sorted(fault_reports() - reports_before)
        mine = [name for name in new_reports if report_is_of(name, pid)]
        print("new ExcUserFault reports since the start: %d; of this launch's process (pid %d): %s"
              % (len(new_reports), pid, ", ".join(mine) if mine else "none"))
        # The engine after the removal: still running, still answering, no crash report of its own.
        alive = engine.process.poll() is None
        answering = False
        if alive:
            try:
                answering = "Browser" in json.loads(engine.http("/json/version"))
            except Exception:
                answering = False
        dumps = [name for _, _, files in os.walk(engine.crashes) for name in files if name.endswith(".dmp")]
        print("engine after the removal: %s, %s, %d crash dumps" % ("running" if alive else "ENDED (status %s)" % engine.process.poll(),
                                                                   "answering" if answering else "NOT answering", len(dumps)))
        if not alive or not answering or dumps:
            print("FAIL: the engine did not go on running after the removal")
            status = 1
        if options.expect == "none":
            if made:
                print("FAIL: removing an extension made %d entries in the home's Applications" % len(made))
                status = 1
            if mine:
                print("FAIL: the process left a fault report")
                status = 1
            if status == 0 and options.read_only_applications:
                print("PASS (empty path forced, engine as built): with the apps folder path empty the removal finished, the engine went on "
                      "running, nothing was made and no fault report was left")
            elif status == 0:
                print("PASS: removing an extension made nothing in the home's Applications and left no fault report")
        else:
            if apps_folder:
                print("CONTROL PASS: without tab/121 the removal made %s%s" % (apps_folder[0][0], "" if mine else " (no fault report this time)"))
            else:
                print("CONTROL FAIL: this engine made no apps folder, so the run does not show what tab/121 changes")
                status = 1
    finally:
        engine.stop()
        if options.read_only_applications and os.path.isdir(os.path.join(engine.home, "Applications")):
            os.chmod(os.path.join(engine.home, "Applications"), 0o755)  # the scratch folder's own, so it can be removed
        real_after = real_applications()
        if real_after != real_before:
            print("FAIL: the person's own ~/Applications changed during the run")
            print("  before: %s" % json.dumps(real_before, ensure_ascii=False))
            print("  after:  %s" % json.dumps(real_after, ensure_ascii=False))
            status = 5
        else:
            print("the person's own ~/Applications: %s entries, unchanged (names and birth times)"
                  % ("no folder," if real_before is None else len(real_before)))
        time.sleep(3)  # helpers end a moment after the browser
        leftover = subprocess.run(["pgrep", "-f", folder], capture_output=True, text=True).stdout.split()
        if leftover:
            print("note: processes of this run still alive: %s" % " ".join(leftover))
        engine_probe.cleanup(scratch, keep=not remove_scratch)
    return status


if __name__ == "__main__":
    sys.exit(main())
