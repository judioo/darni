"""check-component-update-egress.py (security NA-02 and NA-05, 2026-12-14): what it reads in an
update request and in a net log, its verdict on synthetic results, and its wiring into
release.sh. The launches themselves were run on the 160 engine with and without engine patch
tab/124 (docs/releases/next/na-02-05-components.md).

The update check bodies are shaped as the 160.0.8195.20 engine sent them on 2026-12-14 (protocol
4.0): the shipped engine's on-demand request for the models manifest alone, five seconds after
its start, is the positive control of the "names no refused id" verdict."""
import importlib.util
import json
from pathlib import Path
import re
import shlex
import subprocess
import tempfile
import unittest

HERE = Path(__file__).resolve().parent
SCRIPTS = HERE.parents[1]
SCRIPT = SCRIPTS / "check-component-update-egress.py"

spec = importlib.util.spec_from_file_location("check_component_update_egress", SCRIPT)
check = importlib.util.module_from_spec(spec)
spec.loader.exec_module(check)

# The fixtures come from the reviewed list the check reads (docs/engine/NA-01/components.tsv).
ROWS = check.component_list.load()
MANIFEST, ACTOR, TTS = (check.component_list.by_name(ROWS, name)["id"] for name in (
    "Optimization Guide On DeviceModels Manifest", "Actor Safety Lists", "WASM TTS Engine"))
CRLSET = check.CONTROL_ID
HINTS = check.component_list.by_name(ROWS, "Optimization Hints")["id"]
KEPT = tuple(row["name"] for row in ROWS if row["status"] == "allowed")


def body(*ids, protocol="4.0"):
    apps = [{"appid": identifier, "version": "0.0.0.0", "updatecheck": {}} for identifier in ids]
    request = {"@os": "mac", "protocol": protocol, "prodversion": "160.0.8195.20", "sessionid": "{0}"}
    request["apps" if protocol == "4.0" else "app"] = apps
    return json.dumps({"request": request}).encode()


def seen(*ids, scheme="https", host="update.googleapis.com", path="/service/update2/json", method="POST"):
    """A request as the stand-in records it."""
    return {"scheme": scheme, "method": method, "host": host, "path": path, "bytes": 1, "ids": check.ids_in(body(*ids))}


PAGE = {"scheme": "http", "method": "GET", "host": "127.0.0.1:5000", "path": "/blank", "bytes": 0, "ids": []}
FULL = seen(CRLSET, HINTS)


class RequestTests(unittest.TestCase):
    def test_the_ids_of_an_update_check_are_read(self):
        self.assertEqual(check.ids_in(body(CRLSET, MANIFEST)), sorted([CRLSET, MANIFEST]))
        self.assertEqual(check.ids_in(body(CRLSET, protocol="3.1")), [CRLSET], "the older protocol's list")
        self.assertEqual(check.ids_in(b"{}"), [])
        self.assertEqual(check.ids_in(b""), [])

    def test_an_id_is_found_in_a_body_that_is_not_the_known_shape(self):
        """A changed protocol, or a ping: the id's 32 letters are enough."""
        self.assertEqual(check.ids_in(b'{"ping":{"events":[{"component":"%s"}]}}' % TTS.encode()), [TTS])
        self.assertEqual(check.ids_in(("appid=%s&v=1" % ACTOR).encode()), [ACTOR])
        self.assertEqual(check.ids_in(b"not json " + MANIFEST.encode() + b"."), [MANIFEST])
        # 32 letters inside a longer run of them are not an id.
        self.assertEqual(check.ids_in(("x" + "a" * 40).encode()), [])

    def test_the_refused_ids_are_the_installers_key_hashes(self):
        """The id is the first 16 bytes of the key hash in the component's installer, a letter
        a to p for each half byte (crx_file::id_util). The hashes are the 160.0.8195.20 tree's."""
        hashes = {
            "Optimization Guide On DeviceModels Manifest": "24e5033454 5211b626d8 1ded6b2215 90",
            "Actor Safety Lists": "d8de301249 f46b591a73 fb0e6bf215 59",
            "WASM TTS Engine": "19121bc32d 66d814298a feb926a16f 7b",
        }
        for name, digest in hashes.items():
            letters = "".join(chr(ord("a") + int(digit, 16)) for digit in digest.replace(" ", ""))
            self.assertEqual(check.REFUSED[name]["id"], letters, name)
        self.assertEqual(sorted(check.REFUSED), sorted(hashes))

    def test_an_update_check_is_a_request_to_the_update_address_that_names_a_component(self):
        self.assertTrue(check.is_update_check(FULL))
        self.assertTrue(check.is_update_check(seen(MANIFEST, scheme="http", host="update.googleapis.com:80")))
        self.assertFalse(check.is_update_check(PAGE))
        self.assertFalse(check.is_update_check(seen()), "no component named")
        self.assertFalse(check.is_update_check(seen(CRLSET, host="127.0.0.1:5000")))
        self.assertFalse(check.is_update_check(seen(CRLSET, path="/other")))

    def test_a_request_for_one_component_is_not_the_updaters_full_check(self):
        """An engine without tab/124 asks for the manifest alone after five seconds; the launch
        must go on to the check that names everything registered."""
        self.assertFalse(check.is_full_check(seen(MANIFEST)))
        self.assertTrue(check.is_full_check(seen(CRLSET, MANIFEST)))


class JudgeTests(unittest.TestCase):
    def test_the_patched_engine_passes(self):
        self.assertEqual(check.judge([PAGE, FULL], list(KEPT), []), ([], []))

    def test_each_refused_id_in_a_request_fails(self):
        for name, component in check.REFUSED.items():
            verdict, method = check.judge([PAGE, seen(CRLSET, component["id"])], list(KEPT), [])
            self.assertEqual(method, [])
            self.assertEqual(len(verdict), 1, verdict)
            self.assertIn(name, verdict[0])
            self.assertIn(component["id"], verdict[0])
            self.assertIn("POST https://update.googleapis.com/service/update2/json", verdict[0])

    def test_the_shipped_engine_fails_on_every_count(self):
        """2565 and 2606 (overlay 97c858131e), as run on 2026-12-14: the manifest asked for alone
        by https and by the http fallback, then the full check with all three, 17 listed, and no
        folder removed."""
        requests = [PAGE, seen(MANIFEST), seen(MANIFEST, scheme="http"), seen(CRLSET, HINTS, MANIFEST, ACTOR, TTS)]
        folders = ["/p/OptimizationGuideModelsManifest", "/p/ActorSafetyLists", "/p/WasmTtsEngine"]
        verdict, method = check.judge(requests, list(KEPT) + list(check.REFUSED), folders)
        self.assertEqual(method, [])
        self.assertEqual(len(verdict), 9, verdict)
        self.assertEqual(sum("a request names" in failure for failure in verdict), 3)
        self.assertEqual(sum("chrome://components lists" in failure for failure in verdict), 3)
        self.assertEqual(sum("still in the profile" in failure for failure in verdict), 3)
        manifest = [failure for failure in verdict if "a request names Optimization Guide" in failure][0]
        self.assertIn("POST http://update.googleapis.com/service/update2/json", manifest, "the fallback is named too")

    def test_a_refused_id_in_a_request_that_is_no_update_check_fails_too(self):
        ping = {"scheme": "https", "method": "POST", "host": "update.googleapis.com", "path": "/service/update2/json/ping",
                "bytes": 1, "ids": [TTS]}
        verdict, method = check.judge([PAGE, FULL, ping], list(KEPT), [])
        self.assertEqual((len(verdict), method), (1, []))

    def test_a_launch_that_saw_no_update_check_proves_nothing(self):
        verdict, method = check.judge([PAGE], list(KEPT), [])
        self.assertEqual(verdict, [])
        self.assertEqual(len(method), 1)
        self.assertIn("no update check", method[0])

    def test_a_check_that_does_not_name_crlset_was_not_read(self):
        verdict, method = check.judge([PAGE, seen(HINTS)], list(KEPT), [])
        self.assertEqual(verdict, [])
        self.assertIn("CRLSet", method[0])

    def test_a_component_list_that_was_not_read_proves_nothing(self):
        self.assertIn("chrome://components was not read", check.judge([PAGE, FULL], None, [])[1])
        self.assertTrue(any("does not list CRLSet" in failure for failure in check.judge([PAGE, FULL], ["Other"], [])[1]))

    def test_a_folder_left_fails(self):
        verdict, method = check.judge([PAGE, FULL], list(KEPT), ["/profile/WasmTtsEngine"])
        self.assertEqual((verdict, method), (["the folder WasmTtsEngine of an earlier build is still in the profile"], []))

    def test_both_gates_read_one_list(self):
        """Consistency should 1 (REVIEW-2422811ae-5cb4afe59): the refused list and the control
        come from docs/engine/NA-01/components.tsv, not from the other gate's constants."""
        self.assertEqual(check.REFUSED, check.component_list.refused(ROWS))
        self.assertEqual(check.components_gate.ALLOWED_COMPONENTS, check.component_list.allowed(ROWS))
        self.assertTrue(set(check.REFUSED).isdisjoint(check.components_gate.ALLOWED_COMPONENTS))
        self.assertIn(check.CONTROL_NAME, check.components_gate.ALLOWED_COMPONENTS, "the control is a component every Darni keeps")
        text = SCRIPT.read_text()
        self.assertNotIn("components_gate.REFUSED", text)
        self.assertNotIn("components_gate.ALLOWED", text)
        self.assertNotIn(CRLSET, text, "the control's id is read from the file")

    def test_the_folders_are_seeded_as_an_earlier_build_left_them(self):
        with tempfile.TemporaryDirectory() as profile:
            paths, neighbour = check.seed_folders(profile)
            self.assertEqual(sorted(Path(path).name for path in paths), sorted(c["folder"] for c in check.REFUSED.values()))
            for path in paths + [neighbour]:
                self.assertTrue((Path(path) / "1.0.0.0/manifest.json").is_file(), path)

    def test_a_neighbour_is_seeded_beside_them_and_must_stay(self):
        """Security's condition for the deletions (2026-12-14): the three are gone and a neighbour
        stays. Its name starts with one of theirs, so a delete by prefix would take it."""
        folders = {component["folder"] for component in check.REFUSED.values()}
        self.assertNotIn(check.NEIGHBOUR, folders)
        self.assertTrue(any(check.NEIGHBOUR.startswith(folder) for folder in folders))
        with tempfile.TemporaryDirectory() as profile:
            self.assertEqual(Path(check.seed_folders(profile)[1]), Path(profile) / check.NEIGHBOUR)
        verdict, method = check.judge([PAGE, FULL], list(KEPT), [], neighbour_kept=False)
        self.assertEqual((verdict, method),
                         (["the folder ActorSafetyListsKept, which is not one of the three, was removed from the profile"], []))
        self.assertEqual(check.judge([PAGE, FULL], list(KEPT), [], neighbour_kept=True), ([], []))
        text = SCRIPT.read_text()
        self.assertIn('"neighbour_kept": os.path.isfile(os.path.join(neighbour, "1.0.0.0", "manifest.json")),', text)
        self.assertIn('judge(requests, names, result["folders_left"], result["neighbour_kept"])', text)


TYPES = {name: number for number, name in enumerate((
    "REQUEST_ALIVE", "URL_REQUEST_START_JOB", "HOST_RESOLVER_MANAGER_REQUEST", "HOST_RESOLVER_MANAGER_JOB", "DNS_TRANSACTION",
    "DNS_TRANSACTION_QUERY", "UDP_CONNECT", "SOCKET_CONNECT", "UDP_BYTES_SENT", "UDP_BYTES_RECEIVED", "TCP_CONNECT_ATTEMPT",
    "OTHER"), 1)}
ERRORS = {"ERR_NAME_NOT_RESOLVED": -105, "ERR_ADDRESS_UNREACHABLE": -109}
RULES = check.resolver_rules(5001, 5000)
UPDATE = "https://update.googleapis.com/service/update2/json"


def annotation(name):
    return str(check.netlog.annotation_hash(name))


def request(source, url, name, error=None):
    events = [(source, "REQUEST_ALIVE", {"url": url, "traffic_annotation": annotation(name)})]
    if error is not None:
        events.append((source, "URL_REQUEST_START_JOB", {"url": url, "net_error": error}))
    return events


def lookup(source, host, error=None):
    end = {"net_error": error} if error else {"results": [{"endpoints": [{"address": "127.0.0.1"}]}]}
    return [(source, "HOST_RESOLVER_MANAGER_REQUEST", {"host": host}), (source, "HOST_RESOLVER_MANAGER_REQUEST", end)]


# The launch of 2026-12-14 on the 160 engine: the page, the update check answered by the stand-in
# (the lookup shows the mapped address), network time refused, the IPv6 probe failed.
QUIET = (request(1, "http://127.0.0.1:5000/blank", "navigation_url_loader") + lookup(2, "http://127.0.0.1:5000")
         + request(3, UPDATE, "update_client", 0) + lookup(4, "https://127.0.0.1:5001")
         + request(5, "http://clients2.google.com/time/1/current", "network_time_component", -105)
         + lookup(6, "http://~notfound", -105)
         + [(90, "UDP_CONNECT", {"address": "[2001:4860:4860::8888]:443"}), (90, "UDP_CONNECT", {"net_error": -109})])


class NetLogTests(unittest.TestCase):
    def failures(self, events, rules=RULES):
        constants = {"logEventTypes": TYPES, "netError": ERRORS,
                     "clientInfo": {"version": "160.0.8195.20",
                                    "command_line": "Chromium --headless=new %s --log-net-log=x http://127.0.0.1:5000/blank" % rules}}
        log = {"constants": constants,
               "events": [{"params": params, "phase": 0, "source": {"id": source, "type": 1}, "time": "1", "type": TYPES[name]}
                          for source, name, params in events]}
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        path = Path(temp.name) / "netlog.json"
        path.write_text(json.dumps(log))
        lines = []
        return check.net_log_failures(str(path), RULES, out=lines.append), "\n".join(lines)

    def test_the_launch_as_run_has_no_method_failure(self):
        failures, text = self.failures(QUIET)
        self.assertEqual(failures, [])
        self.assertIn("update_client", text)
        self.assertIn("(1 to update.googleapis.com)", text)
        self.assertIn("signs of Chromium's DNS probe: none", text)

    def test_a_dropped_resolver_rule_fails(self):
        failures, _ = self.failures(QUIET, rules="--host-resolver-rules=MAP * ~NOTFOUND")
        self.assertTrue(any("does not carry" in failure for failure in failures))

    def test_a_page_that_did_not_load_fails(self):
        failures, _ = self.failures([event for event in QUIET if event[0] != 1])
        self.assertIn("the net log shows no load of the blank page", failures)

    def test_a_name_that_resolved_fails_but_not_the_mapped_update_server(self):
        self.assertEqual(self.failures(QUIET + lookup(20, "https://update.googleapis.com:443"))[0], [],
                         "the update server's name answers with loopback by the rule")
        failures, _ = self.failures(QUIET + lookup(21, "https://edgedl.me.gvt1.com:443"))
        self.assertEqual(failures, ["a name was resolved: https://edgedl.me.gvt1.com:443"])

    def test_a_socket_outside_this_mac_fails(self):
        failures, _ = self.failures(QUIET + [(30, "TCP_CONNECT_ATTEMPT", {"address": "142.250.0.1:443"})])
        self.assertEqual(failures, ["a socket connected outside this Mac: 142.250.0.1:443"])

    def test_the_dns_probe_fails(self):
        failures, _ = self.failures(QUIET + [(36, "DNS_TRANSACTION", {"hostname": "google.com", "query_type": 1}),
                                             (45, "UDP_CONNECT", {"address": "8.8.8.8:53"})])
        self.assertTrue(any("DNS probe ran" in failure for failure in failures), failures)


class LaunchTests(unittest.TestCase):
    def test_every_launch_is_loopback_only(self):
        """Security, 2026-12-13: MAP * ~NOTFOUND without EXCLUDE 127.0.0.1 sent two lookups out."""
        text = SCRIPT.read_text()
        self.assertEqual(RULES, "--host-resolver-rules=MAP update.googleapis.com:443 127.0.0.1:5001, "
                                "MAP update.googleapis.com:80 127.0.0.1:5000, MAP * ~NOTFOUND, EXCLUDE 127.0.0.1")
        self.assertEqual(text.count("--host-resolver-rules="), 2, "the one rule and its mention in the description")
        self.assertIn('"--remote-debugging-port=0", rules,', text, "the launch passes the one rule")
        self.assertNotIn("allows_network_reason", text, "no launch of this check may reach the network")
        self.assertNotIn("--component-updater", text, "the updater runs as it does in a shipped Darni")

    def test_the_launch_goes_through_the_one_launcher_with_the_shipped_lists(self):
        text = SCRIPT.read_text()
        self.assertIn("engine_probe.command(copy, profile, [", text)
        self.assertIn("engine_probe.qa_copy(app, scratch, QA_NAME)", text)
        self.assertIn("engine_probe.route_guard(NAME", text)
        self.assertIn("env=engine_probe.environment(folder)", text)
        self.assertIn("launch_features.shipped_feature_lists(source)", text)

    def test_the_stand_in_cannot_install_anything(self):
        """Its answer is an unsigned empty object: the client's CUP check refuses it."""
        self.assertIn('self.answer(200, "application/json", b"{}")', SCRIPT.read_text())

    def test_no_option_shortens_the_wait_below_the_updaters_first_check(self):
        result = subprocess.run(["python3", "-I", "-B", str(SCRIPT), "--seconds", "30"], capture_output=True, text=True)
        self.assertEqual(result.returncode, 2, result.stderr)
        self.assertIn("70 or more", result.stderr)


class ReleaseGateTests(unittest.TestCase):
    """release.sh runs the check on the release engine with its other engine gates, and any exit
    status but 0 stops the release."""
    RELEASE = SCRIPTS / "release.sh"

    def gate(self):
        lines = self.RELEASE.read_text().split("\n")
        start = [index for index, line in enumerate(lines) if "check-component-update-egress.py" in line]
        self.assertEqual(len(start), 1, "release.sh runs the check once")
        self.assertTrue(lines[start[0]].rstrip().endswith("\\"), lines[start[0]])
        return lines[start[0]], lines[start[0] + 1]

    def test_it_runs_on_the_release_engine_with_no_option(self):
        command, failure = self.gate()
        self.assertEqual(command.strip(), 'python3 -I -B "$SHELL_DIR/scripts/check-component-update-egress.py" --out-dir "$OUT" \\')
        self.assertTrue(failure.strip().startswith('|| die "'), failure)
        self.assertIn("security NA-02, NA-05", failure)
        self.assertNotIn("|| true", command + failure)

    def test_it_stands_with_the_engine_gates_of_a_dmg_build(self):
        release = self.RELEASE.read_text()
        at = release.index("check-component-update-egress.py")
        self.assertLess(release.index("if [[ $DMG == 1 ]]; then"), at)
        self.assertLess(release.index("check-no-ai-components.py"), at, "after the component gate")
        self.assertLess(release.index("check-autofill-server-egress.py"), at, "after the Autofill egress gate")
        self.assertLess(at, release.index("check_feature_names.py"), "before the feature-name gate")
        self.assertLess(at, release.index("bundle-chromium.sh\" --release"), "before anything is bundled")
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
        (shell / "scripts/check-component-update-egress.py").write_text(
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
        # 1 a refused component named, listed or left; 2 usage or no engine; 3 the method; 143 stopped.
        for exit_status in (1, 2, 3, 143):
            result = self.run_gate(exit_status)
            self.assertNotEqual(result.returncode, 0, exit_status)
            self.assertNotIn("AFTER-THE-GATE", result.stdout, exit_status)
            self.assertIn("security NA-02, NA-05", result.stderr, exit_status)


if __name__ == "__main__":
    unittest.main()
