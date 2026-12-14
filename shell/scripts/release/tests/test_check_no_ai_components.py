"""check-no-ai-components.py (security NA-01 addendum, 2026-12-05): the verdict on synthetic probe
results, the shell's lists as the script reads them, and its wiring into release.sh. The launch
itself is exercised by release.sh on the real engine (and was checked by hand against main's
lists before the fix: six failures)."""
import importlib.util
from pathlib import Path
import unittest

HERE = Path(__file__).resolve().parent
SCRIPT = HERE.parent / "check-no-ai-components.py"
SWIFT = HERE.parents[2] / "Sources/ReArc/Engine/ChromiumLaunchArguments.swift"
RELEASE = HERE.parents[1] / "release.sh"

spec = importlib.util.spec_from_file_location("check_no_ai_components", SCRIPT)
check = importlib.util.module_from_spec(spec)
spec.loader.exec_module(check)

PDF = {"id": "mhjfbmdgcfjbbpaeojofohoefgiehjai", "name": "Chromium PDF Viewer", "location": "COMPONENT"}
CLEAN = {
    "extensions": [PDF],
    "settings_ai": {"href": "chrome://settings/", "title": "Settings", "showAiPage": False},
    "skills": {"href": "chrome-error://chromewebdata/", "title": "chrome://skills/"},
    "contextual_tasks": {"href": "chrome-error://chromewebdata/", "title": "chrome://contextual-tasks/", "standin_requests": []},
    "standin_requests": [{"path": "/search", "header": None}, {"path": "/favicon.ico", "header": None}],
    # What the 160.0.8195.20 engine with engine patch tab/124 registers on a fresh profile (2026-12-14).
    "components": {"href": "chrome://components/", "components": [
        {"name": name, "version": "0.0.0.0", "status": "New collection"} for name in (
            "Amount Extraction Heuristic Regexes", "Captcha Providers", "Certificate Error Assistant",
            "CRLSet", "Crowd Deny", "File Type Policies", "MEI Preload",
            "Optimization Hints", "Origin Trials", "PKI Metadata", "Safety Tips", "Subresource Filter Rules",
            "Trust Token Key Commitments", "Zxcvbn Data Dictionaries")]},
}
# What the 159.0.8154.59 and 160.0.8195.20 engines registered besides, up to builds 2565 and 2606:
# the three security refused on 2026-12-14 (NA-02, NA-05).
REFUSED = ("Actor Safety Lists", "Optimization Guide On DeviceModels Manifest", "WASM TTS Engine")
# What the 159.0.8154.59 engine did on 2026-12-05 before ContextualTasksSidePanel was off (a fresh profile).
REDIRECTED = {"href": "https://www.google.com/search?udm=50&sourceid=chrome&ccb=1", "title": "stand-in",
              "standin_requests": ["/search", "/pixel.png", "/favicon.ico"]}


class VerdictTests(unittest.TestCase):
    def test_a_component_security_has_not_ruled_on_fails(self):
        """Security R-2 at the 160 pin: OnDeviceModelBackgroundDownload left the off list with its
        code, so a model component that registers must stop the release."""
        model = {"name": "Optimization Guide On Device Model", "version": "0.0.0.0", "status": "New collection"}
        results = {**CLEAN, "components": {"href": "chrome://components/", "components": CLEAN["components"]["components"] + [model]}}
        failures = check.verdict(results)
        self.assertEqual(len(failures), 1, failures)
        self.assertIn("Optimization Guide On Device Model", failures[0])
        self.assertEqual(len(check.ALLOWED_COMPONENTS), 14)
        self.assertNotIn("Optimization Guide On Device Model", check.ALLOWED_COMPONENTS)
        self.assertIn("security has not ruled on", failures[0])

    def test_each_refused_component_fails_by_name(self):
        """Security NA-02 and NA-05 (2026-12-14): the models manifest, Actor Safety Lists and the
        WASM TTS Engine left the allowed list with engine patch tab/124. An engine without the
        patch (2565, 2606) fails on all three."""
        self.assertEqual(sorted(check.REFUSED_COMPONENTS), sorted(REFUSED))
        self.assertTrue(set(REFUSED).isdisjoint(check.ALLOWED_COMPONENTS))
        listed = CLEAN["components"]["components"]
        for name in REFUSED:
            again = {"name": name, "version": "0.0.0.0", "status": "New collection"}
            failures = check.verdict({**CLEAN, "components": {"href": "chrome://components/", "components": listed + [again]}})
            self.assertEqual(len(failures), 1, failures)
            self.assertIn(name, failures[0])
            self.assertIn("Darni refuses", failures[0])
            self.assertIn(check.REFUSED_COMPONENTS[name]["finding"], failures[0])
        shipped = listed + [{"name": name, "version": "0.0.0.0", "status": "New collection"} for name in REFUSED]
        self.assertEqual(len(check.verdict({**CLEAN, "components": {"href": "chrome://components/", "components": shipped}})), 3)

    def test_the_stand_ins_certificate_names_the_host_it_stands_in_for(self):
        script = SCRIPT.read_text()
        self.assertIn('def make_cert(scratch, host="www.google.com"):', script)
        self.assertIn('"-subj", f"/CN={host}", "-addext", f"subjectAltName=DNS:{host}"', script)

    def test_a_component_list_that_was_not_read_fails(self):
        for unread in (None, "unreadable", {"href": "chrome-error://chromewebdata/", "components": []},
                       {"href": "chrome://components/", "components": []}):
            self.assertTrue(any("chrome://components" in f for f in check.verdict({**CLEAN, "components": unread})), unread)

    def test_clean_results_pass(self):
        self.assertEqual(check.verdict(CLEAN), [])

    def test_each_ai_piece_fails(self):
        cases = {
            "extensions": [PDF, {"id": "admccjkmockfdflocgggjfgdacdodkdf", "name": "Gemini in Chrome", "location": "COMPONENT"}],
            "settings_ai": {"href": "chrome://settings/ai", "title": "Settings – AI in Chrome", "showAiPage": True},
            "skills": {"href": "chrome://skills/", "title": "Skills"},
            "standin_requests": [{"path": "/search", "header": "1.1"}],
        }
        for key, value in cases.items():
            failures = check.verdict({**CLEAN, key: value})
            self.assertEqual(len(failures), 1 if key != "settings_ai" else 2, (key, failures))

    def test_a_check_that_did_not_run_fails(self):
        self.assertTrue(check.verdict({**CLEAN, "standin_requests": []}))
        self.assertTrue(check.verdict({**CLEAN, "extensions": "unreadable: "}))
        self.assertTrue(check.verdict({**CLEAN, "settings_ai": {"href": "chrome://settings/", "showAiPage": "error: x"}}))
        self.assertTrue(check.verdict({}))

    def test_contextual_tasks_reaching_google_fails(self):
        failures = check.verdict({**CLEAN, "contextual_tasks": REDIRECTED})
        self.assertEqual(len(failures), 1, failures)
        self.assertIn("www.google.com/search?udm=50", failures[0])
        opened = {"href": "chrome://contextual-tasks/", "title": "Tasks", "standin_requests": []}
        self.assertEqual(len(check.verdict({**CLEAN, "contextual_tasks": opened})), 1)
        # A request to the stand-in during the step is enough, whatever the page ends on.
        quiet = {"href": "chrome-error://chromewebdata/", "standin_requests": ["/search"]}
        self.assertEqual(len(check.verdict({**CLEAN, "contextual_tasks": quiet})), 1)
        self.assertTrue(check.verdict({**CLEAN, "contextual_tasks": "error"}), "not read at all")
        self.assertFalse(hasattr(check, "notes"), "the shell's refusal no longer excuses the engine")

    def test_the_off_list_has_the_side_panel(self):
        _, disable = check.launch_features.shipped_feature_lists(SWIFT.read_text())
        self.assertIn("ContextualTasksSidePanel", disable)

    def test_only_the_pdf_viewer_is_allowed(self):
        self.assertEqual(set(check.ALLOWED_EXTENSIONS), {"mhjfbmdgcfjbbpaeojofohoefgiehjai"})


class ShellListTests(unittest.TestCase):
    def test_reads_the_shipped_lists(self):
        enable, disable = check.shell_feature_lists(SWIFT.read_text())
        for name in ("ApiGlicPrivate", "ApiContextualTasksPrivate", "ApiContextualTasksPrivateAba",
                     "SkillsEnabled", "GoogleSearchAiModeWorkspace", "ContextualTasksRearchitecture", "Glic"):
            self.assertIn(name, disable)
        self.assertNotIn("KeychainKeyProviderUserDataDirProtection", disable, "a shipped launch keeps it on")
        self.assertIn("PrepopulatedEnginesMigration", enable)
        self.assertTrue(set(enable).isdisjoint(disable))

    def test_the_launch_is_a_shipped_ones(self):
        # The bridge's own launch adds two to --enable-features; the gate launches as Darni does.
        # Through the one launcher (security 12-05), which passes the shipped lists.
        script = SCRIPT.read_text()
        self.assertIn("engine_probe.command(engine, profile, [", script)
        self.assertIn("engine_probe.qa_copy(args.engine_app, scratch, QA_NAME)", script)
        self.assertIn("shipped_feature_lists", check.engine_probe.__loader__.get_source("engine_probe"))
        enable, _ = check.launch_features.shipped_feature_lists(SWIFT.read_text())
        for name in ("WebContentsDiscard", "UseSCContentSharingPicker"):
            self.assertIn(name, enable)

    def test_a_missing_list_is_an_error(self):
        with self.assertRaises(ValueError):
            check.shell_feature_lists('static let enabledEngineFeatureNames = ["A"]')


class WiringTests(unittest.TestCase):
    def test_release_runs_it_on_the_release_engine_with_the_shell_lists(self):
        release = RELEASE.read_text()
        self.assertIn('check-no-ai-components.py" --engine-app "$OUT/Chromium.app"', release)
        self.assertLess(release.index("check_disabled_features_exist.py"), release.index("check-no-ai-components.py"))

    def test_scratch_is_under_rearc_qa_and_identity_is_rewritten(self):
        self.assertEqual(check.SCRATCH_ROOT, Path.home() / "Library/Caches/rearc-qa")
        self.assertFalse(check.QA_ID.startswith("com.rearc.browser"))
        self.assertEqual(check.QA_ID, "com.rearc.qa.noai", "the launcher's one identifier")


if __name__ == "__main__":
    unittest.main()
