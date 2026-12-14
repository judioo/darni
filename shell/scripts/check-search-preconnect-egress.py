#!/usr/bin/env python3
"""Does the engine connect to the search engine before the person searches (security EG-04)?

Chromium's SearchEnginePreconnector opens a connection to the default search engine's origin
about 5 s after a profile starts, and again whenever that connection closes while the browser is
in use: a TLS or QUIC connection with credentials allowed and no HTTP request, traffic annotation
search_engine_preconnect. One feature gates it, PreconnectToSearch (on by default), and Darni
turns it off (`disabledEngineFeatureNames` in ChromiumLaunchArguments.swift). Checked with
nothing on screen and nothing leaving this Mac:

  1. "darni":   the engine out dir's Chromium (a QA copy, through engine_probe.py), headless, on
                an empty scratch profile, with the --enable-features and --disable-features of
                ChromiumLaunchArguments.swift (read from the source, so the check follows the
                list). It loads a loopback page and stays up for --seconds. Its net log must hold
                no preconnect job (an HTTP_STREAM_JOB_CONTROLLER with is_preconnect true) to the
                search engine's origin or to any other origin outside this Mac, and no event at
                all that names the search engine's host.
  2. "control": the same launch with PreconnectToSearch taken out of --disable-features. Its net
                log must show the preconnect job to that origin, failed at the name lookup.
                Without this the first result would prove nothing.

The search engine is the one an empty profile starts with, SEARCH_ORIGIN. The control is what
shows it still is: if the control's preconnect goes elsewhere, the check fails and says where.

  --lists FILE  read the feature lists from another ChromiumLaunchArguments.swift (an older
                release's), to see what that release does. One launch, "darni"; no control.

This is the engine as headless Chromium with Darni's lists: Chrome's own profile services, which
is where the preconnector lives (one per profile, made with it), and Chrome's own tabs, whose
helper tells it that a tab is visible (it skips the preconnect while none is). One of Darni's
bridge tabs has no such helper: with the feature left on, a bridge tab made no preconnect in 17 s
(run_c_abi.py no_dns_probe, 2026-12-14; docs/releases/next/eg-04-search-preconnect.md). So this
check shows that the feature is what gates it in the engine, not what a Darni tab does.

The net-log reading, the launch and the exit statuses are check-autofill-server-egress.py's
(security EG-02); read its header for the resolver rules and why EXCLUDE 127.0.0.1 matters. Only
loopback is reached: the launch carries --host-resolver-rules="MAP * ~NOTFOUND, EXCLUDE
127.0.0.1", which no option removes.

scripts/release.sh runs it on the release engine before a DMG is made, with --out-dir only, and
stops on any exit status but 0.

Usage: python3 scripts/check-search-preconnect-egress.py [options]
  --out-dir DIR   default: <main checkout>/engine/chromium/src/out/ReArc-codecs-arm64, the
                  release engine. REARC_ENGINE_OUT names another.
  --seconds N     how long each launch runs (default 30, security's window; the first preconnect
                  is made 5 s after the start)
  --only RUN      darni or control: one launch only
  --lists FILE    see above
  --scratch DIR   keep the copy, profiles, net logs and summaries there; under
                  ~/Library/Caches/rearc-qa/ (default: a new folder there, removed on exit). The
                  net logs are evidence: name a folder when a run's log may be wanted afterwards
                  (security, 2026-12-14: a probe's net log was lost with its scratch folder).
Exit status: 0 the verdicts as expected; 1 "darni" failed (the engine reached for the search
             engine); 2 wrong usage or no engine; 3 not launched (a route to the probe address
             exists), stopped (a switch was dropped) or the method failed (something reached
             outside this Mac, or the page never loaded); 4 the control made no preconnect (the
             feature no longer gates it at this pin, or the net log no longer shows it: look at
             the off-list entry and this check again).
"""
import argparse
import http.server
import importlib.util
import json
import os
import re
import signal
import sys
import threading
from urllib.parse import urlsplit

HERE = os.path.dirname(os.path.abspath(__file__))


def _load(name, file):
    spec = importlib.util.spec_from_file_location(name, os.path.join(HERE, file))
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


# The Autofill server check (security EG-02): its launch, its net-log reading and its exit
# statuses, and through it the one engine launcher (engine_probe.py) and launch_features.
egress = _load("check_autofill_server_egress", "check-autofill-server-egress.py")
engine_probe = egress.engine_probe
launch_features = egress.launch_features

NAME = "check-search-preconnect-egress"
QA_NAME = "preconnect-egress"
FEATURE = "PreconnectToSearch"
# The default search engine of an empty profile, as its origin. The control shows it still is.
SEARCH_ORIGIN = "https://www.google.com"
SEARCH_HOST = urlsplit(SEARCH_ORIGIN).hostname
SEARCH_HOST_PATTERN = re.compile(r"(?<![\w.-])%s(?![\w.-])" % re.escape(SEARCH_HOST))
PAGE_PATH = "/page"
PAGE = b"<!doctype html><meta charset=utf-8><title>page</title><body><p>A page with nothing to fetch.</p></body>\n"
RESOLVER_RULES = egress.RESOLVER_RULES


class Fixture(http.server.BaseHTTPRequestHandler):
    served = []

    def do_GET(self):
        body = PAGE if self.path == PAGE_PATH else b""
        Fixture.served.append(self.path)
        self.send_response(200 if body else 404)
        self.send_header("Content-Type", "text/html")
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Cache-Control", "no-store")
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, *arguments):
        pass


def origin_of(url):
    """scheme://host[:port] of an address, the default port left out; "" when it has no host."""
    try:
        parts = urlsplit(str(url))
        port = parts.port
    except ValueError:
        return ""
    if not parts.scheme or not parts.hostname:
        return ""
    default = {"http": 80, "https": 443}.get(parts.scheme)
    return "%s://%s%s" % (parts.scheme, parts.hostname, "" if port in (None, default) else ":%d" % port)


def is_loopback_origin(origin):
    return urlsplit(origin).hostname == "127.0.0.1"


def stream_jobs(constants, events):
    """The stream jobs of a net log, [{url, origin, preconnect, at}]: every
    HTTP_STREAM_JOB_CONTROLLER as it began. Chromium logs one for every HTTP connection it wants,
    with `is_preconnect` true when nothing asked for a page yet
    (net/http/http_stream_factory_job_controller.cc). `at` is seconds after the log's first event."""
    type_names = {number: name for name, number in constants.get("logEventTypes", {}).items()}
    first = None
    jobs = []
    for event in events:
        try:
            time = int(event.get("time"))
        except (TypeError, ValueError):
            time = None
        if first is None:
            first = time
        params = event.get("params") or {}
        if type_names.get(event.get("type")) == "HTTP_STREAM_JOB_CONTROLLER" and "is_preconnect" in params:
            jobs.append({"url": str(params.get("url", "")), "origin": origin_of(params.get("url", "")),
                         "preconnect": params["is_preconnect"] is True,
                         "at": None if time is None or first is None else (time - first) / 1000.0})
    return jobs


def search_host_events(constants, events):
    """Every event of a net log that names the search engine's host, whatever made it, and the
    results of the things those events belong to: ([event type], {net_error}). A preconnect that
    goes by QUIC has no resolver request of its own in the log (and a resolver request shows the
    name the rules mapped it to, not the one asked), so the verdicts read the host's name
    wherever it stands: in a stream job, a QUIC session job, a connect job, a URL request."""
    type_names = {number: name for name, number in constants.get("logEventTypes", {}).items()}
    named, sources = [], set()
    for event in events:
        if SEARCH_HOST_PATTERN.search(json.dumps(event.get("params") or {})):
            named.append(type_names.get(event.get("type"), str(event.get("type"))))
            sources.add((event.get("source") or {}).get("id"))
    errors = {(event.get("params") or {})["net_error"] for event in events
              if (event.get("source") or {}).get("id") in sources and "net_error" in (event.get("params") or {})}
    return named, errors


def analyse(path, expect, scratch=None, out=print):
    """Read one launch's net log, print a summary without this Mac's paths, and return
    (the verdict's failures, the method's failures)."""
    facts = egress.launch_facts(path, scratch)
    constants, events, off_names, error_names = facts["constants"], facts["events"], facts["off_names"], facts["error_names"]
    jobs = stream_jobs(constants, events)
    preconnects = [job for job in jobs if job["preconnect"]]
    to_search = [job for job in preconnects if job["origin"] == SEARCH_ORIGIN]
    elsewhere = sorted({job["origin"] or facts["clean"](job["url"])[:80] for job in preconnects
                        if job["origin"] != SEARCH_ORIGIN and not is_loopback_origin(job["origin"])})
    named, errors = search_host_events(constants, events)
    first = min((job["at"] for job in to_search if job["at"] is not None), default=None)

    egress.print_facts(facts, expect, FEATURE, out)
    out("stream jobs: %d; preconnect jobs (count, origin):" % len(jobs))
    counted = {}
    for job in preconnects:
        key = job["origin"] or facts["clean"](job["url"])[:80]
        counted[key] = counted.get(key, 0) + 1
    if not counted:
        out("  none")
    for origin, count in counted.items():
        out("  x%-3d %s" % (count, origin))
    out("events that name %s: %d%s; their results: %s" % (
        SEARCH_HOST, len(named), " (%s)" % ", ".join(sorted(set(named))) if named else "",
        ", ".join(facts["error_name"](error) for error in sorted(errors)) or "none"))

    method = egress.method_failures(facts, PAGE_PATH, "the page")
    if not jobs:
        method.append("the net log has no stream job at all, not even the page's, so it cannot show a preconnect")
    verdict = []
    if expect == "darni":
        if to_search:
            verdict.append("the engine made %d preconnect job(s) to %s%s" % (
                len(to_search), SEARCH_ORIGIN, "" if first is None else ", the first %.1f s after the start" % first))
        elif named:
            verdict.append("the engine reached for the search engine with no preconnect job: %d event(s) name %s (%s)" % (
                len(named), SEARCH_HOST, ", ".join(sorted(set(named)))))
        if elsewhere:
            verdict.append("the engine made a preconnect job to another origin outside this Mac: " + ", ".join(elsewhere))
        if FEATURE not in off_names:
            verdict.append("%s is not in the launch's off list" % FEATURE)
        passed = ("no preconnect job outside this Mac in %d stream job(s) and no event that names %s; the page loaded; "
                  "every other lookup failed; nothing connected outside this Mac" % (len(jobs), SEARCH_HOST))
    else:
        if FEATURE in off_names:
            method.append("the control launch still turns %s off" % FEATURE)
        if not to_search and elsewhere:
            method.append("the control's preconnect went to %s, not %s: an empty profile's search engine is no longer the one "
                          "this check names (SEARCH_ORIGIN)" % (", ".join(elsewhere), SEARCH_ORIGIN))
        elif not to_search:
            verdict.append("the control made no preconnect job to the search engine: the check cannot tell on from off")
        elif {error_names.get(error) for error in errors} != {"ERR_NAME_NOT_RESOLVED"}:
            method.append("a preconnect of the control did not fail at the name lookup")
        passed = ("without %s in the off list the engine made %d preconnect job(s) to %s%s, "
                  "failed with ERR_NAME_NOT_RESOLVED" % (FEATURE, len(to_search), SEARCH_ORIGIN,
                                                         "" if first is None else ", the first %.1f s after the start" % first))
    egress.print_verdict(expect, verdict, method, passed, out)
    return verdict, method


def main():
    parser = argparse.ArgumentParser(add_help=False)
    parser.add_argument("--out-dir", default=os.environ.get("REARC_ENGINE_OUT"))
    parser.add_argument("--seconds", type=int, default=30)
    parser.add_argument("--only", choices=["darni", "control"])
    parser.add_argument("--lists")
    parser.add_argument("--scratch")
    parser.add_argument("-h", "--help", action="store_true")
    options = parser.parse_args()
    if options.help:
        print(__doc__)
        return 0
    if options.seconds < 15:
        print("%s: --seconds needs 15 or more (the first preconnect is made 5 s after the start)" % NAME, file=sys.stderr)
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
        status = egress.gate_status(
            lambda name, drop: egress.run(name, copy, scratch, server.server_address[1], options.seconds, source, drop,
                                          check=NAME, page=PAGE_PATH, read=analyse),
            options.only, bool(options.lists), feature=FEATURE)
        if PAGE_PATH not in Fixture.served:
            print("%s: FAIL (method): the fixture never served the page" % NAME)
            status = status or 3
    finally:
        server.shutdown()
        engine_probe.cleanup(scratch, keep=not remove_scratch)
    print("%s: %s" % (NAME, "PASS" if status == 0 else "FAIL (exit %d)" % status))
    return status


if __name__ == "__main__":
    sys.exit(main())
