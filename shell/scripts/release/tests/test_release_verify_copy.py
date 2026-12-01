"""release.sh and the verify copy (security/PRE-verify-bundle-identifier.md): which bundle each
step runs on, and what is left afterwards. release.sh runs for real in the throwaway checkout
of test_heavy_job_wiring.py: the build, signing and checks are stubs that note the bundle
identifier and path they were given; release/verify-bundle.sh is the real one, with a stub
lsregister and defaults. No build, no signing, no app, no defaults domain."""
from pathlib import Path
import plistlib
import sys
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parent))
import test_heavy_job_wiring as wiring  # noqa: E402

PRODUCT = "com.rearc.browser"
VERIFY = "com.rearc.browser.verify"
SCRIPTS = Path(__file__).resolve().parents[2]


class VerifyCopyReleaseTests(wiring.ReleaseHarness):
    def setUp(self):
        super().setUp()
        self.app = self.dist / "Darni.app"
        self.copy = self.dist / "verify" / "Darni.app"

    def ran(self, what):
        """[(identifier, path)] for each time `what` was given a bundle."""
        return [tuple(line.split(" ", 2)[1:]) for line in self.seen() if line.startswith(what + "-app ")]

    def info(self):
        return plistlib.loads((self.app / "Contents/Info.plist").read_bytes())

    def cleanups(self):
        return [line for line in self.seen() if line.startswith(("lsregister-call", "defaults-call"))]

    def test_the_checks_run_on_a_verify_copy_and_the_bundle_that_ships_keeps_its_identifier(self):
        result = self.release()
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        # Signed: the bundle that will ship, its verify copy, then the bundle as it ships.
        self.assertEqual(self.ran("sign"), [(PRODUCT, str(self.app)), (VERIFY, str(self.copy)), (PRODUCT, str(self.app))])
        # The exception "shipped": the launch probe of the signature that ships.
        self.assertEqual(self.ran("probe"), [(PRODUCT, str(self.app))])
        # Everything else that starts the app is the verify copy's.
        self.assertEqual(self.ran("launch-check"), [(VERIFY, str(self.copy))])
        self.assertEqual(self.ran("selftest"), [(VERIFY, str(self.copy))])
        self.assertIn("self-test on the verify copy, mock keychain", result.stdout)
        # Afterwards: unregistered by its path, its defaults domain removed, the copy deleted.
        self.assertEqual(self.cleanups(), [f"lsregister-call -u {self.copy}", f"defaults-call delete {VERIFY}"])
        self.assertFalse((self.dist / "verify").exists())
        # What ships: the product's identifier, no verification mode.
        self.assertEqual(self.info()["CFBundleIdentifier"], PRODUCT)
        self.assertNotIn("ReArcReleaseVerification", self.info())

    def test_a_failed_check_still_cleans_up_after_the_verify_copy(self):
        result = self.release(STUB_LAUNCH_FAILS="1")
        self.assertEqual(result.returncode, 1)
        self.assertEqual(self.ran("launch-check"), [(VERIFY, str(self.copy))])
        self.assertEqual(self.ran("selftest"), [])
        self.assertEqual(self.cleanups(), [f"lsregister-call -u {self.copy}", f"defaults-call delete {VERIFY}"])
        self.assertFalse((self.dist / "verify").exists())
        self.assertFalse(self.lock.exists())

    def test_a_signature_that_does_not_start_stops_the_release_before_any_copy(self):
        result = self.release(STUB_PROBE_FAILS="1")
        self.assertEqual(result.returncode, 1)
        self.assertIn("the bundle signed as it ships (com.rearc.browser, with its profile) does not start", result.stderr)
        self.assertEqual(self.ran("launch-check") + self.ran("selftest"), [])
        self.assertEqual(self.cleanups(), [])

    def test_the_probe_of_the_shipped_signature_asks_only_that_it_starts(self):
        # Its shutdown is the launch check's to judge (with its retry), on the verify copy.
        result = self.release(STUB_PROBE_EXIT="1")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn("reached ready and then ended with status 1", result.stderr)
        self.assertEqual(self.ran("selftest"), [(VERIFY, str(self.copy))])
        # A --qa bundle's own probe is its only launch, so its shutdown counts.
        self.calls.write_text("")
        result = self.release("--qa", "--no-verify", STUB_PROBE_EXIT="1")
        self.assertEqual(result.returncode, 1)
        self.assertIn("the --qa bundle does not start (status 1", result.stderr)

    def test_no_verify_makes_no_copy_and_starts_nothing(self):
        result = self.release("--no-verify")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual(self.ran("sign"), [(PRODUCT, str(self.app))])
        self.assertEqual(self.ran("probe") + self.ran("launch-check") + self.ran("selftest"), [])
        self.assertEqual(self.cleanups(), [])
        self.assertEqual(self.info()["CFBundleIdentifier"], PRODUCT)

    def test_a_qa_bundle_is_a_verify_copy_itself(self):
        result = self.release("--qa")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual(self.ran("sign"), [(VERIFY, str(self.app))], "signed once, under the verify identifier")
        self.assertEqual(self.ran("probe"), [], "no bundle with the product's identifier exists to probe")
        self.assertEqual(self.ran("launch-check"), [(VERIFY, str(self.app))])
        self.assertEqual(self.ran("selftest"), [(VERIFY, str(self.app))])
        self.assertEqual(self.info()["CFBundleIdentifier"], VERIFY)
        self.assertIs(self.info()["ReArcReleaseVerification"], True)
        self.assertIn(f"verify-check {self.app}", self.seen(), "its entitlements and profile are checked")
        self.assertEqual(self.cleanups(), [f"lsregister-call -u {self.app}", f"defaults-call delete {VERIFY}"])
        self.assertTrue(self.app.exists(), "a --qa bundle stays")
        self.assertFalse((self.dist / "verify").exists())
        self.assertIn("verify-bundle.sh cleanup", result.stderr, "the reader is told what to run after each run of it")
        self.assertIn("rename-gate", " ".join(self.seen()))

    def test_a_qa_bundle_without_verification_is_probed_unless_told_not_to(self):
        result = self.release("--qa", "--no-verify")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual(self.ran("probe"), [(VERIFY, str(self.app))])
        self.assertEqual(self.ran("launch-check") + self.ran("selftest"), [])
        self.assertEqual(self.cleanups(), [f"lsregister-call -u {self.app}", f"defaults-call delete {VERIFY}"])

    def test_no_probe_starts_nothing_at_all(self):
        result = self.release("--qa", "--no-verify", "--no-probe")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual(self.ran("probe") + self.ran("launch-check") + self.ran("selftest"), [])
        self.assertIn("the --qa bundle was NOT started", result.stderr)
        self.assertEqual(self.info()["CFBundleIdentifier"], VERIFY)
        self.assertEqual(self.ran("sign"), [(VERIFY, str(self.app))])

    def test_no_probe_is_only_for_a_qa_bundle_that_is_not_verified(self):
        result = self.release("--qa", "--no-probe")
        self.assertEqual(result.returncode, 1)
        self.assertIn("--no-probe is for --qa --no-verify", result.stderr)
        self.assertEqual(self.seen_by("bundle"), [], "refused before anything is built")

    def test_no_probe_is_refused_for_a_bundle_to_ship(self):
        # security/MERGE-verify-bundle-id.md: --no-probe is for builds only, never a release run.
        ship = "a bundle to ship is always started before it is distributed"
        could = "--no-probe is refused for a bundle that could ship"
        appcast = str(self.root / "appcast")
        cases = {
            (): could,                                      # a plain release build
            ("--no-verify",): could,
            ("--dmg",): ship,
            ("--no-verify", "--dmg"): ship,
            ("--notarize",): ship,
            ("--appcast", appcast): ship,
            ("--dmg", "--notarize", "--appcast", appcast): ship,
            # Even a --qa bundle, should the rule that keeps --qa from --dmg ever go.
            ("--qa", "--no-verify", "--dmg"): ship,
            ("--qa", "--no-verify", "--notarize"): ship,
            ("--qa", "--no-verify", "--appcast", appcast): ship,
        }
        for arguments, message in cases.items():
            with self.subTest(arguments):
                self.calls.write_text("")
                result = self.release(*arguments, "--no-probe")
                self.assertEqual(result.returncode, 1, result.stdout)
                self.assertIn(message, result.stderr)
                self.assertEqual(self.seen(), [], "refused before anything is built, signed or started")
                self.assertFalse((self.dist / "Darni.app").exists())
        # Its place in the options does not matter.
        result = self.release("--no-probe", "--dmg", "--qa", "--no-verify")
        self.assertEqual(result.returncode, 1)
        self.assertIn(ship, result.stderr)

    def test_an_exception_keeps_the_products_identifier_in_a_qa_bundle(self):
        result = self.release("--qa", "--real-id-for", "onscreen-check")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual(self.ran("sign"), [(PRODUCT, str(self.app))])
        self.assertEqual(self.ran("launch-check"), [(PRODUCT, str(self.app))])
        self.assertEqual(self.ran("selftest"), [(PRODUCT, str(self.app))])
        self.assertEqual(self.info()["CFBundleIdentifier"], PRODUCT)
        self.assertIn("--real-id-for onscreen-check: this --qa bundle keeps com.rearc.browser", result.stderr)
        self.assertIn("self-test, real Keychain: --real-id-for onscreen-check", result.stdout)
        self.assertEqual(self.cleanups(), [], "nothing of the product's is unregistered or removed")
        self.assertNotIn(f"verify-check {self.app}", self.seen())

    def test_only_a_name_on_the_list_keeps_the_products_identifier(self):
        result = self.release("--qa", "--real-id-for", "selftest")
        self.assertEqual(result.returncode, 1)
        self.assertIn("not on the exceptions list", result.stderr)
        self.assertIn("onscreen-check", result.stderr, "the list is named")
        result = self.release("--real-id-for", "onscreen-check")
        self.assertEqual(result.returncode, 1)
        self.assertIn("--real-id-for is for a --qa bundle", result.stderr)
        self.assertEqual(self.seen_by("bundle"), [])

    def test_the_dmg_steps_name_the_right_bundle(self):
        # The DMG gates cannot run in this harness; their bundle is read from the script.
        text = (SCRIPTS / "release.sh").read_text()
        self.assertIn('check-safe-browsing-lists.sh" "$VERIFY_APP"', text, "the list check runs on the verify copy")
        self.assertIn('check-upgrade.sh" "$APP" "$PREVIOUS_APP"', text, "the upgrade check keeps the product's identifier")
        self.assertIn('check-upgrade-data.py" "$PREVIOUS_APP" "$APP"', text)
        self.assertIn('check-upgrade.sh" --keychain-groups "$APP" "$PREVIOUS_APP"', text)
        self.assertIn('make-dmg.sh" "$APP"', text)
        self.assertNotIn('"$VERIFY_APP"', text.split("# 5c.")[1], "nothing after the upgrade checks touches the verify copy")
        # The copy for the list check exists when a DMG is made without the other checks.
        self.assertIn("[[ $VERIFY == 1 || ( $DMG == 1 && $ALLOW_NO_SAFE_BROWSING == 0 ) ]]", text)


if __name__ == "__main__":
    unittest.main()
