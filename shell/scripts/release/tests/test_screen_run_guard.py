"""screen-run-guard.sh with a fake probe (SCREEN_GUARD_PROBE reads a state file the test writes),
a gate file in a temporary directory and a fake step: nothing reads the real HID idle time, the
real gate file or the screen, and nothing is put on screen. The fake step makes a process tree
like release.sh's: children and grandchildren, and a copy of /bin/sleep at the bundle's executable
path started outside the tree in its own process group, as LaunchServices starts the app for the
launch check. Security MERGE-next-engine-build-1203.md (12-02 14:40), requirement 6: input during
the build and during the self-test. The bundle's executable is a small C program built with cc: a
copy of /bin/sleep is killed by the system."""
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import time
import unittest

GUARD = Path(__file__).resolve().parents[1] / "screen-run-guard.sh"
RELEASE = Path(__file__).resolve().parents[2] / "release.sh"
SELFTEST = Path(__file__).resolve().parents[3] / "Sources/ReArc/Chromium/ChromiumSelfTest.swift"

AWAY = "200000 200000 5 0 {front} Terminal"   # 200 s idle (any type, and the self-test's never-posted types), unlocked
STEP = r"""#!/bin/bash
# A release.sh in miniature. $1 = the test's folder.
T=$1; D=$SCREEN_RUN_DIR
echo build > "$T/phase-$(basename "$D")"
# The build: a child, and a grandchild under a subshell.
sleep 300 & echo $! >> "$D/pids"
bash -c 'sleep 300 & echo $! >> "$0/pids"; wait' "$D" & echo $! >> "$D/pids"
# The bundle, started outside the tree in its own process group (as by LaunchServices).
mkdir -p "$D/Darni.app/Contents/MacOS"; cp "$T/sleeper" "$D/Darni.app/Contents/MacOS/ReArc"
( perl -e 'setpgrp(0, 0); exec @ARGV' "$D/Darni.app/Contents/MacOS/ReArc" 300 & echo $! >> "$D/pids" )
while [[ ! -e $T/go ]]; do sleep 0.05; done
"$SCREEN_RUN_CHECK" "self-test" || exit 76
echo selftest > "$T/phase-$(basename "$D")"
"$D/Darni.app/Contents/MacOS/ReArc" 300 & app=$!; echo $app >> "$D/pids"; echo $app > "$D/app"
while [[ ! -e $T/finish ]]; do sleep 0.05; done
kill $app; pkill -P $$; kill $(cat "$D/pids") 2>/dev/null
exit 0
"""


def alive(pid):
    try:
        os.kill(pid, 0)
    except ProcessLookupError:
        return False
    # A zombie is gone for our purposes.
    state = subprocess.run(["ps", "-o", "stat=", "-p", str(pid)], capture_output=True, text=True).stdout.strip()
    return bool(state) and not state.startswith("Z")


class ScreenRunGuardTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(prefix="darni-screen-guard-")
        self.addCleanup(self.temp.cleanup)
        self.dir = Path(self.temp.name)
        self.state = self.dir / "state"
        self.gate = self.dir / "gate"
        self.gate.touch()
        self.set_state(AWAY.format(front=os.getpid()))
        probe = self.dir / "probe"
        probe.write_text(f"#!/bin/bash\ncat '{self.state}'\n")
        probe.chmod(0o755)
        subprocess.run(["cc", "-x", "c", "-", "-o", str(self.dir / "sleeper")], check=True,
                       input="#include <stdlib.h>\n#include <unistd.h>\nint main(int c, char **v) { sleep(atoi(v[1])); return 0; }\n",
                       text=True)
        step = self.dir / "step"
        step.write_text(STEP)
        step.chmod(0o755)
        self.work = self.dir / "work"
        self.log = self.dir / "guard.log"
        env = {**os.environ, "SCREEN_GUARD_PROBE": str(probe), "SCREEN_GUARD_GATE": str(self.gate),
               "SCREEN_GUARD_POLL": "0.05", "SCREEN_GUARD_WAIT_POLL": "0.1", "SCREEN_GUARD_TERM_WAIT": "3"}
        self.guard = subprocess.Popen([str(GUARD), "--work", str(self.work), "--log", str(self.log), "--max-attempts", "3",
                                       "--", str(step), str(self.dir)], env=env, stdout=subprocess.DEVNULL,
                                      stderr=subprocess.DEVNULL, start_new_session=True)
        self.addCleanup(self.cleanup)

    def cleanup(self):
        if self.guard.poll() is None:
            os.killpg(self.guard.pid, 9)
            self.guard.wait()
        for pids in self.work.glob("attempt-*/pids"):
            for pid in map(int, pids.read_text().split()):
                if alive(pid):
                    os.kill(pid, 9)

    def set_state(self, line):
        tmp = self.state.with_suffix(".tmp")
        tmp.write_text(line + "\n")
        tmp.replace(self.state)

    def wait_for(self, what, predicate, timeout=20):
        end = time.time() + timeout
        while time.time() < end:
            if predicate():
                return
            time.sleep(0.05)
        self.fail(f"timed out waiting for {what}; log:\n{self.log.read_text() if self.log.exists() else ''}")

    def phase(self, attempt):
        path = self.dir / f"phase-attempt-{attempt}"
        return path.read_text().strip() if path.exists() else ""

    def pids(self, attempt):
        path = self.work / f"attempt-{attempt}" / "pids"
        return list(map(int, path.read_text().split())) if path.exists() else []

    def log_text(self):
        return self.log.read_text() if self.log.exists() else ""

    def reach_build(self, attempt):
        self.wait_for(f"attempt {attempt}'s build with its tree", lambda: self.phase(attempt) == "build" and len(self.pids(attempt)) == 4)
        self.assertTrue(all(alive(p) for p in self.pids(attempt)))

    def reach_selftest(self, attempt):
        (self.dir / "go").touch()
        app = self.work / f"attempt-{attempt}" / "app"
        self.wait_for(f"attempt {attempt}'s self-test", lambda: self.phase(attempt) == "selftest" and app.exists())
        return int(app.read_text())

    def assert_tree_gone(self, attempt):
        self.wait_for(f"attempt {attempt}'s processes gone", lambda: not any(alive(p) for p in self.pids(attempt)), timeout=10)

    def finish(self, status=0):
        (self.dir / "finish").touch()
        self.assertEqual(self.guard.wait(timeout=20), status, self.log_text())

    def test_input_during_the_build_stops_the_whole_tree_and_the_step_starts_again_after_3_idle_minutes(self):
        self.reach_build(1)
        bundle = self.pids(1)[2]   # the LaunchServices-like bundle process, not our child
        self.set_state(f"100 200000 5 0 {os.getpid()} Telegram")
        self.wait_for("the stop", lambda: "STOPPED attempt 1" in self.log_text())
        self.assert_tree_gone(1)
        self.assertFalse(alive(bundle), "the bundle started outside the tree is stopped too")
        log = self.log_text()
        self.assertIn("STOP attempt 1: input 100 ms ago with Telegram in front", log)
        self.assertNotIn("STILL RUNNING", log)
        # 10 s of idle is not 3 minutes: no new attempt.
        self.set_state(f"10000 200000 5 0 {os.getpid()} Telegram")
        self.wait_for("the wait", lambda: "WAITING: input 10 s ago" in self.log_text())
        time.sleep(0.5)
        self.assertFalse((self.work / "attempt-2").exists(), "resumed before 3 idle minutes")
        self.set_state(AWAY.format(front=os.getpid()))
        self.reach_build(2)
        self.assertIn("START attempt 2", self.log_text())
        self.reach_selftest(2)
        self.finish(0)
        log = self.log_text()
        self.assertIn("CHECK before the self-test: ok", log)
        self.assertIn("END attempt 2: status 0", log)

    def test_input_during_the_self_test_stops_it_but_its_own_clicks_do_not(self):
        self.reach_build(1)
        app = self.reach_selftest(1)
        # The self-test's own clicks: they reset HIDIdleTime but move no per-type idle time, its app
        # (the run's bundle) in front.
        self.set_state(f"100 200000 5 0 {app} Darni")
        time.sleep(0.6)
        self.assertNotIn("STOP", self.log_text())
        self.assertTrue(alive(app))
        # A key press, even with the self-test in front: the self-test never posts one.
        self.set_state(f"100 100 10 0 {app} Darni")
        self.wait_for("the stop", lambda: "STOPPED attempt 1" in self.log_text())
        self.assert_tree_gone(1)
        self.assertIn("STOP attempt 1: event type 10 100 ms ago (the self-test moves none), Darni in front", self.log_text())
        (self.dir / "go").unlink()
        self.set_state(AWAY.format(front=os.getpid()))
        self.reach_build(2)
        self.reach_selftest(2)
        self.finish(0)

    def test_the_check_just_before_the_self_test_refuses_without_3_idle_minutes_and_the_step_starts_again(self):
        self.reach_build(1)
        # Input 60 s ago: not a stop while the build runs (no input within 1.5 s), but no 3 minutes.
        self.set_state(f"60000 200000 5 0 {os.getpid()} Terminal")
        (self.dir / "go").touch()
        self.wait_for("the refusal", lambda: "REFUSED attempt 1" in self.log_text())
        self.assertIn("CHECK before the self-test: input 60 s ago", self.log_text())
        self.assertEqual(self.phase(1), "build", "the self-test never started")
        self.assert_tree_gone(1)
        # Attempt 2 starts from its beginning: it waits for "go" again (else it can be past its
        # build before this test looks at it).
        (self.dir / "go").unlink()
        self.set_state(AWAY.format(front=os.getpid()))
        self.reach_build(2)
        self.reach_selftest(2)
        self.finish(0)

    def test_the_gate_file_going_or_the_screen_locking_stops_the_run(self):
        self.reach_build(1)
        self.gate.unlink()
        self.wait_for("the stop", lambda: "STOPPED attempt 1" in self.log_text())
        self.assertIn("STOP attempt 1: the gate file is gone", self.log_text())
        self.assert_tree_gone(1)
        self.wait_for("the wait", lambda: "WAITING: no gate file" in self.log_text())
        self.gate.touch()
        self.reach_build(2)
        self.set_state(f"200000 200000 5 1 {os.getpid()} loginwindow")
        self.wait_for("the second stop", lambda: "STOPPED attempt 2" in self.log_text())
        self.assertIn("STOP attempt 2: the screen locked", self.log_text())
        self.assert_tree_gone(2)
        self.set_state(f"200000 200000 5 0 {os.getpid()} loginwindow")
        self.wait_for("the wait", lambda: "WAITING: loginwindow is in front" in self.log_text())
        self.set_state(AWAY.format(front=os.getpid()))
        self.reach_build(3)
        self.reach_selftest(3)
        self.finish(0)


    def test_input_with_a_little_snitch_alert_in_front_stops_the_run(self):
        # The owner answering an alert: any HID event with an app other than the run's own in front.
        self.reach_build(1)
        app = self.reach_selftest(1)
        self.set_state(f"100 200000 5 0 {os.getpid()} Little Snitch Agent")
        self.wait_for("the stop", lambda: "STOPPED attempt 1" in self.log_text())
        self.assertIn("STOP attempt 1: input 100 ms ago with Little Snitch Agent in front", self.log_text())
        self.assert_tree_gone(1)
        self.assertFalse(alive(app))

    def test_a_left_click_of_the_owners_in_the_self_tests_window_stops_it(self):
        # Moves leftMouseDown's idle time, which the self-test's own clicks never do.
        self.reach_build(1)
        app = self.reach_selftest(1)
        self.set_state(f"100 100 1 0 {app} Darni")
        self.wait_for("the stop", lambda: "STOPPED attempt 1" in self.log_text())
        self.assertIn("STOP attempt 1: event type 1 100 ms ago (the self-test moves none), Darni in front", self.log_text())
        self.assert_tree_gone(1)
        self.assertFalse(alive(app))

    def test_a_pointer_event_the_self_test_never_posts_stops_it_with_its_own_app_in_front(self):
        # The owner moving the pointer (or scrolling, or a right click) in the self-test's window.
        self.reach_build(1)
        app = self.reach_selftest(1)
        self.set_state(f"100 100 22 0 {app} Darni")
        self.wait_for("the stop", lambda: "STOPPED attempt 1" in self.log_text())
        self.assertIn("STOP attempt 1: event type 22 100 ms ago (the self-test moves none), Darni in front", self.log_text())
        self.assert_tree_gone(1)
        self.assertFalse(alive(app))


class SelfTestPostingTests(unittest.TestCase):
    """The guard counts every per-type HID event as the owner's: the self-test may post pointer
    events only at the session tap from a private source (measured: no per-type idle time moves)."""

    def test_the_self_test_posts_nothing_at_the_hid_tap(self):
        text = SELFTEST.read_text()
        self.assertNotIn(".cghidEventTap", text)
        self.assertNotIn(".hidSystemState", text)
        self.assertNotIn("CGEvent(keyboardEventSource", text)
        posts = text.count(".post(tap:")
        self.assertEqual(posts, text.count(".post(tap: .cgSessionEventTap)"))
        self.assertEqual(posts, 1, "one poster: postSessionMouse")
        self.assertIn("CGEventSource(stateID: .privateState), mouseType: type", text)

    def test_the_guard_counts_the_types_the_self_test_posts(self):
        text = GUARD.read_text()
        default = text.split('PERSON_TYPES="${SCREEN_GUARD_PERSON_TYPES:-', 1)[1].split("}", 1)[0].split()
        for t in ("1", "2", "5", "6", "10", "12", "22"):
            self.assertIn(t, default)
        # Only measured types: the self-test's session-tap click moves type 32 (run 5e, 12-02).
        self.assertEqual(sorted(map(int, default)), [1, 2, 3, 4, 5, 6, 7, 10, 11, 12, 22, 25, 26, 27])


class ReleaseScreenCheckTests(unittest.TestCase):
    """release.sh asks --screen-check just before each step that starts Darni."""

    def test_release_checks_before_the_launch_check_its_retry_and_the_self_test(self):
        text = RELEASE.read_text()
        first = text.index('screen_check "launch check"\n')
        self.assertLess(first, text.index("launch_check || launch_status=$?"))
        retry = text.index('screen_check "launch check retry"\n')
        self.assertLess(retry, text.rindex("launch_check || launch_status=$?"))
        self.assertGreater(retry, text.index("RETRYING once"))
        selftest = text.index('screen_check "self-test"\n')
        # The start is an array; the private-Return loop's flag sits between the program and the mode.
        self.assertLess(selftest, text.index('--rearc-selftest --user-data-dir="$PROFILE"'))
        self.assertGreater(selftest, text.index("selftest-openai-host.sh"))
        self.assertIn("exit 76", text)


if __name__ == "__main__":
    unittest.main()
