"""check-autofill-server-egress.py (security EG-02 and EG-03, 2026-12-13): what it reads in a net
log, on synthetic logs, and that the shell's off list names the feature. The launches themselves
were run on the 160 release engine (docs/releases/next/eg-02-autofill-server.md).

The probe events are those of the trial of 2026-12-13 22:44 (headless Chromium, resolver rules
without EXCLUDE 127.0.0.1): what a net log shows when Chromium's DNS probe runs. They are the
positive control of the "no probe" verdicts here and in engine/tests/run_c_abi.py no_dns_probe."""
import importlib.util
import json
from pathlib import Path
import tempfile
import unittest

HERE = Path(__file__).resolve().parent
SCRIPTS = HERE.parents[1]
SCRIPT = SCRIPTS / "check-autofill-server-egress.py"
SWIFT = SCRIPTS.parent / "Sources/ReArc/Engine/ChromiumLaunchArguments.swift"

spec = importlib.util.spec_from_file_location("check_autofill_server_egress", SCRIPT)
check = importlib.util.module_from_spec(spec)
spec.loader.exec_module(check)

TYPES = {name: number for number, name in enumerate((
    "REQUEST_ALIVE", "URL_REQUEST_START_JOB", "HOST_RESOLVER_MANAGER_REQUEST", "HOST_RESOLVER_MANAGER_JOB", "DNS_TRANSACTION",
    "DNS_TRANSACTION_QUERY", "UDP_CONNECT", "SOCKET_CONNECT", "UDP_BYTES_SENT", "UDP_BYTES_RECEIVED", "TCP_CONNECT_ATTEMPT",
    "DNS_CONFIG_CHANGED", "OTHER"), 1)}
ERRORS = {"ERR_NAME_NOT_RESOLVED": -105, "ERR_ADDRESS_UNREACHABLE": -109}
QUERY = "https://content-autofill.googleapis.com/v1/pages/ChRDaHJvbWUvMTYw?alt=proto"
VOTE = "https://content-autofill.googleapis.com/v1/forms:vote?alt=proto"
PAGE = "http://127.0.0.1:5000/form"
RULES = "--host-resolver-rules=MAP * ~NOTFOUND, EXCLUDE 127.0.0.1"


def annotation(name):
    return str(check.netlog.annotation_hash(name))


def request(source, url, name, error=None):
    """A URL request as the net log has it: its start with the annotation, then its result."""
    events = [(source, "REQUEST_ALIVE", {"url": url, "traffic_annotation": annotation(name)})]
    if error is not None:
        events.append((source, "URL_REQUEST_START_JOB", {"url": url, "net_error": error}))
    return events


def lookup(source, host, error=None):
    end = {"net_error": error} if error else {"results": [{"endpoints": [{"address": "127.0.0.1"}]}]}
    return [(source, "HOST_RESOLVER_MANAGER_REQUEST", {"host": host}), (source, "HOST_RESOLVER_MANAGER_REQUEST", end)]


# The resolver's IPv6 probe, as every launch has it with no IPv6 route: a failed UDP connect.
IPV6 = [(90, "UDP_CONNECT", {"address": "[2001:4860:4860::8888]:443"}),
        (90, "UDP_CONNECT", {"net_error": -109})]
# The system's resolvers are named in the resolver's configuration in every log: not a probe.
CONFIG = [(91, "DNS_CONFIG_CHANGED", {"nameservers": ["192.0.2.53:53"], "search": ["google.com"]})]
QUIET = (request(1, PAGE, "navigation_url_loader") + lookup(2, "http://127.0.0.1:5000")
         + request(3, "http://clients2.google.com/time/1/current", "network_time_component", -105)
         + lookup(4, "http://~notfound", -105) + IPV6 + CONFIG)
# Chromium's DNS probe (chrome/browser/net/dns_probe_runner.cc): google.com asked of the system
# resolver and of 8.8.8.8, on port 53.
DNS_PROBE = [(35, "HOST_RESOLVER_MANAGER_JOB", {"dns_query_types": ["A"], "host": "google.com:443"}),
             (36, "DNS_TRANSACTION", {"hostname": "google.com", "query_type": 1}),
             (36, "DNS_TRANSACTION_QUERY", {"qname": "google.com"}),
             (45, "UDP_CONNECT", {"address": "8.8.8.8:53"}),
             (44, "SOCKET_CONNECT", {"address": "8.8.8.8:53"}),
             (45, "UDP_BYTES_SENT", {"byte_count": 28}),
             (45, "UDP_BYTES_RECEIVED", {"address": "8.8.8.8:53", "byte_count": 44}),
             (38, "UDP_CONNECT", {"address": "192.0.2.53:53"})]


class NetLog(unittest.TestCase):
    def write(self, events, off=("AimEnabled", check.FEATURE), rules=RULES):
        """A net log file with these events and a command line that turns `off` off."""
        constants = {"logEventTypes": TYPES, "netError": ERRORS,
                     "clientInfo": {"version": "160.0.8195.20",
                                    "command_line": "Chromium --disable-features=%s --headless=new %s --log-net-log=x %s" % (
                                        ",".join(off), rules, PAGE)}}
        log = {"constants": constants,
               "events": [{"params": params, "phase": 0, "source": {"id": source, "type": 1}, "time": "1", "type": TYPES[name]}
                          for source, name, params in events]}
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        path = Path(temp.name) / "netlog.json"
        path.write_text(json.dumps(log))
        return str(path)

    def verdict(self, events, expect, **launch):
        lines = []
        verdict, method = check.analyse(self.write(events, **launch), expect, out=lines.append)
        return verdict, method, "\n".join(lines)


class ReaderTests(NetLog):
    def test_a_request_is_found_by_its_address_or_its_annotation(self):
        constants, events, _ = check.read_events(self.write(
            QUIET + request(10, QUERY, "autofill_query", -105) + request(11, VOTE, "autofill_upload", -105)
            + request(12, "https://other.example/autofill", "autofill_query", -105)
            + request(13, "https://content-autofill.googleapis.com/v1/else", "navigation_url_loader")))
        found = check.autofill_server_requests(constants, events)
        self.assertEqual([(entry["annotation"], entry["error"]) for entry in found],
                         [("autofill_query", -105), ("autofill_upload", -105), ("autofill_query", -105), ("navigation_url_loader", None)])

    def test_a_quiet_log_has_no_autofill_request_and_no_probe_sign(self):
        constants, events, _ = check.read_events(self.write(QUIET))
        self.assertEqual(check.autofill_server_requests(constants, events), [])
        self.assertEqual(check.dns_probe_signs(constants, events), [],
                         "neither the IPv6 probe nor the resolver's configuration is the DNS probe")

    def test_the_dns_probe_of_the_trial_is_found(self):
        constants, events, _ = check.read_events(self.write(QUIET + DNS_PROBE))
        signs = check.dns_probe_signs(constants, events)
        for sign in ("HOST_RESOLVER_MANAGER_JOB for google.com:443", "DNS_TRANSACTION for google.com",
                     "DNS_TRANSACTION_QUERY for google.com", "UDP_CONNECT 8.8.8.8:53", "UDP_CONNECT 192.0.2.53:53"):
            self.assertIn(sign, signs)

    def test_each_part_of_the_probe_is_a_sign_alone(self):
        for event in DNS_PROBE:
            if event[1] == "UDP_BYTES_SENT":
                continue  # carries no address: its socket's connect is the sign
            constants, events, _ = check.read_events(self.write(QUIET + [event]))
            self.assertTrue(check.dns_probe_signs(constants, events), event)

    def test_a_dns_query_for_any_name_is_a_sign(self):
        constants, events, _ = check.read_events(self.write(QUIET + [(50, "DNS_TRANSACTION", {"hostname": "example.org", "query_type": 1})]))
        self.assertEqual(check.dns_probe_signs(constants, events), ["DNS_TRANSACTION for example.org"])

    def test_a_socket_to_googles_other_resolver_is_a_sign(self):
        constants, events, _ = check.read_events(self.write(QUIET + [(51, "TCP_CONNECT_ATTEMPT", {"address": "8.8.4.4:443"})]))
        self.assertEqual(check.dns_probe_signs(constants, events), ["TCP_CONNECT_ATTEMPT 8.8.4.4:443"])


class VerdictTests(NetLog):
    def test_darni_passes_with_no_request_to_the_server(self):
        verdict, method, text = self.verdict(QUIET, "darni")
        self.assertEqual((verdict, method), ([], []), text)
        self.assertIn("PASS (darni): no request to the Autofill server", text)

    def test_darni_fails_on_a_query(self):
        """What main's lists of 2026-12-13 did: five queries in 25 s for one page with two forms."""
        events = QUIET + [e for n in range(5) for e in request(10 + n, QUERY, "autofill_query", -105)]
        verdict, method, text = self.verdict(events, "darni", off=("AimEnabled",))
        self.assertEqual(method, [])
        self.assertEqual(verdict, ["the engine asked the Autofill server 5 time(s)",
                                   "AutofillServerCommunication is not in the launch's off list"])
        self.assertIn("x5   autofill_query", text)
        self.assertNotIn("ChRDaHJv", text, "the form signatures are not printed")

    def test_darni_fails_on_an_upload_alone(self):
        verdict, _, _ = self.verdict(QUIET + request(10, VOTE, "autofill_upload", -105), "darni")
        self.assertEqual(verdict, ["the engine asked the Autofill server 1 time(s)"])

    def test_the_control_must_show_the_query(self):
        verdict, method, _ = self.verdict(QUIET, "control", off=("AimEnabled",))
        self.assertEqual(method, [])
        self.assertEqual(verdict, ["the control made no request to the Autofill server: the check cannot tell on from off"])
        verdict, method, text = self.verdict(QUIET + request(10, QUERY, "autofill_query", -105), "control", off=("AimEnabled",))
        self.assertEqual((verdict, method), ([], []), text)
        self.assertIn("PASS (control)", text)

    def test_a_control_that_still_turns_the_feature_off_is_a_method_failure(self):
        _, method, _ = self.verdict(QUIET + request(10, QUERY, "autofill_query", -105), "control")
        self.assertEqual(method, ["the control launch still turns AutofillServerCommunication off"])

    def test_a_control_request_that_did_not_fail_at_the_lookup_is_a_method_failure(self):
        _, method, _ = self.verdict(QUIET + request(10, QUERY, "autofill_query", 0), "control", off=("AimEnabled",))
        self.assertEqual(method, ["a request of the control did not fail at the name lookup"])

    def test_the_method_fails_without_the_exclude_or_the_page(self):
        _, method, _ = self.verdict(QUIET, "darni", rules="--host-resolver-rules=MAP * ~NOTFOUND")
        self.assertEqual(method, ["the engine's command line does not carry " + RULES])
        no_page = [e for e in QUIET if e[2].get("url") != PAGE]
        _, method, _ = self.verdict(no_page, "darni")
        self.assertEqual(method, ["the net log shows no load of the form page, so it proves nothing"])

    def test_the_method_fails_when_the_dns_probe_ran(self):
        _, method, text = self.verdict(QUIET + DNS_PROBE, "darni")
        self.assertTrue(any(failure.startswith("Chromium's DNS probe ran: ") for failure in method), method)
        self.assertTrue(any(failure.startswith("a socket connected outside this Mac: ") and "8.8.8.8:53" in failure for failure in method), method)
        self.assertIn("FAIL (method, darni)", text)

    def test_the_method_fails_when_a_name_was_resolved(self):
        _, method, _ = self.verdict(QUIET + lookup(60, "https://example.org"), "darni")
        self.assertEqual(method, ["a name was resolved: https://example.org"])


class WiringTests(unittest.TestCase):
    def test_the_shell_turns_the_feature_off_and_the_script_follows_the_list(self):
        _, disabled = check.launch_features.shipped_feature_lists(SWIFT.read_text())
        self.assertIn(check.FEATURE, disabled)
        self.assertEqual(check.FEATURE, "AutofillServerCommunication")

    def test_every_launch_carries_the_exclude(self):
        """Security, 2026-12-13: a trial without EXCLUDE 127.0.0.1 sent two lookups out."""
        text = SCRIPT.read_text()
        self.assertEqual(check.RESOLVER_RULES, RULES)
        self.assertEqual(text.count("--host-resolver-rules="), text.count("--host-resolver-rules=MAP * ~NOTFOUND, EXCLUDE 127.0.0.1")
                         + text.count('--host-resolver-rules="MAP * ~NOTFOUND, EXCLUDE'))
        self.assertIn("RESOLVER_RULES,", text, "the launch passes the one rule")

    def test_the_c_abi_runner_reads_net_logs_with_this_script(self):
        runner = (SCRIPTS.parents[1] / "engine/tests/run_c_abi.py").read_text()
        self.assertIn("check-autofill-server-egress.py", runner)
        for name in ("autofill_egress.autofill_server_requests", "autofill_egress.dns_probe_signs", "autofill_egress.url_requests"):
            self.assertIn(name, runner)


if __name__ == "__main__":
    unittest.main()
