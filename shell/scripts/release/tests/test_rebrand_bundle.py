"""rebrand-bundle.py on a fake Darni.app: the alerts helpers macOS shows as the notifying app
say Darni and carry the app's icon, the permission reasons name Darni, and the helpers the
engine build named "ReArc Helper" are named "Darni Helper". No app, no signing."""
import plistlib
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest

RELEASE = Path(__file__).resolve().parents[1]
SCRIPT = RELEASE / "rebrand-bundle.py"
HELPERS = "Contents/Frameworks/Chromium Framework.framework/Versions/Current/Helpers"
ALERTS = ("Chromium Helper (Alerts).app", "Chromium Helper (Aperitif Alerts).app")
OTHERS = ("Chromium Helper.app", "Chromium Helper (Renderer).app", "Chromium Helper (GPU).app",
          "Chromium Helper (Aperitif Renderer).app")

APP_STRINGS = (
    '"Chromium Shortcut" = "Chromium のショートカット";\n'
    'CFBundleGetInfoString = "Chromium 156.0.8078.100, Copyright 2026 The Chromium Authors.";\n'
    'NSCameraUsageDescription = "Chromium にアクセスを許可すると、ウェブサイトからアクセスをリクエストできるようになります。";\n'
    'NSHumanReadableCopyright = "Copyright 2026 The Chromium Authors. All rights reserved.";\n'
)
# Hindi spells the engine's name out (the 156.0.8078.100 engine's hi.lproj).
HINDI_STRINGS = (
    '"Chromium Shortcut" = "Chromium का शॉर्टकट";\n'
    'NSCameraUsageDescription = "क्रोमियम को ऐक्सेस मिलने के बाद, वेबसाइटें आपसे ऐक्सेस मांग सकेंगी.";\n'
)


class RebrandBundleTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        root = Path(self.tmp.name)
        self.app = root / "Darni.app"
        self.icns = root / "ReArc.icns"
        self.icns.write_bytes(b"rearc-icon")
        ja = self.app / "Contents/Resources/ja.lproj"
        ja.mkdir(parents=True)
        (ja / "InfoPlist.strings").write_text(APP_STRINGS, encoding="utf-8")
        hi = self.app / "Contents/Resources/hi.lproj"
        hi.mkdir()
        (hi / "InfoPlist.strings").write_text(HINDI_STRINGS, encoding="utf-8")
        for name in ALERTS:
            res = self.app / HELPERS / name / "Contents/Resources"
            (res / "base.lproj").mkdir(parents=True)
            (res / "base.lproj/InfoPlist.strings").write_bytes(
                plistlib.dumps({"CFBundleDisplayName": "Chromium"}, fmt=plistlib.FMT_BINARY))
            (res / "app.icns").write_bytes(b"chromium-icon")
            (self.app / HELPERS / name / "Contents/Info.plist").write_bytes(plistlib.dumps({
                "CFBundleIdentifier": "com.rearc.browser.framework.AlertNotificationService",
                "CFBundleIconFile": "app.icns", "CFBundleIconName": "AppIcon",
                "CFBundleName": name.removesuffix(".app").replace("Chromium", "ReArc"),
                "CFBundleDisplayName": name.removesuffix(".app"), "CFBundleExecutable": name.removesuffix(".app"),
            }))
        # The other helpers, as the engine build writes them (PRODUCT_SHORTNAME=ReArc).
        for name in OTHERS:
            contents = self.app / HELPERS / name / "Contents"
            contents.mkdir(parents=True)
            (contents / "Info.plist").write_bytes(plistlib.dumps({
                "CFBundleIdentifier": "com.rearc.browser.helper", "CFBundleExecutable": name.removesuffix(".app"),
                "CFBundleName": name.removesuffix(".app").replace("Chromium", "ReArc"),
                "CFBundleDisplayName": name.removesuffix(".app"),
            }, fmt=plistlib.FMT_BINARY))

    def tearDown(self):
        self.tmp.cleanup()

    def run_script(self, *args):
        return subprocess.run([sys.executable, "-I", str(SCRIPT), *args],
                              capture_output=True, text=True)

    def test_alert_helpers_say_darni_with_the_app_icon(self):
        result = self.run_script(str(self.app), str(self.icns))
        self.assertEqual(result.returncode, 0, result.stderr)
        printed = result.stdout.splitlines()
        for name in ALERTS:
            helper = self.app / HELPERS / name
            self.assertIn(str(helper), printed, "the caller re-signs every changed helper")
            strings = plistlib.loads((helper / "Contents/Resources/base.lproj/InfoPlist.strings").read_bytes())
            self.assertEqual(strings["CFBundleDisplayName"], "Darni")
            self.assertEqual((helper / "Contents/Resources/app.icns").read_bytes(), b"rearc-icon")
            info = plistlib.loads((helper / "Contents/Info.plist").read_bytes())
            self.assertNotIn("CFBundleIconName", info, "Assets.car's Chromium AppIcon would win")

    def test_permission_reasons_name_darni_and_the_rest_stays(self):
        self.assertEqual(self.run_script(str(self.app), str(self.icns)).returncode, 0)
        text = (self.app / "Contents/Resources/ja.lproj/InfoPlist.strings").read_text(encoding="utf-8")
        self.assertIn('NSCameraUsageDescription = "Darni にアクセスを許可すると', text)
        self.assertIn('"Chromium Shortcut" = "Chromium のショートカット";', text)
        self.assertIn("Copyright 2026 The Chromium Authors. All rights reserved.", text)
        self.assertIn('CFBundleGetInfoString = "Chromium 156', text)

    def test_a_translated_engine_name_becomes_darni_too(self):
        self.assertEqual(self.run_script(str(self.app), str(self.icns)).returncode, 0)
        text = (self.app / "Contents/Resources/hi.lproj/InfoPlist.strings").read_text(encoding="utf-8")
        self.assertIn('NSCameraUsageDescription = "Darni को ऐक्सेस मिलने के बाद', text)
        self.assertIn('"Chromium Shortcut" = "Chromium का शॉर्टकट";', text)

    def test_every_helper_is_named_darni_and_keeps_its_identity(self):
        result = self.run_script(str(self.app), str(self.icns))
        self.assertEqual(result.returncode, 0, result.stderr)
        printed = result.stdout.splitlines()
        for name in ALERTS + OTHERS:
            helper = self.app / HELPERS / name
            info = plistlib.loads((helper / "Contents/Info.plist").read_bytes())
            stem = name.removesuffix(".app")
            self.assertEqual(info["CFBundleName"], stem.replace("Chromium", "Darni"))
            self.assertEqual(info["CFBundleExecutable"], stem, "the executable keeps Chromium's name")
            self.assertEqual(info["CFBundleDisplayName"], stem)
            self.assertTrue(info["CFBundleIdentifier"].startswith("com.rearc.browser."), "the id stays")
            self.assertEqual(printed.count(str(helper)), 1, "the caller re-signs every changed helper, once")
        raw = (self.app / HELPERS / OTHERS[0] / "Contents/Info.plist").read_bytes()
        self.assertTrue(raw.startswith(b"bplist"), "the plist keeps its format")
        again = self.run_script(str(self.app), str(self.icns))
        self.assertEqual(again.stdout.splitlines(), [str(self.app / HELPERS / name) for name in sorted(ALERTS)],
                         "a second run renames nothing more")

    def test_every_locale_shows_darni_over_the_info_plist_name(self):
        en = self.app / "Contents/Resources/en.lproj"
        en.mkdir()
        (en / "InfoPlist.strings").write_bytes(plistlib.dumps({"NSCameraUsageDescription": "Once Chromium has access"},
                                                              fmt=plistlib.FMT_BINARY))
        utf16 = self.app / "Contents/Resources/de.lproj"
        utf16.mkdir()
        (utf16 / "InfoPlist.strings").write_bytes('"CFBundleDisplayName" = "ReArc";\nNSCameraUsageDescription = "x";'.encode("utf-16"))
        for _ in range(2):
            self.assertEqual(self.run_script(str(self.app), str(self.icns)).returncode, 0)
        for locale in ("ja", "hi", "en", "de"):
            path = self.app / f"Contents/Resources/{locale}.lproj/InfoPlist.strings"
            found = subprocess.run(["plutil", "-extract", "CFBundleDisplayName", "raw", str(path)],
                                   capture_output=True, text=True)
            self.assertEqual(found.stdout.strip(), "Darni", f"{locale}: {found.stderr}")
        ja = (self.app / "Contents/Resources/ja.lproj/InfoPlist.strings").read_text(encoding="utf-8")
        self.assertEqual(ja.count("CFBundleDisplayName"), 1, "a second run adds no second line")
        self.assertIn('"Chromium Shortcut" = "Chromium のショートカット";', ja)
        de = (utf16 / "InfoPlist.strings").read_bytes().decode("utf-16")
        self.assertEqual(de.count("CFBundleDisplayName"), 1, "the old ReArc line is replaced")
        self.assertTrue((self.app / "Contents/Resources/en.lproj/InfoPlist.strings").read_bytes().startswith(b"bplist"))

    def test_an_engine_without_the_aperitif_helpers_is_rebranded(self):
        """Chromium 160 builds four helpers, not eight: the Aperitif ones are gone."""
        for name in ("Chromium Helper (Aperitif Alerts).app", "Chromium Helper (Aperitif Renderer).app"):
            shutil.rmtree(self.app / HELPERS / name)
        result = self.run_script(str(self.app), str(self.icns))
        self.assertEqual(result.returncode, 0, result.stderr)
        helper = self.app / HELPERS / ALERTS[0]
        strings = plistlib.loads((helper / "Contents/Resources/base.lproj/InfoPlist.strings").read_bytes())
        self.assertEqual(strings["CFBundleDisplayName"], "Darni")
        self.assertEqual((helper / "Contents/Resources/app.icns").read_bytes(), b"rearc-icon")
        self.assertEqual(sorted(result.stdout.splitlines()),
                         sorted(str(self.app / HELPERS / name) for name in (ALERTS[0], "Chromium Helper.app",
                                                                           "Chromium Helper (Renderer).app", "Chromium Helper (GPU).app")))

    def test_any_other_alerts_helper_is_rebranded_too(self):
        """A twin of the alerts helper under a name this script has not seen never keeps Chromium's."""
        twin = self.app / HELPERS / "Chromium Helper (Later Alerts).app"
        shutil.copytree(self.app / HELPERS / ALERTS[0], twin)
        result = self.run_script(str(self.app), str(self.icns))
        self.assertEqual(result.returncode, 0, result.stderr)
        strings = plistlib.loads((twin / "Contents/Resources/base.lproj/InfoPlist.strings").read_bytes())
        self.assertEqual(strings["CFBundleDisplayName"], "Darni")
        self.assertIn(str(twin), result.stdout.splitlines())

    def test_no_app_locales_fails(self):
        shutil.rmtree(self.app / "Contents/Resources")
        result = self.run_script(str(self.app), str(self.icns))
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("InfoPlist.strings", result.stderr)

    def test_a_missing_helper_fails(self):
        shutil.rmtree(self.app / HELPERS / ALERTS[0])
        result = self.run_script(str(self.app), str(self.icns))
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("missing", result.stderr)


if __name__ == "__main__":
    unittest.main()
