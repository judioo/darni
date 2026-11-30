"""run_c_abi.py stops a host run whose engine dropped a test switch (security M-2)."""
import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import tempfile  # noqa: E402
import json  # noqa: E402
from run_c_abi import ignored_test_switches, outside_connects, refuse_offline_unsafe_host, wait_for_netlog  # noqa: E402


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


if __name__ == "__main__":
    unittest.main()
