"""check-launch.sh against a stub app and a stub `open`: exit statuses and the crash baseline (S-10)."""
import os
from pathlib import Path
import subprocess
import tempfile
import unittest

import window_fakes

SCRIPT = Path(__file__).resolve().parents[2] / "check-launch.sh"

# `open -n -W --env K=V -a APP --stderr LOG --stdout LOG [URL] --args ...`, run in the foreground.
FAKE_OPEN = r"""#!/bin/bash
envs=(); app=""; out=/dev/null; link=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    -n|-W|-g) ;;
    --env) envs+=("$2"); shift ;;
    --stdout|--stderr) out="$2"; shift ;;
    -a) app="$2"; shift ;;
    --args) shift; break ;;
    *) link="$1" ;;
  esac
  shift
done
env "${envs[@]}" STUB_LINK="$link" "$app/Contents/MacOS/ReArc" "$@" >>"$out" 2>&1
"""

STUB_APP = r"""#!/bin/bash
for arg in "$@"; do [[ $arg == --rearc-launch-probe=* ]] && result="${arg#*=}"; done
printf 'ready=1 engine=chromium source=infoPlist links=%s\n' "$STUB_LINK" > "$result"
if [[ -n ${STUB_CRASH:-} ]]; then
  printf '{"procPath" : "\\/Users\\/USER\\/x\\/%s\\/Contents\\/Frameworks\\/Chromium Helper"}' "${STUB_CRASH_APP:-ReArc.app}" \
    > "$REARC_TEST_REPORTS/Chromium Helper (Renderer)-$RANDOM.ips"
fi
if [[ -n ${STUB_DUMP:-} ]]; then
  mkdir -p "$REARC_CRASHPAD_DIRS/completed"
  printf 'MDMP /Applications/%s/Contents/Frameworks/x' "$STUB_DUMP" > "$REARC_CRASHPAD_DIRS/completed/$RANDOM.dmp"
fi
if [[ -n ${STUB_WATCHDOG:-} ]]; then echo "Teardown watchdog expired"; exit 1; fi
echo "launch probe: ReArcEngineRun returned 0, shutdown ok"
"""

SHIPPED_PLIST = """<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict><key>ReArcRelease</key><true/>%s</dict></plist>
"""


class CheckLaunchTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(prefix="rearc-launch-test-")
        root = Path(self.temp.name)
        tools = root / "bin"
        tools.mkdir()
        (tools / "open").write_text(FAKE_OPEN)
        self.app = root / "ReArc.app"
        (self.app / "Contents" / "MacOS").mkdir(parents=True)
        (self.app / "Contents" / "MacOS" / "ReArc").write_text(STUB_APP)
        for path in [tools / "open", self.app / "Contents" / "MacOS" / "ReArc"]:
            path.chmod(0o755)
        self.reports = root / "reports"
        self.reports.mkdir()
        (self.reports / "Chromium Helper (Renderer)-old.ips").write_text("ReArc.app")
        self.baseline = root / "baseline.txt"
        tmp = root / "tmp"
        tmp.mkdir()
        self.crashpad = root / "Crashpad"
        self.env = dict(os.environ, PATH=f"{tools}:{os.environ['PATH']}", TMPDIR=str(tmp),
                        REARC_CRASH_REPORTS=str(self.reports), REARC_TEST_REPORTS=str(self.reports),
                        REARC_CRASHPAD_DIRS=str(self.crashpad),
                        # A first look at the windows, as release.sh has taken one (security PT-01).
                        DARNI_PROMPT_WATCH=window_fakes.first_look(root / "prompt-look.json"))

    def tearDown(self):
        self.temp.cleanup()

    def run_check(self, **stub):
        return subprocess.run(["bash", SCRIPT, "--crash-baseline", str(self.baseline), str(self.app)],
                              capture_output=True, text=True, env=dict(self.env, **stub), timeout=60)

    def test_a_clean_launch_passes_despite_old_reports(self):
        result = self.run_check()
        self.assertEqual(result.returncode, 0, result.stderr)

    def test_the_watchdog_alone_is_status_2(self):
        self.assertEqual(self.run_check(STUB_WATCHDOG="1").returncode, 2)

    def test_a_crash_in_the_first_attempt_fails_the_retry(self):
        first = self.run_check(STUB_WATCHDOG="1", STUB_CRASH="1")
        self.assertEqual(first.returncode, 1, "a crash is never only the watchdog")
        retry = self.run_check()
        self.assertEqual(retry.returncode, 1, "the baseline was taken before the first attempt")
        self.assertIn("new crash report", retry.stderr)

    def test_a_shipped_bundle_is_refused_before_anything_launches(self):
        # RC-0.1.0-602 T-04: it ignores the probe and the profile, so it would open the real data.
        (self.app / "Contents" / "Info.plist").write_text(SHIPPED_PLIST % "")
        result = self.run_check()
        self.assertEqual(result.returncode, 1)
        self.assertIn("shipped release bundle", result.stderr)
        self.assertFalse(self.baseline.exists(), "refused before the crash baseline or any launch")
        # The bundle release.sh is verifying runs: a copy with the product's identifier for a step on
        # the exceptions list, said by name (qa-start-guard.sh, rule 3), and for no other reason.
        real = "<key>ReArcReleaseVerification</key><true/><key>CFBundleIdentifier</key><string>com.rearc.browser</string>"
        (self.app / "Contents" / "Info.plist").write_text(SHIPPED_PLIST % real)
        self.assertEqual(self.run_check(DARNI_REAL_ID_FOR="onscreen-check").returncode, 0)
        result = self.run_check(DARNI_REAL_ID_FOR="")
        self.assertEqual(result.returncode, 64, "nothing is started")
        self.assertIn("has the bundle identifier 'com.rearc.browser', not a verify copy's", result.stderr)

    def test_a_verify_copy_runs_and_is_cleaned_up_after(self):
        # What release.sh gives the launch check: com.rearc.browser.verify. When the check ends it
        # is unregistered by its path and its defaults domain is removed (verify-bundle.sh cleanup,
        # here with a stub lsregister and defaults and a throwaway home).
        root = Path(self.temp.name)
        verify = "<key>ReArcReleaseVerification</key><true/><key>CFBundleIdentifier</key><string>com.rearc.browser.verify</string>"
        (self.app / "Contents" / "Info.plist").write_text(SHIPPED_PLIST % verify)
        calls = root / "cleanup-calls.txt"
        for tool in ["lsregister", "defaults"]:
            stub = root / "bin" / tool
            stub.write_text(f'#!/bin/bash\necho "{tool} $*" >> "{calls}"\n')
            stub.chmod(0o755)
        home = root / "home"
        left = home / "Library" / "Caches" / "com.rearc.browser.verify"
        kept = home / "Library" / "Caches" / "com.rearc.browser"
        for folder in [left, kept]:
            folder.mkdir(parents=True)
        result = self.run_check(HOME=str(home), REARC_LSREGISTER=str(root / "bin" / "lsregister"), DARNI_REAL_ID_FOR="",
                                REARC_CODE_SIGN_CLONE_DIR=str(root / "X"))
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("a verify copy (com.rearc.browser.verify)", result.stdout)
        self.assertEqual(calls.read_text().splitlines(), [f"lsregister -u {self.app}", "defaults delete com.rearc.browser.verify"])
        self.assertFalse(left.exists())
        self.assertTrue(kept.exists(), "nothing of the product's identifier is touched")

    def test_a_helper_minidump_in_crashpad_fails(self):
        # RC-0.1.0-602 T-11: renderer and GPU crashes go to Crashpad, not DiagnosticReports.
        result = self.run_check(STUB_DUMP="ReArc.app")
        self.assertEqual(result.returncode, 1)
        self.assertIn("new Chromium crash dump", result.stderr)

    def test_a_darni_bundle_is_watched_like_a_rearc_one(self):
        """The app is Darni.app from build 1054; its executable and its crash reports' names stay ReArc."""
        darni = self.app.with_name("Darni.app")
        self.app.rename(darni)
        self.app = darni
        self.assertEqual(self.run_check().returncode, 0, "the stub app runs under its new name")
        crash = self.run_check(STUB_CRASH="1", STUB_CRASH_APP="Darni.app")
        self.assertEqual(crash.returncode, 1, "a helper's report from a Darni.app counts")
        self.assertIn("new crash report", crash.stderr)
        self.baseline.unlink()
        dump = self.run_check(STUB_DUMP="Darni.app")
        self.assertEqual(dump.returncode, 1, "and so does its minidump")
        self.assertIn("new Chromium crash dump", dump.stderr)

    def test_another_chromiums_minidump_is_ignored(self):
        self.assertEqual(self.run_check(STUB_DUMP="Chromium.app").returncode, 0)

    def test_other_browsers_helper_reports_are_ignored(self):
        self.run_check()  # writes the baseline
        (self.reports / "Chromium Helper (GPU)-x.ips").write_text('"procPath" : "\\/x\\/Chromium.app\\/y"')
        self.assertEqual(self.run_check().returncode, 0)


if __name__ == "__main__":
    unittest.main()
