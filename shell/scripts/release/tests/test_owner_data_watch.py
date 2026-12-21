"""owner-data-watch.py (security QD-01) on folders of the test's own that look like a person's
Darni folder. The real folder is never read here: every run names its folder."""
import contextlib
import importlib.util
import io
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
    def test_a_link_at_the_first_looks_path_is_not_followed(self):
        # private_file.py, which the prompt-window watch writes its look with as well.
        elsewhere = self.root / "someone-elses-file.txt"
        elsewhere.write_text("not ours to write\n")
        self.before.symlink_to(elsewhere)
        self.snapshot()
        self.assertEqual(elsewhere.read_text(), "not ours to write\n")
        self.assertFalse(self.before.is_symlink())
        self.assertEqual(self.before.lstat().st_mode & 0o777, 0o600)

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
            self.assertEqual(watch.owner_process(str(self.folder), started=lambda pid: "Fri Dec  4 04:15:29 2026",
                                                 executable=lambda pid: "/Applications/ReArc.app/Contents/MacOS/ReArc",
                                                 cdhash=lambda pid: "12021a672434141206c0a393082460c0767d25c4"),
                             {"pid": 4242, "started": "Fri Dec  4 04:15:29 2026", "executable": "/Applications/ReArc.app/Contents/MacOS/ReArc",
                              "cdhash": "12021a672434141206c0a393082460c0767d25c4"})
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


# The journal save (security ruling 2026-12-07). The cases of the rule itself are files, read by
# this suite and by OwnerJournalSaveTests (swift test): fixtures/owner-journal, one folder a case.
CASES = Path(__file__).resolve().parent / "fixtures" / "owner-journal"
spec = importlib.util.spec_from_file_location("owner_journal_cases", CASES / "make-cases.py")
make_cases = importlib.util.module_from_spec(spec)
spec.loader.exec_module(make_cases)

SECRETS = (make_cases.SECRET_TITLE, make_cases.SECRET_ADDRESS, "private.example", make_cases.TAB1, make_cases.TAB3, make_cases.DEVICE, "Personal")
PERSONS_EXECUTABLE = "/Applications/ReArc.app/Contents/MacOS/ReArc"
DARNI = {"pid": 5374, "started": "Mon Dec  7 15:36:33 2026", "executable": PERSONS_EXECUTABLE}


def case_folders():
    return sorted(folder for folder in CASES.iterdir() if (folder / "case.json").is_file())


def case_file(name, which):
    """`before` or `after` of the case `name`, as bytes."""
    return (CASES / name / f"{which}.json").read_bytes()


def case_of(name):
    return json.loads((CASES / name / "case.json").read_text(encoding="utf-8"))


SAVE = "save-three-fields"
BEGAN, ENDED = case_of(SAVE)["began"], case_of(SAVE)["ended"]


class SharedCaseTests(Folder):
    """Every case folder, through this script's rule. The Swift rule reads the same folders."""

    def test_the_folders_are_what_the_script_beside_them_writes(self):
        written = Path(self.temp.name) / "cases"
        self.assertEqual(make_cases.write(written), len(case_folders()))
        self.assertEqual(sorted(folder.name for folder in written.iterdir()), [folder.name for folder in case_folders()])
        for folder in case_folders():
            for name in ("before.json", "after.json", "case.json"):
                self.assertEqual((written / folder.name / name).read_bytes(), (folder / name).read_bytes(),
                                 f"{folder.name}/{name}: run fixtures/owner-journal/make-cases.py")
            self.assertEqual(sorted(entry.name for entry in folder.iterdir()), ["after.json", "before.json", "case.json"])

    def test_there_are_cases_of_both_kinds(self):
        verdicts = [json.loads((folder / "case.json").read_text(encoding="utf-8"))["verdict"] for folder in case_folders()]
        self.assertGreater(verdicts.count("journal-save"), 10)
        self.assertGreater(verdicts.count("other"), 100)
        self.assertEqual(set(verdicts), {"journal-save", "other"})

    def test_every_case_through_the_rule(self):
        for folder in case_folders():
            with self.subTest(folder.name):
                case = case_of(folder.name)
                fields, why = watch.journal_verdict(watch.journal_look(case_file(folder.name, "before")),
                                                    watch.journal_look(case_file(folder.name, "after")), case["began"], case["ended"])
                if case["verdict"] == "journal-save":
                    self.assertEqual((fields, why), (case["fields"], None))
                else:
                    self.assertIsNone(fields)
                    self.assertIn(case["reason"], why)
                for secret in SECRETS:
                    self.assertNotIn(secret, fields or why, "never a value from the file")

    def test_every_case_through_the_watch_beside_the_persons_darni(self):
        """The same cases as files in a folder, looked at twice: a journal save is reported, and
        anything else fails with its reason."""
        for folder in case_folders():
            with self.subTest(folder.name):
                case = case_of(folder.name)
                (self.folder / "sidebar.json").write_bytes(case_file(folder.name, "before"))
                first = watch.entries(str(self.folder))
                sidebar_first = watch.read_journal_look(str(self.folder), first)
                new = self.folder / "sidebar.json.new"
                new.write_bytes(case_file(folder.name, "after"))
                os.replace(new, self.folder / "sidebar.json")
                last = watch.entries(str(self.folder))
                journal = {"before": sidebar_first, "after": watch.read_journal_look(str(self.folder), last), "began": case["began"],
                           "ended": case["ended"], "not_the_persons_app": None}
                failures, reported = watch.judge(first, last, DARNI, DARNI, journal)
                if case["verdict"] == "journal-save":
                    self.assertEqual(failures, [])
                    self.assertEqual(len(reported), 1)
                    self.assertTrue(reported[0].startswith('"sidebar.json" has other contents ('), reported[0])
                    self.assertTrue(reported[0].endswith(f", in its journal's numbers only ({case['fields']})"), reported[0])
                else:
                    self.assertEqual(reported, [])
                    self.assertEqual(len(failures), 1)
                    self.assertTrue(failures[0].startswith('"sidebar.json" has other contents ('), failures[0])
                    self.assertIn("; not the journal save of the person's Darni: ", failures[0])
                    self.assertIn(case["reason"], failures[0])
                for secret in SECRETS:
                    self.assertNotIn(secret, " ".join(failures + reported), "never a value from the file")

    def test_the_rules_numbers_are_the_cases_numbers(self):
        self.assertEqual((watch.SLACK, watch.TIMESTAMP_EPOCH), (make_cases.SLACK, make_cases.EPOCH))


class JournalSaveTests(Folder):
    """Whose save it is, and which files: the journal save is reported only beside the person's
    own Darni, running throughout; History.json only with the same bytes; nothing else."""

    def setUp(self):
        super().setUp()
        (self.folder / "sidebar.json").write_bytes(case_file(SAVE, "before"))
        (self.folder / "History.json").write_text('[{"url":"' + make_cases.SECRET_ADDRESS + '","visits":3}]')

    def judged(self, after=None, change=None, owner_before=DARNI, owner_after=DARNI, not_the_persons_app=None, began=BEGAN, ended=ENDED):
        """(failures, reported) of a run: the first look at the case's `before`, then sidebar.json
        written as `after` and `change()`, then the last look."""
        (self.folder / "sidebar.json").write_bytes(case_file(SAVE, "before"))
        first = watch.entries(str(self.folder))
        sidebar_first = watch.read_journal_look(str(self.folder), first)
        if after is not None:
            self.rewrite("sidebar.json", after)
        if change:
            change()
        last = watch.entries(str(self.folder))
        journal = {"before": sidebar_first, "after": watch.read_journal_look(str(self.folder), last), "began": began, "ended": ended,
                   "not_the_persons_app": not_the_persons_app}
        return watch.judge(first, last, owner_before, owner_after, journal)

    def rewrite(self, name, data):
        """As Darni saves: a new file moved into place."""
        new = self.folder / (name + ".new")
        new.write_bytes(data.encode() if isinstance(data, str) else data)
        os.replace(new, self.folder / name)

    def assertNoContents(self, text):
        for secret in SECRETS:
            self.assertNotIn(secret, text, "never a value from the file")

    # Which files

    def test_history_written_again_with_the_same_bytes_is_a_note_too(self):
        history = (self.folder / "History.json").read_bytes()
        failures, reported = self.judged(case_file(SAVE, "after"), change=lambda: self.rewrite("History.json", history))
        self.assertEqual(failures, [])
        self.assertEqual(len(reported), 2)
        self.assertIn('"History.json" was written again with the same contents', reported[0])
        self.assertTrue(reported[1].endswith(f"in its journal's numbers only ({case_of(SAVE)['fields']})"), reported[1])
        self.assertNoContents(" ".join(reported))
        # The two files are saved by two writers, in either order: History alone is the same save.
        failures, reported = self.judged(change=lambda: self.rewrite("History.json", history))
        self.assertEqual(failures, [])
        self.assertEqual(len(reported), 1)

    def test_nothing_changed_is_no_note_and_no_failure(self):
        self.assertEqual(self.judged(), ([], []))

    def test_history_with_other_bytes_fails(self):
        failures, reported = self.judged(case_file(SAVE, "after"), change=lambda: self.rewrite("History.json", "[]"))
        self.assertEqual(len(failures), 1)
        self.assertIn('"History.json" has other contents', failures[0])
        self.assertEqual(len(reported), 1, "the sidebar's own save is still only said")
        # The same length, other bytes.
        self.rewrite("History.json", '[{"visits":3}]')
        failures, _ = self.judged(case_file(SAVE, "after"), change=lambda: self.rewrite("History.json", '[{"visits":4}]'))
        self.assertIn('"History.json" has other contents', failures[0])

    def test_another_file_changed_fails(self):
        def log():
            with open(self.folder / "debugger.log", "a") as handle:
                handle.write("x\n")
        failures, reported = self.judged(case_file(SAVE, "after"), change=log)
        self.assertEqual(len(failures), 1)
        self.assertIn('"debugger.log" has other contents', failures[0])
        failures, _ = self.judged(case_file(SAVE, "after"), change=lambda: (self.folder / "scripting.log").write_text("x"))
        self.assertIn('"scripting.log" is new', failures[0])
        # sidebar.json itself written again with the same bytes is not the journal save.
        failures, reported = self.judged(change=lambda: self.rewrite("sidebar.json", case_file(SAVE, "before")))
        self.assertIn('"sidebar.json" was written again with the same contents', failures[0])
        self.assertEqual(reported, [])

    # Whose save

    def test_the_same_save_with_no_darni_of_the_persons_fails(self):
        again = dict(DARNI, started="Mon Dec  7 16:00:00 2026")
        other = dict(DARNI, pid=4711)
        for before, after in ((None, None), (DARNI, None), (None, DARNI), (DARNI, again), (DARNI, other)):
            with self.subTest(str((before, after))):
                history = (self.folder / "History.json").read_bytes()
                failures, reported = self.judged(case_file(SAVE, "after"), change=lambda: self.rewrite("History.json", history),
                                                 owner_before=before, owner_after=after)
                self.assertEqual(reported, [])
                self.assertEqual(len(failures), 2)
                self.assertIn('"History.json" was written again with the same contents', failures[0])
                self.assertIn("no Darni of the person's ran from before the run to after it", failures[1])

    def test_the_same_save_beside_a_process_that_is_not_the_persons_app_fails(self):
        history = (self.folder / "History.json").read_bytes()
        why = "the process that holds the person's engine profile (pid 5374) does not run from /Applications/ReArc.app"
        failures, reported = self.judged(case_file(SAVE, "after"), change=lambda: self.rewrite("History.json", history), not_the_persons_app=why)
        self.assertEqual(reported, [])
        self.assertEqual(len(failures), 2)
        self.assertIn(why, failures[1])

    def test_the_persons_app_is_the_one_in_applications_and_not_the_copy(self):
        is_darni = lambda app: "com.rearc.browser"
        why = lambda owner, **more: watch.why_not_the_persons_app(owner, bundle_identifier=is_darni, **more)
        self.assertIsNone(why(DARNI))
        self.assertIsNone(why(DARNI, copy="/tmp/qa/Darni.app"))
        self.assertIn("no process holds", why(None))
        self.assertIn("does not say what it runs", why(dict(DARNI, executable=None)))
        for path in ("/tmp/qa/Darni.app/Contents/MacOS/ReArc", "/Applications/ReArc.app.old/Contents/MacOS/ReArc",
                     "/Applications/ReArc.app/Contents/Frameworks/Helper", "/Users/x/Applications/ReArc.app/Contents/MacOS/ReArc",
                     "/Applications/Darni.app/Contents/MacOS/ReArc", "/usr/bin/python3"):
            self.assertIn("does not run from /Applications/ReArc.app", why(dict(DARNI, executable=path)), path)
        self.assertIn("is one of the copy's", why(DARNI, copy="/Applications/ReArc.app"))
        self.assertIn("is one of the copy's", why(DARNI, copy="/Applications/ReArc.app/"))
        self.assertIn("does not call itself com.rearc.browser",
                      watch.why_not_the_persons_app(DARNI, bundle_identifier=lambda app: "com.example.other"))
        self.assertIn("does not call itself com.rearc.browser", watch.why_not_the_persons_app(DARNI, bundle_identifier=lambda app: None))
        self.assertEqual((watch.PERSONS_APP, watch.PERSONS_BUNDLE_ID), ("/Applications/ReArc.app", "com.rearc.browser"))
        self.assertIsNone(watch.bundle_identifier(str(self.root / "none.app")))
        child = subprocess.Popen(["/bin/sleep", "30"])
        self.addCleanup(child.wait)
        self.addCleanup(child.kill)
        self.assertEqual(watch.executable(child.pid), "/bin/sleep", "the file it runs, as the system says it")
        self.assertIsNone(watch.executable(0x3FFFFFF0))

    def test_a_file_that_changed_while_a_look_read_it_fails(self):
        first = watch.entries(str(self.folder))
        sidebar_first = watch.read_journal_look(str(self.folder), first)
        self.rewrite("sidebar.json", case_file(SAVE, "after"))
        last = watch.entries(str(self.folder))
        self.rewrite("sidebar.json", case_file("save-two-in-one-run", "after"))        # between the look's two reads
        journal = {"before": sidebar_first, "after": watch.read_journal_look(str(self.folder), last), "began": BEGAN, "ended": ENDED,
                   "not_the_persons_app": None}
        failures, reported = watch.judge(first, last, DARNI, DARNI, journal)
        self.assertEqual(reported, [])
        self.assertTrue(failures[0].endswith("it changed while the last look read it"), failures[0])
        failures, _ = watch.judge(first, last, DARNI, DARNI, None)
        self.assertTrue(failures[0].endswith("the file was not read as JSON"), failures[0])

    # The whole of it, as release.sh runs it

    def in_process(self, *arguments, at):
        """The script's own main, with the clock at `at`."""
        out = io.StringIO()
        with contextlib.redirect_stdout(out), contextlib.redirect_stderr(out), mock.patch.object(watch.time, "time", return_value=at):
            status = watch.main(list(arguments))
        return status, out.getvalue()

    def test_the_run_passes_with_a_note_that_names_fields_and_numbers_only(self):
        history = (self.folder / "History.json").read_bytes()
        with mock.patch.object(watch, "owner_process", return_value=DARNI), mock.patch.object(watch, "why_not_the_persons_app", return_value=None):
            status, _ = self.in_process("snapshot", "--out", str(self.before), "--folder", str(self.folder), at=BEGAN)
            self.assertEqual(status, 0)
            kept = self.before.read_text()
            self.assertNoContents(kept)
            self.assertEqual(json.loads(kept)["sidebar"]["tail"], [[42, make_cases.STAMP_BEFORE]])
            self.assertEqual(sorted(json.loads(kept)["sidebar"]), ["file_sha256", "last_flushed", "rest_sha256", "tail"],
                             "the first look keeps digests and the three numbers, never contents")
            self.rewrite("sidebar.json", case_file(SAVE, "after"))
            self.rewrite("History.json", history)
            status, said = self.in_process("compare", "--before", str(self.before), at=ENDED)
        self.assertEqual(status, 0, said)
        lines = said.splitlines()
        self.assertEqual(len(lines), 3, said)
        self.assertTrue(lines[0].startswith('owner data: NOTE "History.json" was written again with the same contents ('), lines[0])
        self.assertTrue(lines[1].startswith('owner data: NOTE "sidebar.json" has other contents ('), lines[1])
        self.assertIn(f"in its journal's numbers only ({case_of(SAVE)['fields']})", lines[1])
        self.assertTrue(lines[1].endswith(": the person's Darni (pid 5374) ran from before the run to after it, which saves that file by itself"), lines[1])
        self.assertTrue(lines[2].startswith("owner data: PASS "), lines[2])
        self.assertIn("5 file(s), 3 of them with the same contents", lines[2])
        self.assertNoContents(said)

    def test_the_run_fails_on_one_changed_title_and_says_no_contents(self):
        with mock.patch.object(watch, "owner_process", return_value=DARNI), mock.patch.object(watch, "why_not_the_persons_app", return_value=None):
            self.in_process("snapshot", "--out", str(self.before), "--folder", str(self.folder), at=BEGAN)
            self.rewrite("sidebar.json", case_file("more-title", "after"))
            status, said = self.in_process("compare", "--before", str(self.before), at=ENDED)
        self.assertEqual(status, 1, said)
        self.assertIn("owner data: FAIL", said)
        self.assertIn("more than lastFlushedSequence and journalPersistedTail's sequence and timestamp differs in its data", said)
        self.assertIn("and the sidebar's journal numbers (lastFlushedSequence, journalPersistedTail sequence and timestamp) "
                      "with the history file written again unchanged", said)
        self.assertNotIn("PASS", said)
        self.assertNotIn("Another", said)
        self.assertNoContents(said)

    def test_the_run_fails_when_the_save_is_stamped_outside_it(self):
        """The window is the run's own: from the first look to the last."""
        with mock.patch.object(watch, "owner_process", return_value=DARNI), mock.patch.object(watch, "why_not_the_persons_app", return_value=None):
            self.in_process("snapshot", "--out", str(self.before), "--folder", str(self.folder), at=ENDED + 60)
            self.rewrite("sidebar.json", case_file(SAVE, "after"))
            status, said = self.in_process("compare", "--before", str(self.before), at=ENDED + 400)
        self.assertEqual(status, 1, said)
        self.assertIn("s before the run began", said)

    def test_the_script_itself_fails_the_save_beside_a_process_that_is_not_the_persons_app(self):
        """Nothing put in by a test: the profile's lock names this test's own process, which runs
        throughout and is not /Applications/ReArc.app."""
        self.held_by(os.getpid())
        self.snapshot()
        self.rewrite("sidebar.json", case_file(SAVE, "after"))
        result = self.compare()
        self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
        self.assertIn("owner data: FAIL", result.stdout)
        self.assertIn(f"(pid {os.getpid()}) does not run from /Applications/ReArc.app", result.stdout)
        self.assertNoContents(result.stdout)
        # And with no process holding the profile at all.
        self.held_by(None)
        self.snapshot()
        self.rewrite("sidebar.json", case_file("save-two-in-one-run", "after"))
        result = self.compare()
        self.assertEqual(result.returncode, 1)
        self.assertIn("no Darni of the person's ran from before the run to after it", result.stdout)

    def test_the_run_beside_the_persons_darni_on_its_clone(self):
        """The journal save while the person's Darni is named by its code-sign clone (2819: from
        the 12-19 Sparkle relaunch to 12-20 03:09): allowed with the file's own CDHash, and the
        NOTE says so; refused with another."""
        clone = {"pid": 5374, "started": "Mon Dec  7 15:36:33 2026", "cdhash": "12021a672434141206c0a393082460c0767d25c4",
                 "executable": ("/private/var/folders/77/gm57ynl17sjf45q91d238kk40000gn/X/com.rearc.browser.code_sign_clone/"
                                "code_sign_clone.dSYpdM/ReArc.app.bundle/Contents/MacOS/ReArc")}
        for on_disk, passes in (("12021a672434141206c0a393082460c0767d25c4", True), ("9f0c1b2a3d4e5f60718293a4b5c6d7e8f9001122", False)):
            with self.subTest(on_disk=on_disk), mock.patch.object(watch, "owner_process", return_value=clone), \
                    mock.patch.object(watch, "bundle_identifier", return_value="com.rearc.browser"), \
                    mock.patch.object(watch, "main_executable", return_value=PERSONS_EXECUTABLE), \
                    mock.patch.object(watch, "file_identity", return_value=(16777234, 4242)), \
                    mock.patch.object(watch, "cdhashes_on_disk", return_value=frozenset({on_disk})):
                self.rewrite("sidebar.json", case_file(SAVE, "before"))
                self.in_process("snapshot", "--out", str(self.before), "--folder", str(self.folder), at=BEGAN)
                self.rewrite("sidebar.json", case_file(SAVE, "after"))
                status, said = self.in_process("compare", "--before", str(self.before), at=ENDED)
                if passes:
                    self.assertEqual(status, 0, said)
                    self.assertIn("in its journal's numbers only", said)
                    self.assertIn("ran from before the run to after it, running /Applications/ReArc.app's program under another "
                                  f"name ({clone['executable']}: the same file, and the CDHash 12021a67… of that file on disk)", said)
                else:
                    self.assertEqual(status, 1, said)
                    self.assertIn("not the journal save of the person's Darni: the process that holds the person's engine profile "
                                  "(pid 5374) does not run from /Applications/ReArc.app", said)
                self.assertNoContents(said)

    def test_a_first_look_of_another_version_cannot_be_compared(self):
        self.snapshot()
        look = json.loads(self.before.read_text())
        self.assertEqual(look["version"], 2)
        look["version"] = 1
        self.before.write_text(json.dumps(look))
        result = self.compare()
        self.assertEqual(result.returncode, 2)
        self.assertIn("another version", result.stderr)


# The same process at both looks (the 2819 nightly's false alarm 1, GATE-FIX-BRIEF.md): a Darni
# of the person's whose program has a second name, the hard link of Chromium's code-sign clone.
CLONE_EXECUTABLE = ("/private/var/folders/77/gm57ynl17sjf45q91d238kk40000gn/X/com.rearc.browser.code_sign_clone/"
                    "code_sign_clone.dSYpdM/ReArc.app.bundle/Contents/MacOS/ReArc")
CDHASH = "12021a672434141206c0a393082460c0767d25c4"
OTHER_CDHASH = "9f0c1b2a3d4e5f60718293a4b5c6d7e8f9001122"
SIGNED = dict(DARNI, cdhash=CDHASH)


class SameProcessTests(Folder):
    """Identity is the process number with its start time. A program path that reads otherwise is
    read again; still otherwise, the code the kernel runs (CDHash) decides. A real start again,
    another program run in the same process, or a look without a start time fails (security a)."""

    def throughout(self, before, after, reads=(), running=None, started=None):
        """ran_throughout with the re-reads faked: `reads` are what executable(pid) gives, in order,
        then the last of them again; `running` what cdhash(pid) gives."""
        self.sleeps, self.reads = [], list(reads)

        def executable(pid):
            self.assertEqual(pid, before["pid"])
            return self.reads.pop(0) if len(self.reads) > 1 else (self.reads[0] if self.reads else None)

        def cdhash(pid):
            self.assertEqual(pid, before["pid"])
            return running

        return watch.ran_throughout(before, after, started=started or (lambda pid: before["started"]), executable=executable,
                                    cdhash=cdhash, sleep=self.sleeps.append)

    def test_a_path_that_reads_otherwise_once_and_then_back_is_the_same_process(self):
        after = dict(SIGNED, executable=CLONE_EXECUTABLE)
        self.assertTrue(self.throughout(SIGNED, after, reads=[CLONE_EXECUTABLE, PERSONS_EXECUTABLE], running=OTHER_CDHASH))
        self.assertEqual(self.sleeps, [0.05, 0.05], "read again 50 ms apart, until it reads as at the first look")
        self.assertEqual(watch.owner_line(SIGNED, after, True), "the person's Darni (pid 5374) ran from before the run to after it")

    def test_a_clone_path_with_the_same_cdhash_is_the_same_process(self):
        after = dict(SIGNED, executable=CLONE_EXECUTABLE)
        self.assertTrue(self.throughout(SIGNED, after, reads=[CLONE_EXECUTABLE], running=CDHASH))
        self.assertEqual(self.sleeps, [0.05, 0.05, 0.05], "read again 3 times before the CDHash decides")
        # And the other way round: a clone at the first look, /Applications at the last.
        before = dict(SIGNED, executable=CLONE_EXECUTABLE)
        self.assertTrue(self.throughout(before, SIGNED, reads=[PERSONS_EXECUTABLE], running=CDHASH))

    def test_the_same_pid_with_another_start_time_fails(self):
        again = dict(SIGNED, started="Sun Dec 20 02:09:54 2026")
        self.assertFalse(self.throughout(SIGNED, again, reads=[PERSONS_EXECUTABLE], running=CDHASH))
        self.assertEqual(self.sleeps, [], "nothing is read again for another process")
        self.assertIn("was started again during the run (pid 5374, then 5374)", watch.owner_line(SIGNED, again, False))

    def test_another_pid_fails(self):
        other = dict(SIGNED, pid=4711)
        self.assertFalse(watch.ran_throughout(SIGNED, other, started=lambda pid: SIGNED["started"],
                                              executable=lambda pid: PERSONS_EXECUTABLE, cdhash=lambda pid: CDHASH,
                                              sleep=lambda seconds: None))
        self.assertIn("was started again during the run (pid 5374, then 4711)", watch.owner_line(SIGNED, other, False))

    def test_the_same_pid_and_start_time_with_another_cdhash_fails(self):
        # An exec of another program keeps the process number and the start time.
        same_path = dict(SIGNED, cdhash=OTHER_CDHASH)
        self.assertFalse(self.throughout(SIGNED, same_path, reads=[PERSONS_EXECUTABLE], running=OTHER_CDHASH))
        line = watch.owner_line(SIGNED, same_path, False)
        self.assertIn("pid 5374", line)
        self.assertIn("another program", line)
        self.assertIn(f"CDHash {CDHASH[:8]}", line)
        self.assertIn(f"then {OTHER_CDHASH[:8]}", line)
        # Another path that reads otherwise at every re-read, and another running CDHash.
        elsewhere = dict(SIGNED, executable="/tmp/other/Darni.app/Contents/MacOS/ReArc", cdhash=OTHER_CDHASH)
        self.assertFalse(self.throughout(SIGNED, elsewhere, reads=[elsewhere["executable"]], running=OTHER_CDHASH))
        # The running CDHash cannot be read, or the first look has none: nothing is excused.
        clone = dict(SIGNED, executable=CLONE_EXECUTABLE, cdhash=None)
        self.assertFalse(self.throughout(SIGNED, clone, reads=[CLONE_EXECUTABLE], running=None))
        self.assertFalse(self.throughout(dict(SIGNED, cdhash=None), dict(clone, cdhash=CDHASH), reads=[CLONE_EXECUTABLE], running=CDHASH))
        self.assertFalse(self.throughout(DARNI, dict(DARNI, executable=CLONE_EXECUTABLE), reads=[CLONE_EXECUTABLE], running=CDHASH),
                         "a first look without a CDHash excuses no other path")

    def test_a_start_time_missing_in_either_look_fails(self):
        for before, after in ((dict(SIGNED, started=None), SIGNED), (SIGNED, dict(SIGNED, started=None)),
                              (dict(SIGNED, started=None), dict(SIGNED, started=None)), (dict(SIGNED, started=""), dict(SIGNED, started=""))):
            with self.subTest(before=before["started"], after=after["started"]):
                self.assertFalse(self.throughout(before, after, reads=[PERSONS_EXECUTABLE], running=CDHASH))
        self.assertFalse(watch.ran_throughout(None, SIGNED))
        self.assertFalse(watch.ran_throughout(SIGNED, None))

    def test_a_re_read_counts_only_while_the_process_is_the_same(self):
        # The pid was taken by another process between the last look and a re-read.
        after = dict(SIGNED, executable=CLONE_EXECUTABLE)
        self.assertFalse(self.throughout(SIGNED, after, reads=[PERSONS_EXECUTABLE], running=CDHASH,
                                         started=lambda pid: "Sun Dec 20 02:09:54 2026"))

    def test_the_owner_look_keeps_the_running_cdhash(self):
        self.held_by(4242)
        self.assertEqual(watch.owner_process(str(self.folder), started=lambda pid: SIGNED["started"],
                                             executable=lambda pid: PERSONS_EXECUTABLE, cdhash=lambda pid: CDHASH),
                         {"pid": 4242, "started": SIGNED["started"], "executable": PERSONS_EXECUTABLE, "cdhash": CDHASH})

    def test_the_kernels_cdhash_of_a_process_this_test_starts(self):
        child = subprocess.Popen(["/bin/sleep", "30"])
        self.addCleanup(child.wait)
        self.addCleanup(child.kill)
        running = watch.cdhash(child.pid)
        self.assertRegex(running or "", r"\A[0-9a-f]{40}\Z")
        on_disk = watch.cdhashes_on_disk("/bin/sleep")
        self.assertIn(running, on_disk, "the running code is one of the file's code directories")
        shown = subprocess.run(["/usr/bin/codesign", "-dvvv", "/bin/sleep"], capture_output=True, text=True).stderr
        self.assertIn(next(line[7:] for line in shown.splitlines() if line.startswith("CDHash=")), on_disk,
                      "codesign's CDHash= (of the slice it picks) is one of them")
        self.assertGreater(len(on_disk), 1, "every slice of a universal file")
        self.assertIsNone(watch.cdhash(0x3FFFFFF0), "no such process")
        self.assertEqual(watch.cdhashes_on_disk(str(self.folder / "sidebar.json")), frozenset(), "no signature")
        self.assertEqual(watch.cdhashes_on_disk(str(self.folder / "none")), frozenset())

    # The whole of it, as release.sh runs it: the 2819 nightly's case.

    def in_process(self, *arguments):
        out = io.StringIO()
        with contextlib.redirect_stdout(out), contextlib.redirect_stderr(out):
            status = watch.main(list(arguments))
        return status, out.getvalue()

    def run_with(self, before, after, reads, running, started=None):
        self.reads = list(reads)

        def executable(pid):
            return self.reads.pop(0) if len(self.reads) > 1 else self.reads[0]

        with mock.patch.object(watch, "owner_process", return_value=before):
            self.in_process("snapshot", "--out", str(self.before), "--folder", str(self.folder))
        self.saves = getattr(self, "saves", 0) + 1
        (self.folder / "window-session.json").write_text('{"windows":[%d]}' % (100 + self.saves))
        with mock.patch.object(watch, "owner_process", return_value=after), mock.patch.object(watch, "executable", executable), \
                mock.patch.object(watch, "cdhash", return_value=running), \
                mock.patch.object(watch, "started", started or (lambda pid: before["started"])), \
                mock.patch.object(watch.time, "sleep"):
            return self.in_process("compare", "--before", str(self.before))

    def test_the_run_passes_when_the_path_read_otherwise_for_a_moment(self):
        status, said = self.run_with(SIGNED, dict(SIGNED, executable=CLONE_EXECUTABLE), [PERSONS_EXECUTABLE], OTHER_CDHASH)
        self.assertEqual(status, 0, said)
        self.assertIn("NOTE \"window-session.json\" has other contents", said)
        self.assertIn("the person's Darni (pid 5374) ran from before the run to after it", said)
        self.assertIn("owner data: PASS", said)
        self.assertNotIn("started again", said)

    def test_the_run_passes_on_a_clone_with_the_same_cdhash(self):
        status, said = self.run_with(SIGNED, dict(SIGNED, executable=CLONE_EXECUTABLE), [CLONE_EXECUTABLE], CDHASH)
        self.assertEqual(status, 0, said)
        self.assertIn("ran from before the run to after it", said)

    def test_the_run_fails_on_a_start_again_or_another_program(self):
        for after, running in ((dict(SIGNED, started="Sun Dec 20 02:09:54 2026"), CDHASH), (dict(SIGNED, pid=4711), CDHASH),
                               (dict(SIGNED, executable=CLONE_EXECUTABLE, cdhash=OTHER_CDHASH), OTHER_CDHASH),
                               (dict(SIGNED, cdhash=OTHER_CDHASH), OTHER_CDHASH)):
            with self.subTest(after=after):
                status, said = self.run_with(SIGNED, after, [after["executable"]], running)
                self.assertEqual(status, 1, said)
                self.assertIn('owner data: FAIL', said)
                self.assertIn('"window-session.json" has other contents', said)
                self.assertNotIn("ran from before the run to after it", said)

    def test_the_first_look_keeps_the_cdhash(self):
        self.held_by(4242)
        with mock.patch.object(watch, "started", return_value=SIGNED["started"]), \
                mock.patch.object(watch, "executable", return_value=PERSONS_EXECUTABLE), \
                mock.patch.object(watch, "cdhash", return_value=CDHASH):
            self.in_process("snapshot", "--out", str(self.before), "--folder", str(self.folder))
        self.assertEqual(json.loads(self.before.read_text())["owner"]["cdhash"], CDHASH)


class PersonsAppOnAClone(unittest.TestCase):
    """The journal save's rule (why_not_the_persons_app) while the person's Darni is named by its
    code-sign clone: accepted only when that path is the same file as /Applications/ReArc.app's
    program and the running CDHash is that file's; the bundle identifier stays a condition."""

    APP_FILE = (16777234, 4242)

    def verdict(self, owner, on_disk=CDHASH, files=None, identifier="com.rearc.browser", **more):
        files = files if files is not None else {PERSONS_EXECUTABLE: self.APP_FILE, CLONE_EXECUTABLE: self.APP_FILE}
        return watch.persons_app(owner, bundle_identifier=lambda app: identifier, cdhashes_on_disk=lambda path: {on_disk} if on_disk else set(),
                                 file_identity=lambda path: files.get(path),
                                 main_executable=lambda app: app + "/Contents/MacOS/ReArc", **more)

    def test_a_clone_with_the_matching_cdhash_is_the_persons_app_and_says_so(self):
        why, note = self.verdict(dict(SIGNED, executable=CLONE_EXECUTABLE))
        self.assertIsNone(why)
        self.assertIn(CLONE_EXECUTABLE, note)
        self.assertIn("/Applications/ReArc.app", note)
        self.assertIn(CDHASH[:8], note)
        self.assertEqual(self.verdict(SIGNED), (None, None), "from /Applications itself: nothing to say")

    def test_a_clone_with_another_cdhash_is_refused(self):
        clone = dict(SIGNED, executable=CLONE_EXECUTABLE)
        for owner, on_disk in ((dict(clone, cdhash=OTHER_CDHASH), CDHASH), (clone, OTHER_CDHASH), (clone, None), (dict(clone, cdhash=None), CDHASH)):
            with self.subTest(running=owner["cdhash"], on_disk=on_disk):
                why, note = self.verdict(owner, on_disk=on_disk)
                self.assertIn("does not run from /Applications/ReArc.app", why)
                self.assertIsNone(note)

    def test_the_same_code_in_another_file_is_refused(self):
        # A copy of the same build (the RC the person updated to) has the same CDHash, and is not
        # the person's app: the file must be /Applications/ReArc.app's own.
        copy = dict(SIGNED, executable="/tmp/qa/Darni.app/Contents/MacOS/ReArc")
        why, _ = self.verdict(copy, files={PERSONS_EXECUTABLE: self.APP_FILE, copy["executable"]: (16777234, 9)})
        self.assertIn("does not run from /Applications/ReArc.app", why)
        why, _ = self.verdict(dict(SIGNED, executable=CLONE_EXECUTABLE), files={PERSONS_EXECUTABLE: self.APP_FILE})
        self.assertIn("does not run from /Applications/ReArc.app", why, "a path that names no file")

    def test_the_copy_and_the_bundle_identifier_still_count(self):
        clone = dict(SIGNED, executable=CLONE_EXECUTABLE)
        self.assertIn("does not call itself com.rearc.browser", self.verdict(clone, identifier="com.example.other")[0])
        copy = "/private/var/folders/77/gm57ynl17sjf45q91d238kk40000gn/X/com.rearc.browser.code_sign_clone/code_sign_clone.dSYpdM"
        self.assertIn("is one of the copy's", self.verdict(clone, copy=copy)[0])
        self.assertIn("is one of the copy's", self.verdict(SIGNED, copy="/Applications/ReArc.app")[0])
        self.assertEqual(watch.why_not_the_persons_app(clone, bundle_identifier=lambda app: "com.rearc.browser",
                                                       cdhashes_on_disk=lambda path: {CDHASH},
                                                       file_identity=lambda path: self.APP_FILE,
                                                       main_executable=lambda app: app + "/Contents/MacOS/ReArc"), None)

    def test_the_journal_rule_beside_the_persons_darni_on_a_clone(self):
        clone = dict(SIGNED, executable=CLONE_EXECUTABLE)
        allowed = watch.why_not_the_persons_app(clone, bundle_identifier=lambda app: "com.rearc.browser",
                                                cdhashes_on_disk=lambda path: {CDHASH}, file_identity=lambda path: self.APP_FILE,
                                                main_executable=lambda app: app + "/Contents/MacOS/ReArc")
        refused = watch.why_not_the_persons_app(dict(clone, cdhash=OTHER_CDHASH), bundle_identifier=lambda app: "com.rearc.browser",
                                                cdhashes_on_disk=lambda path: {CDHASH}, file_identity=lambda path: self.APP_FILE,
                                                main_executable=lambda app: app + "/Contents/MacOS/ReArc")
        self.assertIsNone(allowed)
        self.assertIn("does not run from /Applications/ReArc.app", refused)
        self.assertEqual(watch.journal_save({}, {}, True, {"not_the_persons_app": refused, "before": None, "after": None,
                                                         "began": 0, "ended": 0}), (None, refused))


RAN_THROUGHOUT = Path(__file__).resolve().parent / "fixtures" / "ran-throughout.json"


class SharedSameProcessCases(unittest.TestCase):
    """fixtures/ran-throughout.json through ran_throughout. The Swift watch
    (SelfTestOwnerDataWatch.ranThroughout) reads the same cases and must give the same verdicts."""

    def test_there_are_cases_of_both_kinds(self):
        cases = json.loads(RAN_THROUGHOUT.read_text(encoding="utf-8"))["cases"]
        self.assertGreater(len(cases), 20)
        self.assertEqual({case["same"] for case in cases}, {True, False})
        self.assertEqual(len({case["what"] for case in cases}), len(cases), "each case says what it is, once")

    def test_every_case(self):
        for case in json.loads(RAN_THROUGHOUT.read_text(encoding="utf-8"))["cases"]:
            with self.subTest(case["what"]):
                before, after = case["before"], case["after"]
                pid = before["pid"] if before else None
                reads, pauses = list(case["reads"]), []

                def executable(asked):
                    self.assertEqual(asked, pid)
                    return reads.pop(0) if len(reads) > 1 else (reads[0] if reads else None)

                def cdhash(asked):
                    self.assertEqual(asked, pid)
                    return case["running"]

                def started(asked):
                    self.assertEqual(asked, pid)
                    return case["startedNow"] if "startedNow" in case else before["started"]

                same = watch.ran_throughout(before, after, started=started, executable=executable, cdhash=cdhash, sleep=pauses.append)
                self.assertEqual(same, case["same"])
                self.assertEqual(pauses, [0.05] * case["pauses"])


if __name__ == "__main__":
    unittest.main()
