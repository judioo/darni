"""check-no-test-guard.py on fake bundles: the test-only pasteboard guard is never in the bundle
(security MERGE-c2519635d..fb43ed80b Should 2), and release.sh runs the gate on every build."""
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

HERE = Path(__file__).resolve().parent
SCRIPT = HERE.parent / "check-no-test-guard.py"
RELEASE = HERE.parents[1] / "release.sh"
MACHO = b"\xcf\xfa\xed\xfe" + b"\x00" * 60


class NoTestGuardTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory(prefix="darni-no-test-guard-")
        self.addCleanup(self.tmp.cleanup)
        self.app = Path(self.tmp.name) / "Darni.app"

    def binary(self, relative, payload=b""):
        path = self.app / relative
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_bytes(MACHO + payload + b"\x00" * 32)
        return path

    def run_gate(self):
        return subprocess.run([sys.executable, "-I", "-B", str(SCRIPT), str(self.app)], capture_output=True, text=True)

    def test_a_clean_bundle_passes_with_the_apps_own_stand_in(self):
        self.binary("Contents/MacOS/Darni", b"_PasteboardStandInInstall\x00")
        self.binary("Contents/Frameworks/Chromium Framework.framework/Versions/A/Chromium Framework")
        result = self.run_gate()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("2 executable files", result.stdout)

    def test_the_guard_in_the_app_binary_fails(self):
        self.binary("Contents/MacOS/Darni", b"_PasteboardTestGuardIsInstalled\x00")
        result = self.run_gate()
        self.assertEqual(result.returncode, 1)
        self.assertIn("Contents/MacOS/Darni holds PasteboardTestGuard", result.stderr)

    def test_the_guard_in_a_framework_fails(self):
        self.binary("Contents/MacOS/Darni")
        self.binary("Contents/Frameworks/Sparkle.framework/Versions/B/Sparkle", b"PasteboardTestGuardLoader")
        self.assertEqual(self.run_gate().returncode, 1)

    def test_text_files_are_not_read_and_an_empty_bundle_is_refused(self):
        (self.app / "Contents/MacOS").mkdir(parents=True)
        (self.app / "Contents/MacOS/notes.txt").write_text("PasteboardTestGuard")
        self.assertEqual(self.run_gate().returncode, 2, "no executable file: refused, not passed")

    def test_release_sh_runs_the_gate_on_the_bundle_before_signing(self):
        text = RELEASE.read_text()
        gate = text.index("check-no-test-guard.py")
        self.assertLess(text.index('APP="$DIST/Darni.app"'), gate)
        self.assertLess(gate, text.index("# 3. Version stamp"))
        self.assertIn('check-no-test-guard.py" "$APP"', text)


if __name__ == "__main__":
    unittest.main()
