"""screen-run-guard.sh with a fake probe (SCREEN_GUARD_PROBE reads a state file the test writes),
a gate file in a temporary directory and a fake step: nothing reads the real HID idle time, the
real gate file or the screen, and nothing is put on screen. The fake step makes a process tree
like release.sh's: children and grandchildren, and a copy of /bin/sleep at the bundle's executable
path started outside the tree in its own process group, as LaunchServices starts the app for the
launch check. Security MERGE-next-engine-build-1203.md (12-02 14:40), requirement 6: input during
the build and during the self-test. The bundle's executable is a small C program built with cc: a
copy of /bin/sleep is killed by the system."""
import importlib.util
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import time
import unittest

import window_fakes

GUARD = Path(__file__).resolve().parents[1] / "screen-run-guard.sh"
RELEASE = Path(__file__).resolve().parents[2] / "release.sh"
SELFTEST = Path(__file__).resolve().parents[3] / "Sources/ReArc/Chromium/ChromiumSelfTest.swift"

AWAY = "200000 200000 5 0 {front} Terminal"   # 200 s idle (any type, and the self-test's never-posted types), unlocked
STEP = r"""#!/bin/bash
# A release.sh in miniature. $1 = the test's folder.
T=$1; D=$SCREEN_RUN_DIR
echo "$SCREEN_RUN_UPGRADE_TMP" > "$T/upgrade-tmp-$(basename "$D")"
echo build > "$T/phase-$(basename "$D")"
# The build: a child, and a grandchild under a subshell.
sleep 300 & echo $! >> "$D/pids"
bash -c 'sleep 300 & echo $! >> "$0/pids"; wait' "$D" & echo $! >> "$D/pids"
# The bundle, started outside the tree in its own process group (as by LaunchServices).
mkdir -p "$D/Darni.app/Contents/MacOS"; cp "$T/sleeper" "$D/Darni.app/Contents/MacOS/ReArc"
( perl -e 'setpgrp(0, 0); exec @ARGV' "$D/Darni.app/Contents/MacOS/ReArc" 300 & echo $! >> "$D/pids" )
while [[ ! -e $T/go ]]; do sleep 0.05; done
"$SCREEN_RUN_CHECK" "self-test" || exit 76
# The first look at the windows, where the guard reads it, as release.sh takes it just before its
# first start; removed after the last start (the test says when: drop-look).
python3 -I "$STEP_WATCH" snapshot --out "$SCREEN_RUN_PROMPT_LOOK" >> "$T/look.log" 2>&1 || exit 9
echo selftest > "$T/phase-$(basename "$D")"
"$D/Darni.app/Contents/MacOS/ReArc" 300 & app=$!; echo $app >> "$D/pids"; echo $app > "$D/app"
while [[ ! -e $T/finish ]]; do [[ ! -e $T/drop-look ]] || rm -f "$SCREEN_RUN_PROMPT_LOOK"; sleep 0.05; done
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
    # Seconds between the guard's looks at the windows: one, but for a test that must take a
    # window away again between two looks.
    PROMPT_POLLS = {"test_a_prompt_owners_window_that_is_gone_at_the_next_look_stops_nothing_and_is_logged": "4"}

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
        # This Mac's windows, made up (window_fakes.py): the person's own Local Network prompt is
        # there from before the run. The step's first look and the guard's looks read this list.
        self.windows = self.dir / "windows.json"
        window_fakes.write_list(self.windows, window_fakes.desktop() + [window_fakes.local_network_prompt()])
        (self.dir / "tmp").mkdir()
        env = {**os.environ, "SCREEN_GUARD_PROBE": str(probe), "SCREEN_GUARD_GATE": str(self.gate),
               "SCREEN_GUARD_POLL": "0.05", "SCREEN_GUARD_WAIT_POLL": "0.1", "SCREEN_GUARD_TERM_WAIT": "3",
               "SCREEN_GUARD_PROMPT_POLL": self.PROMPT_POLLS.get(self._testMethodName, "1"),
               window_fakes.ENVIRONMENT_LIST: str(self.windows),
               "STEP_WATCH": str(window_fakes.WATCH), "TMPDIR": str(self.dir / "tmp")}
        env.pop(window_fakes.ENVIRONMENT_LOOK, None)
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

    # Point 7: a prompt window while the step has a first look stops the run at once.

    def watching(self, attempt=1):
        self.wait_for("the guard's looks at the windows", lambda: "PROMPT WATCH on" in self.log_text())
        return self.work / f"attempt-{attempt}.prompt-look.json"

    def add_window(self, new):
        self.added.append(new)
        self.write_windows()

    def remove_window(self, number):
        self.added[:] = [window for window in self.added if window["id"] != number]
        self.write_windows()

    def write_windows(self):
        # Written whole and moved into place: the guard may be reading.
        tmp = self.windows.with_suffix(".tmp")
        window_fakes.write_list(tmp, window_fakes.desktop() + [window_fakes.local_network_prompt()] + self.added)
        tmp.replace(self.windows)

    added = ()

    def looks(self, seconds=2.5):
        """Long enough for two of the guard's looks at the windows (one a second here)."""
        time.sleep(seconds)

    def test_a_prompt_window_during_the_self_test_stops_the_run_at_the_second_look_and_nothing_starts_again(self):
        self.added = []
        self.reach_build(1)
        app = self.reach_selftest(1)
        look = self.watching()
        self.assertTrue(look.exists())
        # The person's own prompt, there since before the run, stops nothing.
        self.looks()
        self.assertNotIn("PROMPT attempt", self.log_text())
        self.assertTrue(alive(app))
        self.add_window(window_fakes.local_network_prompt(number=512400))
        self.assertEqual(self.guard.wait(timeout=20), 77, self.log_text())
        log = self.log_text()
        self.assertIn("PROMPT attempt 1: a prompt window appeared; stopping the run. Answer none, close none", log)
        self.assertIn('prompt windows: FAIL new window: UserNotificationCenter "" layer 8 at 682,100 410x400 id 512400', log)
        self.assertEqual([line for line in log.splitlines() if "FAIL new window" in line and "id 511995" in line], [],
                         "the person's own prompt is not the one that stopped it")
        # Point 8: the look that first found it logged it and went on; the next one stopped the run.
        once = [n for n, line in enumerate(log.splitlines()) if "PROMPT WATCH: prompt windows: ONCE new window: UserNotificationCenter" in line and "id 512400" in line]
        stop = [n for n, line in enumerate(log.splitlines()) if "PROMPT attempt 1: a prompt window appeared" in line]
        self.assertEqual((len(once), len(stop)), (1, 1), log)
        self.assertLess(once[0], stop[0])
        self.assertIn("owned by UserNotificationCenter, seen at two looks in a row (", log)
        self.assertFalse((self.work / "attempt-1.prompt-seen-once.json").exists(), "what the looks told each other is removed")
        self.assertIn("STOPPED attempt 1; nothing is started again (status 77)", log)
        self.assertNotIn("STILL RUNNING", log)
        self.assert_tree_gone(1)
        self.assertFalse(alive(app), "the copy does not stay on top of the prompt")
        self.assertFalse((self.work / "attempt-2").exists(), "a new attempt would take the prompt for a known one")
        self.assertFalse(look.exists(), "the first look is removed")

    def test_a_prompt_owners_window_that_is_gone_at_the_next_look_stops_nothing_and_is_logged(self):
        # The trial run of 2026-12-14 (docs/releases/next/guard-trial-1214.md): CoreServicesUIAgent
        # showed a window for a fraction of a second, twice, each time a newly signed copy of the
        # previous release was first started. A look that finds one logs it; the run goes on.
        self.added = []
        self.reach_build(1)
        app = self.reach_selftest(1)
        self.watching()
        memory = self.work / "attempt-1.prompt-seen-once.json"
        for number in (516318, 516323):
            self.add_window(window_fakes.window(number, "CoreServicesUIAgent", "", pid=19848, layer=3, bounds=(-1142, -474, 8, 2)))
            self.wait_for(f"the look that finds window {number}", lambda: f"id {number} pid 19848" in self.log_text())
            self.remove_window(number)                                   # gone well before the next look, 4 s later
            self.wait_for("a look that finds it gone", lambda: memory.exists() and '"windows": []' in memory.read_text(), timeout=30)
        log = self.log_text()
        self.assertEqual(log.count("PROMPT WATCH: prompt windows: ONCE new window: CoreServicesUIAgent"), 2, log)
        self.assertIn('ONCE new window: CoreServicesUIAgent "" layer 3 at -1142,-474 8x2 id 516323 pid 19848 (on screen): '
                      "owned by CoreServicesUIAgent: seen at this look and not at the one before", log)
        self.assertNotIn("PROMPT attempt", log)
        self.assertNotIn("FAIL", log)
        self.assertTrue(alive(app), "the run goes on")
        (self.dir / "drop-look").touch()
        self.wait_for("the end of the watch", lambda: "PROMPT WATCH off" in self.log_text())
        self.assertRegex(self.log_text(), r"PROMPT WATCH off: .*; [0-9]+ look\(s\), none found a prompt window, "
                                          r"2 time\(s\) a prompt owner's window was seen at one look only")
        self.finish(0)
        self.assertFalse(memory.exists())

    def test_a_darni_titled_window_stops_the_run_at_the_first_look_that_finds_it(self):
        # Only a prompt owner's new window waits a look (point 8): the title rule does not.
        self.added = []
        self.reach_build(1)
        self.reach_selftest(1)
        self.watching()
        self.add_window(window_fakes.window(812, "Darni", "Little Darni", exe="/Applications/ReArc.app/Contents/MacOS/ReArc"))
        self.assertEqual(self.guard.wait(timeout=20), 77, self.log_text())
        log = self.log_text()
        self.assertIn("id 812", log)
        self.assertNotIn("ONCE", log)
        self.assertNotIn("two looks in a row", log)

    def test_the_guards_look_is_the_only_one_that_waits_a_look(self):
        code = [line for line in GUARD.read_text().splitlines() if not line.lstrip().startswith("#")]
        compares = [line for line in code if "compare --before" in line]
        self.assertEqual(len(compares), 1)
        self.assertIn('compare --before "$look" --keep --twice "$once" --own-app "$dir"', compares[0])
        self.assertIn('once="$WORK/attempt-$attempt.prompt-seen-once.json"', "\n".join(code))
        # release.sh's look after each step fails at the first sight, as before.
        release = RELEASE.read_text()
        self.assertNotIn("--twice", release)
        self.assertNotIn("prompt-seen-once", release)
        # (Both of the run's bundles are its own since the verify copy: `own` holds the --own-app words.)
        self.assertIn('prompt_watch compare --before "$PROMPT_WATCH_LOOK" --keep "${own[@]}" 2>&1', release)
        self.assertIn('own=(--own-app "$APP")\n  [[ -z $VERIFY_APP ]] || own+=(--own-app "$VERIFY_APP")\n', release)

    def test_no_window_is_watched_before_the_step_took_its_first_look(self):
        # The build: no copy is running, and a window that appears now is there at the step's first look.
        self.added = []
        self.reach_build(1)
        self.add_window(window_fakes.window(801, "Terminal", "darni-browser — build"))
        self.looks()
        self.assertNotIn("PROMPT", self.log_text())
        self.reach_selftest(1)
        self.watching()
        self.looks()
        self.assertNotIn("PROMPT attempt", self.log_text())
        self.finish(0)
        self.assertIn("END attempt 1: status 0", self.log_text())
        self.assertFalse((self.work / "attempt-1.prompt-look.json").exists())

    def test_the_runs_own_copies_windows_are_no_prompt_and_another_darnis_is(self):
        self.added = []
        self.reach_build(1)
        self.reach_selftest(1)
        self.watching()
        bundle = (self.work / "attempt-1" / "Darni.app" / "Contents" / "MacOS" / "ReArc").resolve()
        # A copy of the previous release, as upgrade-bundles.sh makes and names it for the guard.
        copy = self.previous_copy("rearc-upgrade.Ab12Cd", "2565")
        self.name_copies(copy)
        self.add_window(window_fakes.window(810, "Darni", "ReArc Chromium selftest", exe=str(bundle)))
        self.add_window(window_fakes.window(811, "Darni", "Darni", exe=str(copy / "Contents" / "MacOS" / "ReArc")))
        self.looks()
        self.assertNotIn("PROMPT attempt", self.log_text())
        self.assertNotIn("not excused", self.log_text())
        # The person's own Darni opening a window in the run: a link that went to it, or the person.
        self.add_window(window_fakes.window(812, "Darni", "Little Darni", exe="/Applications/ReArc.app/Contents/MacOS/ReArc"))
        self.assertEqual(self.guard.wait(timeout=20), 77, self.log_text())
        log = self.log_text()
        self.assertIn("id 812", log)
        self.assertIn("its title names Darni", log)
        self.assertNotIn("FAIL new window: Darni (program ReArc) \"ReArc Chromium selftest\"", log)
        self.assert_tree_gone(1)

    def test_the_runs_own_copies_named_by_their_code_sign_clones_are_no_prompt_and_the_persons_is(self):
        """The 2819 nightly's false alarm 2, GATE-FIX-BRIEF.md: Chromium's code-sign clone gives a
        running copy's program a second name outside the attempt folder (a hard link in
        .../X/com.rearc.browser.code_sign_clone/), and the system may give that name. The copy in
        the attempt folder (--own-app "$dir") and a named copy of the previous release (OWN_APPS)
        are known by that name being the same file with the file's CDHash. The person's Darni of
        the same build, on its own clone, has the same CDHash and another file: it stops the run,
        though its argv[0] names the attempt's program."""
        self.added = []
        self.reach_build(1)
        self.reach_selftest(1)
        self.watching()
        plist = (b'<?xml version="1.0" encoding="UTF-8"?>\n<plist version="1.0"><dict>'
                 b"<key>CFBundleExecutable</key><string>ReArc</string></dict></plist>\n")
        program = (self.work / "attempt-1" / "Darni.app" / "Contents" / "MacOS" / "ReArc").resolve()
        (program.parents[1] / "Info.plist").write_bytes(plist)
        copy = self.previous_copy("rearc-upgrade.Ab12Cd", "2565")
        (copy / "Contents" / "Info.plist").write_bytes(plist)
        shutil.copyfile(self.dir / "sleeper", copy / "Contents" / "MacOS" / "ReArc")
        persons = self.dir / "Applications" / "ReArc.app" / "Contents" / "MacOS" / "ReArc"
        persons.parent.mkdir(parents=True)
        (persons.parents[1] / "Info.plist").write_bytes(plist)
        shutil.copyfile(self.dir / "sleeper", persons)
        clones = (self.dir / "X" / "com.rearc.browser.code_sign_clone").resolve()

        def clone(of, suffix, name):
            link = clones / f"code_sign_clone.{suffix}" / f"{name}.bundle" / "Contents" / "MacOS" / "ReArc"
            link.parent.mkdir(parents=True)
            os.link(of, link)
            return str(link)

        shown = subprocess.run(["/usr/bin/codesign", "-dvvv", str(program)], capture_output=True, text=True).stderr
        cdhash = next(line[7:] for line in shown.splitlines() if line.startswith("CDHash="))
        self.name_copies(copy)
        self.add_window({**window_fakes.window(840, "Darni", "Little Darni", exe=clone(program, "Ab12Cd", "Darni.app")),
                         "ps_name": "(ReArc)", "cdhash": cdhash})
        self.add_window({**window_fakes.window(841, "Darni", "Darni", exe=clone(copy / "Contents" / "MacOS" / "ReArc", "Cd34Ef", "ReArc.app")),
                         "ps_name": "(ReArc)", "cdhash": cdhash})
        self.looks()
        self.assertNotIn("PROMPT attempt", self.log_text())
        self.add_window({**window_fakes.window(842, "Darni", "Darni", exe=clone(persons, "Zz98Yy", "ReArc.app")),
                         "ps_name": str(program), "cdhash": cdhash})
        self.assertEqual(self.guard.wait(timeout=20), 77, self.log_text())
        log = self.log_text()
        self.assertIn("id 842", log)
        self.assertIn("its title names Darni", log)
        self.assertNotIn("id 840", log)
        self.assertNotIn("id 841", log)
        self.assert_tree_gone(1)

    # The input check (input_seen) knows the run's own app in front by the program the system says
    # it runs (running_program.py runs-own), never by `ps`'s name, argv[0], which the process
    # chooses (consistency REVIEW-f338f3b81-e0517acaa should 1).

    def front_process(self, program, argv0):
        """A process in front, running `program` and started under the name `argv0`."""
        front = subprocess.Popen([argv0, "300"], executable=str(program))
        self.addCleanup(front.wait)
        self.addCleanup(front.kill)
        self.wait_for("the process's name", lambda: subprocess.run(["ps", "-o", "comm=", "-p", str(front.pid)], capture_output=True,
                                                                   text=True).stdout.strip() == argv0)
        return front

    def attempts_program(self):
        program = self.work / "attempt-1" / "Darni.app" / "Contents" / "MacOS" / "ReArc"
        (program.parents[1] / "Info.plist").write_bytes(
            b'<?xml version="1.0" encoding="UTF-8"?>\n<plist version="1.0"><dict>'
            b"<key>CFBundleExecutable</key><string>ReArc</string></dict></plist>\n")
        return program

    def test_input_with_the_runs_own_copy_in_front_on_its_code_sign_clone_is_the_self_tests(self):
        """The 2819 false alarm 2 for the input check: the attempt's copy, its program named by its
        code-sign clone (a hard link outside the attempt folder) and argv[0] no path, is the run's
        own app: the same file with the file's CDHash. Its clicks stop nothing."""
        self.reach_build(1)
        app = self.reach_selftest(1)
        program = self.attempts_program()
        clone = self.dir / "X" / "com.rearc.browser.code_sign_clone" / "code_sign_clone.Ab12Cd" / "Darni.app.bundle" / "Contents" / "MacOS" / "ReArc"
        clone.parent.mkdir(parents=True)
        os.link(program, clone)
        front = self.front_process(clone, "ReArc")
        os.stat(clone)
        self.set_state(f"100 200000 5 0 {front.pid} Darni")
        time.sleep(1)
        self.assertNotIn("STOP", self.log_text())
        self.assertTrue(alive(app))
        # A key press still stops it: the self-test never posts one.
        self.set_state(f"100 100 10 0 {front.pid} Darni")
        self.wait_for("the stop", lambda: "STOPPED attempt 1" in self.log_text())
        self.assertIn("STOP attempt 1: event type 10 100 ms ago (the self-test moves none), Darni in front", self.log_text())
        self.assert_tree_gone(1)

    def test_input_with_a_foreign_process_in_front_whose_argv0_is_in_the_attempt_folder_stops_the_run(self):
        """A process that chose the attempt's program as its argv[0]: the same build in another file
        (the same CDHash). Not the run's own: the person's input in it stops the run."""
        self.reach_build(1)
        app = self.reach_selftest(1)
        program = self.attempts_program()
        other = self.dir / "elsewhere" / "Darni.app" / "Contents" / "MacOS" / "ReArc"
        other.parent.mkdir(parents=True)
        shutil.copy(self.dir / "sleeper", other)
        front = self.front_process(other, str(program))
        self.set_state(f"100 200000 5 0 {front.pid} Darni")
        self.wait_for("the stop", lambda: "STOPPED attempt 1" in self.log_text())
        self.assertIn("STOP attempt 1: input 100 ms ago with Darni in front", self.log_text())
        self.assert_tree_gone(1)
        self.assertFalse(alive(app))

    def upgrade_tmp(self, attempt=1):
        """The folder the guard made for this attempt's upgrade checks, as the step was told."""
        return Path((self.dir / f"upgrade-tmp-attempt-{attempt}").read_text().strip())

    def previous_copy(self, work, build, name="ReArc.app", inside=None):
        """A copy as upgrade-bundles.sh makes it: <inside>/<work>/previous-app-<build>/<name>;
        in the attempt's own folder for the upgrade checks unless another is given."""
        copy = (inside or self.upgrade_tmp()) / work / f"previous-app-{build}" / name
        (copy / "Contents" / "MacOS").mkdir(parents=True)
        return copy.resolve()

    def name_copies(self, *lines):
        """The step names its copies, as upgrade-bundles.sh does before it signs and starts one.
        A copy's window comes seconds after its name; here, after the guard's next look."""
        with open(self.work / "attempt-1.prompt-own-apps", "a") as names:
            names.write("".join(f"{line}\n" for line in lines))
        self.looks(1.5)

    def test_a_program_in_the_temporary_folder_that_is_no_named_copy_is_not_excused(self):
        # Security's narrowing: only the exact copies the upgrade checks made, never all of TMPDIR.
        self.added = []
        self.reach_build(1)
        self.reach_selftest(1)
        self.watching()
        named = self.previous_copy("rearc-upgrade.Ab12Cd", "2565")
        other = self.previous_copy("someone-elses-qa.Zz99", "2565", inside=self.dir / "tmp")   # the same shape, never named
        self.name_copies(named)
        self.add_window(window_fakes.window(830, "Darni", "Darni", exe=str(named / "Contents" / "MacOS" / "ReArc")))
        self.looks()
        self.assertNotIn("PROMPT attempt", self.log_text())
        self.add_window(window_fakes.window(831, "Darni", "Darni", exe=str(other / "Contents" / "MacOS" / "ReArc")))
        self.assertEqual(self.guard.wait(timeout=20), 77, self.log_text())
        log = self.log_text()
        self.assertIn("id 831", log)
        self.assertNotIn("id 830", log)
        self.assert_tree_gone(1)

    def test_a_named_copy_outside_the_attempts_own_upgrade_folder_is_not_excused(self):
        # Another run's copy: the same shape, in the temporary folder, and named. It is not this attempt's.
        self.added = []
        self.reach_build(1)
        self.reach_selftest(1)
        self.watching()
        mine = self.upgrade_tmp()
        self.assertRegex(str(mine), r"/rearc-guard-upgrade\.[^/]+$")
        self.assertTrue(mine.is_dir() and mine == mine.resolve() and str(mine).startswith(str((self.dir / "tmp").resolve()) + "/"))
        elsewhere = self.previous_copy("rearc-upgrade.Other", "2565", inside=self.dir / "tmp")
        self.name_copies(elsewhere)
        self.assertEqual(self.log_text().count(f"not excused: {elsewhere}\n"), 1)
        self.add_window(window_fakes.window(860, "Darni", "Darni", exe=str(elsewhere / "Contents" / "MacOS" / "ReArc")))
        self.assertEqual(self.guard.wait(timeout=20), 77, self.log_text())
        self.assertIn("id 860", self.log_text())
        self.assertFalse(mine.exists(), "the guard removes the folder it made")

    def test_a_named_copy_reached_through_a_linked_folder_is_not_excused(self):
        # Security's review of f22140812..7b9335b30: the line itself is no link, its
        # previous-app-<build> folder is, to the folder the person's own app is in.
        self.added = []
        self.reach_build(1)
        self.reach_selftest(1)
        self.watching()
        applications = (self.dir / "Applications").resolve()             # stands for /Applications
        persons = applications / "ReArc.app"
        (persons / "Contents" / "MacOS").mkdir(parents=True)
        work = self.upgrade_tmp() / "rearc-upgrade.Ab12Cd"
        work.mkdir()
        (work / "previous-app-1").symlink_to(applications)
        through_parent = work / "previous-app-1" / "ReArc.app"
        self.assertTrue(through_parent.is_dir() and not through_parent.is_symlink(), "a folder, and no link itself")
        # The work folder a link: the shape is elsewhere, outside the attempt's folder.
        outside = self.dir / "tmp" / "outside"
        self.previous_copy("x", "7", inside=outside).parent.parent.rename(outside / "work")
        (self.upgrade_tmp() / "rearc-upgrade.Linked").symlink_to(outside / "work")
        through_work = self.upgrade_tmp() / "rearc-upgrade.Linked" / "previous-app-7" / "ReArc.app"
        self.assertTrue(through_work.is_dir())
        self.name_copies(through_parent, through_work)
        log = self.log_text()
        for refused in [through_parent, through_work]:
            self.assertEqual(log.count(f"not excused: {refused}\n"), 1, refused)
        self.add_window(window_fakes.window(861, "Darni", "Darni", exe=str(persons / "Contents" / "MacOS" / "ReArc")))
        self.assertEqual(self.guard.wait(timeout=20), 77, self.log_text())
        log = self.log_text()
        self.assertIn("id 861", log)
        self.assertIn("its title names Darni", log)
        self.assertTrue(persons.is_dir(), "what a link pointed at is never removed with the guard's folder")
        self.assertTrue((outside / "work" / "previous-app-7" / "ReArc.app").is_dir())

    def test_a_link_to_a_copy_inside_the_attempts_folder_names_that_copy(self):
        self.added = []
        self.reach_build(1)
        self.reach_selftest(1)
        self.watching()
        copy = self.previous_copy("rearc-upgrade.Ab12Cd", "2565")
        alias = self.dir / "tmp" / "alias.app"
        alias.symlink_to(copy)
        self.name_copies(alias)
        self.assertNotIn("not excused", self.log_text())
        self.add_window(window_fakes.window(862, "Darni", "Darni", exe=str(copy / "Contents" / "MacOS" / "ReArc")))
        self.looks()
        self.assertNotIn("PROMPT attempt", self.log_text())
        self.finish(0)

    def test_a_copy_running_from_the_attempts_upgrade_folder_is_stopped_with_the_run(self):
        # LaunchServices starts a copy of the previous release: it is no child of the step and
        # its program is not in the attempt's folder. It is in the folder the guard made.
        self.added = []
        self.reach_build(1)
        self.reach_selftest(1)
        self.watching()
        copy = self.previous_copy("rearc-upgrade.Ab12Cd", "2565")
        program = copy / "Contents" / "MacOS" / "ReArc"
        shutil.copy(self.dir / "sleeper", program)
        running = subprocess.Popen([str(program), "300"], start_new_session=True)
        self.addCleanup(lambda: (running.poll() is None and running.kill(), running.wait()))
        self.name_copies(copy)
        self.add_window(window_fakes.local_network_prompt(number=512400))
        self.assertEqual(self.guard.wait(timeout=20), 77, self.log_text())
        self.assertIn(f"stopping {running.pid} {program}", self.log_text())
        self.wait_for("the copy's end", lambda: running.poll() is not None, timeout=10)
        self.assertFalse(self.upgrade_tmp().exists(), "and the folder is removed once it has gone")

    def test_only_a_copy_of_the_shape_the_upgrade_checks_make_is_taken(self):
        self.added = []
        self.reach_build(1)
        self.reach_selftest(1)
        self.watching()
        tmp = (self.dir / "tmp").resolve()
        mine = self.upgrade_tmp()
        loose = mine / "loose" / "Darni.app"                             # an app, in no previous-app-<build> folder
        (loose / "Contents" / "MacOS").mkdir(parents=True)
        deep = mine / "a" / "b" / "previous-app-2565" / "ReArc.app"      # the shape, one folder too deep
        (deep / "Contents" / "MacOS").mkdir(parents=True)
        gone = mine / "rearc-upgrade.Gone" / "previous-app-2565" / "ReArc.app"       # the shape, and not there
        link = mine / "rearc-upgrade.Link" / "previous-app-2565" / "ReArc.app"       # the shape, and a link to another app
        link.parent.mkdir(parents=True)
        link.symlink_to(loose)
        self.name_copies(tmp, mine, "/", "/Applications/ReArc.app", loose, deep, gone, link,
                         f"{mine}/x/../rearc-upgrade.Link/previous-app-2565/ReArc.app", "relative/previous-app-1/ReArc.app")
        self.add_window(window_fakes.window(840, "Finder", "Downloads"))
        self.looks()
        log = self.log_text()
        for refused in [tmp, mine, "/Applications/ReArc.app", loose, deep, gone, link]:
            self.assertEqual(log.count(f"not excused: {refused}\n"), 1, f"{refused}: said once")
        self.assertNotIn("PROMPT attempt", log)
        # None of them excuses anything: a window of a program in the temporary folder stops the run.
        self.add_window(window_fakes.window(841, "Darni", "Darni", exe=str(loose / "Contents" / "MacOS" / "ReArc")))
        self.assertEqual(self.guard.wait(timeout=20), 77, self.log_text())
        self.assertIn("id 841", self.log_text())

    def test_a_prompt_owners_window_inside_a_named_copy_still_stops_it(self):
        self.added = []
        self.reach_build(1)
        self.reach_selftest(1)
        self.watching()
        copy = self.previous_copy("rearc-upgrade.Ab12Cd", "2565")
        self.name_copies(copy)
        self.add_window(window_fakes.window(850, "Little Snitch Agent", "", exe=str(copy / "Contents" / "MacOS" / "Little Snitch Agent")))
        self.assertEqual(self.guard.wait(timeout=20), 77, self.log_text())
        self.assertIn("owned by Little Snitch Agent", self.log_text())

    def test_the_guard_excuses_no_folder_by_itself_but_the_attempts(self):
        code = [line for line in GUARD.read_text().splitlines() if not line.lstrip().startswith("#")]
        compares = [line for line in code if "compare --before" in line]
        self.assertEqual(len(compares), 1)
        self.assertIn('--own-app "$dir" ${OWN_APPS[@]+"${OWN_APPS[@]}"}', compares[0])
        self.assertNotIn("TMPDIR", compares[0])
        self.assertEqual([line.strip() for line in code if "OWN_APPS+=" in line], ['OWN_APPS+=(--own-app "$real")'],
                         "the resolved path is the one excused, never the line as written")
        release = RELEASE.read_text()
        self.assertIn('[[ -z ${SCREEN_RUN_UPGRADE_TMP:-} ]] || upgrade_check+=(TMPDIR="$SCREEN_RUN_UPGRADE_TMP")', release)
        self.assertIn('[[ -z ${SCREEN_RUN_PROMPT_OWN_APPS:-} ]] || upgrade_check+=(REARC_UPGRADE_COPY_LIST="$SCREEN_RUN_PROMPT_OWN_APPS")', release)
        for check in ['check-upgrade.sh" "$APP" "$PREVIOUS_APP"', 'check-upgrade-data.py" "$PREVIOUS_APP" "$APP"',
                      'check-upgrade-data.py" --profile "$profile" "$APP"']:
            self.assertIn('"${upgrade_check[@]}" "$SHELL_DIR/scripts/release/' + check, release)

    def test_a_prompt_owners_window_inside_the_runs_folder_still_stops_it(self):
        self.added = []
        self.reach_build(1)
        self.reach_selftest(1)
        self.watching()
        inside = (self.work / "attempt-1" / "Darni.app" / "Contents" / "Helpers" / "SecurityAgent").resolve()
        self.add_window(window_fakes.window(820, "SecurityAgent", "", exe=str(inside)))
        self.assertEqual(self.guard.wait(timeout=20), 77, self.log_text())
        self.assertIn("owned by SecurityAgent", self.log_text())

    def test_after_the_step_removed_its_look_nothing_is_watched(self):
        self.added = []
        self.reach_build(1)
        self.reach_selftest(1)
        self.watching()
        (self.dir / "drop-look").touch()
        self.wait_for("the end of the watch", lambda: "PROMPT WATCH off" in self.log_text())
        self.add_window(window_fakes.local_network_prompt(number=512400))
        self.looks()
        self.assertNotIn("PROMPT attempt", self.log_text())
        self.finish(0)

    def test_windows_that_can_no_longer_be_looked_at_stop_the_run(self):
        self.reach_build(1)
        self.reach_selftest(1)
        self.watching()
        tmp = self.windows.with_suffix(".tmp")
        window_fakes.write_list(tmp, window_fakes.desktop() + [window_fakes.local_network_prompt()], titles_readable=False)
        tmp.replace(self.windows)
        self.assertEqual(self.guard.wait(timeout=20), 3, self.log_text())
        log = self.log_text()
        self.assertIn("PROMPT attempt 1: the windows could not be looked at (status 3); stopping the run", log)
        self.assertIn("the title rule would check nothing", log)
        self.assert_tree_gone(1)
        self.assertFalse((self.work / "attempt-2").exists())

    def test_a_stop_for_input_starts_again_with_a_new_look(self):
        self.added = []
        self.reach_build(1)
        self.reach_selftest(1)
        first = self.watching(1)
        self.set_state(f"100 100 10 0 {os.getpid()} Telegram")
        self.wait_for("the stop", lambda: "STOPPED attempt 1" in self.log_text())
        self.assertFalse(first.exists(), "the stopped attempt's look is removed")
        (self.dir / "go").unlink()
        self.set_state(AWAY.format(front=os.getpid()))
        self.reach_build(2)
        self.reach_selftest(2)
        self.wait_for("attempt 2's looks", lambda: self.log_text().count("PROMPT WATCH on") == 2)
        self.assertTrue((self.work / "attempt-2.prompt-look.json").exists())
        self.finish(0)

    # Point 3, the app in front: which apps show prompts is the prompt watch's list.

    def check(self, front_name, front_pid=None, guard=GUARD):
        """The check before a step (`screen-run-guard.sh STEP`), with this app in front."""
        self.set_state(AWAY.format(front=front_pid or os.getpid()).replace("Terminal", front_name))
        log = self.dir / "check.log"
        log.write_text("")
        env = {**os.environ, "SCREEN_GUARD_PROBE": str(self.dir / "probe"), "SCREEN_GUARD_GATE": str(self.gate), "SCREEN_GUARD_LOG": str(log)}
        result = subprocess.run([str(guard), "self-test"], env=env, capture_output=True, text=True, timeout=30)
        return result.returncode, log.read_text()

    def test_every_prompt_owner_in_front_stops_the_guard(self):
        spec = importlib.util.spec_from_file_location("prompt_window_watch", window_fakes.WATCH)
        watch = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(watch)
        self.assertEqual(len(watch.PROMPT_OWNERS), 6)
        for name in [*watch.PROMPT_OWNERS, "Little Snitch Network Monitor", "loginwindow", "ScreenSaverEngine"]:
            status, log = self.check(name)
            self.assertNotEqual(status, 0, name)
            self.assertIn(f"CHECK before the self-test: {name} is in front", log)
        for name in ["Terminal", "Darni", "Finder"]:
            status, log = self.check(name)
            self.assertEqual(status, 0, f"{name}: {log}")
            self.assertIn(f"CHECK before the self-test: ok idle 200 s, front {name}", log)

    def test_a_prompt_owner_is_known_by_its_program_when_macos_shows_another_name(self):
        program = self.dir / "coreautha"
        shutil.copy(self.dir / "sleeper", program)
        front = subprocess.Popen([str(program), "30"])
        self.addCleanup(lambda: (front.kill(), front.wait()))
        status, log = self.check("Authentifizierung", front.pid)
        self.assertNotEqual(status, 0, log)
        self.assertIn("CHECK before the self-test: Authentifizierung is in front", log)

    def test_the_guard_keeps_no_list_of_its_own(self):
        code = GUARD.read_text()
        self.assertIn('python3 -I "$PROMPT_WATCH" is-prompt-owner "$fname"', code)
        self.assertIn("    loginwindow|ScreenSaverEngine)\n", code)
        for name in ["SecurityAgent", "coreautha", "UserNotificationCenter", "CoreServicesUIAgent", "universalAccessAuthWarn"]:
            self.assertNotIn(name, code, "a second list of prompt owners")

    def test_a_guard_that_cannot_ask_the_watch_does_not_say_ok(self):
        alone = self.dir / "alone" / "screen-run-guard.sh"
        alone.parent.mkdir()
        shutil.copy(GUARD, alone)
        status, log = self.check("Terminal", guard=alone)
        self.assertNotEqual(status, 0, log)
        self.assertIn("the prompt watch could not say whether Terminal shows prompts", log)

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
