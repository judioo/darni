"""clean-selftest-debugger-log.py (security QD-01) on a log and fixture folders of the test's own.
It is never run on the person's file here."""
import hashlib
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
import uuid

SCRIPT = Path(__file__).resolve().parents[2] / "clean-selftest-debugger-log.py"
VERBS = ["attach", "stop", "detach", "attach", "turn-off", "detach", "attach", "detach", "attach", "detach", "attach", "turn-off", "detach"]


def chromium_id(folder):
    digest = hashlib.sha256(os.path.realpath(folder).encode()).hexdigest()[:32]
    return "".join(chr(ord("a") + int(digit, 16)) for digit in digest)


class CleanTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(prefix="darni-clean-log-")
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name).resolve()
        self.fixtures = self.root / "T"
        self.fixtures.mkdir()
        self.data = self.root / "ReArc"
        (self.data / "Chromium").mkdir(parents=True)
        self.log = self.data / "debugger.log"
        self.backups = self.root / "backups"
        self.whole = [self.fixture() for _ in range(3)]
        self.partial = self.fixture()
        self.cleared = chromium_id(self.root / "T" / f"rearc-selftest-extensions-{uuid.uuid4()}".upper() / "debugger")  # its folder is gone
        self.own = "abcdefghijklmnopabcdefghijklmnop"       # an extension of the person's own
        lines = []
        for index, fixture in enumerate(self.whole):
            lines += [self.line(fixture, verb, hour=index) for verb in VERBS]
        lines += [self.line(self.partial, verb, hour=5) for verb in VERBS[:4]]
        lines += [self.line(self.cleared, verb, hour=6) for verb in VERBS]
        lines += [self.line(self.own, verb, hour=7) for verb in VERBS]            # thirteen lines too, and never a fixture
        lines += [self.line(self.own, "attach", hour=8), "a line of another kind\n", "\n"]
        self.lines = lines
        self.log.write_text("".join(lines))
        self.log.chmod(0o600)

    def fixture(self):
        folder = self.fixtures / f"rearc-selftest-extensions-{str(uuid.uuid4()).upper()}" / "debugger"
        folder.mkdir(parents=True)
        return chromium_id(folder)

    def line(self, extension, verb, hour):
        return f"2026-12-0{1 + hour % 4}T{hour:02d}:00:00Z debugger {verb} extension={extension} tab={str(uuid.uuid4()).upper()} session=1\n"

    def run_clean(self, *arguments):
        return subprocess.run([sys.executable, "-I", str(SCRIPT), "--log", str(self.log), "--fixtures", str(self.fixtures),
                               "--backup-dir", str(self.backups), *arguments], capture_output=True, text=True, timeout=60)

    def test_the_default_only_counts(self):
        before = self.log.read_bytes()
        stat_before = self.log.stat()
        result = self.run_clean()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("fixture folders found in the temporary directory: 4", result.stdout)
        self.assertIn(f"lines in the log: {len(self.lines)}", result.stdout)
        self.assertIn("the self-test's, whole runs: 39 lines of 3 fixture ids (13 lines each)", result.stdout)
        self.assertIn("kept unless --include-partial-fixtures: 4 lines of 1 fixture ids with another number of lines", result.stdout)
        self.assertIn(f"    fixture {self.partial}: 4 lines", result.stdout, "a partial run's fixture is listed, with its lines")
        self.assertIn("39 lines would be removed with --apply --owner-agreed, 43 with --include-partial-fixtures as well", result.stdout)
        self.assertIn("kept: 27 lines of 2 ids that are no fixture found on this Mac", result.stdout)
        self.assertIn("kept: 2 lines that are not debugger session lines", result.stdout)
        self.assertIn("dry run: nothing was changed", result.stdout)
        self.assertEqual(self.log.read_bytes(), before)
        self.assertEqual((self.log.stat().st_mtime_ns, self.log.stat().st_ino), (stat_before.st_mtime_ns, stat_before.st_ino))
        self.assertFalse(self.backups.exists())
        # Counts, and the partial runs' fixture ids: no other id, no tab, no line.
        for secret in self.whole + [self.cleared, self.own, "tab=", "attach"]:
            self.assertNotIn(secret, result.stdout + result.stderr)

    def test_apply_needs_the_persons_agreement(self):
        before = self.log.read_bytes()
        result = self.run_clean("--apply")
        self.assertEqual(result.returncode, 1)
        self.assertIn("--owner-agreed", result.stderr)
        self.assertEqual(self.log.read_bytes(), before)

    def test_apply_is_refused_while_the_persons_darni_runs(self):
        (self.data / "Chromium" / "SingletonLock").symlink_to(f"Some-Mac.local-{os.getpid()}")
        before = self.log.read_bytes()
        result = self.run_clean("--apply", "--owner-agreed")
        self.assertEqual(result.returncode, 1)
        self.assertIn(f"the person's Darni is running (pid {os.getpid()})", result.stderr)
        self.assertEqual(self.log.read_bytes(), before)
        self.assertFalse(self.backups.exists())

    def test_apply_removes_whole_runs_of_found_fixtures_and_nothing_else(self):
        # A lock left by a Darni that has quit names a process that is gone.
        gone = subprocess.Popen(["/usr/bin/true"])
        gone.wait()
        (self.data / "Chromium" / "SingletonLock").symlink_to(f"Some-Mac.local-{gone.pid}")
        before = self.log.read_text()
        result = self.run_clean("--apply", "--owner-agreed")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn(f"removed 39 lines; {len(self.lines) - 39} left", result.stdout)
        after = self.log.read_text()
        for fixture in self.whole:
            self.assertNotIn(fixture, after)
        expected = "".join(line for line in self.lines if not any(f"extension={fixture} " in line for fixture in self.whole))
        self.assertEqual(after, expected, "every other line is there, in order, byte for byte")
        self.assertEqual(after.count(self.partial), 4, "a run that stopped early stays")
        self.assertEqual(after.count(self.cleared), 13, "an id with no fixture folder stays, even with thirteen lines")
        self.assertEqual(after.count(self.own), 14)
        self.assertEqual(self.log.stat().st_mode & 0o777, 0o600)
        backups = list(self.backups.iterdir())
        self.assertEqual(len(backups), 1)
        self.assertEqual(backups[0].read_text(), before)
        self.assertEqual(backups[0].stat().st_mode & 0o777, 0o600)
        # Again: nothing left to remove, nothing changed.
        again = self.run_clean("--apply", "--owner-agreed")
        self.assertEqual(again.returncode, 0)
        self.assertIn("nothing to remove", again.stdout)
        self.assertEqual(self.log.read_text(), after)

    def lock_gone(self):
        """A lock left by a Darni that has quit names a process that is gone."""
        gone = subprocess.Popen(["/usr/bin/true"])
        gone.wait()
        lock = self.data / "Chromium" / "SingletonLock"
        if lock.is_symlink():
            lock.unlink()
        lock.symlink_to(f"Some-Mac.local-{gone.pid}")

    def test_partial_runs_go_only_with_the_switch_and_the_persons_agreement(self):
        self.lock_gone()
        before = self.log.read_text()
        # Without --apply, or without --owner-agreed, the switch changes nothing.
        for arguments in [["--include-partial-fixtures"], ["--include-partial-fixtures", "--apply"], ["--include-partial-fixtures", "--owner-agreed"]]:
            result = self.run_clean(*arguments)
            self.assertEqual(self.log.read_text(), before, arguments)
            self.assertIn("kept unless --include-partial-fixtures: 4 lines", result.stdout, arguments)
        result = self.run_clean("--apply", "--owner-agreed", "--include-partial-fixtures")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn("the self-test's, partial runs: 4 lines of 1 fixture ids", result.stdout)
        self.assertIn(f"removed 43 lines; {len(self.lines) - 43} left", result.stdout)
        after = self.log.read_text()
        self.assertNotIn(self.partial, after)
        expected = "".join(line for line in self.lines if not any(f"extension={fixture} " in line for fixture in self.whole + [self.partial]))
        self.assertEqual(after, expected, "every other line is there, in order, byte for byte")
        self.assertEqual(after.count(self.cleared), 13)

    def test_an_id_with_no_fixture_folder_survives_every_flag_combination(self):
        """Security's addendum: the id with no fixture folder on disk (30 lines on the person's Mac)
        is never removed, whatever is asked; no switch reaches it."""
        unknown = "ponmlkjihgfedcbaponmlkjihgfedcba"
        self.log.write_text("".join(self.lines) + "".join(self.line(unknown, VERBS[index % 13], hour=9) for index in range(30)))
        flags = ["--apply", "--owner-agreed", "--include-partial-fixtures"]
        for mask in range(1 << len(flags)):
            chosen = [flag for index, flag in enumerate(flags) if mask & (1 << index)]
            for running in (False, True):
                lock = self.data / "Chromium" / "SingletonLock"
                if lock.is_symlink():
                    lock.unlink()
                if running:
                    lock.symlink_to(f"Some-Mac.local-{os.getpid()}")
                else:
                    self.lock_gone()
                self.run_clean(*chosen)
                text = self.log.read_text()
                self.assertEqual(text.count(f"extension={unknown} "), 30, f"{chosen}, Darni running {running}")
                self.assertEqual(text.count(f"extension={self.cleared} "), 13, f"{chosen}, Darni running {running}")
                self.assertEqual(text.count(f"extension={self.own} "), 14, f"{chosen}, Darni running {running}")
        # The run that applied everything did remove the fixtures' lines: the survivors are not a run that did nothing.
        final = self.log.read_text()
        for fixture in self.whole + [self.partial]:
            self.assertNotIn(fixture, final)

    def test_a_fixture_id_is_chromiums_id_of_its_folder(self):
        # crx_file::id_util::GenerateIdForPath: SHA-256 of the path, the first 32 hex digits as a to p.
        folder = self.fixtures / "rearc-selftest-extensions-00000000-0000-0000-0000-000000000000" / "debugger"
        folder.mkdir(parents=True)
        expected = hashlib.sha256(str(folder).encode()).hexdigest()[:32].translate(str.maketrans("0123456789abcdef", "abcdefghijklmnop"))
        self.log.write_text("".join(self.line(expected, verb, hour=1) for verb in VERBS))
        result = self.run_clean()
        self.assertIn("whole runs: 13 lines of 1 fixture ids", result.stdout)

    def test_folders_that_are_not_the_fixtures_give_no_id(self):
        # Another name, a link to a fixture root, a fixture root with no debugger folder.
        other = self.fixtures / "some-other-folder" / "debugger"
        other.mkdir(parents=True)
        (self.fixtures / "rearc-selftest-extensions-11111111-1111-1111-1111-111111111111").symlink_to(self.fixtures / "some-other-folder")
        (self.fixtures / "rearc-selftest-extensions-22222222-2222-2222-2222-222222222222").mkdir()
        self.log.write_text("".join(self.line(chromium_id(other), verb, hour=1) for verb in VERBS))
        result = self.run_clean()
        self.assertIn("whole runs: 0 lines of 0 fixture ids", result.stdout)
        self.assertIn("kept: 13 lines of 1 ids that are no fixture found on this Mac", result.stdout)

    def test_no_log_and_a_log_that_is_not_a_plain_file(self):
        self.log.unlink()
        self.assertEqual(self.run_clean().returncode, 0)
        self.log.symlink_to(self.root / "elsewhere")
        (self.root / "elsewhere").write_text("x")
        result = self.run_clean("--apply", "--owner-agreed")
        self.assertEqual(result.returncode, 1)
        self.assertIn("not a plain file", result.stderr)
        self.assertEqual((self.root / "elsewhere").read_text(), "x")


if __name__ == "__main__":
    unittest.main()
