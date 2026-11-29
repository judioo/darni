"""check-rename-update.sh --as-shipped: a shipped copy opens the account's own data, Keychain and
passkeys, so `launch` must refuse any account that already has Darni data.

Only the guard is run here, with a home, `open` and `curl` of the test's own: nothing is launched,
signed or fetched. `prepare` (signing, DMGs, the feed) and the update itself need the screen."""
import os
import plistlib
import subprocess
import tempfile
import unittest
from pathlib import Path

SCRIPT = Path(__file__).resolve().parents[1] / "check-rename-update.sh"


class AsShippedLaunchGuardTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        root = Path(self.temp.name).resolve()
        self.work = root / "work"
        self.home = root / "home"
        self.bin = root / "bin"
        for folder in (self.work / "Applications", self.home, self.bin):
            folder.mkdir(parents=True)
        self.opened = root / "opened.txt"
        (self.bin / "open").write_text(f'#!/bin/sh\necho "$@" >> "{self.opened}"\n')
        (self.bin / "curl").write_text("#!/bin/sh\nexit 0\n")
        for tool in ("open", "curl"):
            (self.bin / tool).chmod(0o755)
        self.settings(as_shipped=1)
        self.app(release=True)

    def settings(self, as_shipped):
        (self.work / "settings").write_text(
            f"PORT=8123\nINSTALLED_AS=Darni.app\nFROM_BUILD=1517\nTO_BUILD=1600\nNEXT_BUILD=1610\nEXPECT_BUILD=1600\nAS_SHIPPED={as_shipped}\n")

    def app(self, release, verification=False, data_dir=None):
        info = {"CFBundleIdentifier": "com.rearc.browser", "CFBundleVersion": "1517", "CFBundleName": "Darni"}
        if release:
            info["ReArcRelease"] = True
        if verification:
            info["ReArcReleaseVerification"] = True
        if data_dir:
            info["LSEnvironment"] = {"REARC_DATA_DIR": data_dir}
        contents = self.work / "Applications/Darni.app/Contents"
        contents.mkdir(parents=True, exist_ok=True)
        (contents / "Info.plist").write_bytes(plistlib.dumps(info))

    def launch(self, home=None):
        env = dict(os.environ, HOME=str(home or self.home), PATH=f"{self.bin}:/usr/bin:/bin")
        return subprocess.run(["/bin/bash", str(SCRIPT), "launch", str(self.work)], capture_output=True, text=True, env=env)

    def test_a_fresh_account_is_launched_and_remembered(self):
        result = self.launch()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual((self.work / "as-shipped-home").read_text(), str(self.home))
        self.assertIn("Darni.app", self.opened.read_text())
        # No throwaway data folder is made for a shipped copy.
        self.assertFalse((self.work / "data").exists())

    def test_an_account_with_darni_data_is_refused(self):
        (self.home / "Library/Application Support/ReArc").mkdir(parents=True)
        result = self.launch()
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("this account has Darni data", result.stderr)
        self.assertFalse(self.opened.exists(), "the copy was opened on a person's data")
        self.assertFalse((self.work / "as-shipped-home").exists())

    def test_the_same_account_launches_again_after_the_copy_made_its_data(self):
        self.assertEqual(self.launch().returncode, 0)
        (self.home / "Library/Application Support/ReArc/Chromium").mkdir(parents=True)  # made by the copy
        result = self.launch()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(len(self.opened.read_text().splitlines()), 2)

    def test_another_account_is_refused(self):
        self.assertEqual(self.launch().returncode, 0)
        other = Path(self.temp.name).resolve() / "other-home"
        other.mkdir()
        result = self.launch(home=other)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("belongs to the account", result.stderr)
        self.assertEqual(len(self.opened.read_text().splitlines()), 1)

    def test_a_copy_not_stamped_as_shipped_is_refused(self):
        for verification, data_dir in ((True, None), (False, str(self.work / "data")), (True, str(self.work / "data"))):
            self.app(release=True, verification=verification, data_dir=data_dir)
            result = self.launch()
            self.assertNotEqual(result.returncode, 0, (verification, data_dir))
            self.assertIn("not stamped as shipped", result.stderr)
        self.assertFalse(self.opened.exists())

    def test_the_throwaway_mode_still_needs_its_data_folder(self):
        self.settings(as_shipped=0)
        result = self.launch()
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("no throwaway data directory", result.stderr)
        self.app(release=True, verification=True, data_dir=str(self.work / "data"))
        result = self.launch()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertTrue((self.work / "data/sidebar.json").exists())
        self.assertFalse((self.work / "as-shipped-home").exists())

    def test_settings_made_before_the_option_are_the_throwaway_mode(self):
        (self.work / "settings").write_text("PORT=8123\nINSTALLED_AS=Darni.app\nFROM_BUILD=1\nTO_BUILD=2\nNEXT_BUILD=3\nEXPECT_BUILD=2\n")
        result = self.launch()
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("no throwaway data directory", result.stderr)


if __name__ == "__main__":
    unittest.main()
