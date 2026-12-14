"""check-safe-browsing-lists.sh against a stub app and a stub `open`: no LaunchServices, no ReArc."""
import os
from pathlib import Path
import subprocess
import tempfile
import unittest

import window_fakes

SCRIPT = Path(__file__).resolve().parents[1] / "check-safe-browsing-lists.sh"

# Stands in for `open -n -g --env K=V --stdout F --stderr F -a APP --args ...`: runs the
# app's executable in the background with that environment, as LaunchServices would.
FAKE_OPEN = r"""#!/bin/bash
envs=(); app=""; out=/dev/null
while [[ $# -gt 0 ]]; do
  case "$1" in
    -n|-g) ;;
    --env) envs+=("$2"); shift ;;
    --stdout|--stderr) out="$2"; shift ;;
    -a) app="$2"; shift ;;
    --args) shift; break ;;
  esac
  shift
done
printf 'open:%s\n' "$app" >> "$TEST_LOG"
# OPEN_NEVER: `open` returns and no process ever appears, as when the launch is refused.
[[ -z ${OPEN_NEVER:-} ]] || exit 0
# OPEN_DELAY: the process appears that long after `open` returns, as a slow launch would.
( sleep "${OPEN_DELAY:-0}"; exec env "${envs[@]}" "$app/Contents/MacOS/ReArc" "$@" ) >>"$out" 2>&1 &
exit 0
"""

# The "browser": stores a list after STUB_DELAY seconds (STUB_BYTES of it), or exits at once
# with STUB_EXIT; records that it was asked to quit.
STUB_APP = r"""#!/bin/bash
trap 'echo terminated >> "$TEST_LOG"; exit 0' TERM
printf 'args:%s\n' "$*" >> "$TEST_LOG"
printf 'data:%s\n' "$REARC_DATA_DIR" >> "$TEST_LOG"
[[ -n ${STUB_EXIT:-} ]] && exit "$STUB_EXIT"
if [[ -n ${STUB_DELAY:-} ]]; then
  sleep "$STUB_DELAY" & wait $!
  mkdir -p "$REARC_DATA_DIR/Chromium/Safe Browsing"
  for list in ${STUB_LISTS:-UrlSoceng UrlMalware}; do
    head -c "${STUB_BYTES:-64}" /dev/zero > "$REARC_DATA_DIR/Chromium/Safe Browsing/$list.store"
  done
fi
while true; do sleep 1; done
"""

SHIPPED_PLIST = """<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict><key>ReArcRelease</key><true/>%s</dict></plist>
"""


class CheckSafeBrowsingTests(unittest.TestCase):
    def run_check(self, root, timeout="4", plist=None, **stub):
        tools = root / "bin"
        tools.mkdir()
        (tools / "open").write_text(FAKE_OPEN)
        app = root / "Rel ease" / "ReArc.app"
        (app / "Contents" / "MacOS").mkdir(parents=True)
        (app / "Contents" / "MacOS" / "ReArc").write_text(STUB_APP)
        if plist is not None:
            (app / "Contents" / "Info.plist").write_text(plist)
        for path in [tools / "open", app / "Contents" / "MacOS" / "ReArc"]:
            path.chmod(0o755)
        log = root / "calls"
        log.touch()
        tmp = root / "tmp"
        tmp.mkdir()
        # DARNI_PROMPT_WATCH: a first look at the windows, as release.sh has taken one (security PT-01).
        env = dict(os.environ, PATH=f"{tools}:{os.environ['PATH']}", TEST_LOG=str(log), TMPDIR=str(tmp),
                   DARNI_PROMPT_WATCH=window_fakes.first_look(root / "prompt-look.json"),
                   REARC_SB_TIMEOUT=timeout, REARC_SB_POLL="1", REARC_SB_LAUNCH_WAIT="5", **stub)
        result = subprocess.run(["bash", SCRIPT, str(app)], capture_output=True, text=True, env=env, timeout=120)
        return result, log.read_text().splitlines(), tmp

    def test_passes_once_a_list_is_stored_and_quits_the_instance(self):
        with tempfile.TemporaryDirectory(prefix="rearc-sb-test-") as temp:
            result, calls, tmp = self.run_check(Path(temp), STUB_DELAY="2")
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertIn("PASS: phishing and malware lists stored (2 list store(s))", result.stdout)
            self.assertIn("terminated", calls)
            args = next(c for c in calls if c.startswith("args:"))
            self.assertIn("--no-onboarding", args)
            data = next(c for c in calls if c.startswith("data:"))[5:]
            self.assertTrue(data.startswith(str(tmp)), "a throwaway data dir, never the user's")
            self.assertIn(f"--user-data-dir={data}/Chromium", args)
            self.assertFalse(Path(data).exists(), "removed after a pass")

    def test_fails_when_no_list_arrives_and_keeps_the_data(self):
        with tempfile.TemporaryDirectory(prefix="rearc-sb-test-") as temp:
            result, calls, _ = self.run_check(Path(temp), timeout="3", STUB_DELAY="60")
            self.assertNotEqual(result.returncode, 0)
            self.assertIn("FAIL: the phishing and malware lists were not both stored", result.stderr)
            self.assertIn("terminated", calls)
            data = next(c for c in calls if c.startswith("data:"))[5:]
            self.assertTrue(Path(data).exists(), "kept for inspection")

    def test_an_empty_store_is_not_a_list(self):
        with tempfile.TemporaryDirectory(prefix="rearc-sb-test-") as temp:
            result, _, _ = self.run_check(Path(temp), timeout="4", STUB_DELAY="1", STUB_BYTES="0")
            self.assertNotEqual(result.returncode, 0)

    def test_other_lists_alone_are_not_enough(self):
        # RC-0.1.0-602 T-11: the gate's name says phishing and malware lists; others are not that.
        with tempfile.TemporaryDirectory(prefix="rearc-sb-test-") as temp:
            result, _, _ = self.run_check(Path(temp), timeout="4", STUB_DELAY="1", STUB_LISTS="UrlBilling UrlSoceng")
            self.assertNotEqual(result.returncode, 0)
            self.assertIn("(2 list store(s))", result.stderr)

    def test_fails_when_the_instance_exits_early(self):
        with tempfile.TemporaryDirectory(prefix="rearc-sb-test-") as temp:
            result, _, _ = self.run_check(Path(temp), timeout="10", STUB_EXIT="3")
            self.assertNotEqual(result.returncode, 0)
            self.assertTrue("did not appear" in result.stderr or "exited before" in result.stderr, result.stderr)

    def test_waits_for_an_instance_that_appears_late(self):
        # The first look finds no process: under pipefail the empty grep once ended the script
        # at once, status 1, nothing said (the flaky early-exit test, 2026-12-05).
        with tempfile.TemporaryDirectory(prefix="rearc-sb-test-") as temp:
            result, calls, _ = self.run_check(Path(temp), OPEN_DELAY="2", STUB_DELAY="1")
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertIn("PASS: phishing and malware lists stored", result.stdout)
            self.assertIn("terminated", calls)

    def test_an_instance_that_never_appears_is_said_so(self):
        # `open` starts nothing here. Until 2026-12-14 this test let an instance appear after 2 s and
        # exit at once: the script looks once a second, and when a look fell in the 50 ms the
        # instance lived it said "exited before any list arrived" instead, which is also right.
        # That case, either message, is test_an_instance_that_appears_late_and_exits_at_once_fails_either_way.
        with tempfile.TemporaryDirectory(prefix="rearc-sb-test-") as temp:
            result, calls, _ = self.run_check(Path(temp), OPEN_NEVER="1")
            self.assertEqual(result.returncode, 1, result.stderr)
            self.assertIn("the launched instance did not appear within 5s", result.stderr)
            self.assertEqual(len([c for c in calls if c.startswith("open:")]), 1, "the launch was asked for, once")
            self.assertFalse(any(c.startswith("args:") for c in calls), "no instance ran")

    def test_an_instance_that_appears_late_and_exits_at_once_fails_either_way(self):
        # The old fixture, with both of the script's true answers taken.
        with tempfile.TemporaryDirectory(prefix="rearc-sb-test-") as temp:
            result, calls, _ = self.run_check(Path(temp), OPEN_DELAY="2", STUB_EXIT="3")
            self.assertEqual(result.returncode, 1, result.stderr)
            self.assertTrue("did not appear within 5s" in result.stderr or "exited before any list arrived" in result.stderr, result.stderr)
            self.assertTrue(any(c.startswith("args:") for c in calls), "the instance ran")


    def test_a_shipped_bundle_is_refused_before_anything_launches(self):
        # RC-0.1.0-602 T-04: it ignores REARC_DATA_DIR, so it would open the person's own profile.
        with tempfile.TemporaryDirectory(prefix="rearc-sb-test-") as temp:
            result, calls, _ = self.run_check(Path(temp), plist=SHIPPED_PLIST % "", STUB_DELAY="1")
            self.assertEqual(result.returncode, 1)
            self.assertIn("shipped release bundle", result.stderr)
            self.assertFalse(any(c.startswith("open:") for c in calls))


if __name__ == "__main__":
    unittest.main()
