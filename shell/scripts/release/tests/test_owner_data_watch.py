"""owner-data-watch.py (security QD-01) on folders of the test's own that look like a person's
Darni folder. The real folder is never read here: every run names its folder."""
import importlib.util
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest import mock

SCRIPT = Path(__file__).resolve().parents[1] / "owner-data-watch.py"
spec = importlib.util.spec_from_file_location("owner_data_watch", SCRIPT)
watch = importlib.util.module_from_spec(spec)
spec.loader.exec_module(watch)


class Folder(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(prefix="darni-owner-watch-")
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name).resolve()
        self.folder = self.root / "ReArc"
        (self.folder / "Chromium" / "Default").mkdir(parents=True)
        (self.folder / "Favicons").mkdir()
        (self.folder / "sidebar.json").write_text('{"spaces":[]}')
        (self.folder / "window-session.json").write_text('{"windows":[]}')
        (self.folder / "sync-state.json").write_text('{"enabled":false}')
        (self.folder / "debugger.log").write_text("2026-12-03T18:01:02Z debugger attach extension=abc tab=T session=1\n")
        (self.folder / "Chromium" / "Local State").write_text("state")
        (self.folder / "Chromium" / "Default" / "Cookies").write_text("cookies")
        for path in self.folder.rglob("*"):
            os.utime(path, (1_796_000_000, 1_796_000_000), follow_symlinks=False)
        self.before = self.root / "before.json"

    def held_by(self, pid):
        """The engine's own link in the profile folder: this process holds it."""
        link = self.folder / "Chromium" / "SingletonLock"
        if link.is_symlink():
            link.unlink()
        if pid is not None:
            link.symlink_to(f"Some-Mac.local-{pid}")

    def run_watch(self, *arguments):
        return subprocess.run([sys.executable, "-I", str(SCRIPT), *arguments], capture_output=True, text=True, timeout=60)

    def snapshot(self):
        result = self.run_watch("snapshot", "--out", str(self.before), "--folder", str(self.folder))
        self.assertEqual(result.returncode, 0, result.stderr)
        return result

    def compare(self, *more):
        return self.run_watch("compare", "--before", str(self.before), *more)


class WatchTests(Folder):
    def test_a_folder_left_alone_passes(self):
        first = self.snapshot()
        self.assertIn("first look", first.stdout)
        self.assertIn("6 name(s), 4 file(s)", first.stdout)
        self.assertEqual(self.before.stat().st_mode & 0o777, 0o600, "the digests are the person's alone to read")
        result = self.compare()
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn("owner data: PASS", result.stdout)
        self.assertIn("no Darni of the person's was running", result.stdout)
        self.assertFalse(self.before.exists(), "the first look is removed once it was compared")

    def test_what_happened_until_12_04_fails(self):
        self.snapshot()
        with open(self.folder / "debugger.log", "a") as log:
            log.write("2026-12-04T08:55:12Z debugger attach extension=hcpfgimmhnfcdifeelpokgedjohbkjmk tab=Q session=1\n")
        result = self.compare()
        self.assertEqual(result.returncode, 1)
        self.assertIn('owner data: FAIL', result.stdout)
        self.assertIn('"debugger.log" has other contents', result.stdout)
        self.assertNotIn("hcpfgimmhnfcdifeelpokgedjohbkjmk", result.stdout + result.stderr, "never a file's contents")
        self.assertNotIn("sidebar.json", result.stdout)

    def test_the_two_files_of_a_running_darni_are_reported_not_failed(self):
        self.held_by(os.getppid())      # a process that runs through the whole test
        self.snapshot()
        (self.folder / "window-session.json").write_text('{"windows":[]}')       # the same bytes, written again
        (self.folder / "sync-state.json").write_text('{"enabled":false,"token":1}')
        result = self.compare()
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn('NOTE "window-session.json" was written again with the same contents (14 bytes, at ', result.stdout)
        self.assertIn('NOTE "sync-state.json" has other contents (17 → 27 bytes, written at ', result.stdout)
        self.assertIn(f"the person's Darni (pid {os.getppid()}) ran from before the run to after it", result.stdout)
        self.assertIn("owner data: PASS", result.stdout)
        self.assertIn("2 of them with the same contents", result.stdout)

    def test_those_two_files_fail_when_no_darni_of_the_persons_was_running(self):
        self.snapshot()
        (self.folder / "window-session.json").write_text('{"windows":[1]}')
        result = self.compare()
        self.assertEqual(result.returncode, 1)
        self.assertIn('"window-session.json" has other contents', result.stdout)
        self.assertIn("no Darni of the person's was running", result.stdout)

    def test_those_two_files_fail_when_the_persons_darni_did_not_run_throughout(self):
        child = subprocess.Popen(["/bin/sleep", "30"])
        self.addCleanup(child.kill)
        self.held_by(child.pid)
        self.snapshot()
        child.kill()
        child.wait()
        (self.folder / "window-session.json").write_text('{"windows":[1]}')
        ended = self.compare("--keep")
        self.assertEqual(ended.returncode, 1)
        self.assertIn(f"the person's Darni (pid {child.pid}) ended during the run", ended.stdout)
        # Started again on the same profile: another process now holds it.
        self.held_by(os.getppid())
        again = self.compare()
        self.assertEqual(again.returncode, 1)
        self.assertIn("was started again during the run", again.stdout)

    def test_any_other_file_fails_even_beside_a_running_darni(self):
        self.held_by(os.getppid())
        self.snapshot()
        (self.folder / "window-session.json").write_text('{"windows":[1]}')
        (self.folder / "sidebar.json").write_text('{"spaces":[1]}')
        (self.folder / "scripting.log").write_text("new")
        result = self.compare()
        self.assertEqual(result.returncode, 1)
        self.assertIn('"sidebar.json" has other contents', result.stdout)
        self.assertIn('"scripting.log" is new', result.stdout)
        self.assertIn('NOTE "window-session.json"', result.stdout, "still said, and not among the failures")
        fail = next(line for line in result.stdout.splitlines() if "FAIL" in line)
        self.assertNotIn("window-session.json\" has", fail)

    def test_one_of_the_two_names_that_is_no_plain_file_fails(self):
        self.held_by(os.getppid())
        self.snapshot()
        (self.folder / "sync-state.json").unlink()
        (self.folder / "sync-state.json").symlink_to(self.folder / "sidebar.json")
        result = self.compare()
        self.assertEqual(result.returncode, 1)
        self.assertIn('"sync-state.json" is no longer the kind of thing it was', result.stdout)

    def test_what_is_inside_a_folder_is_not_judged(self):
        self.snapshot()
        (self.folder / "Chromium" / "Local State").write_text("other")
        (self.folder / "Favicons" / "example.png").write_text("icon")
        self.assertEqual(self.compare().returncode, 0)

    def test_a_first_look_that_cannot_be_read_decides_nothing(self):
        self.before.write_text("not json")
        result = self.compare()
        self.assertEqual(result.returncode, 2)
        self.assertIn("cannot be read", result.stderr)

    def test_wrong_usage(self):
        self.assertEqual(self.run_watch().returncode, 64)
        self.assertEqual(self.run_watch("compare").returncode, 64)


class NothingUnderTheEngineProfileIsOpenedTests(Folder):
    """Security's condition: the hashing opens top-level files only, never anything under Chromium/."""

    def test_only_plain_files_directly_in_the_folder_are_opened(self):
        (self.folder / "linked.json").symlink_to(self.folder / "Chromium" / "Local State")
        opened = []
        real = os.open

        def noting(path, flags, *rest, **named):
            opened.append(os.fspath(path))
            return real(path, flags, *rest, **named)

        with mock.patch.object(watch.os, "open", noting):
            first = watch.entries(str(self.folder))
        self.assertEqual(sorted(opened), sorted(str(self.folder / name) for name in
                                                ["debugger.log", "sidebar.json", "sync-state.json", "window-session.json"]))
        self.assertFalse(any("/Chromium" in path for path in opened))
        self.assertIsNone(first["Chromium"]["sha256"])
        self.assertFalse(first["Chromium"]["file"])
        self.assertIsNone(first["linked.json"]["sha256"], "a link is listed, never followed")

    def test_a_plain_file_named_as_the_engine_folder_is_not_opened_either(self):
        import shutil
        shutil.rmtree(self.folder / "Chromium")
        (self.folder / "Chromium").write_text("not a folder")
        with mock.patch.object(watch, "digest", side_effect=lambda path: self.assertNotIn("Chromium", path) or "d"):
            first = watch.entries(str(self.folder))
        self.assertTrue(first["Chromium"]["file"])
        self.assertIsNone(first["Chromium"]["sha256"])

    def test_the_owner_is_read_from_the_link_without_opening_anything(self):
        self.held_by(4242)
        with mock.patch.object(watch.os, "open", side_effect=AssertionError("opened a file")), \
                mock.patch("builtins.open", side_effect=AssertionError("opened a file")):
            self.assertEqual(watch.owner_process(str(self.folder), started=lambda pid: "Fri Dec  4 04:15:29 2026"),
                             {"pid": 4242, "started": "Fri Dec  4 04:15:29 2026"})
            self.assertIsNone(watch.owner_process(str(self.folder), started=lambda pid: None), "no such process")
        self.held_by(None)
        self.assertIsNone(watch.owner_process(str(self.folder)))
        for target, pid in [("Mac.local-99266", 99266), ("a-b-c-17", 17), ("nodash", None), ("host-", None), ("host-12x", None),
                            ("host-1", None), ("host-9999999999", None)]:
            self.assertEqual(watch.lock_holder(target), pid, target)


class AfterTheCopyHasGoneTests(Folder):
    """`--gone APP`: the last look waits for every process of the copy."""

    def test_the_copys_processes_are_those_inside_its_bundle_without_the_persons_darni(self):
        table = [(10, 1, "/tmp/qa/Darni.app/Contents/MacOS/ReArc --rearc-selftest"),
                 (11, 10, "/tmp/qa/Darni.app/Contents/Frameworks/Chromium Framework.framework/Helpers/Chromium Helper.app/Contents/MacOS/Chromium Helper"),
                 (20, 1, "/Applications/ReArc.app/Contents/MacOS/ReArc"),
                 (30, 1, "/tmp/qa/Darni.app.other/Contents/MacOS/ReArc"),
                 (40, 1, "python3 owner-data-watch.py compare --gone /tmp/qa/Darni.app")]
        self.assertEqual(watch.copy_processes("/tmp/qa/Darni.app", None, lambda: table), [10, 11])
        self.assertEqual(watch.copy_processes("/tmp/qa/Darni.app/", None, lambda: table), [10, 11])
        # The person's own copy at that very path, and its helpers, are not the copy under test.
        self.assertEqual(watch.copy_processes("/tmp/qa/Darni.app", {"pid": 10, "started": "x"}, lambda: table), [])

    def test_it_waits_and_says_who_is_left(self):
        seen = []

        def table():
            seen.append(1)
            return [(10, 1, "/tmp/qa/Darni.app/Contents/MacOS/ReArc")] if len(seen) < 3 else []

        self.assertEqual(watch.wait_until_gone("/tmp/qa/Darni.app", None, 30, table, sleep=lambda seconds: None), [])
        self.assertEqual(len(seen), 3)
        always = lambda: [(10, 1, "/tmp/qa/Darni.app/Contents/MacOS/ReArc")]
        self.assertEqual(watch.wait_until_gone("/tmp/qa/Darni.app", None, 0, always, sleep=lambda seconds: None), [10])

    def test_a_copy_still_running_fails_the_look(self):
        app = self.root / "Darni.app" / "Contents" / "MacOS"
        app.mkdir(parents=True)
        exe = app / "ReArc"
        exe.symlink_to("/bin/sleep")      # a copy of /bin/sleep is killed by the system; ps names the path it was started by
        child = subprocess.Popen([str(exe), "30"])
        self.addCleanup(child.wait)
        self.addCleanup(child.kill)
        self.snapshot()
        result = self.compare("--gone", str(self.root / "Darni.app"), "--timeout", "1")
        self.assertEqual(result.returncode, 1)
        self.assertIn(f"are still running 1 s after the run (pid {child.pid})", result.stdout)
        self.assertNotIn("PASS", result.stdout)
        child.kill()
        child.wait()
        self.snapshot()
        gone = self.compare("--gone", str(self.root / "Darni.app"), "--timeout", "5")
        self.assertEqual(gone.returncode, 0, gone.stdout + gone.stderr)
        self.assertIn("before and after the copy had gone", gone.stdout)


if __name__ == "__main__":
    unittest.main()
