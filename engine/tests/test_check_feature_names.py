"""The feature-name readers see every name the shell passes (security NA-01 should-fix, 12-01).

check_feature_names.py once stopped matching the shell's lists when they gained a `: [String]`
annotation, and read 11 names instead of 14 without a word. These tests tie its reader, and
check_disabled_features_exist.py's, to the Swift source: each name in an off or on list must be
read, and the count release.sh asks for (--min-names) must hold.

Run: cd engine/tests && python3 -m unittest test_check_feature_names
"""
import importlib.util
import re
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parent
SWIFT = HERE.parents[1] / "shell/Sources/ReArc/Engine/ChromiumLaunchArguments.swift"
RELEASE = HERE.parents[1] / "shell/scripts/release.sh"


def load(name, path):
    spec = importlib.util.spec_from_file_location(name, path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


names = load("check_feature_names", HERE / "check_feature_names.py")
disabled = load("check_disabled_features_exist", HERE.parent / "scripts/check_disabled_features_exist.py")


def every_listed_name(text):
    """Each quoted name in any `static let …FeatureNames` array, read loosely (whatever sits
    between the name and the bracket), so a stricter reader that misses one shows up."""
    found = set()
    for match in re.finditer(r"static let \w*[Ff]eatureNames[^=\n]*=\s*\[(.*?)\]", text, re.S):
        found.update(re.findall(r'"([A-Z][A-Za-z0-9]+)"', match.group(1)))
    return found


class ReadersSeeEveryNameTests(unittest.TestCase):
    def setUp(self):
        self.text = SWIFT.read_text()

    def test_check_feature_names_reads_every_listed_name(self):
        read = set(names.shell_names(self.text))
        listed = every_listed_name(self.text)
        self.assertGreaterEqual(len(listed), 55, "the shell's lists: 52 off, 4 on")
        self.assertEqual(listed - read, set(), "names in the shell's lists that check_feature_names.py does not read")

    def test_check_disabled_features_exist_reads_every_off_name(self):
        off = set(disabled.off_names(self.text))
        self.assertIn("AIPromptAPI", off)
        self.assertIn("ClientSideDetectionImageEmbeddingMatch", off)
        self.assertIn("KeychainKeyProviderUserDataDirProtection", off)
        self.assertIn("TopChromeWebUISharedRenderer", off)  # security DM-01
        self.assertIn("OmniboxEverywhere", off)  # security NA-04
        self.assertIn("Dictation", off)  # security NA-04
        self.assertNotIn("OptimizationHints", off)
        self.assertGreaterEqual(len(off), 52)
        self.assertTrue(off <= set(names.shell_names(self.text)), "the two readers disagree")

    def test_both_readers_take_annotated_and_plain_lists(self):
        text = '''
            static let disabledEngineFeatureNames: [String] = ["Alpha", "Beta"]
                + noAIEngineFeatureNames
            static let unshippedDisabledEngineFeatureNames = ["Gamma"]
            static let noAIEngineFeatureNames: [String] = [
                "Delta",
            ]
        '''
        self.assertEqual(set(names.shell_names(text)), {"Alpha", "Beta", "Gamma", "Delta"})
        self.assertEqual(set(disabled.off_names(text)), {"Alpha", "Beta", "Gamma", "Delta"})

    def test_a_missing_off_list_fails(self):
        with self.assertRaises(AssertionError):
            disabled.off_names('static let disabledEngineFeatureNames = ["Alpha"]')

    def test_release_runs_both_checks_with_a_floor(self):
        release = RELEASE.read_text()
        self.assertIn("check_disabled_features_exist.py", release)
        floor = re.search(r"check_feature_names\.py[^\n]*--min-names (\d+)", release)
        self.assertIsNotNone(floor, "release.sh runs check_feature_names.py with --min-names")
        # The floor is what the reader finds now, so a reader that loses names fails release.
        found = len(set(names.shell_names(SWIFT.read_text())) | set(names.runner_names((HERE / "run_c_abi.py").read_text())))
        self.assertLessEqual(int(floor.group(1)), found + len(self.bridge_names_or_zero()))
        self.assertGreaterEqual(int(floor.group(1)), 60)

    @staticmethod
    def bridge_names_or_zero():
        bridge = names.SRC / "chrome/browser/rearc_bridge/rearc_engine_abi.mm"
        return names.bridge_names(bridge.read_text(errors="replace")) if bridge.is_file() else {}


if __name__ == "__main__":
    unittest.main()
