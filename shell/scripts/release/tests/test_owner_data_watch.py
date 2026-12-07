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
                                                 executable=lambda pid: "/Applications/ReArc.app/Contents/MacOS/ReArc"),
                             {"pid": 4242, "started": "Fri Dec  4 04:15:29 2026", "executable": "/Applications/ReArc.app/Contents/MacOS/ReArc"})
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


# The journal save (security ruling 2026-12-07): ids, a device and two looks at a sidebar file.
TAB1, TAB2, TAB3, TAB4 = (f"0000000{n}-AAAA-4AAA-8AAA-00000000000{n}" for n in range(1, 5))
SPACE, FOLDER1, FOLDER2, SPLIT, PROFILE, DEVICE = (f"1000000{n}-BBBB-4BBB-8BBB-00000000000{n}" for n in range(1, 7))
SECRET_TITLE = "Quarterly numbers, do not share"
SECRET_ADDRESS = "https://private.example/inbox?id=7781"
PERSONS_EXECUTABLE = "/Applications/ReArc.app/Contents/MacOS/ReArc"
DARNI = {"pid": 5374, "started": "Mon Dec  7 15:36:33 2026", "executable": PERSONS_EXECUTABLE}
# A save stamped 300 s after the one before it, in a run that began 100 s before it and ended 200 s after.
STAMP_BEFORE, STAMP_AFTER = 786890000.5, 786890300.25
BEGAN, ENDED = STAMP_AFTER + watch.TIMESTAMP_EPOCH - 100, STAMP_AFTER + watch.TIMESTAMP_EPOCH + 200


def flat(dictionary, order=0):
    """A Swift dictionary keyed by an id as JSONEncoder writes it: [key, value, key, value, …],
    in an order that is not fixed (`order` turns the pairs)."""
    pairs = list(dictionary.items())
    pairs = pairs[order % len(pairs):] + pairs[:order % len(pairs)] if pairs else pairs
    return [part for pair in pairs for part in pair]


def sidebar(flushed=41, tail=((42, STAMP_BEFORE),), order=0, edit=None, indent=2):
    """A sidebar.json in the shape Darni saves: pretty printed, keys sorted, dictionaries keyed by
    an id as flat lists. `edit` changes the data before it is written."""
    tabs = {
        TAB1: {"id": TAB1, "title": SECRET_TITLE, "url": SECRET_ADDRESS, "lastActiveAt": 786889000.125},
        TAB2: {"id": TAB2, "title": "Two", "url": "https://two.example/"},
        TAB3: {"id": TAB3, "title": "Three", "url": "https://three.example/"},
        TAB4: {"id": TAB4, "title": "Four", "url": "https://four.example/"},
    }
    data = {
        "schemaVersion": 10,
        "lastFlushedSequence": flushed,
        "journalPersistedTail": [{"deviceID": DEVICE, "mutation": {"upsertItem": {"id": TAB3}}, "sequence": sequence, "timestamp": stamp}
                                 for sequence, stamp in tail],
        "activeSpaceID": SPACE,
        "selectedItemID": TAB1,
        "spaces": [{"id": SPACE, "name": "Personal", "arcImportedItemIDs": [TAB1, TAB2, TAB3, TAB4]}],
        "expandedFolderIDs": [FOLDER1, FOLDER2],
        "tabsByID": flat(tabs, order),
        "foldersByID": flat({FOLDER1: {"title": "Work", "childIDs": [TAB1, TAB2]}, FOLDER2: {"title": "Home", "childIDs": []}}, order),
        "spaceContainers": flat({SPACE: {"pinned": {"childIDs": [FOLDER1, FOLDER2]}, "unpinned": {"childIDs": [TAB3, TAB4]}}}, order),
        "splitsByID": flat({SPLIT: {"id": SPLIT, "widthFactors": [TAB1, 0.5, TAB2, 0.5]}}, order),
        "lastActiveSpaceByProfile": flat({PROFILE: SPACE}, order),
        "closedTabStack": {"entries": []},
        "commandBarUsageBumps": {"two.example": 3},
    }
    if edit:
        edit(data)
    return json.dumps(data, indent=indent, sort_keys=True)


def value_of(pairs, key):
    """The value under `key` in a dictionary written as a flat list, wherever its pair stands."""
    return pairs[pairs.index(key) + 1]


def journal_only():
    """The save as it is on the person's Mac: the three numbers, and the dictionaries' pairs turned."""
    return sidebar(flushed=42, tail=((43, STAMP_AFTER),), order=1)


class JournalSaveTests(Folder):
    """sidebar.json changed in lastFlushedSequence and journalPersistedTail's sequence and
    timestamp alone, beside the person's own Darni, is reported; anything else fails."""

    def setUp(self):
        super().setUp()
        (self.folder / "sidebar.json").write_text(sidebar())
        (self.folder / "History.json").write_text('[{"url":"' + SECRET_ADDRESS + '","visits":3}]')

    def judged(self, after=None, change=None, owner_before=DARNI, owner_after=DARNI, not_the_persons_app=None, began=BEGAN, ended=ENDED,
               before=None):
        """(failures, reported) of a run: the first look, then sidebar.json written as `after`
        and `change()`, then the last look."""
        (self.folder / "sidebar.json").write_text(sidebar() if before is None else before)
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

    def rewrite(self, name, text):
        """As Darni saves: a new file moved into place."""
        new = self.folder / (name + ".new")
        new.write_text(text)
        os.replace(new, self.folder / name)

    def assertFails(self, result, said=None):
        failures, reported = result
        self.assertEqual(len(failures), 1, (failures, reported))
        self.assertIn('"sidebar.json" has other contents', failures[0])
        self.assertIn("; not the journal save of the person's Darni: ", failures[0])
        if said:
            self.assertIn(said, failures[0])
        self.assertEqual(reported, [])
        self.assertNoContents(failures[0])

    def assertNoContents(self, text):
        for secret in (SECRET_TITLE, SECRET_ADDRESS, "private.example", TAB1, TAB3, DEVICE, "Personal"):
            self.assertNotIn(secret, text, "never a value from the file")

    # The save itself

    def test_the_three_fields_alone_are_a_note(self):
        failures, reported = self.judged(journal_only())
        self.assertEqual(failures, [])
        self.assertEqual(len(reported), 1)
        self.assertIn('"sidebar.json" has other contents (', reported[0])
        self.assertTrue(reported[0].endswith(
            f"in its journal's numbers only (lastFlushedSequence 41 → 42, journalPersistedTail[0].sequence 42 → 43, "
            f"journalPersistedTail[0].timestamp {STAMP_BEFORE!r} → {STAMP_AFTER!r})"), reported[0])
        self.assertNoContents(reported[0])

    def test_history_written_again_with_the_same_bytes_is_a_note_too(self):
        history = (self.folder / "History.json").read_text()
        failures, reported = self.judged(journal_only(), change=lambda: self.rewrite("History.json", history))
        self.assertEqual(failures, [])
        self.assertEqual(len(reported), 2)
        self.assertIn('"History.json" was written again with the same contents', reported[0])
        # The two files are saved by two writers, in either order: History alone is the same save.
        failures, reported = self.judged(change=lambda: self.rewrite("History.json", history))
        self.assertEqual(failures, [])
        self.assertEqual(len(reported), 1)

    def test_two_saves_in_one_run_and_a_flush_alone(self):
        failures, reported = self.judged(sidebar(flushed=43, tail=((44, STAMP_AFTER),), order=2))
        self.assertEqual(failures, [])
        self.assertIn("lastFlushedSequence 41 → 43, journalPersistedTail[0].sequence 42 → 44", reported[0])
        failures, reported = self.judged(before=sidebar(flushed=41, tail=()), after=sidebar(flushed=42, tail=(), order=1))
        self.assertEqual(failures, [])
        self.assertTrue(reported[0].endswith("(lastFlushedSequence 41 → 42)"), reported[0])

    def test_nothing_changed_is_no_note_and_no_failure(self):
        self.assertEqual(self.judged(), ([], []))

    # One thing more

    def test_one_more_field_fails(self):
        def title(data): value_of(data["tabsByID"], TAB1)["title"] = "Another"
        def address(data): value_of(data["tabsByID"], TAB1)["url"] = "https://elsewhere.example/"
        def one_byte_more(data): value_of(data["tabsByID"], TAB2)["title"] += "!"
        def number(data): value_of(data["tabsByID"], TAB1)["lastActiveAt"] += 0.001
        def selection(data): data["selectedItemID"] = TAB2
        def added_key(data): value_of(data["tabsByID"], TAB2)["isUnread"] = True
        def removed_key(data): del value_of(data["tabsByID"], TAB2)["url"]
        def added_top_key(data): data["archivedTabs"] = []
        def added_tab(data): data["tabsByID"] += ["00000009-AAAA-4AAA-8AAA-000000000009", {"title": "New"}]
        def removed_tab(data): del data["tabsByID"][6:]
        def true_for_one(data): data["commandBarUsageBumps"]["two.example"] = True
        def version(data): data["schemaVersion"] = 11
        for edit in (title, address, one_byte_more, number, selection, added_key, removed_key, added_top_key, added_tab, removed_tab,
                     true_for_one, version):
            with self.subTest(edit.__name__):
                self.assertFails(self.judged(sidebar(flushed=42, tail=((43, STAMP_AFTER),), order=1, edit=edit)),
                                 "more than lastFlushedSequence and journalPersistedTail's sequence and timestamp differs in its data")

    def test_the_order_of_a_list_is_data(self):
        def rows(data): value_of(data["spaceContainers"], SPACE)["unpinned"]["childIDs"].reverse()
        def folder_rows(data): value_of(data["foldersByID"], FOLDER1)["childIDs"].reverse()
        def expanded(data): data["expandedFolderIDs"].reverse()
        def imported(data): data["spaces"][0]["arcImportedItemIDs"] = [TAB3, TAB4, TAB1, TAB2]
        # A dictionary inside a value is not one of the named top-level ones: its order counts.
        def nested_pairs(data): value_of(data["splitsByID"], SPLIT)["widthFactors"] = [TAB2, 0.5, TAB1, 0.5]
        for edit in (rows, folder_rows, expanded, imported, nested_pairs):
            with self.subTest(edit.__name__):
                self.assertFails(self.judged(sidebar(flushed=42, tail=((43, STAMP_AFTER),), edit=edit)))
        # A pair of a named dictionary whose value went to another key is other data, not another order.
        def swapped_values(data): data["tabsByID"][1], data["tabsByID"][3] = data["tabsByID"][3], data["tabsByID"][1]
        self.assertFails(self.judged(sidebar(flushed=42, tail=((43, STAMP_AFTER),), edit=swapped_values)))

    def test_a_journal_entry_that_changed_fails(self):
        def other_tab(data): data["journalPersistedTail"][0]["mutation"] = {"upsertItem": {"id": TAB4}}
        def other_kind(data): data["journalPersistedTail"][0]["mutation"] = {"deleteItem": {"id": TAB3}}
        def other_device(data): data["journalPersistedTail"][0]["deviceID"] = PROFILE
        def one_more_key(data): data["journalPersistedTail"][0]["note"] = 1
        for edit in (other_tab, other_kind, other_device, one_more_key):
            with self.subTest(edit.__name__):
                self.assertFails(self.judged(sidebar(flushed=42, tail=((43, STAMP_AFTER),), order=1, edit=edit)))
        # One entry more, or one fewer.
        self.assertFails(self.judged(sidebar(flushed=42, tail=((43, STAMP_AFTER), (44, STAMP_AFTER)))))
        self.assertFails(self.judged(sidebar(flushed=42, tail=())))

    def test_history_with_other_bytes_fails(self):
        failures, reported = self.judged(journal_only(), change=lambda: self.rewrite("History.json", "[]"))
        self.assertEqual(len(failures), 1)
        self.assertIn('"History.json" has other contents', failures[0])
        self.assertEqual(len(reported), 1, "the sidebar's own save is still only said")
        # The same length, other bytes.
        self.rewrite("History.json", '[{"visits":3}]')
        failures, _ = self.judged(journal_only(), change=lambda: self.rewrite("History.json", '[{"visits":4}]'))
        self.assertIn('"History.json" has other contents', failures[0])

    def test_another_file_changed_fails(self):
        def log():
            with open(self.folder / "debugger.log", "a") as handle:
                handle.write("x\n")
        failures, reported = self.judged(journal_only(), change=log)
        self.assertEqual(len(failures), 1)
        self.assertIn('"debugger.log" has other contents', failures[0])
        failures, _ = self.judged(journal_only(), change=lambda: (self.folder / "scripting.log").write_text("x"))
        self.assertIn('"scripting.log" is new', failures[0])
        # sidebar.json itself written again with the same bytes is not the journal save.
        failures, reported = self.judged(change=lambda: self.rewrite("sidebar.json", sidebar()))
        self.assertIn('"sidebar.json" was written again with the same contents', failures[0])
        self.assertEqual(reported, [])

    # The three fields themselves

    def test_a_sequence_that_fell_fails(self):
        self.assertFails(self.judged(sidebar(flushed=40, tail=((43, STAMP_AFTER),))), "lastFlushedSequence fell (41 → 40)")
        self.assertFails(self.judged(sidebar(flushed=42, tail=((41, STAMP_AFTER),))), "journalPersistedTail[0].sequence fell (42 → 41)")

    def test_a_timestamp_outside_the_run_fails(self):
        early = STAMP_AFTER - 100 - watch.SLACK - 1
        late = STAMP_AFTER + 200 + watch.SLACK + 1
        self.assertFails(self.judged(sidebar(flushed=42, tail=((43, early),))), "s before the run began")
        self.assertFails(self.judged(sidebar(flushed=42, tail=((43, late),))), "s after the run ended")
        # The entry of the save before: its sequence rose and its time did not.
        self.assertFails(self.judged(sidebar(flushed=42, tail=((43, STAMP_BEFORE),))), "s before the run began")
        # A time that moved under the same sequence is not a new entry.
        self.assertFails(self.judged(sidebar(flushed=42, tail=((42, STAMP_AFTER),))), "under the same sequence (42)")
        for stamp in (STAMP_AFTER - 100 - watch.SLACK + 1, STAMP_AFTER + 200 + watch.SLACK - 1):
            self.assertEqual(self.judged(sidebar(flushed=42, tail=((43, stamp),)))[0], [], "a few seconds either side")

    def test_the_three_fields_must_be_numbers(self):
        def edits():
            def text_sequence(data): data["journalPersistedTail"][0]["sequence"] = "43"
            def text_flushed(data): data["lastFlushedSequence"] = "42"
            def true_flushed(data): data["lastFlushedSequence"] = True
            def fraction(data): data["lastFlushedSequence"] = 42.5
            def negative(data): data["lastFlushedSequence"] = -1
            def text_stamp(data): data["journalPersistedTail"][0]["timestamp"] = "786890300.25"
            def null_stamp(data): data["journalPersistedTail"][0]["timestamp"] = None
            def no_stamp(data): del data["journalPersistedTail"][0]["timestamp"]
            def no_sequence(data): del data["journalPersistedTail"][0]["sequence"]
            def no_flushed(data): del data["lastFlushedSequence"]
            def no_tail(data): del data["journalPersistedTail"]
            def entry_no_object(data): data["journalPersistedTail"][0] = [43, STAMP_AFTER]
            return [value for value in locals().values() if callable(value)]
        for edit in edits():
            with self.subTest(edit.__name__):
                self.assertFails(self.judged(sidebar(flushed=42, tail=((43, STAMP_AFTER),), edit=edit)), "at the last look ")
        # And at the first look: a file that was not right before is not made right by the save.
        self.assertFails(self.judged(before=sidebar(edit=edits()[0]), after=journal_only()), "at the first look ")

    def test_a_file_that_is_not_json_fails(self):
        good = journal_only()
        for text in (good[:-1], good + "x", "", "[]", "7", good.replace('"schemaVersion": 10', '"schemaVersion": 10, "schemaVersion": 10'),
                     good.replace('"schemaVersion": 10', '"schemaVersion": NaN'), "﻿" + good):
            with self.subTest(text[-20:]):
                self.assertFails(self.judged(text), "at the last look ")
        self.assertFails(self.judged(before=sidebar()[:-1], after=good), "at the first look it cannot be read as JSON")
        self.assertFails(self.judged(before="\ufeff" + sidebar(), after=good), "at the first look it cannot be read as JSON")
        # A named dictionary that is no list of pairs, or has a key twice, is not the file this rule knows.
        def odd(data): data["tabsByID"].append(TAB1)
        def twice(data): data["tabsByID"] += [TAB1, {}]
        def object_instead(data): data["foldersByID"] = {}
        for edit in (odd, twice, object_instead):
            self.assertFails(self.judged(sidebar(flushed=42, tail=((43, STAMP_AFTER),), edit=edit)), "at the last look ")

    def test_bytes_that_differ_with_no_sequence_risen_fail(self):
        self.assertFails(self.judged(sidebar(order=1)), "no sequence rose")
        self.assertFails(self.judged(sidebar(indent=1)), "no sequence rose")

    def test_spaces_between_tokens_are_not_data(self):
        """The rule compares the files as JSON (the ruling's condition 1): the same save printed
        with other spacing is the same data."""
        self.assertEqual(self.judged(sidebar(flushed=42, tail=((43, STAMP_AFTER),), indent=1))[0], [])

    # Whose save

    def test_the_same_save_with_no_darni_of_the_persons_fails(self):
        again = dict(DARNI, started="Mon Dec  7 16:00:00 2026")
        other = dict(DARNI, pid=4711)
        for before, after in ((None, None), (DARNI, None), (None, DARNI), (DARNI, again), (DARNI, other)):
            with self.subTest(str((before, after))):
                history = (self.folder / "History.json").read_text()
                failures, reported = self.judged(journal_only(), change=lambda: self.rewrite("History.json", history),
                                                 owner_before=before, owner_after=after)
                self.assertEqual(reported, [])
                self.assertEqual(len(failures), 2)
                self.assertIn('"History.json" was written again with the same contents', failures[0])
                self.assertIn("no Darni of the person's ran from before the run to after it", failures[1])

    def test_the_same_save_beside_a_process_that_is_not_the_persons_app_fails(self):
        history = (self.folder / "History.json").read_text()
        why = "the process that holds the person's engine profile (pid 5374) does not run from /Applications/ReArc.app"
        failures, reported = self.judged(journal_only(), change=lambda: self.rewrite("History.json", history), not_the_persons_app=why)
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
        self.rewrite("sidebar.json", sidebar(flushed=42, tail=((43, STAMP_AFTER),)))
        last = watch.entries(str(self.folder))
        self.rewrite("sidebar.json", sidebar(flushed=43, tail=((44, STAMP_AFTER),)))        # between the look's two reads
        journal = {"before": sidebar_first, "after": watch.read_journal_look(str(self.folder), last), "began": BEGAN, "ended": ENDED,
                   "not_the_persons_app": None}
        self.assertFails(watch.judge(first, last, DARNI, DARNI, journal), "it changed while the last look read it")
        self.assertFails(watch.judge(first, last, DARNI, DARNI, None), "the file was not read as JSON")

    # The whole of it, as release.sh runs it

    def in_process(self, *arguments):
        out = io.StringIO()
        with contextlib.redirect_stdout(out), contextlib.redirect_stderr(out):
            status = watch.main(list(arguments))
        return status, out.getvalue()

    def test_the_run_passes_with_a_note_that_names_fields_and_numbers_only(self):
        history = (self.folder / "History.json").read_text()
        now = watch.time.time()
        with mock.patch.object(watch, "owner_process", return_value=DARNI), mock.patch.object(watch, "why_not_the_persons_app", return_value=None):
            status, _ = self.in_process("snapshot", "--out", str(self.before), "--folder", str(self.folder))
            self.assertEqual(status, 0)
            kept = self.before.read_text()
            for secret in (SECRET_TITLE, SECRET_ADDRESS, "private.example", TAB1, "Personal"):
                self.assertNotIn(secret, kept, "the first look keeps digests and the three numbers, never contents")
            self.assertEqual(json.loads(kept)["sidebar"]["tail"], [[42, STAMP_BEFORE]])
            self.rewrite("sidebar.json", sidebar(flushed=42, tail=((43, now - watch.TIMESTAMP_EPOCH),), order=1))
            self.rewrite("History.json", history)
            status, said = self.in_process("compare", "--before", str(self.before))
        self.assertEqual(status, 0, said)
        lines = said.splitlines()
        self.assertEqual(len(lines), 3, said)
        self.assertTrue(lines[0].startswith('owner data: NOTE "History.json" was written again with the same contents ('), lines[0])
        self.assertTrue(lines[1].startswith('owner data: NOTE "sidebar.json" has other contents ('), lines[1])
        self.assertIn("in its journal's numbers only (lastFlushedSequence 41 → 42, journalPersistedTail[0].sequence 42 → 43, "
                      "journalPersistedTail[0].timestamp 786890000.5 → ", lines[1])
        self.assertTrue(lines[1].endswith(": the person's Darni (pid 5374) ran from before the run to after it, which saves that file by itself"), lines[1])
        self.assertTrue(lines[2].startswith("owner data: PASS "), lines[2])
        self.assertIn("5 file(s), 3 of them with the same contents", lines[2])
        self.assertNoContents(said)

    def test_the_run_fails_on_one_changed_title_and_says_no_contents(self):
        def title(data): value_of(data["tabsByID"], TAB1)["title"] = "Another secret"
        now = watch.time.time()
        with mock.patch.object(watch, "owner_process", return_value=DARNI), mock.patch.object(watch, "why_not_the_persons_app", return_value=None):
            self.in_process("snapshot", "--out", str(self.before), "--folder", str(self.folder))
            self.rewrite("sidebar.json", sidebar(flushed=42, tail=((43, now - watch.TIMESTAMP_EPOCH),), order=1, edit=title))
            status, said = self.in_process("compare", "--before", str(self.before))
        self.assertEqual(status, 1, said)
        self.assertIn("owner data: FAIL", said)
        self.assertIn("more than lastFlushedSequence and journalPersistedTail's sequence and timestamp differs in its data", said)
        self.assertIn("and the sidebar's journal numbers (lastFlushedSequence, journalPersistedTail sequence and timestamp) "
                      "with the history file written again unchanged", said)
        self.assertNotIn("PASS", said)
        self.assertNotIn("Another secret", said)
        self.assertNoContents(said)

    def test_the_script_itself_fails_the_save_beside_a_process_that_is_not_the_persons_app(self):
        """Nothing put in by a test: the profile's lock names this test's own process, which runs
        throughout and is not /Applications/ReArc.app."""
        self.held_by(os.getpid())
        self.snapshot()
        self.rewrite("sidebar.json", sidebar(flushed=42, tail=((43, watch.time.time() - watch.TIMESTAMP_EPOCH),), order=1))
        result = self.compare()
        self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
        self.assertIn("owner data: FAIL", result.stdout)
        self.assertIn(f"(pid {os.getpid()}) does not run from /Applications/ReArc.app", result.stdout)
        self.assertNoContents(result.stdout)
        # And with no process holding the profile at all.
        self.held_by(None)
        self.snapshot()
        self.rewrite("sidebar.json", sidebar(flushed=43, tail=((44, watch.time.time() - watch.TIMESTAMP_EPOCH),)))
        result = self.compare()
        self.assertEqual(result.returncode, 1)
        self.assertIn("no Darni of the person's ran from before the run to after it", result.stdout)

    def test_a_first_look_of_another_version_cannot_be_compared(self):
        self.snapshot()
        look = json.loads(self.before.read_text())
        self.assertEqual(look["version"], 2)
        look["version"] = 1
        self.before.write_text(json.dumps(look))
        result = self.compare()
        self.assertEqual(result.returncode, 2)
        self.assertIn("another version", result.stderr)


if __name__ == "__main__":
    unittest.main()
