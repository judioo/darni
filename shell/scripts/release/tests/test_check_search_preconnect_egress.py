"""check-search-preconnect-egress.py (security EG-04, 2026-12-14): what it reads in a net log, on
synthetic logs, and that the shell's off list names the feature. The launches themselves were run
on the 160 release engine (docs/releases/next/eg-04-search-preconnect.md).

The preconnect's events are those of the control of 2026-12-14 13:05 (headless Chromium
160.0.8195.20, PreconnectToSearch left on): the job to https://www.google.com/ 4.9 s after the
start, sent by QUIC, failed at the name lookup. They are the positive control of the verdicts."""
import importlib.util
import inspect
import json
from pathlib import Path
import re
import shlex
import subprocess
import tempfile
import unittest
from unittest import mock

HERE = Path(__file__).resolve().parent
SCRIPTS = HERE.parents[1]
SCRIPT = SCRIPTS / "check-search-preconnect-egress.py"
SWIFT = SCRIPTS.parent / "Sources/ReArc/Engine/ChromiumLaunchArguments.swift"

spec = importlib.util.spec_from_file_location("check_search_preconnect_egress", SCRIPT)
check = importlib.util.module_from_spec(spec)
spec.loader.exec_module(check)

TYPES = {name: number for number, name in enumerate((
    "REQUEST_ALIVE", "URL_REQUEST_START_JOB", "HOST_RESOLVER_MANAGER_REQUEST", "HOST_RESOLVER_MANAGER_JOB", "DNS_TRANSACTION",
    "UDP_CONNECT", "SOCKET_CONNECT", "TCP_CONNECT_ATTEMPT", "HTTP_STREAM_JOB_CONTROLLER", "HTTP_STREAM_JOB_CONTROLLER_ALT_SVC_FOUND",
    "QUIC_SESSION_POOL_JOB", "QUIC_SESSION_POOL_ASYNC_DNS_JOB_COMPLETE", "TRANSPORT_CONNECT_JOB_CONNECT", "OTHER"), 1)}
ERRORS = {"ERR_NAME_NOT_RESOLVED": -105, "ERR_ADDRESS_UNREACHABLE": -109, "ERR_CONNECTION_REFUSED": -102}
PAGE = "http://127.0.0.1:5000/page"
SEARCH = "https://www.google.com/"
RULES = "--host-resolver-rules=MAP * ~NOTFOUND, EXCLUDE 127.0.0.1"


def annotation(name):
    return str(check.egress.netlog.annotation_hash(name))


def request(source, url, name, error=None):
    events = [(source, "REQUEST_ALIVE", {"url": url, "traffic_annotation": annotation(name)})]
    if error is not None:
        events.append((source, "URL_REQUEST_START_JOB", {"url": url, "net_error": error}))
    return events


def lookup(source, host, error=None):
    end = {"net_error": error} if error else {"results": [{"endpoints": [{"address": "127.0.0.1"}]}]}
    return [(source, "HOST_RESOLVER_MANAGER_REQUEST", {"host": host}), (source, "HOST_RESOLVER_MANAGER_REQUEST", end)]


def job(source, url, preconnect, at=0):
    """A stream job as the net log has it: (source, type, params, ms after the first event)."""
    return [(source, "HTTP_STREAM_JOB_CONTROLLER", {"allowed_bad_certs": [], "is_preconnect": preconnect, "privacy_mode": "disabled", "url": url}, at),
            (source, "HTTP_STREAM_JOB_CONTROLLER", {}, at + 1)]


# The resolver's IPv6 probe, as every launch has it with no IPv6 route: a failed UDP connect.
IPV6 = [(90, "UDP_CONNECT", {"address": "[2001:4860:4860::8888]:443"}), (90, "UDP_CONNECT", {"net_error": -109})]
# What every launch of the trial shows with the feature off: the page (which Chromium preconnects
# to before it loads it, on loopback), the network time and component update requests, failed.
QUIET = (job(1, PAGE, True, 303) + job(2, "http://127.0.0.1:5000/", True, 489) + job(3, PAGE, False, 496)
         + request(4, PAGE, "navigation_url_loader") + lookup(5, "http://127.0.0.1:5000")
         + job(6, "http://clients2.google.com/time/1/current?cup2key=1", False, 459)
         + request(7, "http://clients2.google.com/time/1/current", "network_time_component", -105)
         + job(8, "https://update.googleapis.com/service/update2/json?cup2key=2", False, 562)
         + request(9, "https://update.googleapis.com/service/update2/json", "update_client", -105)
         + lookup(10, "http://~notfound", -105) + lookup(11, "https://~notfound", -105) + IPV6)
# The search engine preconnect of the control: its job, the QUIC session job it starts (Chromium
# knows www.google.com speaks QUIC), and that job's end at the name lookup. No resolver request.
PRECONNECT = [(48, "HTTP_STREAM_JOB_CONTROLLER", {"allowed_bad_certs": [], "is_preconnect": True, "privacy_mode": "disabled", "url": SEARCH}, 4933),
              (48, "HTTP_STREAM_JOB_CONTROLLER_ALT_SVC_FOUND", {"alt_svc": "quic www.google.com:443, expires 293878-01-10 08:00:54", "is_broken": False}, 4933),
              (51, "QUIC_SESSION_POOL_JOB", {"host": "www.google.com", "network_anonymization_key": "https://google.com same_site", "port": 443}, 4933),
              (51, "QUIC_SESSION_POOL_ASYNC_DNS_JOB_COMPLETE", {"attempt_count": 0, "completion_reason": "failed", "net_error": -105}, 4934),
              (48, "HTTP_STREAM_JOB_CONTROLLER", {}, 4934)]


class NetLog(unittest.TestCase):
    def write(self, events, off=("AimEnabled", check.FEATURE), rules=RULES):
        """A net log file with these events and a command line that turns `off` off."""
        constants = {"logEventTypes": TYPES, "netError": ERRORS,
                     "clientInfo": {"version": "160.0.8195.20",
                                    "command_line": "Chromium --disable-features=%s --headless=new %s --log-net-log=x %s" % (
                                        ",".join(off), rules, PAGE)}}
        log = {"constants": constants,
               "events": [{"params": event[2], "phase": 0, "source": {"id": event[0], "type": 1},
                           "time": str(1000 + (event[3] if len(event) > 3 else 0)), "type": TYPES[event[1]]}
                          for event in events]}
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        path = Path(temp.name) / "netlog.json"
        path.write_text(json.dumps(log))
        return str(path)

    def read(self, events):
        constants, events, _ = check.egress.read_events(self.write(events))
        return constants, events

    def verdict(self, events, expect, **launch):
        lines = []
        verdict, method = check.analyse(self.write(events, **launch), expect, out=lines.append)
        return verdict, method, "\n".join(lines)


class ReaderTests(NetLog):
    def test_an_origin_is_the_scheme_host_and_a_port_that_is_not_the_default(self):
        self.assertEqual(check.origin_of("https://www.google.com/"), "https://www.google.com")
        self.assertEqual(check.origin_of("https://www.google.com:443/search?q=x"), "https://www.google.com")
        self.assertEqual(check.origin_of("http://127.0.0.1:5000/page"), "http://127.0.0.1:5000")
        self.assertEqual(check.origin_of("https://WWW.Google.com:8443"), "https://www.google.com:8443")
        for no_origin in ("", "about:blank", "www.google.com", "https://[bad", None):
            self.assertEqual(check.origin_of(no_origin), "", no_origin)

    def test_the_stream_jobs_are_read_with_their_kind_and_time(self):
        jobs = check.stream_jobs(*self.read(job(1, PAGE, True, 303) + job(3, PAGE, False, 496) + PRECONNECT))
        self.assertEqual([(entry["origin"], entry["preconnect"], entry["at"]) for entry in jobs],
                         [("http://127.0.0.1:5000", True, 0.0), ("http://127.0.0.1:5000", False, 0.193), ("https://www.google.com", True, 4.63)])

    def test_a_job_counts_once_and_only_a_true_is_preconnect_is_one(self):
        # The job's end event has no parameters; "true" as a string is not Chromium's boolean.
        events = [(1, "HTTP_STREAM_JOB_CONTROLLER", {"url": SEARCH, "is_preconnect": "true"}), (1, "HTTP_STREAM_JOB_CONTROLLER", {}),
                  (2, "OTHER", {"url": SEARCH, "is_preconnect": True})]
        jobs = check.stream_jobs(*self.read(events))
        self.assertEqual([(entry["origin"], entry["preconnect"]) for entry in jobs], [("https://www.google.com", False)])

    def test_the_search_host_is_found_wherever_it_is_named(self):
        named, errors = check.search_host_events(*self.read(QUIET + PRECONNECT))
        self.assertEqual(named, ["HTTP_STREAM_JOB_CONTROLLER", "HTTP_STREAM_JOB_CONTROLLER_ALT_SVC_FOUND", "QUIC_SESSION_POOL_JOB"])
        self.assertEqual(errors, {-105}, "the QUIC job's own end, which does not name the host")

    def test_a_quiet_log_names_no_search_host(self):
        self.assertEqual(check.search_host_events(*self.read(QUIET)), ([], set()))

    def test_another_host_that_contains_the_name_is_not_the_search_host(self):
        others = (job(20, "https://notwww.google.com/", True) + job(21, "https://www.google.com.example.org/", True)
                  + job(22, "https://google.com/", True) + job(23, "https://xwww.google.comx/", True))
        self.assertEqual(check.search_host_events(*self.read(others))[0], [])
        self.assertEqual(check.search_host_events(*self.read(job(24, "https://www.google.com:443/", False)))[0], ["HTTP_STREAM_JOB_CONTROLLER"])


class VerdictTests(NetLog):
    def test_darni_passes_with_no_preconnect_outside_this_mac(self):
        verdict, method, text = self.verdict(QUIET, "darni")
        self.assertEqual((verdict, method), ([], []), text)
        self.assertIn("PASS (darni): no preconnect job outside this Mac in 5 stream job(s) and no event that names www.google.com", text)
        self.assertIn("  x2   http://127.0.0.1:5000", text, "the page's own preconnects are listed, and are not a failure")

    def test_darni_fails_on_the_preconnect(self):
        """What main's lists of 2026-12-14 did: one preconnect job 4.9 s after the start."""
        verdict, method, text = self.verdict(QUIET + PRECONNECT, "darni", off=("AimEnabled",))
        self.assertEqual(method, [])
        self.assertEqual(verdict, ["the engine made 1 preconnect job(s) to https://www.google.com, the first 4.6 s after the start",
                                   "PreconnectToSearch is not in the launch's off list"])
        self.assertIn("  x1   https://www.google.com", text)
        self.assertIn("FAIL (darni)", text)

    def test_darni_fails_on_the_preconnect_with_the_feature_in_the_off_list(self):
        # A pin where the feature no longer gates it: the name is off and the job is still made.
        verdict, _, _ = self.verdict(QUIET + PRECONNECT, "darni")
        self.assertEqual(verdict, ["the engine made 1 preconnect job(s) to https://www.google.com, the first 4.6 s after the start"])

    def test_darni_fails_on_a_preconnect_to_another_origin_outside_this_mac(self):
        verdict, _, _ = self.verdict(QUIET + job(30, "https://duckduckgo.com/", True, 5000), "darni")
        self.assertEqual(verdict, ["the engine made a preconnect job to another origin outside this Mac: https://duckduckgo.com"])

    def test_darni_fails_when_the_search_engine_is_reached_another_way(self):
        # No preconnect job, but something asks for the host: a page load, a QUIC job of its own.
        verdict, _, _ = self.verdict(QUIET + job(31, SEARCH, False, 5000), "darni")
        self.assertEqual(verdict, ["the engine reached for the search engine with no preconnect job: 1 event(s) name www.google.com "
                                   "(HTTP_STREAM_JOB_CONTROLLER)"])
        verdict, _, _ = self.verdict(QUIET + [PRECONNECT[2], PRECONNECT[3]], "darni")
        self.assertEqual(verdict, ["the engine reached for the search engine with no preconnect job: 1 event(s) name www.google.com "
                                   "(QUIC_SESSION_POOL_JOB)"])

    def test_the_control_must_show_the_preconnect(self):
        verdict, method, _ = self.verdict(QUIET, "control", off=("AimEnabled",))
        self.assertEqual(method, [])
        self.assertEqual(verdict, ["the control made no preconnect job to the search engine: the check cannot tell on from off"])
        verdict, method, text = self.verdict(QUIET + PRECONNECT, "control", off=("AimEnabled",))
        self.assertEqual((verdict, method), ([], []), text)
        self.assertIn("PASS (control): without PreconnectToSearch in the off list the engine made 1 preconnect job(s) to "
                      "https://www.google.com, the first 4.6 s after the start, failed with ERR_NAME_NOT_RESOLVED", text)

    def test_a_control_that_still_turns_the_feature_off_is_a_method_failure(self):
        _, method, _ = self.verdict(QUIET + PRECONNECT, "control")
        self.assertEqual(method, ["the control launch still turns PreconnectToSearch off"])

    def test_a_control_whose_preconnect_goes_elsewhere_is_a_method_failure(self):
        """An empty profile whose search engine is another one: the check names the wrong origin."""
        verdict, method, _ = self.verdict(QUIET + job(30, "https://duckduckgo.com/", True, 5000), "control", off=("AimEnabled",))
        self.assertEqual(verdict, [])
        self.assertEqual(method, ["the control's preconnect went to https://duckduckgo.com, not https://www.google.com: an empty profile's "
                                  "search engine is no longer the one this check names (SEARCH_ORIGIN)"])

    def test_a_control_preconnect_that_did_not_fail_at_the_lookup_is_a_method_failure(self):
        no_result = QUIET + [PRECONNECT[0], PRECONNECT[2]]
        refused = QUIET + PRECONNECT + [(51, "TRANSPORT_CONNECT_JOB_CONNECT", {"net_error": -102})]
        for events in (no_result, refused):
            _, method, _ = self.verdict(events, "control", off=("AimEnabled",))
            self.assertEqual(method, ["a preconnect of the control did not fail at the name lookup"])

    def test_the_method_fails_without_the_exclude_or_the_page_or_any_stream_job(self):
        _, method, _ = self.verdict(QUIET, "darni", rules="--host-resolver-rules=MAP * ~NOTFOUND")
        self.assertEqual(method, ["the engine's command line does not carry " + RULES])
        no_page = [event for event in QUIET if not (event[1] in ("REQUEST_ALIVE", "URL_REQUEST_START_JOB") and event[2].get("url") == PAGE)]
        _, method, _ = self.verdict(no_page, "darni")
        self.assertEqual(method, ["the net log shows no load of the page, so it proves nothing"])
        no_jobs = [event for event in QUIET if event[1] != "HTTP_STREAM_JOB_CONTROLLER"]
        _, method, _ = self.verdict(no_jobs, "darni")
        self.assertEqual(method, ["the net log has no stream job at all, not even the page's, so it cannot show a preconnect"])

    def test_the_method_fails_when_something_reached_outside_this_mac(self):
        _, method, _ = self.verdict(QUIET + lookup(60, "https://example.org"), "darni")
        self.assertEqual(method, ["a name was resolved: https://example.org"])
        _, method, _ = self.verdict(QUIET + [(61, "TCP_CONNECT_ATTEMPT", {"address": "142.250.1.1:443"})], "darni")
        self.assertEqual(method, ["a socket connected outside this Mac: 142.250.1.1:443"])
        _, method, text = self.verdict(QUIET + [(62, "DNS_TRANSACTION", {"hostname": "google.com", "query_type": 1})], "darni")
        self.assertEqual(method, ["Chromium's DNS probe ran: DNS_TRANSACTION for google.com"])
        self.assertIn("FAIL (method, darni)", text)


class WiringTests(unittest.TestCase):
    def test_the_shell_turns_the_feature_off_and_the_script_follows_the_list(self):
        _, disabled = check.launch_features.shipped_feature_lists(SWIFT.read_text())
        self.assertIn(check.FEATURE, disabled)
        self.assertEqual(check.FEATURE, "PreconnectToSearch")
        self.assertEqual((check.SEARCH_ORIGIN, check.SEARCH_HOST), ("https://www.google.com", "www.google.com"))

    def test_every_launch_is_the_autofill_checks_with_its_resolver_rules(self):
        """One launch for both checks: the rules with EXCLUDE 127.0.0.1, the route guard, the
        dropped-switch stop, the QA copy. This script passes its name, its page and its reader."""
        text = SCRIPT.read_text()
        self.assertEqual(check.RESOLVER_RULES, RULES)
        self.assertIs(check.RESOLVER_RULES, check.egress.RESOLVER_RULES)
        self.assertNotIn("Popen", text, "no launch of its own")
        self.assertNotIn("engine_probe.command(", text)
        self.assertEqual(text.count("egress.run("), 1)
        self.assertIn("egress.run(name, copy, scratch, server.server_address[1], options.seconds, source, drop,", text)
        self.assertIn("check=NAME, page=PAGE_PATH, read=analyse)", text)
        parameters = inspect.signature(check.egress.run).parameters
        self.assertEqual([parameters[name].default for name in ("check", "page", "read")], [check.egress.NAME, "/form", None],
                         "the Autofill check's own launch is unchanged")

    def test_the_shared_launch_loads_this_checks_page_and_reads_with_its_reader(self):
        """egress.run with the engine replaced: the command line ends in this check's page, the
        route guard is asked in this check's name, and the net log goes to this check's reader."""
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        seen = {}

        class Engine:
            def __init__(self, command, **_):
                seen["command"] = command

            def poll(self):
                return None

            def terminate(self):
                seen["stopped"] = True

            def wait(self, *_):
                return 0

        def read(net_log, name, scratch, out):
            seen["read"] = (Path(net_log).name, name, scratch)
            out("a line of the summary")
            return ["verdict"], []

        probe = check.egress.engine_probe
        with mock.patch.object(probe, "route_guard", lambda name, label: seen.update(guard=(name, label))), \
                mock.patch.object(probe, "command", lambda copy, profile, extra, source=None, drop_disabled=(): ["engine", *extra, list(drop_disabled)]), \
                mock.patch.object(probe, "environment", lambda folder: {}), \
                mock.patch.object(check.egress.subprocess, "Popen", Engine), \
                mock.patch.object(check.egress.time, "sleep", lambda _: None), \
                mock.patch.object(check.egress.time, "time", mock.Mock(side_effect=[0, 0, 100])), \
                mock.patch("builtins.print"):
            result = check.egress.run("control", "/copy/Chromium.app", temp.name, 5000, 30, "source", [check.FEATURE],
                                      check=check.NAME, page=check.PAGE_PATH, read=read)
        self.assertEqual(result, (["verdict"], []))
        self.assertEqual(seen["guard"], ("check-search-preconnect-egress", "control"))
        self.assertEqual(seen["command"][-2:], ["http://127.0.0.1:5000/page", ["PreconnectToSearch"]])
        self.assertIn(RULES, seen["command"])
        self.assertEqual(seen["read"], ("netlog.json", "control", temp.name))
        self.assertTrue(seen["stopped"])
        self.assertEqual((Path(temp.name) / "control/summary.txt").read_text(), "a line of the summary\n")

    def test_the_window_is_securitys_thirty_seconds(self):
        """EG-04's test: no preconnect job within 30 s of the start. The first is made at 5 s."""
        text = SCRIPT.read_text()
        self.assertIn('parser.add_argument("--seconds", type=int, default=30)', text)
        self.assertIn("if options.seconds < 15:", text)


class GateStatusTests(unittest.TestCase):
    """The exit status is the Autofill check's gate_status, with this check's feature: 0 only when
    "darni" made no preconnect AND the control made one."""

    def status(self, darni, control, **options):
        launches = []

        def launch(name, drop_disabled):
            launches.append((name, list(drop_disabled)))
            return {"darni": darni, "control": control}[name]

        return check.egress.gate_status(launch, feature=check.FEATURE, **options), launches

    def test_both_verdicts_as_expected_pass(self):
        status, launches = self.status(([], []), ([], []))
        self.assertEqual(status, 0)
        self.assertEqual(launches, [("darni", []), ("control", ["PreconnectToSearch"])],
                         "darni with the shell's lists, then the control with the one feature left on")

    def test_a_preconnect_from_darni_fails_and_no_control_is_made(self):
        status, launches = self.status((["the engine made 1 preconnect job(s)"], []), ([], []))
        self.assertEqual((status, launches), (1, [("darni", [])]))

    def test_a_control_that_shows_no_preconnect_fails(self):
        status, launches = self.status(([], []), (["the control made no preconnect job to the search engine"], []))
        self.assertEqual(status, 4)
        self.assertEqual([name for name, _ in launches], ["darni", "control"])

    def test_a_method_failure_fails_whichever_launch_has_it(self):
        self.assertEqual(self.status(([], ["the net log shows no load of the page"]), ([], [])), (3, [("darni", [])]))
        self.assertEqual(self.status(([], []), ([], ["a preconnect of the control did not fail at the name lookup"]))[0], 3)

    def test_the_autofill_checks_own_control_is_unchanged(self):
        launches = []
        check.egress.gate_status(lambda name, drop: launches.append((name, list(drop))) or ([], []))
        self.assertEqual(launches, [("darni", []), ("control", ["AutofillServerCommunication"])])

    def test_main_takes_its_status_from_it(self):
        text = SCRIPT.read_text()
        self.assertEqual(text.count("status = egress.gate_status("), 1)
        self.assertIn("options.only, bool(options.lists), feature=FEATURE)", text)


class ReleaseGateTests(unittest.TestCase):
    """release.sh runs the check on the release engine beside the Autofill server one, and any
    exit status but 0 stops the release."""
    RELEASE = SCRIPTS / "release.sh"

    def gate(self):
        """The gate's own lines of release.sh: the command and what follows a failure."""
        lines = self.RELEASE.read_text().split("\n")
        start = [index for index, line in enumerate(lines) if "check-search-preconnect-egress.py" in line]
        self.assertEqual(len(start), 1, "release.sh runs the check once")
        self.assertTrue(lines[start[0]].rstrip().endswith("\\"), lines[start[0]])
        return lines[start[0]], lines[start[0] + 1]

    def test_it_runs_on_the_release_engine_with_no_option_that_skips_a_launch(self):
        command, failure = self.gate()
        self.assertEqual(command.strip(), 'python3 -I -B "$SHELL_DIR/scripts/check-search-preconnect-egress.py" --out-dir "$OUT" \\')
        for option in ("--only", "--lists", "--seconds", "--scratch"):
            self.assertNotIn(option, command)
        self.assertTrue(failure.strip().startswith('|| die "'), failure)
        self.assertIn("security EG-04", failure)
        self.assertNotIn("|| true", command + failure)

    def test_it_stands_with_the_engine_gates_of_a_dmg_build(self):
        release = self.RELEASE.read_text()
        at = release.index("check-search-preconnect-egress.py")
        self.assertLess(release.index("if [[ $DMG == 1 ]]; then"), at)
        self.assertLess(release.index("check-autofill-server-egress.py"), at, "after the Autofill server gate")
        self.assertLess(at, release.index("check_feature_names.py"), "before the feature-name gate")
        self.assertLess(at, release.index("bundle-chromium.sh\" --release"), "before anything is bundled")
        # No allow-switch of release.sh turns it off.
        before = release[release.rindex("\n", 0, release.rindex("\n", 0, at)):at]
        self.assertNotIn("ALLOW_", before)
        self.assertNotIn("VERIFY", before)

    def run_gate(self, exit_status):
        """The gate's lines in bash, with release.sh's own die and a stand-in for the script."""
        release = self.RELEASE.read_text()
        die = re.search(r"^die\(\) \{.*?\}$", release, re.M | re.S)
        self.assertIsNotNone(die, "release.sh's die")
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        shell = Path(temp.name) / "shell"
        (shell / "scripts").mkdir(parents=True)
        (shell / "scripts/check-search-preconnect-egress.py").write_text(
            "import sys\nprint('stand-in ran with', sys.argv[1:])\nsys.exit(%d)\n" % exit_status)
        script = "set -euo pipefail\n%s\nSHELL_DIR=%s\nOUT=/engine/out\n%s\necho AFTER-THE-GATE\n" % (
            die.group(0), shlex.quote(str(shell)), "\n".join(self.gate()))
        return subprocess.run(["bash", "-c", script], capture_output=True, text=True)

    def test_a_pass_lets_the_release_go_on(self):
        result = self.run_gate(0)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("stand-in ran with ['--out-dir', '/engine/out']", result.stdout)
        self.assertIn("AFTER-THE-GATE", result.stdout)

    def test_every_failure_stops_the_release(self):
        # 1 darni preconnected; 2 usage or no engine; 3 the method; 4 the control saw nothing; 143 stopped.
        for exit_status in (1, 2, 3, 4, 143):
            result = self.run_gate(exit_status)
            self.assertNotEqual(result.returncode, 0, exit_status)
            self.assertNotIn("AFTER-THE-GATE", result.stdout, exit_status)
            self.assertIn("search engine", result.stderr, exit_status)
            self.assertIn("security EG-04", result.stderr, exit_status)


if __name__ == "__main__":
    unittest.main()
