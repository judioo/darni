"""run_c_abi.py stops a host run whose engine dropped a test switch (security M-2)."""
import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import tempfile  # noqa: E402
import json  # noqa: E402
from run_c_abi import ignored_test_switches, outside_connects, refuse_offline_unsafe_host, wait_for_netlog  # noqa: E402
import run_c_abi  # noqa: E402


class IgnoredTestSwitchTests(unittest.TestCase):
    def test_a_dropped_host_resolver_rule_is_found(self):
        log = ("[123:456:1124/203000.1:WARNING:chrome/browser/rearc_bridge/rearc_engine_abi.mm(1101)] "
               "ReArc engine: ignoring launch switch --host-resolver-rules\n"
               "other line\n")
        self.assertEqual(ignored_test_switches(log), ["--host-resolver-rules"])

    def test_several_are_listed_once_each(self):
        log = ("ReArc engine: ignoring launch switch --load-extension\n"
               "ReArc engine: ignoring launch switch --host-resolver-rules\n"
               "ReArc engine: ignoring launch switch --load-extension\n")
        self.assertEqual(ignored_test_switches(log), ["--host-resolver-rules", "--load-extension"])

    def test_a_never_allowed_switch_is_not_a_test_switch(self):
        log = "ReArc engine: ignoring launch switch --remote-debugging-port\n"
        self.assertEqual(ignored_test_switches(log), [])

    def test_a_clean_log_has_none(self):
        self.assertEqual(ignored_test_switches("display_capture phase=0 PASS\n"), [])


class OutsideConnectsTests(unittest.TestCase):
    """The network audit of a net log, whole or cut short (a host that left without an engine
    shutdown: the network service was still writing when the runner read the file)."""
    TYPES = {"TCP_CONNECT_ATTEMPT": 1, "SOCKET_CONNECT": 2, "UDP_CONNECT": 3, "UDP_BYTES_SENT": 4, "OTHER": 5}
    PROBE = "[2001:4860:4860::8888]:443"

    def log(self, events, cut=None):
        """A net log as Chromium writes it: the constants on the first line, one event a line.
        cut "end": the events' list is closed and the rest is missing; "event": the last event
        is half written."""
        lines = ['{"constants":' + json.dumps({"logEventTypes": self.TYPES}) + ",", '"events": [']
        body = [json.dumps({"params": params, "phase": 0, "source": {"id": source, "type": 1}, "time": "1", "type": self.TYPES[name]})
                for source, name, params in events]
        if cut == "event":
            text = "\n".join(lines + [b + "," for b in body[:-1]] + [body[-1][:len(body[-1]) // 2]])
        else:
            text = "\n".join(lines + [b + "," for b in body[:-1]] + [body[-1] + "]"])
            text += "\n" if cut == "end" else ',\n"polledData": {}}\n'
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        path = Path(temp.name) / "netlog.json"
        path.write_text(text)
        if cut:
            with self.assertRaises(ValueError):
                json.loads(text)
        else:
            json.loads(text)
        return path

    def probe(self):
        # HostResolver's IPv6 reachability probe: a UDP connect() that sends nothing.
        return [(14, "UDP_CONNECT", {"address": self.PROBE}), (13, "SOCKET_CONNECT", {"address": self.PROBE, "net_error": -109}),
                (20, "TCP_CONNECT_ATTEMPT", {"address": "127.0.0.1:5000"}), (21, "OTHER", {})]

    def test_a_bare_udp_connect_is_not_traffic(self):
        self.assertEqual(outside_connects(self.log(self.probe())), [])

    def test_a_bare_udp_connect_is_not_traffic_in_a_log_cut_after_its_events(self):
        self.assertEqual(outside_connects(self.log(self.probe(), cut="end")), [])

    def test_a_bare_udp_connect_is_not_traffic_in_a_log_cut_inside_an_event(self):
        self.assertEqual(outside_connects(self.log(self.probe(), cut="event")), [])

    def test_a_tcp_connect_outside_is_found_whole_or_cut(self):
        events = [(30, "TCP_CONNECT_ATTEMPT", {"address": "203.0.113.7:443"}), (31, "OTHER", {})]
        for cut in (None, "end", "event"):
            self.assertEqual(outside_connects(self.log(events, cut=cut)), ["203.0.113.7:443"], cut)

    def test_udp_bytes_sent_outside_are_found_whole_or_cut(self):
        events = [(14, "UDP_CONNECT", {"address": self.PROBE}), (14, "UDP_BYTES_SENT", {"byte_count": 40}), (31, "OTHER", {})]
        for cut in (None, "end", "event"):
            self.assertEqual(outside_connects(self.log(events, cut=cut)), [self.PROBE], cut)

    def test_text_that_is_no_net_log_is_reported(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        path = Path(temp.name) / "netlog.json"
        path.write_text("not a net log")
        self.assertEqual(outside_connects(path), ["<unparsable net log>"])
        path.write_text('garbage {"params":{"address":"203.0.113.7:443"}')
        self.assertEqual(outside_connects(path), ["203.0.113.7:443"])

    def test_waiting_for_a_net_log_ends_when_it_parses_or_the_time_is_up(self):
        self.assertTrue(wait_for_netlog(self.log(self.probe()), seconds=1))
        self.assertFalse(wait_for_netlog(self.log(self.probe(), cut="end"), seconds=0.6))


class OfflineUnsafeHostTests(unittest.TestCase):
    def out_dir(self, args):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        out = Path(temp.name)
        (out / "args.gn").write_text(args)
        return out

    def test_a_release_engine_refuses_a_host_that_does_not_ask(self):
        out = self.out_dir('is_debug=false\nis_official_build=false\n')
        with self.assertRaises(SystemExit) as raised:
            refuse_offline_unsafe_host("launch", "int main() { ReArcEngineStart(); }", out)
        self.assertIn("ReArcEngineAllowTestSwitches", str(raised.exception))

    def test_a_release_engine_runs_a_host_that_asks(self):
        out = self.out_dir("is_debug=false\n")
        refuse_offline_unsafe_host("display_capture", "assert(ReArcEngineAllowTestSwitches() == REARC_OK);", out)

    def test_a_debug_engine_keeps_the_switches(self):
        out = self.out_dir("is_debug = true\n")
        refuse_offline_unsafe_host("launch", "int main() {}", out)


class ShippedListKindsTests(unittest.TestCase):
    """autofill_local and no_dns_probe (security EG-02, EG-03, 2026-12-13): the two kinds that start
    the bridge with a shipped Darni's feature lists, and what the runner reads in their net logs."""
    TYPES = {name: number for number, name in enumerate((
        "REQUEST_ALIVE", "URL_REQUEST_START_JOB", "HOST_RESOLVER_MANAGER_JOB", "DNS_TRANSACTION", "UDP_CONNECT", "OTHER"), 1)}
    FEATURE = "AutofillServerCommunication"
    QUERY = "https://content-autofill.googleapis.com/v1/pages/ChRD?alt=proto"
    VOTE = "https://content-autofill.googleapis.com/v1/forms:vote?alt=proto"

    def request(self, source, url, annotation, error=None):
        number = str(run_c_abi.annotation_hash(annotation))
        events = [(source, "REQUEST_ALIVE", {"url": url, "traffic_annotation": number})]
        return events + ([(source, "URL_REQUEST_START_JOB", {"url": url, "net_error": error})] if error is not None else [])

    def log(self, events, off=("AimEnabled", "AutofillServerCommunication"), cut=False):
        constants = {"logEventTypes": self.TYPES, "clientInfo": {"command_line": "Chromium --disable-features=" + ",".join(off) + " --x"}}
        lines = ['{"constants":' + json.dumps(constants) + ",", '"events": [']
        body = [json.dumps({"params": params, "phase": 0, "source": {"id": source, "type": 1}, "time": "1", "type": self.TYPES[name]})
                for source, name, params in events]
        text = "\n".join(lines + [b + "," for b in body[:-1]] + [body[-1] + "]"]) + ("\n" if cut else ',\n"polledData": {}}\n')
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        path = Path(temp.name) / "netlog.json"
        path.write_text(text)
        return path

    def page(self):
        return self.request(1, "https://127.0.0.1:5000/autofill-local", "navigation_url_loader")

    def test_the_lists_are_the_shells_and_a_control_leaves_one_on(self):
        launch_features = run_c_abi.engine_probe.launch_features
        enabled, disabled = launch_features.shell_feature_lists(launch_features.load())
        self.assertIn(self.FEATURE, disabled)
        self.assertEqual(run_c_abi.shipped_list_switches(),
                         ["--enable-features=" + ",".join(enabled), "--disable-features=" + ",".join(disabled)])
        control = run_c_abi.shipped_list_switches(drop_disabled=[self.FEATURE], add_disabled=["RWHVMacHasFocusReturnsFalseForNonKeyWindow"])
        off = control[1].split("=", 1)[1].split(",")
        self.assertEqual(off, [name for name in disabled if name != self.FEATURE] + ["RWHVMacHasFocusReturnsFalseForNonKeyWindow"])
        with self.assertRaises(AssertionError):
            run_c_abi.shipped_list_switches(drop_disabled=["NotInTheOffList"])

    def test_the_launcher_takes_the_lists_from_the_harness(self):
        # The bridge adds its own two to --enable-features; none of the shell's is one a shipped Darni turns off.
        line = run_c_abi.merge_disabled_features(["host", *run_c_abi.shipped_list_switches(), "--disable-features=Extra"])
        self.assertEqual(sum(1 for word in line if word.startswith("--disable-features=")), 1)
        self.assertTrue(line[-1].endswith(",Extra") and self.FEATURE in line[-1].split("=", 1)[1].split(","))

    def test_darnis_phase_passes_only_with_no_request_to_the_server(self):
        run_c_abi.check_autofill_local(0, "AUTOFILL_LOCAL PASS", self.log(self.page()))
        run_c_abi.check_autofill_local(0, "AUTOFILL_LOCAL PASS", self.log(self.page(), cut=True))
        for extra in (self.request(5, self.QUERY, "autofill_query", -105), self.request(5, self.VOTE, "autofill_upload", -105),
                      self.request(5, "https://content-autofill.googleapis.com/other", "navigation_url_loader")):
            with self.assertRaises(AssertionError):
                run_c_abi.check_autofill_local(0, "AUTOFILL_LOCAL PASS", self.log(self.page() + extra))
        with self.assertRaises(AssertionError):  # the launch must turn the feature off
            run_c_abi.check_autofill_local(0, "AUTOFILL_LOCAL PASS", self.log(self.page(), off=("AimEnabled",)))
        with self.assertRaises(AssertionError):  # the host must have finished
            run_c_abi.check_autofill_local(0, "AUTOFILL_LOCAL address fill", self.log(self.page()))

    def test_the_control_must_show_the_query_and_the_upload_failed_at_the_lookup(self):
        query, vote = self.request(5, self.QUERY, "autofill_query", -105), self.request(6, self.VOTE, "autofill_upload", -105)
        on = ("AimEnabled",)
        run_c_abi.check_autofill_local(1, "AUTOFILL_LOCAL PASS", self.log(self.page() + query + vote, off=on))
        for events, launch in ((self.page(), on), (self.page() + query, on), (self.page() + vote, on),
                               (self.page() + query + vote, ("AimEnabled", self.FEATURE)),
                               (self.page() + query + self.request(6, self.VOTE, "autofill_upload", 0), on)):
            with self.assertRaises(AssertionError):
                run_c_abi.check_autofill_local(1, "AUTOFILL_LOCAL PASS", self.log(events, off=launch))

    HOST_TEXT = "NO_DNS_PROBE 3 error page(s) committed\nNO_DNS_PROBE PASS\n"

    def refused(self, count=3):
        return [event for n in range(count)
                for event in self.request(10 + n, f"http://eg03-{n}.darni-no-such-host.test/", "navigation_url_loader", -105)]

    def test_no_probe_passes_on_the_refused_loads_alone(self):
        run_c_abi.check_no_dns_probe(self.HOST_TEXT, self.log(self.refused()))
        # The reachability probe's bare connect is not the DNS probe.
        run_c_abi.check_no_dns_probe(self.HOST_TEXT, self.log(self.refused() + [(30, "UDP_CONNECT", {"address": "[2001:4860:4860::8888]:443"})]))

    def test_any_part_of_the_dns_probe_fails_it(self):
        # As the trial of 2026-12-13 22:44 showed it in headless Chromium.
        for sign in ((35, "HOST_RESOLVER_MANAGER_JOB", {"host": "google.com:443"}), (36, "DNS_TRANSACTION", {"hostname": "google.com"}),
                     (45, "UDP_CONNECT", {"address": "8.8.8.8:53"}), (45, "UDP_CONNECT", {"address": "8.8.4.4:53"}),
                     (38, "UDP_CONNECT", {"address": "192.0.2.53:53"}), (37, "DNS_TRANSACTION", {"hostname": "example.org"})):
            with self.assertRaises(AssertionError) as raised:
                run_c_abi.check_no_dns_probe(self.HOST_TEXT, self.log(self.refused() + [sign]))
            self.assertIn("DNS probe", str(raised.exception), sign)

    def test_no_probe_needs_the_three_failures_in_the_log(self):
        for events, text in ((self.refused(2), self.HOST_TEXT), (self.refused(), "NO_DNS_PROBE PASS\n"),
                             (self.refused(), "NO_DNS_PROBE 3 error page(s) committed\n"),
                             (self.refused() + self.request(20, "http://eg03-x.darni-no-such-host.test/", "navigation_url_loader", 0), self.HOST_TEXT)):
            with self.assertRaises(AssertionError):
                run_c_abi.check_no_dns_probe(text, self.log(events))

    def test_both_hosts_ask_for_the_test_switches_and_stay_off_screen(self):
        out = OfflineUnsafeHostTests.out_dir(self, "is_debug=false\n")
        for kind in ("autofill_local", "no_dns_probe"):
            source = (Path(run_c_abi.__file__).parent / f"c_abi_{kind}_host.mm").read_text()
            refuse_offline_unsafe_host(kind, source, out)
            self.assertIn("NSMakeRect(-20000, -20000", source)
            self.assertIn("window.alphaValue = 0", source)
            self.assertNotIn("makeKeyAndOrderFront", source)
            self.assertNotIn("CGEventPost", source, "no input is posted to the system")
            self.assertNotIn(kind, run_c_abi.MAY_ACTIVATE_KINDS)

    def test_the_form_page_names_no_field_type(self):
        """The fill is typed by Chromium's local rules, the part the server would add to."""
        self.assertNotIn(b"autocomplete", run_c_abi.AUTOFILL_LOCAL_PAGE)


if __name__ == "__main__":
    unittest.main()


class PrivatePasteboardTests(unittest.TestCase):
    """Owner bug 12-18: a host runs the engine in its own process and the engine's clipboard is the
    general pasteboard, so every host is built with c_abi_private_pasteboard.mm, which stands a
    private pasteboard in for it (context's Copy Link, Cut, Copy, Paste; permissions' clipboard read)."""
    HERE = Path(__file__).resolve().parent

    def test_every_host_is_built_with_the_private_pasteboard(self):
        runner = (self.HERE / "run_c_abi.py").read_text()
        build = runner[runner.index('"xcrun", "clang++"'):]
        build = build[:build.index("check=True")]
        self.assertIn('str(ENGINE / "tests/c_abi_private_pasteboard.mm")', build)
        self.assertIn('str(ENGINE / "tests/c_abi_no_activation.mm")', build)

    def test_hosts_use_the_shells_one_stand_in(self):
        """One implementation (consistency Could 2): the host includes the shell's stand-in as
        source and the runner gives it the header's folder."""
        host = (self.HERE / "c_abi_private_pasteboard.mm").read_text()
        self.assertIn('#include "../../shell/Sources/PasteboardStandIn/PasteboardStandIn.m"', host)
        self.assertIn("PasteboardStandInInstall(hostBoard", host)
        self.assertIn("pasteboardWithUniqueName", host)
        self.assertIn("__attribute__((constructor))", host)
        shared = (self.HERE.parents[1] / "shell/Sources/PasteboardStandIn/PasteboardStandIn.m").read_text()
        self.assertIn("@selector(generalPasteboard)", shared)
        self.assertIn("@selector(pasteboardWithName:)", shared)
        self.assertIn("NSPasteboardNameGeneral", shared)
        runner = (self.HERE / "run_c_abi.py").read_text()
        self.assertIn("shell/Sources/PasteboardStandIn/include", runner)
