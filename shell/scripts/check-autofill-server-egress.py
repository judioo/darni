#!/usr/bin/env python3
"""Does the engine tell Google's Autofill server which forms a page has (security EG-02)?

Chromium's Autofill asks a server for field predictions for every form it sees: a request with
the form's signature (hashes of its field structure) to https://content-autofill.googleapis.com,
traffic annotation autofill_query, with the build's Google API key. After a form is submitted it
can upload its own findings there too (autofill_upload). One feature gates both,
AutofillServerCommunication, and Darni turns it off (`disabledEngineFeatureNames` in
ChromiumLaunchArguments.swift). Checked with nothing on screen and nothing leaving this Mac:

  1. "darni":   the engine out dir's Chromium (a QA copy, through engine_probe.py), headless, on
                an empty scratch profile, with the --enable-features and --disable-features of
                ChromiumLaunchArguments.swift (read from the source, so the check follows the
                list). It loads a loopback page with an address form and a card form for
                --seconds. Its net log must hold no request with either annotation and none to
                the Autofill server.
  2. "control": the same launch with AutofillServerCommunication taken out of --disable-features.
                Its net log must show the query made and failed at the name lookup. Without this
                the first result would prove nothing.

  --lists FILE  read the feature lists from another ChromiumLaunchArguments.swift (an older
                release's), to see what that release does. One launch, "darni"; no control.

This is the engine as headless Chromium with Darni's lists: Chrome's own tab helpers, not the
bridge's. The bridge's own tabs are checked by engine/tests/run_c_abi.py autofill_local.

Only loopback is reached: the launch carries --host-resolver-rules="MAP * ~NOTFOUND, EXCLUDE
127.0.0.1", which no option removes. The EXCLUDE matters twice. Without it the page itself fails
its lookup, and a tab of headless Chromium then runs Chromium's DNS probe, which asks the system
resolver and 8.8.8.8 for google.com whatever the rules say (security, 2026-12-13: two lookups
left the Mac from a trial without it). So the page is loaded from the literal 127.0.0.1 only, the
fixture is listening before the launch, and the verdict fails on any sign of that probe. The
scratch profile starts with Secure DNS off; there is no launch when this Mac has a route to the
resolver's IPv6 probe address; the launch is stopped if the engine says it dropped a switch. The
engine starts through the shared launcher (engine_probe.py): a QA copy with its one QA
identifier under ~/Library/Caches/rearc-qa/, mock keychain, basic password store, a scratch
profile and home folder.

scripts/release.sh runs it on the release engine before a DMG is made, with --out-dir only, and
stops on any exit status but 0 (security, 2026-12-14).

Usage: python3 scripts/check-autofill-server-egress.py [options]
  --out-dir DIR   default: <main checkout>/engine/chromium/src/out/ReArc-codecs-arm64, the
                  release engine. REARC_ENGINE_OUT names another.
  --seconds N     how long each launch runs (default 20; the first query goes out in the first second)
  --only RUN      darni or control: one launch only
  --lists FILE    see above
  --scratch DIR   keep the copy, profiles, net logs and summaries there; under
                  ~/Library/Caches/rearc-qa/ (default: a new folder there, removed on exit)
Exit status: 0 the verdicts as expected; 1 "darni" failed (the engine asked the Autofill server);
             2 wrong usage or no engine; 3 not launched (a route to the probe address exists),
             stopped (a switch was dropped) or the method failed (something reached outside this
             Mac, or the page never loaded); 4 the control made no query (the feature no longer
             gates it at this pin: look at the off-list entry and this check again).
"""
import argparse
import http.server
import importlib.util
import json
import os
import re
import shutil
import signal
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


# The one engine launcher (security 12-05) and the net-log reading of the AI Mode check.
engine_probe = _load("engine_probe", "engine_probe.py")
netlog = _load("check_aim_eligibility_egress", "check-aim-eligibility-egress.py")
launch_features = engine_probe.launch_features

NAME = "check-autofill-server-egress"
QA_NAME = "autofill-egress"
FEATURE = "AutofillServerCommunication"
SERVER_HOST = "content-autofill.googleapis.com"
ANNOTATIONS = ("autofill_query", "autofill_upload")
RESOLVER_RULES = "--host-resolver-rules=MAP * ~NOTFOUND, EXCLUDE 127.0.0.1"
# Chromium's DNS probe (chrome/browser/net/dns_probe_runner.cc) asks for this name on port 53 of
# the system resolver and of Google's public one, outside the resolver rules.
DNS_PROBE_NAME = "google.com"
DNS_PROBE_SERVERS = ("8.8.8.8", "8.8.4.4")
SOCKET_EVENTS = ("TCP_CONNECT_ATTEMPT", "SOCKET_CONNECT", "UDP_CONNECT", "UDP_BYTES_SENT", "UDP_BYTES_RECEIVED")
# Names for the annotations these launches are known to make; others print as their number.
KNOWN_ANNOTATIONS = ANNOTATIONS + ("navigation_url_loader", "favicon_loader", "network_time_component", "update_client",
                                   "safe_browsing_v4_update")

PAGE = b"""<!doctype html><meta charset=utf-8><title>form</title><body>
<form id="a" action="/done" method="get">
<label>Name <input id="name" name="name" autocomplete="name"></label>
<label>Street <input id="street" name="street" autocomplete="street-address"></label>
<label>City <input id="city" name="city" autocomplete="address-level2"></label>
<label>Postcode <input id="zip" name="zip" autocomplete="postal-code"></label>
<label>Email <input id="email" name="email" autocomplete="email"></label>
</form>
<form id="c" action="/done" method="get">
<label>Name on card <input id="ccname" name="ccname" autocomplete="cc-name"></label>
<label>Card number <input id="ccnum" name="ccnum" autocomplete="cc-number"></label>
<label>Expires <input id="ccexp" name="ccexp" autocomplete="cc-exp"></label>
</form></body>
"""


class Fixture(http.server.BaseHTTPRequestHandler):
    served = []

    def do_GET(self):
        body = PAGE if self.path == "/form" else b""
        Fixture.served.append(self.path)
        self.send_response(200 if body else 404)
        self.send_header("Content-Type", "text/html")
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Cache-Control", "no-store")
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, *arguments):
        pass


def read_events(path):
    """(constants, events, cut short) of a net log; the events of one a stopped engine left unfinished too."""
    log, _, cut_short = netlog.load_net_log(path)
    return log.get("constants", {}), log.get("events", []), cut_short


def url_requests(constants, events):
    """The URL requests of a net log: [{url, annotation (its name when known here, else its number), error}]."""
    type_names = {number: name for name, number in constants.get("logEventTypes", {}).items()}
    names = {netlog.annotation_hash(name): name for name in KNOWN_ANNOTATIONS}
    requests = {}
    for event in events:
        params = event.get("params") or {}
        source = (event.get("source") or {}).get("id")
        name = type_names.get(event.get("type"))
        # REQUEST_ALIVE names the address and the annotation (a number in a string).
        if name in ("REQUEST_ALIVE", "URL_REQUEST_START_JOB") and "url" in params:
            entry = requests.setdefault(source, {"url": params["url"], "annotation": None, "error": None})
            if "traffic_annotation" in params:
                try:
                    entry["annotation"] = names.get(int(params["traffic_annotation"]), int(params["traffic_annotation"]))
                except (TypeError, ValueError):
                    entry["annotation"] = params["traffic_annotation"]
        if source in requests and "net_error" in params:
            requests[source]["error"] = params["net_error"]
    return list(requests.values())


def autofill_server_requests(constants, events):
    """The requests a net log shows to Google's Autofill server, by address or by annotation."""
    return [entry for entry in url_requests(constants, events)
            if SERVER_HOST in entry["url"] or entry["annotation"] in ANNOTATIONS]


def dns_probe_signs(constants, events):
    """What a net log shows of Chromium's DNS probe, or of any name asked outside the resolver
    rules: a resolver job or DNS query for the probe's name, any DNS query at all (with every
    name refused or loopback there is none), a socket to port 53 or to Google's resolvers."""
    type_names = {number: name for name, number in constants.get("logEventTypes", {}).items()}
    signs = set()
    for event in events:
        params = event.get("params") or {}
        name = type_names.get(event.get("type"), "")
        if name.startswith("DNS_TRANSACTION"):
            signs.add("%s%s" % (name, " for %s" % (params.get("hostname") or params.get("qname"))
                                if params.get("hostname") or params.get("qname") else ""))
        elif name.startswith("HOST_RESOLVER_MANAGER") and str(params.get("host", "")).split("://")[-1].split(":")[0] == DNS_PROBE_NAME:
            signs.add("%s for %s" % (name, params["host"]))
        if name in SOCKET_EVENTS:
            for address in netlog.addresses_in(params):
                if address.endswith(":53") or address.rsplit(":", 1)[0] in DNS_PROBE_SERVERS:
                    signs.add("%s %s" % (name, address))
    return sorted(signs)


def launch_facts(path, scratch=None):
    """What one launch's net log shows, whatever the check looks for: its URL requests, name
    lookups, socket addresses, signs of the DNS probe and command line. Shared with
    check-search-preconnect-egress.py."""
    constants, events, cut_short = read_events(path)
    type_names = {number: name for name, number in constants.get("logEventTypes", {}).items()}
    error_names = {number: name for name, number in constants.get("netError", {}).items()}

    def error_name(number):
        return "no result yet" if number is None else "OK" if number == 0 else "%s (%d)" % (error_names.get(number, "?"), number)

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

    command_line = clean(str(constants.get("clientInfo", {}).get("command_line", "")))
    off = re.search(r"--disable-features=(\S*)", command_line)
    outside = {address: entry for address, entry in connects.items() if not netlog.is_loopback(address)}
    return {
        "constants": constants, "events": events, "cut_short": cut_short, "error_names": error_names,
        "error_name": error_name, "clean": clean, "requests": url_requests(constants, events),
        "probe_signs": dns_probe_signs(constants, events), "lookups": lookups,
        "off_names": off.group(1).split(",") if off else [], "rules_kept": RESOLVER_RULES in command_line,
        "resolved": [entry for entry in lookups if entry["answered"] and "127.0.0.1" not in entry["host"]],
        "outside": outside,
        # The resolver's IPv6 probe is expected here, failed (no route). One that did not fail counts.
        "outside_connected": {address: entry for address, entry in outside.items() if entry["error"] in (None, 0)},
    }


def print_facts(facts, expect, feature, out, shown_url=lambda url: url):
    """The summary of one launch, without this Mac's paths. `shown_url` cuts what an address must
    not show in a release's record."""
    constants, requests, lookups, outside = facts["constants"], facts["requests"], facts["lookups"], facts["outside"]
    out("--- %s ---" % expect)
    out("engine: %s; net log: %d events%s; %d URL requests, %d name lookups" % (
        constants.get("clientInfo", {}).get("version", "?"), len(facts["events"]),
        " (cut short: the engine was stopped)" if facts["cut_short"] else "", len(requests), len(lookups)))
    out("resolver rules with EXCLUDE 127.0.0.1 on the command line: %s; --disable-features names: %d; %s in the off list: %s" % (
        facts["rules_kept"], len(facts["off_names"]), feature, feature in facts["off_names"]))
    out("URL requests (count, annotation, result, address without its query):")
    grouped = {}
    for entry in requests:
        key = (str(entry["annotation"]), facts["error_name"](entry["error"]), facts["clean"](shown_url(entry["url"].split("?")[0]))[:120])
        grouped[key] = grouped.get(key, 0) + 1
    for (annotation, result, url), count in grouped.items():
        out("  x%-3d %-26s %-30s %s" % (count, annotation, result, url))
    out("name lookups (name: result):")
    seen = {}
    for entry in lookups:
        key = (entry["host"], "ANSWERED" if entry["answered"] else facts["error_name"](entry["error"]))
        seen[key] = seen.get(key, 0) + 1
    for (host, result), count in seen.items():
        out("  %s: %s%s" % (host, result, " x%d" % count if count > 1 else ""))
    out("socket addresses that are not loopback:")
    if not outside:
        out("  none")
    for address, entry in outside.items():
        out("  %s: %s, %s" % (address, "/".join(sorted(entry["events"])), facts["error_name"](entry["error"])))
    out("signs of Chromium's DNS probe (%s asked on port 53): %s" % (DNS_PROBE_NAME, ", ".join(facts["probe_signs"]) or "none"))


def method_failures(facts, page="/form", page_name="the form page"):
    """Why a launch proves nothing, whatever its verdict: the rules were not on its command line,
    its loopback page never loaded, a name was resolved, a socket connected outside this Mac, or
    Chromium's DNS probe ran."""
    method = []
    if not facts["rules_kept"]:
        method.append("the engine's command line does not carry %s" % RESOLVER_RULES)
    if not [entry for entry in facts["requests"] if entry["url"].startswith("http://127.0.0.1:") and entry["url"].endswith(page)]:
        method.append("the net log shows no load of %s, so it proves nothing" % page_name)
    if facts["resolved"]:
        method.append("a name was resolved: " + ", ".join(sorted({entry["host"] for entry in facts["resolved"]})))
    if facts["outside_connected"]:
        method.append("a socket connected outside this Mac: " + ", ".join(sorted(facts["outside_connected"])))
    if facts["probe_signs"]:
        method.append("Chromium's DNS probe ran: " + ", ".join(facts["probe_signs"]))
    return method


def print_verdict(expect, verdict, method, passed, out):
    for failure in method:
        out("FAIL (method, %s): %s" % (expect, failure))
    for failure in verdict:
        out("FAIL (%s): %s" % (expect, failure))
    if not method and not verdict:
        out("PASS (%s): %s" % (expect, passed))


def analyse(path, expect, scratch=None, out=print):
    """Read one launch's net log, print a summary without this Mac's paths, and return
    (the verdict's failures, the method's failures)."""
    facts = launch_facts(path, scratch)
    requests, off_names, error_names = facts["requests"], facts["off_names"], facts["error_names"]
    autofill = autofill_server_requests(facts["constants"], facts["events"])
    # The Autofill server's query carries the form signatures in its path: cut there.
    print_facts(facts, expect, FEATURE, out, lambda url: re.sub(r"(/v1/pages/).*", r"\1<signatures>", url))
    method = method_failures(facts)
    verdict = []
    if expect == "darni":
        if autofill:
            verdict.append("the engine asked the Autofill server %d time(s)" % len(autofill))
        if FEATURE not in off_names:
            verdict.append("%s is not in the launch's off list" % FEATURE)
        passed = ("no request to the Autofill server in %d URL requests; the form page loaded; "
                  "every other lookup failed; nothing connected outside this Mac" % len(requests))
    else:
        if FEATURE in off_names:
            method.append("the control launch still turns %s off" % FEATURE)
        if not autofill:
            verdict.append("the control made no request to the Autofill server: the check cannot tell on from off")
        elif not all(SERVER_HOST in entry["url"] and error_names.get(entry["error"]) == "ERR_NAME_NOT_RESOLVED" for entry in autofill):
            method.append("a request of the control did not fail at the name lookup")
        passed = ("without %s in the off list the engine asked the Autofill server %d time(s), "
                  "each failed with ERR_NAME_NOT_RESOLVED" % (FEATURE, len(autofill)))
    print_verdict(expect, verdict, method, passed, out)
    return verdict, method


def run(name, copy, scratch, port, seconds, source=None, drop_disabled=(), check=NAME, page="/form", read=None):
    """One launch for `seconds`, then its net log's (verdict failures, method failures). `check`,
    `page` and `read` are another check's name, loopback page and `analyse`
    (check-search-preconnect-egress.py)."""
    folder = os.path.join(scratch, name)
    shutil.rmtree(folder, ignore_errors=True)
    os.makedirs(os.path.join(folder, "profile"))
    with open(os.path.join(folder, "profile", "Local State"), "w") as state:
        state.write('{"dns_over_https":{"mode":"off"}}')  # Secure DNS off before the first start
    engine_probe.route_guard(check, name)
    log_path, net_log = os.path.join(folder, "engine.log"), os.path.join(folder, "netlog.json")
    print("==> %s: %d s%s" % (name, seconds, ", without %s in the off list" % ", ".join(drop_disabled) if drop_disabled else ""), flush=True)
    with open(log_path, "w") as log:
        # The shared launcher: QA copy, mock keychain, basic password store, scratch profile and
        # home, and the feature lists a shipped Darni's engine starts with (less a control's).
        process = subprocess.Popen(
            engine_probe.command(copy, os.path.join(folder, "profile"), [
                "--headless=new", "--no-first-run", "--enable-logging=stderr", RESOLVER_RULES,
                "--log-net-log=" + net_log, "http://127.0.0.1:%d%s" % (port, page)],
                source=source, drop_disabled=drop_disabled),
            env=engine_probe.environment(folder), stdout=log, stderr=subprocess.STDOUT)
        try:
            deadline = time.time() + seconds
            while time.time() < deadline:
                time.sleep(0.5)
                if "ignoring launch switch" in open(log_path, errors="replace").read():
                    print("%s: STOPPED (%s): the engine dropped a launch switch" % (check, name), file=sys.stderr)
                    sys.exit(3)
                if process.poll() is not None:
                    print("%s: FAIL (%s): the engine ended by itself (%s)" % (check, name, log_path), file=sys.stderr)
                    sys.exit(3)
        finally:
            if process.poll() is None:
                process.terminate()
                try:
                    process.wait(20)
                except subprocess.TimeoutExpired:
                    process.kill()
                    process.wait()
    lines = []
    result = (read or analyse)(net_log, name, scratch, lines.append)
    with open(os.path.join(folder, "summary.txt"), "w") as summary:
        summary.write("\n".join(lines) + "\n")
    print("\n".join(lines), flush=True)
    return result


def gate_status(launch, only=None, older_lists=False, feature=FEATURE):
    """The exit status from the launches' verdicts. `launch(name, drop_disabled)` makes one launch
    and returns (verdict failures, method failures). With no option it is 0 only when "darni"
    asked the server nothing AND the control asked it: the control runs only after "darni"
    passed, and a control that shows no request is a failure of its own (4), so a check that
    cannot see the request never passes. A method failure (3) is a failure whichever launch.
    `feature` is the one the control leaves on (another check's: check-search-preconnect-egress.py)."""
    status = 0
    if only != "control":
        verdict, method = launch("darni", ())
        status = 3 if method else 1 if verdict else 0
    if only != "darni" and status == 0 and not older_lists:
        verdict, method = launch("control", [feature])
        status = 3 if method else 4 if verdict else 0
    return status


def main():
    parser = argparse.ArgumentParser(add_help=False)
    parser.add_argument("--out-dir", default=os.environ.get("REARC_ENGINE_OUT"))
    parser.add_argument("--seconds", type=int, default=20)
    parser.add_argument("--only", choices=["darni", "control"])
    parser.add_argument("--lists")
    parser.add_argument("--scratch")
    parser.add_argument("-h", "--help", action="store_true")
    options = parser.parse_args()
    if options.help:
        print(__doc__)
        return 0
    if options.seconds < 5:
        print("%s: --seconds needs 5 or more" % NAME, file=sys.stderr)
        return 2
    out_dir = options.out_dir or str(engine_probe.default_out_dir())
    app = os.path.join(out_dir, "Chromium.app")
    if not os.path.isfile(os.path.join(app, "Contents/Info.plist")):
        print("%s: no Chromium in %s" % (NAME, out_dir), file=sys.stderr)
        return 2
    try:
        source = launch_features.load(options.lists) if options.lists else launch_features.load()
        _, disabled = launch_features.shipped_feature_lists(source)
    except (OSError, ValueError) as error:
        print("%s: %s" % (NAME, error), file=sys.stderr)
        return 2
    if FEATURE not in disabled and not options.lists:
        print("%s: FAIL: ChromiumLaunchArguments.swift does not turn %s off" % (NAME, FEATURE), file=sys.stderr)
        return 1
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
    if not os.path.isdir(copy):
        copy = str(engine_probe.qa_copy(app, scratch, QA_NAME))
    # The fixture listens before any launch: a page that failed to load would start the DNS probe.
    server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Fixture)
    threading.Thread(target=server.serve_forever, daemon=True).start()
    versions = os.path.join(out_dir, "Chromium.app/Contents/Frameworks/Chromium Framework.framework/Versions")
    print("engine: %s (%s); lists: %s" % (" ".join(v for v in sorted(os.listdir(versions)) if v != "Current"), os.path.basename(out_dir),
                                        "the file named by --lists" if options.lists else "this checkout's ChromiumLaunchArguments.swift"))
    status = 0
    try:
        status = gate_status(lambda name, drop: run(name, copy, scratch, server.server_address[1], options.seconds, source, drop),
                             options.only, bool(options.lists))
        if "/form" not in Fixture.served:
            print("%s: FAIL (method): the fixture never served the form page" % NAME)
            status = status or 3
    finally:
        server.shutdown()
        engine_probe.cleanup(scratch, keep=not remove_scratch)
    print("%s: %s" % (NAME, "PASS" if status == 0 else "FAIL (exit %d)" % status))
    return status


if __name__ == "__main__":
    sys.exit(main())
