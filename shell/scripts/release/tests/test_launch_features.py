"""launch_features.py: the one reader of the shell's engine feature lists, for every script that
launches or checks the engine with the lists a shipped Darni passes."""
import importlib.util
from pathlib import Path
import re
import unittest

HERE = Path(__file__).resolve().parent
SCRIPTS = HERE.parents[1]
SWIFT = SCRIPTS.parent / "Sources/ReArc/Engine/ChromiumLaunchArguments.swift"

spec = importlib.util.spec_from_file_location("launch_features", SCRIPTS / "launch_features.py")
launch_features = importlib.util.module_from_spec(spec)
spec.loader.exec_module(launch_features)


class ListTests(unittest.TestCase):
    def test_reads_the_shells_lists(self):
        enabled, disabled = launch_features.shell_feature_lists(SWIFT.read_text())
        self.assertIn("PrepopulatedEnginesMigration", enabled)
        self.assertIn("ApiGlicPrivate", disabled, "the engine's AI features are in the off list (NA-01)")
        self.assertTrue(set(enabled).isdisjoint(disabled))
        self.assertTrue(set(launch_features.ENGINE_OWN_ENABLED).isdisjoint(enabled), "the bridge's are not the shell's")

    def test_a_shipped_launch_adds_the_bridges_own(self):
        enabled, disabled = launch_features.shell_feature_lists(SWIFT.read_text())
        shipped_enabled, shipped_disabled = launch_features.shipped_feature_lists(SWIFT.read_text())
        self.assertEqual(shipped_enabled, enabled + ["WebContentsDiscard", "UseSCContentSharingPicker"])
        self.assertEqual(shipped_disabled, disabled)

    def test_the_switches_every_launch_carries(self):
        self.assertEqual(launch_features.shell_switches(SWIFT.read_text()), ["--disable-stack-profiler"])
        self.assertEqual(launch_features.shell_switches("enum ChromiumLaunchArguments {}"), [], "a shell from before the list")

    def test_a_missing_list_is_an_error(self):
        with self.assertRaises(ValueError):
            launch_features.shell_feature_lists('static let enabledEngineFeatureNames = ["A"]')

    def test_a_list_with_a_parameter_is_read_whole(self):
        source = 'static let disabledEngineFeatureNames = ["A", "B:x/1"]\nstatic let noAIEngineFeatureNames = []\n'
        self.assertEqual(launch_features.swift_list(source, "disabledEngineFeatureNames"), ["A", "B:x/1"])


class OneReaderTests(unittest.TestCase):
    """No script under shell/scripts reads the Swift lists with a regex of its own."""

    def test_no_script_has_its_own_reader(self):
        own = []
        for path in sorted(SCRIPTS.rglob("*.py")):
            if path.name == "launch_features.py" or "tests" in path.parts:
                continue
            if re.search(r"static let %s", path.read_text(errors="replace")):
                own.append(str(path.relative_to(SCRIPTS)))
        self.assertEqual(own, [], "read the lists through launch_features.py")

    def test_the_scripts_that_launch_the_engine_use_it(self):
        for name in ("check-closed-tab-process.py", "check-no-apps-folder.py", "check-aim-eligibility-egress.py",
                     "check-autofill-server-egress.py", "check-search-preconnect-egress.py",
                     "check-component-update-egress.py",
                     "release/check-no-ai-components.py"):
            self.assertIn("launch_features", (SCRIPTS / name).read_text(), name)


if __name__ == "__main__":
    unittest.main()
