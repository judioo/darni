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


class DefinitionFormsTests(unittest.TestCase):
    """Chromium 160 defines features with more than `BASE_FEATURE(`: a reader that knows only
    that form reported AutofillAmbientAutofill (on Darni's off list) as gone from the tree."""

    def test_plain_and_named_forms(self):
        self.assertEqual(names.parse_definition("BASE_FEATURE(kGlic, base::FEATURE_DISABLED_BY_DEFAULT);"), ("Glic", "off"))
        self.assertEqual(names.parse_definition('BASE_FEATURE(kEnableComposeSavedStateNudge, "ComposeNudge", base::FEATURE_ENABLED_BY_DEFAULT); BASE_FEATURE(kOther, base::FEATURE_DISABLED_BY_DEFAULT);'),
                         ("ComposeNudge", "on"))
        self.assertEqual(names.parse_definition("BASE_FEATURE(kByPlatform, #if BUILDFLAG(IS_MAC) base::FEATURE_ENABLED_BY_DEFAULT #else base::FEATURE_DISABLED_BY_DEFAULT #endif );")[1],
                         "by platform")

    def test_the_country_form_is_a_definition(self):
        name, default = names.parse_definition(
            'BASE_FEATURE_WITH_COUNTRY_RESTRICTIONS(kAutofillAmbientAutofill, base::FEATURE_ENABLED_FOR_COUNTRIES, "us");')
        self.assertEqual(name, "AutofillAmbientAutofill")
        self.assertEqual(default, "by country (off with no country known)")
        self.assertEqual(names.parse_definition(
            "BASE_FEATURE_WITH_COUNTRY_RESTRICTIONS(kAutofillAiWalletPrivatePasses, base::FEATURE_DISABLED_FOR_COUNTRIES, WALLET_UNSUPPORTED_COUNTRIES);"),
            ("AutofillAiWalletPrivatePasses", "by country (on with no country known)"))

    def test_a_files_own_defining_macro_is_a_definition(self):
        self.assertEqual(names.parse_definition("DEFINE_SYNC_AUTOFILL_AI_FEATURE(kSyncAccountSettings);"),
                         ("SyncAccountSettings", "by platform"))

    def test_declarations_and_parameters_are_not_definitions(self):
        self.assertIsNone(names.parse_definition("BASE_DECLARE_FEATURE(kGlic);"))
        self.assertIsNone(names.parse_definition("BASE_FEATURE_PARAM(int, kGlicMaxTabs, &kGlic, \"max\", 3);"))
        self.assertIsNone(names.parse_definition("DECLARE_SYNC_AUTOFILL_AI_FEATURE(kSyncAccountSettings);"))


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

    def test_ai_private_api_guard_picks_the_gates_of_ai_component_extensions(self):
        # Security NA-01 addendum (12-05): these features load "Gemini in Chrome" and
        # "Contextual Tasks" by themselves; the guard must pick them and any like them.
        tree = {"ApiGlicPrivate", "ApiContextualTasksPrivate", "ApiContextualTasksPrivateAba",
                "ApiGeminiFooPrivate", "ApiActorPrivate", "ApiOdfsConfigPrivate", "ApiProxyOverrideRulesPrivate",
                "ApiEnterpriseReportingPrivateOnDataMaskingRulesTriggered", "Glic", "GlicActor", "ContextualTasks"}
        self.assertEqual(disabled.ai_private_apis(tree),
                         ["ApiActorPrivate", "ApiContextualTasksPrivate", "ApiContextualTasksPrivateAba",
                          "ApiGeminiFooPrivate", "ApiGlicPrivate"])

    def test_the_known_ai_private_api_gates_are_in_the_ai_list(self):
        no_ai = {name for name, lists in disabled.off_names(self.text).items() if "noAIEngineFeatureNames" in lists}
        for name in ("ApiGlicPrivate", "ApiContextualTasksPrivate", "ApiContextualTasksPrivateAba"):
            self.assertIn(name, no_ai)
        for name in ("SkillsEnabled", "GoogleSearchAiModeWorkspace", "ContextualTasksRearchitecture"):
            self.assertIn(name, no_ai)

    def test_wide_ai_guard_fails_new_and_stale_names(self):
        tree = {"GlicNewThing": ("chrome/common/chrome_features.cc", 1, "on"),
                "GlicOld": ("chrome/common/chrome_features.cc", 2, "on"),
                "SkillsEnabled": ("components/skills/features.cc", 3, "on"),
                "AiModeX": ("chrome/browser/x.cc", 4, "off"),
                "Unrelated": ("chrome/browser/y.cc", 5, "on")}
        no_ai = {"SkillsEnabled", "AiModeX"}
        # A name with an AI word that is not off, kept or baselined is new.
        new, stale = disabled.wide_check(tree, no_ai, {"GlicOld": "Glic"})
        self.assertEqual(new, ["GlicNewThing"])
        self.assertEqual(stale, [])
        # A baseline entry the tree lost, or that is now off, is stale: the baseline only shrinks.
        new, stale = disabled.wide_check(tree, no_ai, {"GlicOld": "Glic", "GlicNewThing": "Glic", "Gone": "Glic", "AiModeX": "AimEnabled"})
        self.assertEqual(new, [])
        self.assertEqual(stale, ["AiModeX", "Gone"])

    def test_the_committed_baseline_names_a_parent_for_every_entry(self):
        baseline = disabled.read_baseline()
        self.assertGreater(len(baseline), 400)
        self.assertEqual([name for name, parent in baseline.items() if not parent or "UNASSIGNED" in parent], [])
        no_ai = {name for name, lists in disabled.off_names(self.text).items() if "noAIEngineFeatureNames" in lists}
        self.assertEqual(sorted(set(baseline) & no_ai), [], "a name both off and baselined")
        self.assertEqual(disabled.KEPT, {}, "security has named no kept AI feature")

    def test_release_runs_both_checks_with_a_floor(self):
        release = RELEASE.read_text()
        self.assertIn("check_disabled_features_exist.py", release)
        floor = re.search(r"check_feature_names\.py[^\n]*--min-names (\d+)", release)
        self.assertIsNotNone(floor, "release.sh runs check_feature_names.py with --min-names")
        # The floor is what the reader finds now, so a reader that loses names fails release.
        found = len(set(names.shell_names(SWIFT.read_text())) | set(names.runner_names((HERE / "run_c_abi.py").read_text())))
        self.assertLessEqual(int(floor.group(1)), found + len(self.bridge_names_or_zero()))
        self.assertGreaterEqual(int(floor.group(1)), 60)

    def test_release_lists_the_features_with_a_default_by_country(self):
        """Security's condition at the 160 pin: each release prints them, and a new one that is
        on with no country stops it."""
        release = RELEASE.read_text()
        self.assertRegex(release, r"list_country_features\.py[^\n]*--src[^\n]*\\\n[^\n]*--framework[^\n]*\\\n[^\n]*--fail-on-new")
        reviewed = HERE.parents[1] / "docs/engine/NA-01/country-features.tsv"
        self.assertTrue(reviewed.is_file(), "the reviewed list release.sh names")
        rows = [line.split("\t") for line in reviewed.read_text().splitlines() if line and not line.startswith("#")]
        self.assertGreaterEqual(len(rows), 7)
        off = set(disabled.off_names(self.text))
        running = [row[0] for row in rows if row[3].startswith("ON") and row[0] not in off]
        self.assertEqual(running, [], "a feature that is on with no country known and not on Darni's off lists")
        self.assertIn("AutofillAiWalletPrivatePasses", off)

    @staticmethod
    def bridge_names_or_zero():
        bridge = names.SRC / "chrome/browser/rearc_bridge/rearc_engine_abi.mm"
        return names.bridge_names(bridge.read_text(errors="replace")) if bridge.is_file() else {}


if __name__ == "__main__":
    unittest.main()
