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
