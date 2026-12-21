#!/usr/bin/env python3
"""Does the engine's component updater name a component Darni refuses (security NA-02, NA-05)?

Chromium's component updater asks Google (https://update.googleapis.com/service/update2/json,
traffic annotation update_client) for a new version of every component it has registered. The
request's body lists each component's id, so a registered component is named to Google at every
check, and fetched when Google offers it. Darni ships no AI: a shipped 2565 or 2606 still
registered, named and fetched the on-device models manifest, and registered Actor Safety Lists
and the WASM TTS Engine. Engine patch tab/124 stops all three: the refused rows of
docs/engine/NA-01/components.tsv, read through release/component_list.py. Checked with the updater's own check
going out, and nothing leaving this Mac:

  One launch: the engine out dir's Chromium (a QA copy, through engine_probe.py), headless, on a
  scratch profile, with the feature lists a shipped Darni passes, until the updater has made its
  first check of everything registered (one minute after the start) and --settle seconds more. The update
  server's name is mapped to a stand-in on loopback, for https and for the http fallback, which
  records each request's body. The stand-in cannot sign an answer, so the engine counts every
  check as failed and installs nothing.

  FAIL when a request to the stand-in names a refused id, when chrome://components (read through
  DevTools after the check) lists a refused name, when one of the three folders an earlier
  build downloaded, put into the profile before the launch, is still there at the end, or when
  the neighbour put beside them (a folder whose name starts with one of theirs) is gone:
  security's condition for the patch's deletions, 2026-12-14.

  The check proves nothing, and fails as a method failure, when the stand-in saw no update check,
  or one that does not name CRLSet (the sign that the ids were read), when chrome://components
  was not read, or when the net log shows anything of the kind below.

Only loopback is reached: the launch carries --host-resolver-rules="MAP update.googleapis.com:443
127.0.0.1:<port>, MAP update.googleapis.com:80 127.0.0.1:<port>, MAP * ~NOTFOUND, EXCLUDE
127.0.0.1", which no option removes. As in check-autofill-server-egress.py: the page is loaded
from the literal 127.0.0.1 and is listening before the launch, the scratch profile starts with
Secure DNS off, there is no launch when this Mac has a route to the resolver's IPv6 probe
address, the launch is stopped if the engine says it dropped a switch, and the verdict fails on a
name resolved (but the update server's, to loopback), a socket connected outside this Mac or any
sign of Chromium's DNS probe.

This is the engine as headless Chromium with Darni's lists. The components are registered by
the browser process at its start, before any tab: the same code in a shipped Darni.

Usage: python3 scripts/check-component-update-egress.py [options]
  --out-dir DIR   default: <main checkout>/engine/chromium/src/out/ReArc-codecs-arm64, the
                  release engine. REARC_ENGINE_OUT names another.
  --seconds N     how long to wait for the updater's check (default 150; it comes after 60)
  --settle N      seconds the launch goes on after the first check, for its fallback request and
                  the start-up clean-up (default 20)
  --scratch DIR   keep the copy, profile, net log and summary there; under
                  ~/Library/Caches/rearc-qa/ (default: a new folder there, removed on exit)
  --json FILE     write what was read (requests, ids, components, folders) as JSON
Exit status: 0 no refused component named, listed or left on disk; 1 one was; 2 wrong usage or no
             engine; 3 not launched (a route to the probe address exists), stopped (a switch was
             dropped) or the method failed (no update check seen, the list not read, something
             reached outside this Mac).
"""
import argparse
import http.server
import importlib.util
import json
import os
import re
import shutil
import signal
import ssl
import subprocess
import sys
import threading
import time

HERE = os.path.dirname(os.path.abspath(__file__))


def _load(name, file):
    spec = importlib.util.spec_from_file_location(name, os.path.join(HERE, file))
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


# The one engine launcher (security 12-05), the net-log reading of the Autofill and AI Mode
# checks, the reviewed component list, and the component gate's certificate and DevTools client
# (shared helpers for those are consistency's should 2 and could 3, REVIEW-2422811ae-5cb4afe59).
engine_probe = _load("engine_probe", "engine_probe.py")
autofill_egress = _load("check_autofill_server_egress", "check-autofill-server-egress.py")
component_list = _load("component_list", os.path.join("release", "component_list.py"))
components_gate = _load("check_no_ai_components", os.path.join("release", "check-no-ai-components.py"))
netlog = autofill_egress.netlog
launch_features = engine_probe.launch_features

NAME = "check-component-update-egress"
QA_NAME = "component-egress"
UPDATE_HOST = "update.googleapis.com"
UPDATE_PATH = "/service/update2/json"
COMPONENTS = component_list.load()
REFUSED = component_list.refused(COMPONENTS)
# A component every Darni registers: an update check that does not name it was not read.
CONTROL_NAME = "CRLSet"
CONTROL_ID = component_list.by_name(COMPONENTS, CONTROL_NAME)["id"]
RESOLVER_RULES = ("--host-resolver-rules=MAP %s:443 127.0.0.1:{tls}, MAP %s:80 127.0.0.1:{plain}, "
                  "MAP * ~NOTFOUND, EXCLUDE 127.0.0.1" % (UPDATE_HOST, UPDATE_HOST))
COMPONENT_ID = re.compile(r"(?<![a-p])[a-p]{32}(?![a-p])")
# A folder beside the three, its name starting with one of theirs: the engine must leave it.
NEIGHBOUR = "ActorSafetyListsKept"
PAGE = b"<!doctype html><meta charset=utf-8><title>blank</title><body>component update check</body>\n"


def resolver_rules(tls_port, plain_port):
    return RESOLVER_RULES.format(tls=tls_port, plain=plain_port)


def ids_in(body):
    """The component ids a request's body names: the appids of an update check (protocol 4.0:
    request.apps[].appid; 3.x: request.app[].appid), and any other 32-letter id in its text, so
    a changed protocol still shows them."""
    text = body.decode("utf-8", "replace") if isinstance(body, bytes) else str(body)
    found = set(COMPONENT_ID.findall(text))
    try:
        request = json.loads(text).get("request", {})
        apps = request.get("apps") or request.get("app") or []
        found.update(str(app.get("appid")) for app in apps if isinstance(app, dict) and app.get("appid"))
    except (ValueError, AttributeError):
        pass
    return sorted(found)


def is_update_check(entry):
    """A request to the update server's address that names at least one component."""
    return entry["host"].split(":")[0] == UPDATE_HOST and entry["path"] == UPDATE_PATH and bool(entry["ids"])


def is_full_check(entry):
    """The updater's own check of everything registered (it names CRLSet), not a request for one
    component on demand: an engine without tab/124 asks for the models manifest alone, five
    seconds after its start."""
    return is_update_check(entry) and CONTROL_ID in entry["ids"]


class StandIn(http.server.BaseHTTPRequestHandler):
    """The update server on loopback (https and http), and the launch's blank page."""
    seen = []
    scheme = "http"

    def record(self, body=b""):
        StandIn.seen.append({"scheme": self.scheme, "method": self.command, "host": self.headers.get("Host", ""),
                             "path": self.path.split("?")[0], "bytes": len(body), "ids": ids_in(body)})

    def answer(self, status, content_type, body):
        self.send_response(status)
        self.send_header("Content-Type", content_type)
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Cache-Control", "no-store")
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):
        self.record()
        if self.path == "/blank":
            self.answer(200, "text/html", PAGE)
        else:
            self.answer(404, "text/plain", b"")

    def do_POST(self):
        body = self.rfile.read(int(self.headers.get("Content-Length") or 0))
        self.record(body)
        # Not signed (the client's CUP check refuses it): every check fails and nothing is installed.
        self.answer(200, "application/json", b"{}")

    def log_message(self, *arguments):
        pass


class TLSStandIn(StandIn):
    scheme = "https"


def start_standins(key, cert):
    plain = http.server.ThreadingHTTPServer(("127.0.0.1", 0), StandIn)
    tls = http.server.ThreadingHTTPServer(("127.0.0.1", 0), TLSStandIn)
    context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    context.load_cert_chain(str(cert), str(key))
    tls.socket = context.wrap_socket(tls.socket, server_side=True)
    for server in (plain, tls):
        threading.Thread(target=server.serve_forever, daemon=True).start()
    return plain, tls


def seed_folders(profile):
    """What an earlier build downloaded, as folders with one file each, and the neighbour the
    engine must leave; returns (the three folders' paths, the neighbour's path)."""
    paths = []
    for name in [component["folder"] for component in REFUSED.values()] + [NEIGHBOUR]:
        folder = os.path.join(profile, name, "1.0.0.0")
        os.makedirs(folder)
        with open(os.path.join(folder, "manifest.json"), "w") as manifest:
            manifest.write('{"manifest_version": 2, "name": "seeded by %s", "version": "1.0.0.0"}\n' % NAME)
        paths.append(os.path.join(profile, name))
    return paths[:-1], paths[-1]


def judge(requests, components, folders_left, neighbour_kept=True):
    """(the verdict's failures, the method's failures) from what the stand-in saw, what
    chrome://components listed (a list of names, or None when it was not read), the seeded
    folders still on disk and whether the neighbour is."""
    verdict, method = [], []
    checks = [entry for entry in requests if is_update_check(entry)]
    named = sorted({identifier for entry in requests for identifier in entry["ids"]})
    by_id = {component["id"]: name for name, component in REFUSED.items()}
    for identifier in named:
        if identifier in by_id:
            where = sorted({"%s %s://%s%s" % (entry["method"], entry["scheme"], entry["host"], entry["path"])
                            for entry in requests if identifier in entry["ids"]})
            verdict.append("a request names %s (%s): %s" % (by_id[identifier], identifier, ", ".join(where)))
    if not checks:
        method.append("the stand-in saw no update check: nothing shows which components the engine names")
    elif CONTROL_ID not in named:
        method.append("no update check names %s (%s): the ids were not read" % (CONTROL_NAME, CONTROL_ID))
    if components is None:
        method.append("chrome://components was not read")
    else:
        for name in sorted(set(components) & set(REFUSED)):
            verdict.append("chrome://components lists %s" % name)
        if CONTROL_NAME not in components:
            method.append("chrome://components does not list %s: the list was not read" % CONTROL_NAME)
    for folder in folders_left:
        verdict.append("the folder %s of an earlier build is still in the profile" % os.path.basename(folder))
    if not neighbour_kept:
        verdict.append("the folder %s, which is not one of the three, was removed from the profile" % NEIGHBOUR)
    return verdict, method


def net_log_failures(path, rules, scratch=None, out=print):
    """Print one launch's net log summary and return the method's failures it shows."""
    constants, events, cut_short = autofill_egress.read_events(path)
    type_names = {number: name for name, number in constants.get("logEventTypes", {}).items()}
    error_names = {number: name for name, number in constants.get("netError", {}).items()}

    def error_name(number):
        return "no result yet" if number is None else "OK" if number == 0 else "%s (%d)" % (error_names.get(number, "?"), number)

    requests = autofill_egress.url_requests(constants, events)
    probe_signs = autofill_egress.dns_probe_signs(constants, events)
    lookups, open_lookup, connects, connecting = [], {}, {}, {}
    for event in events:
        params = event.get("params") or {}
        source = (event.get("source") or {}).get("id")
        name = type_names.get(event.get("type"), str(event.get("type")))
        if name == "HOST_RESOLVER_MANAGER_REQUEST":
            if "host" in params:
                lookups.append({"host": str(params["host"]), "error": None, "answered": False})
                open_lookup[source] = lookups[-1]
            elif source in open_lookup:
                entry = open_lookup.pop(source)
                entry["error"] = params.get("net_error", 0)
                entry["answered"] = "net_error" not in params or bool(params.get("results") or params.get("address_list"))
        for address in netlog.addresses_in(params):
            connects.setdefault(address, {"events": set(), "error": None})["events"].add(name)
            connecting[source] = address
        if "net_error" in params and "CONNECT" in name and source in connecting:
            connects[connecting[source]]["error"] = params["net_error"]

    def clean(value):
        if scratch:
            value = value.replace(scratch, "<scratch>")
        return re.sub(r"/(?:Users|private|var|tmp)/[^\s\"',]*", "<path>", value)

    def host_of(lookup):
        return lookup["host"].split("://")[-1].rsplit(":", 1)[0]

    command_line = str(constants.get("clientInfo", {}).get("command_line", ""))
    rules_kept = rules in command_line
    # The update server's name answers with loopback by the rule; nothing else may answer.
    resolved = [entry for entry in lookups if entry["answered"] and host_of(entry) not in ("127.0.0.1", UPDATE_HOST)]
    outside = {address: entry for address, entry in connects.items() if not netlog.is_loopback(address)}
    outside_connected = {address: entry for address, entry in outside.items() if entry["error"] in (None, 0)}
    page_loads = [entry for entry in requests if entry["url"].startswith("http://127.0.0.1:") and entry["url"].endswith("/blank")]
    to_update_server = [entry for entry in requests if UPDATE_HOST in entry["url"]]

    out("engine: %s; net log: %d events%s; %d URL requests (%d to %s), %d name lookups" % (
        constants.get("clientInfo", {}).get("version", "?"), len(events),
        " (cut short: the engine was stopped)" if cut_short else "", len(requests), len(to_update_server), UPDATE_HOST, len(lookups)))
    out("resolver rules (the update server to loopback, every other name refused, EXCLUDE 127.0.0.1) on the command line: %s" % rules_kept)
    out("URL requests (count, annotation, result, address without its query):")
    grouped = {}
    for entry in requests:
        key = (str(entry["annotation"]), error_name(entry["error"]), clean(entry["url"].split("?")[0])[:120])
        grouped[key] = grouped.get(key, 0) + 1
    for (annotation, result, url), count in grouped.items():
        out("  x%-3d %-26s %-30s %s" % (count, annotation, result, url))
    out("name lookups (name: result):")
    seen = {}
    for entry in lookups:
        key = (entry["host"], "ANSWERED" if entry["answered"] else error_name(entry["error"]))
        seen[key] = seen.get(key, 0) + 1
    for (host, result), count in seen.items():
        out("  %s: %s%s" % (host, result, " x%d" % count if count > 1 else ""))
    out("socket addresses that are not loopback:")
    if not outside:
        out("  none")
    for address, entry in outside.items():
        out("  %s: %s, %s" % (address, "/".join(sorted(entry["events"])), error_name(entry["error"])))
    out("signs of Chromium's DNS probe: %s" % (", ".join(probe_signs) or "none"))

    method = []
    if not rules_kept:
        method.append("the engine's command line does not carry %s" % rules)
    if not page_loads:
        method.append("the net log shows no load of the blank page")
    if resolved:
        method.append("a name was resolved: " + ", ".join(sorted({entry["host"] for entry in resolved})))
    if outside_connected:
        method.append("a socket connected outside this Mac: " + ", ".join(sorted(outside_connected)))
    if probe_signs:
        method.append("Chromium's DNS probe ran: " + ", ".join(probe_signs))
    return method


def read_components(profile, wait=5):
    """chrome://components through DevTools: [{name, version, status}], or None when it could not be read."""
    port_file = os.path.join(profile, "DevToolsActivePort")
    try:
        port, path = open(port_file).read().split()[:2]
        tools = components_gate.DevTools("ws://127.0.0.1:%s%s" % (port, path))
        listed = tools.evaluate_in("chrome://components", components_gate.COMPONENTS_JS, wait)
        if not isinstance(listed, dict) or not str(listed.get("href", "")).startswith("chrome://components"):
            return None, tools
        return listed.get("components") or None, tools
    except (OSError, ValueError, RuntimeError) as error:
        print("%s: chrome://components: %s" % (NAME, error), file=sys.stderr)
        return None, None


def run(copy, scratch, plain_port, tls_port, spki, seconds, settle, source=None):
    """One launch. Returns what was read: {requests, components, folders_left, net_log, rules}."""
    folder = os.path.join(scratch, "darni")
    shutil.rmtree(folder, ignore_errors=True)
    profile = os.path.join(folder, "profile")
    os.makedirs(profile)
    with open(os.path.join(profile, "Local State"), "w") as state:
        state.write('{"dns_over_https":{"mode":"off"}}')  # Secure DNS off before the first start
    seeded, neighbour = seed_folders(profile)
    engine_probe.route_guard(NAME, "darni")
    rules = resolver_rules(tls_port, plain_port)
    log_path, net_log = os.path.join(folder, "engine.log"), os.path.join(folder, "netlog.json")
    print("==> up to %d s for the updater's check of every component, then %d s more" % (seconds, settle), flush=True)
    components, tools = None, None
    with open(log_path, "w") as log:
        # The shared launcher: QA copy, mock keychain, basic password store, scratch profile and
        # home, and the feature lists a shipped Darni's engine starts with.
        process = subprocess.Popen(
            engine_probe.command(copy, profile, [
                "--headless=new", "--no-first-run", "--no-default-browser-check", "--enable-logging=stderr",
                "--remote-debugging-port=0", rules, "--ignore-certificate-errors-spki-list=" + spki,
                "--log-net-log=" + net_log, "http://127.0.0.1:%d/blank" % plain_port], source=source),
            env=engine_probe.environment(folder), stdout=log, stderr=subprocess.STDOUT)
        try:
            deadline, first_check = time.time() + seconds, None
            while time.time() < (first_check + settle if first_check else deadline):
                time.sleep(0.5)
                if "ignoring launch switch" in open(log_path, errors="replace").read():
                    print("%s: STOPPED: the engine dropped a launch switch" % NAME, file=sys.stderr)
                    sys.exit(3)
                if process.poll() is not None:
                    print("%s: FAIL: the engine ended by itself (%s)" % (NAME, log_path), file=sys.stderr)
                    sys.exit(3)
                if first_check is None and any(is_full_check(entry) for entry in list(StandIn.seen)):
                    first_check = time.time()
                    print("    the updater's check of every component after %.0f s" % (first_check - (deadline - seconds)), flush=True)
            components, tools = read_components(profile)
            if tools is not None:
                try:
                    tools.call("Browser.close")  # a clean end, so the net log is whole
                except Exception:
                    pass
        finally:
            try:
                process.wait(20 if tools is not None else 0.1)
            except subprocess.TimeoutExpired:
                process.terminate()
                try:
                    process.wait(20)
                except subprocess.TimeoutExpired:
                    process.kill()
                    process.wait()
    return {"requests": list(StandIn.seen), "components": components,
            "folders_left": [path for path in seeded if os.path.exists(path)],
            "neighbour_kept": os.path.isfile(os.path.join(neighbour, "1.0.0.0", "manifest.json")),
            "net_log": net_log, "rules": rules}


def report(result, scratch=None, out=print):
    """Print what one launch showed and return (verdict failures, method failures)."""
    requests = result["requests"]
    out("requests the stand-in saw (count, method, address, ids named):")
    grouped = {}
    for entry in requests:
        key = (entry["method"], "%s://%s%s" % (entry["scheme"], entry["host"], entry["path"]), len(entry["ids"]))
        grouped[key] = grouped.get(key, 0) + 1
    for (method_name, address, ids), count in grouped.items():
        out("  x%-3d %-5s %-62s %d ids" % (count, method_name, address, ids))
    named = sorted({identifier for entry in requests for identifier in entry["ids"]})
    out("component ids named in update requests (%d): %s" % (len(named), ", ".join(named) or "none"))
    listed = result["components"]
    out("chrome://components (%s): %s" % (
        "not read" if listed is None else len(listed),
        "; ".join("%s %s [%s]" % (c.get("name"), c.get("version"), c.get("status")) for c in listed or [])))
    out("folders of an earlier build still in the profile: %s" % (
        ", ".join(os.path.basename(path) for path in result["folders_left"]) or "none (all %d removed)" % len(REFUSED)))
    out("the neighbour folder %s: %s" % (NEIGHBOUR, "kept, with its file" if result["neighbour_kept"] else "REMOVED"))
    names = None if listed is None else [component.get("name") for component in listed]
    verdict, method = judge(requests, names, result["folders_left"], result["neighbour_kept"])
    method += net_log_failures(result["net_log"], result["rules"], scratch, out)
    for failure in method:
        out("FAIL (method): %s" % failure)
    for failure in verdict:
        out("FAIL: %s" % failure)
    if not method and not verdict:
        checks = [entry for entry in requests if is_update_check(entry)]
        out("PASS: %d update check(s) named %d components, %s among them and none of %s; chrome://components lists none "
            "of them; their folders are gone and the neighbour stays; nothing connected outside this Mac" % (
                len(checks), len(named), CONTROL_NAME, ", ".join(sorted(REFUSED))))
    return verdict, method


def main():
    parser = argparse.ArgumentParser(add_help=False)
    parser.add_argument("--out-dir", default=os.environ.get("REARC_ENGINE_OUT"))
    parser.add_argument("--seconds", type=int, default=150)
    parser.add_argument("--settle", type=int, default=20)
    parser.add_argument("--scratch")
    parser.add_argument("--json")
    parser.add_argument("-h", "--help", action="store_true")
    options = parser.parse_args()
    if options.help:
        print(__doc__)
        return 0
    if options.seconds < 70 or options.settle < 5:
        print("%s: --seconds needs 70 or more (the first check comes after 60) and --settle 5 or more" % NAME, file=sys.stderr)
        return 2
    out_dir = options.out_dir or str(engine_probe.default_out_dir())
    app = os.path.join(out_dir, "Chromium.app")
    if not os.path.isfile(os.path.join(app, "Contents/Info.plist")):
        print("%s: no Chromium in %s" % (NAME, out_dir), file=sys.stderr)
        return 2
    try:
        source = launch_features.load()
        launch_features.shipped_feature_lists(source)
    except (OSError, ValueError) as error:
        print("%s: %s" % (NAME, error), file=sys.stderr)
        return 2
    if options.scratch and not engine_probe.under_scratch_root(options.scratch):
        print("%s: --scratch must be under %s" % (NAME, engine_probe.SCRATCH_ROOT), file=sys.stderr)
        return 2
    remove_scratch = options.scratch is None
    scratch = os.path.realpath(options.scratch or str(engine_probe.scratch(QA_NAME)))
    os.makedirs(scratch, exist_ok=True)
    signal.signal(signal.SIGTERM, lambda *_: sys.exit(143))
    copy = os.path.join(scratch, "Chromium.app")
    if os.path.isdir(copy) and not engine_probe.is_qa_copy(copy):
        print("%s: %s is not a QA copy" % (NAME, copy), file=sys.stderr)
        return 2
    status = 3
    plain = tls = None
    try:
        if not os.path.isdir(copy):
            copy = str(engine_probe.qa_copy(app, scratch, QA_NAME))
        key, cert, spki = components_gate.make_cert(components_gate.Path(scratch), UPDATE_HOST)
        # The stand-ins listen before the launch: a page that failed to load would start the DNS probe.
        plain, tls = start_standins(key, cert)
        versions = os.path.join(out_dir, "Chromium.app/Contents/Frameworks/Chromium Framework.framework/Versions")
        print("engine: %s (%s); lists: this checkout's ChromiumLaunchArguments.swift" % (
            " ".join(v for v in sorted(os.listdir(versions)) if v != "Current"), os.path.basename(out_dir)))
        result = run(copy, scratch, plain.server_address[1], tls.server_address[1], spki, options.seconds, options.settle, source)
        lines = []
        verdict, method = report(result, scratch, lines.append)
        with open(os.path.join(scratch, "summary.txt"), "w") as summary:
            summary.write("\n".join(lines) + "\n")
        print("\n".join(lines), flush=True)
        if options.json:
            with open(options.json, "w") as record:
                json.dump({"requests": result["requests"], "components": result["components"],
                           "folders_left": [os.path.basename(path) for path in result["folders_left"]],
                           "neighbour_kept": result["neighbour_kept"],
                           "verdict": verdict, "method": method}, record, indent=1)
        status = 3 if method else 1 if verdict else 0
    finally:
        for server in (plain, tls):
            if server is not None:
                server.shutdown()
        engine_probe.cleanup(scratch, keep=not remove_scratch)
    print("%s: %s" % (NAME, "PASS" if status == 0 else "FAIL (exit %d)" % status))
    return status


if __name__ == "__main__":
    sys.exit(main())
