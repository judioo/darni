"""running_program.py, what a running process runs as the kernel says it, on programs this test
builds and starts itself: no window, no other app's process. They show what the 2819 nightly
met (docs/releases/2819/rc/GATE-FIX-BRIEF.md). Chromium's code-sign clone gives a running
program a second name (a hard link), and proc_pidpath names whichever name was looked up last.
A name the process chose (argv[0]) is never its program."""
import importlib.util
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import time
import unittest

import git_isolation  # first: no GIT_DIR or the like reaches the git this test runs

SCRIPT = Path(__file__).resolve().parents[1] / "running_program.py"
spec = importlib.util.spec_from_file_location("darni_running_program", SCRIPT)
program = importlib.util.module_from_spec(spec)
spec.loader.exec_module(program)

CLANG = "/usr/bin/clang"


def developer_tools():
    """/usr/bin/clang without the install prompt: only when the developer tools are there."""
    found = subprocess.run(["/usr/bin/xcode-select", "-p"], capture_output=True, text=True)
    return found.returncode == 0 and os.path.isdir(found.stdout.strip())


@unittest.skipUnless(developer_tools(), "needs the developer tools to build a signed program")
class AProgramWithTwoNames(unittest.TestCase):
    """A bundle's main program, started from the bundle, with a hard link to it in a clone folder,
    as code_sign_clone_manager.mm makes one at every Darni start."""

    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(prefix="darni-running-program-")
        self.addCleanup(self.temp.cleanup)
        root = Path(self.temp.name).resolve()
        self.app = root / "attempt-1" / "Darni.app"
        (self.app / "Contents" / "MacOS").mkdir(parents=True)
        (self.app / "Contents" / "Info.plist").write_bytes(
            b'<?xml version="1.0" encoding="UTF-8"?>\n<plist version="1.0"><dict>'
            b"<key>CFBundleExecutable</key><string>ReArc</string>"
            b"<key>CFBundleIdentifier</key><string>com.rearc.browser</string></dict></plist>\n")
        self.exe = self.app / "Contents" / "MacOS" / "ReArc"
        source = root / "wait.c"
        source.write_text("#include <unistd.h>\nint main(void) { sleep(60); return 0; }\n")
        subprocess.run([CLANG, "-o", str(self.exe), str(source)], check=True, capture_output=True)
        self.clone = root / "X" / "com.rearc.browser.code_sign_clone" / "code_sign_clone.Ab12Cd" / "Darni.app.bundle" / "Contents" / "MacOS" / "ReArc"
        self.clone.parent.mkdir(parents=True)
        # The same build elsewhere: another file with the same code (the same CDHash).
        self.other = root / "elsewhere" / "Darni.app" / "Contents" / "MacOS" / "ReArc"
        self.other.parent.mkdir(parents=True)
        shutil.copyfile(self.exe, self.other)
        self.other.chmod(0o755)

    def start(self, path, argv0=None):
        child = subprocess.Popen([argv0 or str(path)], executable=str(path))
        self.addCleanup(child.wait)
        self.addCleanup(child.kill)
        deadline = time.monotonic() + 5
        while program.program_path(child.pid) in (None, sys.executable) and time.monotonic() < deadline:
            time.sleep(0.01)
        return child

    def test_the_path_is_the_name_looked_up_last(self):
        child = self.start(self.exe)
        self.assertEqual(program.program_path(child.pid), str(self.exe))
        os.link(self.exe, self.clone)
        os.stat(self.clone)
        self.assertEqual(program.program_path(child.pid), str(self.clone), "the clone's name, outside the attempt folder")
        os.stat(self.exe)
        self.assertEqual(program.program_path(child.pid), str(self.exe), "and back")

    def test_the_clones_name_is_the_same_file_and_the_same_code(self):
        child = self.start(self.exe)
        os.link(self.exe, self.clone)
        os.stat(self.clone)
        path = program.program_path(child.pid)
        self.assertEqual(path, str(self.clone))
        self.assertEqual(program.main_executable(str(self.app)), str(self.exe))
        self.assertTrue(program.runs_the_file(child.pid, path, str(self.exe)))
        running = program.running_cdhash(child.pid)
        self.assertRegex(running or "", r"\A[0-9a-f]{40}\Z")
        self.assertEqual(program.cdhashes_on_disk(str(self.exe)), frozenset({running}))

    def test_the_same_code_in_another_file_is_not_the_file(self):
        child = self.start(self.other)
        self.assertEqual(program.running_cdhash(child.pid), next(iter(program.cdhashes_on_disk(str(self.exe)))),
                         "the same code")
        self.assertFalse(program.runs_the_file(child.pid, program.program_path(child.pid), str(self.exe)), "another file")

    def test_a_name_the_process_chose_is_not_its_program(self):
        # Another program started with argv[0] inside the attempt folder: ps prints that name.
        child = self.start(self.other, argv0=str(self.exe))
        shown = subprocess.run(["/bin/ps", "-o", "comm=", "-p", str(child.pid)], capture_output=True, text=True).stdout.strip()
        self.assertEqual(shown, str(self.exe))
        self.assertEqual(program.program_path(child.pid), str(self.other))
        self.assertFalse(program.runs_the_file(child.pid, program.program_path(child.pid), str(self.exe)))
        # The same code (a copy of the same build), so only the file tells them apart: `path` is
        # the system's path for the process's program, never a name the process gave.
        self.assertEqual(program.running_cdhash(child.pid), next(iter(program.cdhashes_on_disk(str(self.exe)))))

    def test_a_program_that_changed_after_its_start_is_not_its_files_code(self):
        child = self.start(self.exe)
        os.link(self.exe, self.clone)
        self.assertTrue(program.runs_the_file(child.pid, str(self.clone), str(self.exe)))
        self.assertFalse(program.runs_the_file(child.pid, str(self.clone), str(self.exe), running_cdhash=lambda pid: None),
                         "no CDHash, no answer")
        self.assertFalse(program.runs_the_file(child.pid, str(self.clone), str(self.exe), cdhashes_on_disk=lambda path: frozenset()))


    # The command line (consistency REVIEW-f338f3b81-e0517acaa, should 1): the one reader of a
    # process's program for the shell scripts (screen-run-guard.sh, qa-send-link.sh).

    def program_read(self, child, name):
        """`program PID` until it prints `name`: a second reader can see the other name of a hard
        link for a moment after a lookup (seen here: up to about 0.3 s)."""
        printed = set()
        for attempt in range(20):
            os.stat(name)
            time.sleep(0.05 * attempt)
            ran = command("program", child.pid)
            self.assertEqual(ran.returncode, 0, ran.stderr)
            printed.add(ran.stdout)
            if ran.stdout == f"{name}\n":
                return printed
        self.fail(f"program never printed {name}: {printed}")

    def test_the_command_line_prints_the_program_the_system_names(self):
        child = self.start(self.exe, argv0="ReArc")
        os.link(self.exe, self.clone)
        printed = self.program_read(child, self.clone) | self.program_read(child, self.exe)
        self.assertLessEqual(printed, {f"{self.clone}\n", f"{self.exe}\n"}, "one of its names, never argv[0]")

    def test_the_runs_own_copy_on_its_clone_is_its_own(self):
        # Started from the attempt folder, named by its clone, argv[0] no path: as in the 2819 stop.
        child = self.start(self.exe, argv0="ReArc")
        os.link(self.exe, self.clone)
        attempt = str(self.app.parent)
        # By the clone's name: not inside the attempt folder, the same file with its CDHash.
        self.assertFalse(program.inside(str(self.clone), [attempt]))
        self.assertTrue(program.runs_own(child.pid, str(self.clone), [attempt]))
        self.assertTrue(program.runs_own(child.pid, str(self.clone), [str(self.app)]))
        self.assertFalse(program.runs_own(child.pid, str(self.clone), [attempt], running_cdhash=lambda pid: None),
                         "no CDHash, not own")
        # The command line, whichever name the system gives at its read.
        for own in (self.app, self.app.parent):
            for name in (self.clone, self.exe):
                with self.subTest(own=own, name=name):
                    self.program_read(child, name)
                    ran = command("runs-own", child.pid, own)
                    self.assertEqual(ran.returncode, 0, ran.stderr)
        # Not the run's own when the own app named is another.
        self.assertEqual(command("runs-own", child.pid, self.other.parents[2]).returncode, 1)

    def test_a_foreign_process_whose_argv0_is_in_the_attempt_folder_is_not_its_own(self):
        # The same build in another file (the same CDHash), its argv[0] the attempt's program.
        child = self.start(self.other, argv0=str(self.exe))
        for own in (self.app, self.app.parent):
            with self.subTest(own=own):
                self.assertEqual(command("runs-own", child.pid, own).returncode, 1)
        # Its own clone (a hard link of its file) is no better.
        other_clone = self.clone.parents[4] / "code_sign_clone.Zz98Yy" / "Darni.app.bundle" / "Contents" / "MacOS" / "ReArc"
        other_clone.parent.mkdir(parents=True)
        os.link(self.other, other_clone)
        self.assertFalse(program.runs_own(child.pid, str(other_clone), [str(self.app.parent)]))
        self.program_read(child, other_clone)
        self.assertEqual(command("runs-own", child.pid, self.app.parent).returncode, 1)

def command(*arguments):
    return subprocess.run([sys.executable, "-I", str(SCRIPT), *map(str, arguments)], capture_output=True, text=True, timeout=30)


class CommandLine(unittest.TestCase):
    def test_no_process_has_no_program_and_is_nothing_own(self):
        for pid in (0x3FFFFFF0, 999999):
            with self.subTest(pid=pid):
                ran = command("program", pid)
                self.assertEqual((ran.returncode, ran.stdout), (1, ""))
                self.assertIn(f"process {pid}", ran.stderr)
                self.assertEqual(command("runs-own", pid, "/Applications").returncode, 1)

    def test_wrong_usage(self):
        for arguments in ((), ("program",), ("program", "abc"), ("program", "0"), ("program", "-1"), ("program", "1", "2"),
                          ("runs-own", "1"), ("runs-own", "x", "/tmp"), ("runs-own", "1", "relative/Darni.app"), ("what", "1")):
            with self.subTest(arguments=arguments):
                ran = command(*arguments)
                self.assertEqual((ran.returncode, ran.stdout), (64, ""), ran.stderr)
                self.assertIn("usage", ran.stderr)

    def test_a_name_an_empty_read_or_a_parenthesised_name_is_never_own(self):
        apps = [str(Path(__file__).resolve().parents[1])]
        never = lambda *a: self.fail("nothing is read for a name")
        for path in (None, "", "(ReArc)", "ReArc", "tests/test_running_program.py", "./x"):
            with self.subTest(path=path):
                self.assertFalse(program.runs_own(7, path, apps, running_cdhash=never, cdhashes_on_disk=never, file_identity=never))
        self.assertTrue(program.runs_own(7, str(Path(__file__).resolve()), apps), "a path inside an own folder")
        self.assertFalse(program.runs_own(7, str(Path(__file__).resolve()), []), "no own app, nothing own")


class OneReader(unittest.TestCase):
    """Consistency REVIEW-f338f3b81-e0517acaa should 2: one reader of a process's program for every
    script. Only running_program.py calls proc_pidpath; the shell scripts run its command line."""

    SCRIPTS = SCRIPT.parents[1]

    def code(self, path):
        return [line for line in (self.SCRIPTS / path).read_text(encoding="utf-8").splitlines() if not line.lstrip().startswith("#")]

    def test_only_running_program_reads_proc_pidpath(self):
        listed = git_isolation.run(["git", "-C", str(self.SCRIPTS), "ls-files", "-z", "--", "*.sh", "*.py", "*.zsh"],
                                   capture_output=True, text=True, check=True).stdout
        paths = sorted(path for path in listed.split("\0") if path and "/tests/" not in f"/{path}")
        self.assertIn("release/running_program.py", paths)
        readers = sorted(path for path in paths if any("proc_pidpath(" in line for line in self.code(path)))
        self.assertEqual(readers, ["release/running_program.py"])

    def test_the_onscreen_check_allows_a_darni_only_by_its_verified_program(self):
        # Could 2: applescript/onscreen-check.sh allowed a run when `ps -o comm=` (argv[0]) of
        # every Darni was under the QA app.
        code = "\n".join(self.code("applescript/onscreen-check.sh"))
        self.assertNotIn("comm=", code)
        self.assertIn('"$RUNNING_PROGRAM" runs-own', code)

    def test_the_shell_scripts_run_its_command_line(self):
        for path, uses in (("release/screen-run-guard.sh", ('"$RUNNING_PROGRAM" program', '"$RUNNING_PROGRAM" runs-own')),
                           ("release/qa-send-link.sh", ('"$RUNNING_PROGRAM" program',))):
            code = "\n".join(self.code(path))
            for use in uses:
                with self.subTest(script=path, use=use):
                    self.assertIn(use, code)
            self.assertIn('RUNNING_PROGRAM="$(', code, path)


class Reads(unittest.TestCase):
    def test_a_path_that_comes_back_empty_is_read_again_three_times(self):
        reads, sleeps = [None, "", None, "/x/Darni.app/Contents/MacOS/ReArc"], []
        self.assertEqual(program.program_path_read_again(7, read=lambda pid: reads.pop(0), sleep=sleeps.append),
                         "/x/Darni.app/Contents/MacOS/ReArc")
        self.assertEqual(sleeps, [0.05, 0.05, 0.05])
        sleeps.clear()
        self.assertIsNone(program.program_path_read_again(7, read=lambda pid: None, sleep=sleeps.append))
        self.assertEqual(sleeps, [0.05, 0.05, 0.05], "3 times and no more")
        sleeps.clear()
        self.assertEqual(program.program_path_read_again(7, read=lambda pid: "/bin/sleep", sleep=sleeps.append), "/bin/sleep")
        self.assertEqual(sleeps, [])

    def test_one_loop_reads_again_until_a_value_will_do(self):
        # Consistency REVIEW-f338f3b81-e0517acaa could 1: program_path_read_again (until not empty)
        # and owner-data-watch.py's ran_throughout (until it equals the first look's) share it.
        reads, sleeps = ["/a", "/b", "/c"], []
        self.assertEqual(program.read_again(lambda: reads.pop(0), lambda value: value == "/b", sleep=sleeps.append), "/b")
        self.assertEqual(sleeps, [0.05, 0.05], "the pause before each read")
        sleeps.clear()
        self.assertIsNone(program.read_again(lambda: "/a", lambda value: value == "/b", sleep=sleeps.append))
        self.assertEqual(sleeps, [0.05, 0.05, 0.05], "3 times and no more")

    def test_the_loop_takes_its_own_count_and_pause(self):
        # Consistency 436f85ef6: the prompt watch's second looks (2, 0.25 s apart) go through the same loop.
        reads, sleeps = [1, 2, 3], []
        self.assertIsNone(program.read_again(lambda: reads.pop(0), lambda value: value == 9, sleep=sleeps.append,
                                             times=2, pause=0.25))
        self.assertEqual(sleeps, [0.25, 0.25], "2 times and no more, 0.25 s before each")
        self.assertEqual(reads, [3])
        sleeps.clear()
        self.assertEqual(program.read_again(lambda: 9, lambda value: value == 9, sleep=sleeps.append, times=2, pause=0.25), 9)
        self.assertEqual(sleeps, [0.25])


class Gone(unittest.TestCase):
    """running_program.gone: ESRCH from os.kill(pid, 0) only (security fc8968773). Signal 0 sends
    nothing; EPERM, another user's process, is there."""

    def test_a_reaped_child_is_gone_and_a_running_one_is_not(self):
        running = subprocess.Popen(["/bin/sleep", "30"])
        try:
            self.assertFalse(program.gone(running.pid))
        finally:
            running.kill()
            running.wait()
        self.assertTrue(program.gone(running.pid))

    def test_a_process_of_another_user_is_not_gone(self):
        self.assertFalse(program.gone(1), "launchd answers EPERM: it is there")

    def test_a_number_that_is_no_pid_is_not_gone(self):
        self.assertFalse(program.gone(-1), "kill(-1, 0) names every process, not one that ended")
        self.assertFalse(program.gone("38843"), "only a number is asked")

    def test_what_is_not_a_process_or_a_signed_file(self):
        self.assertIsNone(program.program_path(0x3FFFFFF0))
        self.assertIsNone(program.running_cdhash(0x3FFFFFF0))
        self.assertEqual(program.cdhashes_on_disk("/etc/hosts"), frozenset())
        self.assertEqual(program.cdhashes_on_disk("/no/such/file"), frozenset())
        self.assertIsNone(program.file_identity("/no/such/file"))
        self.assertIsNone(program.file_identity("/etc"), "a link (/etc is one) or a folder is no plain file")
        self.assertIsNone(program.main_executable("/no/such.app"))

    def test_every_slice_of_a_universal_file(self):
        found = program.cdhashes_on_disk("/bin/sleep")
        for arch in ("x86_64", "arm64e"):
            shown = subprocess.run(["/usr/bin/codesign", "-dvvv", "--arch", arch, "/bin/sleep"], capture_output=True, text=True).stderr
            cdhash = next(line[7:] for line in shown.splitlines() if line.startswith("CDHash="))
            self.assertIn(cdhash, found, arch)
        child = subprocess.Popen(["/bin/sleep", "30"])
        self.addCleanup(child.wait)
        self.addCleanup(child.kill)
        self.assertIn(program.running_cdhash(child.pid), found)


if __name__ == "__main__":
    unittest.main()
