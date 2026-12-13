#!/usr/bin/env python3
"""list_country_features.py reads the Mac's branch of a file and both forms of definition.

Run: python3 -B engine/scripts/test-list-country-features.py"""
import importlib.util
import subprocess
import tempfile
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parent
spec = importlib.util.spec_from_file_location("list_country_features", HERE / "list_country_features.py")
country = importlib.util.module_from_spec(spec)
spec.loader.exec_module(country)

FEATURES = '''#define UNSUPPORTED "at", "de"
#if BUILDFLAG(IS_ANDROID)
#define DEFINE_MOBILE(feature_name)                                  \\
  BASE_FEATURE_WITH_COUNTRY_RESTRICTIONS(feature_name,                \\
                                         base::FEATURE_DISABLED_FOR_COUNTRIES, \\
                                         UNSUPPORTED)
#else
#define DEFINE_MOBILE(feature_name) \\
  BASE_FEATURE(feature_name, base::FEATURE_ENABLED_BY_DEFAULT)
#endif
#define DEFINE_ALWAYS(feature_name) \\
  BASE_FEATURE_WITH_COUNTRY_RESTRICTIONS(feature_name, base::FEATURE_ENABLED_FOR_COUNTRIES, "us")
DEFINE_MOBILE(kOnlyByCountryOnAndroid);
DEFINE_ALWAYS(kThroughAWrapper);
#if BUILDFLAG(IS_IOS)
BASE_FEATURE_WITH_COUNTRY_RESTRICTIONS(kWallet,
                                       base::FEATURE_ENABLED_FOR_COUNTRIES,
                                       "us");
#else
BASE_FEATURE_WITH_COUNTRY_RESTRICTIONS(kWallet,
                                       base::FEATURE_DISABLED_FOR_COUNTRIES,
                                       UNSUPPORTED);
#endif
BASE_FEATURE_WITH_COUNTRY_RESTRICTIONS(
    kAmbient,
    base::FEATURE_ENABLED_FOR_COUNTRIES,
    "us");
#if BUILDFLAG(ENABLE_SOMETHING_ELSE)
BASE_FEATURE_WITH_COUNTRY_RESTRICTIONS(kUndecided, base::FEATURE_DISABLED_FOR_COUNTRIES, "fr");
#endif
BASE_FEATURE(kPlain, base::FEATURE_ENABLED_BY_DEFAULT);
'''


class ConditionTests(unittest.TestCase):
    def test_the_macs_flags(self):
        self.assertIs(country.condition(" BUILDFLAG(IS_MAC)"), True)
        self.assertIs(country.condition(" BUILDFLAG(IS_IOS) || BUILDFLAG(IS_ANDROID)"), False)
        self.assertIs(country.condition(" !BUILDFLAG(IS_ANDROID) && BUILDFLAG(IS_APPLE)  // desktop"), True)
        self.assertIs(country.condition(" BUILDFLAG(IS_WIN) || (BUILDFLAG(IS_MAC) && !BUILDFLAG(IS_IOS))"), True)

    def test_what_it_cannot_decide_is_none(self):
        self.assertIsNone(country.condition(" BUILDFLAG(ENABLE_GLIC)"))
        self.assertIsNone(country.condition(" defined(ARCH_CPU_ARM64)"))
        self.assertIsNone(country.condition(" __has_feature(objc_arc)"))

    def test_the_mac_branch_of_a_file(self):
        text = "a\n#if BUILDFLAG(IS_IOS)\nb\n#elif BUILDFLAG(IS_MAC)\nc\n#else\nd\n#endif\ne\n#if BUILDFLAG(X)\nf\n#else\ng\n#endif"
        self.assertEqual([(line, ok) for _, line, ok in country.mac_lines(text)],
                         [("a", True), ("c", True), ("e", True), ("f", False), ("g", False)])


class ShellListTests(unittest.TestCase):
    def test_the_lists_are_a_shipped_launchs(self):
        """Read through launch_features.py: what a release turns off, not what only a development build does."""
        enabled, disabled = country.launch_features.shipped_feature_lists(country.launch_features.load())
        self.assertIn("AutofillAiWalletPrivatePasses", disabled)
        unshipped = country.launch_features.swift_list(country.launch_features.load(), "unshippedDisabledEngineFeatureNames")
        self.assertTrue(unshipped)
        self.assertFalse(set(unshipped) & set(disabled), "a name off only in unshipped builds counts as off in a release")


class DefinitionTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.src = Path(self.temp.name)
        (self.src / "components/x").mkdir(parents=True)
        (self.src / "ios/chrome").mkdir(parents=True)
        (self.src / "components/x/features.cc").write_text(FEATURES)
        (self.src / "ios/chrome/features.mm").write_text('BASE_FEATURE_WITH_COUNTRY_RESTRICTIONS(kIosOnly, base::FEATURE_DISABLED_FOR_COUNTRIES, "us");\n')
        for command in (["init", "-q"], ["add", "."], ["-c", "user.name=t", "-c", "user.email=t@localhost", "commit", "-q", "-m", "t"]):
            subprocess.run(["git", "-C", str(self.src), *command], check=True)

    def tearDown(self):
        self.temp.cleanup()

    def test_the_mac_build_definitions(self):
        found = {name: (kind, countries, certain) for name, kind, countries, _, _, certain in country.definitions(self.src)}
        self.assertEqual(sorted(found), ["Ambient", "ThroughAWrapper", "Undecided", "Wallet"],
                         "not the plain feature, not the iOS file, not the wrapper that is plain on the Mac")
        self.assertEqual(found["Wallet"], ("FEATURE_DISABLED_FOR_COUNTRIES", "UNSUPPORTED", True), "the Mac's branch, not iOS's")
        self.assertEqual(found["Ambient"][0], "FEATURE_ENABLED_FOR_COUNTRIES")
        self.assertEqual(found["ThroughAWrapper"][:2], ("FEATURE_ENABLED_FOR_COUNTRIES", '"us" (through DEFINE_ALWAYS)'))
        self.assertFalse(found["Undecided"][2], "a definition under a condition the script cannot decide is listed and marked")

    def test_the_run_names_what_is_on_and_fails_on_a_new_one(self):
        script = str(HERE / "list_country_features.py")
        run = subprocess.run(["python3", "-B", script, "--src", str(self.src)], capture_output=True, text=True)
        self.assertEqual(run.returncode, 0, run.stderr)
        rows = {line.split("\t")[0]: line.split("\t") for line in run.stdout.splitlines() if not line.startswith("#")}
        self.assertEqual(rows["Wallet"][3], "ON")
        self.assertEqual(rows["Ambient"][3], "off")
        self.assertTrue(rows["Undecided"][3].startswith("ON ("))
        self.assertIn("on with no country and not off in Darni: Undecided, Wallet", run.stdout)
        reviewed = self.src / "reviewed.tsv"
        reviewed.write_text("# header\nWallet\tdisabled for\n")
        run = subprocess.run(["python3", "-B", script, "--src", str(self.src), "--fail-on-new", str(reviewed)], capture_output=True, text=True)
        self.assertEqual(run.returncode, 1)
        self.assertIn("Undecided", run.stderr)
        self.assertNotIn("Wallet", run.stderr)

    def test_a_name_in_the_binary(self):
        binary = self.src / "framework"
        binary.write_bytes(b"\0Wallet\0AmbientOther\0")
        run = subprocess.run(["python3", "-B", str(HERE / "list_country_features.py"), "--src", str(self.src), "--framework", str(binary)],
                             capture_output=True, text=True)
        rows = {line.split("\t")[0]: line.split("\t") for line in run.stdout.splitlines() if not line.startswith("#")}
        self.assertEqual((rows["Wallet"][5], rows["Ambient"][5]), ("yes", "no"))


if __name__ == "__main__":
    unittest.main()
