"""scripts/train.sh on a made-up repository: the train branch, merges in order, a conflict that
stops it, the checks in one heavy job (stub `swift` and compile check, the real unittest runner on
a tiny release suite), the summary and the likely culprit. main is never moved. The lock and the
records are temporary paths."""
import os
from pathlib import Path
import re
import shutil
import subprocess
import tempfile
import textwrap
import unittest

import test_affected_tests

import git_isolation  # first: no GIT_DIR or the like reaches any git these tests run

SCRIPTS = Path(__file__).resolve().parents[2]

def xctest(module, suite, test, result="passed"):
    return f"Test Case '-[{module}.{suite} {test}]' started.\nTest Case '-[{module}.{suite} {test}]' {result} (0.002 seconds).\n"


# swift test's lines as rc-tests-summary.py reads them: 4 + 3 XCTest (one skipped) and 2 Swift Testing.
PASSING = (xctest("SidebarModelTests", "TabTests", "testTab") + xctest("SidebarModelTests", "TabTests", "testTwo")
           + xctest("SidebarModelTests", "TabTests", "testThree") + xctest("SidebarModelTests", "TabTests", "testSkip", "skipped")
           + xctest("ReArcTests", "CaptureMenuTests", "testOne") + xctest("ReArcTests", "CaptureMenuTests", "testTwo")
           + xctest("ReArcTests", "SidebarShellTests", "testToggle")
           + "\u25c7 Test row() started.\n\u2714 Test row() passed after 0.01 seconds.\n"
           + "\u25c7 Test other() started.\n\u2714 Test other() passed after 0.01 seconds.\n")
FAILING = PASSING.replace("CaptureMenuTests testOne]' passed", "CaptureMenuTests testOne]' failed")


class TrainCase(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(prefix="darni-train-")
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        self.repo = self.root / "repo"
        for path, content in test_affected_tests.FILES.items():
            self.write(path, content)
        for name in ("train.sh", "train_summary.py", "affected_tests.py", "affected-tests.sh", "heavy-job.sh", "package-resolved.sh",
                     "engine-build-env.sh", "release/rc-tests-summary.py"):
            shutil.copy(SCRIPTS / name, self.repo / "shell/scripts" / name)
        self.calls = self.root / "calls.txt"
        check = self.repo / "shell/scripts/chromium-compile-check.sh"
        check.write_text(textwrap.dedent(f'''\
            #!/bin/bash
            echo "compile shell=$DARNI_SHELL_DIR held=$DARNI_HEAVY_JOB_HELD" >> "{self.calls}"
            if [ -n "${{STUB_COMPILE_ERROR:-}}" ]; then
              echo "$DARNI_SHELL_DIR/$STUB_COMPILE_ERROR:3:1: error: no such thing"
              echo "compile check: 1 Swift errors, swift build exit 1, 9 s; log x"; exit 1
            fi
            echo "compile check: 0 Swift errors, swift build exit 0, 9 s; log x"
            '''))
        check.chmod(0o755)
        self.git("init", "-q", "-b", "main")
        self.git("add", ".")
        self.git("commit", "-q", "-m", "base")
        self.bin = self.root / "bin"
        self.bin.mkdir()
        (self.root / "passing.txt").write_text(PASSING)
        swift = self.bin / "swift"
        swift.write_text(textwrap.dedent(f'''\
            #!/bin/bash
            echo "swift $* pwd=$PWD held=${{DARNI_HEAVY_JOB_HELD-none}}" >> "{self.calls}"
            echo '{{}}' > Package.resolved
            cat "${{STUB_SWIFT_OUTPUT:-{self.root / 'passing.txt'}}}"
            exit ${{STUB_SWIFT_EXIT:-0}}
            '''))
        swift.chmod(0o755)
        self.records = self.root / "records"
        self.tree = self.root / "train-tree"
        self.env = git_isolation.scrubbed({**os.environ, "PATH": f"{self.bin}:{os.environ['PATH']}", "DARNI_HEAVY_JOB_LOCK": str(self.root / "heavy.lock"),
                    "DARNI_HEAVY_JOB_POLL": "0.05", "DARNI_TRAIN_RECORDS": str(self.records), "DARNI_TRAIN_STAMP": "20261214-1530",
                    "DARNI_TRAIN_WORKTREE": str(self.tree)})
        self.env.pop("DARNI_HEAVY_JOB_HELD", None)
        self.main = self.git("rev-parse", "main").strip()

    def write(self, path, content):
        target = self.repo / path
        target.parent.mkdir(parents=True, exist_ok=True)
        target.write_text(content)

    def git(self, *arguments, cwd=None):
        return git_isolation.run(["git", "-C", str(cwd or self.repo), "-c", "user.name=t", "-c", "user.email=t@example.invalid", *arguments],
                              check=True, capture_output=True, text=True).stdout

    def branch(self, name, changes):
        self.git("checkout", "-q", "-b", name, "main")
        for path, content in changes.items():
            self.write(path, content)
        self.git("add", ".")
        self.git("commit", "-q", "-m", name)
        self.git("checkout", "-q", "main")

    def train(self, *arguments, **env):
        return subprocess.run([str(self.repo / "shell/scripts/train.sh"), *arguments], cwd=self.repo, capture_output=True, text=True,
                              timeout=120, env={**self.env, **env})

    def summary(self):
        return (self.records / "20261214-1530" / "summary.md").read_text()

    def calls_made(self):
        return self.calls.read_text().splitlines() if self.calls.exists() else []


class TrainTests(TrainCase):
    def setUp(self):
        super().setUp()
        self.branch("t3/capture", {"shell/Sources/ReArc/Capture/CaptureMenu.swift": "struct CaptureMenu { var x = 1 }\nfinal class CaptureMenuModel {}\n"})
        self.branch("t3/docs", {"docs/NOTES.md": "more notes\n"})
        self.branch("t3/clash", {"shell/Sources/ReArc/Capture/CaptureMenu.swift": "struct CaptureMenu { var y = 2 }\n"})
        self.branch("t3/chromium", {"shell/Sources/ReArc/Chromium/ChromiumThing.swift": "#if REARC_CHROMIUM\nstruct ChromiumThing { }\n#endif\n"})

    def test_a_green_train_merges_in_order_runs_the_checks_once_and_leaves_main_alone(self):
        result = self.train("t3/capture", "t3/docs")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        log = self.git("log", "--format=%s", "--first-parent", "train/20261214-1530", cwd=self.tree).splitlines()
        self.assertEqual(log[:2], ["Train 20261214-1530: merge t3/docs", "Train 20261214-1530: merge t3/capture"])
        self.assertEqual(self.git("rev-parse", "main").strip(), self.main, "main is not moved")
        self.assertEqual(self.calls_made(), [f"swift test pwd={self.tree}/shell held=train-20261214-1530",
                                             f"compile shell={self.tree}/shell held=train-20261214-1530"])
        summary = self.summary()
        self.assertIn("**GREEN**", summary)
        self.assertIn("git merge --ff-only train/20261214-1530", summary)
        self.assertIn("`swift test` (exit 0): PASS. XCTest 7 tests (ReArcTests 3, SidebarModelTests 4), 0 failed, 1 skipped, "
                      "0 unfinished; Swift Testing 2 tests, 0 failed (counted by release/rc-tests-summary.py)", summary)
        self.assertIn("compile check (exit 0): compile check: 0 Swift errors", summary)
        self.assertRegex(summary, r"Release-script suite \(exit 0\): 3 tests, OK")
        self.assertRegex(summary, r"\| `t3/capture` \| `\w+` \| `\w+` \| pass \|")
        self.assertRegex(summary, r"\| `t3/docs` \| `\w+` \| `\w+` \| pass \|")
        self.assertEqual(self.git("status", "--porcelain", cwd=self.tree), "", "Package.resolved is put back")
        history = (self.root / "heavy.history.tsv").read_text().splitlines()
        self.assertEqual([line.split("\t")[0] for line in history[1:]], ["train-20261214-1530"])

    def test_a_conflict_stops_the_train_and_names_the_branch(self):
        result = self.train("t3/capture", "t3/clash", "t3/docs")
        self.assertEqual(result.returncode, 2)
        self.assertIn("CONFLICT merging t3/clash: shell/Sources/ReArc/Capture/CaptureMenu.swift", result.stderr)
        self.assertEqual(self.calls_made(), [], "no check ran")
        summary = self.summary()
        self.assertIn("STOPPED: merge conflict", summary)
        self.assertIn("| `t3/clash` |", summary)
        self.assertIn("conflict: shell/Sources/ReArc/Capture/CaptureMenu.swift", summary)
        self.assertNotIn("t3/docs", summary, "nothing after the conflict was merged")
        self.assertEqual(self.git("status", "--porcelain", cwd=self.tree), "", "the merge was aborted")
        self.assertEqual(self.git("log", "-1", "--format=%s", cwd=self.tree).strip(), "Train 20261214-1530: merge t3/capture")
        self.assertEqual(self.git("rev-parse", "main").strip(), self.main)

    def test_a_failing_test_points_at_the_branch_whose_tests_cover_it(self):
        (self.root / "failing.txt").write_text(FAILING)
        result = self.train("t3/capture", "t3/docs", STUB_SWIFT_OUTPUT=str(self.root / "failing.txt"), STUB_SWIFT_EXIT="1")
        self.assertEqual(result.returncode, 1)
        summary = self.summary()
        self.assertIn("**RED**", summary)
        self.assertIn("`swift test` (exit 1): FAIL: 1 failed.", summary)
        self.assertIn("failed: `ReArcTests.CaptureMenuTests`", summary)
        self.assertRegex(summary, r"\| `t3/capture` \|.*\| \*\*likely culprit\*\*: `ReArcTests.CaptureMenuTests` \|")
        self.assertRegex(summary, r"\| `t3/docs` \|.*\| pass \(no failing test in its reach\) \|")
        self.assertIn("Nothing was dropped", summary)
        self.assertEqual(self.git("rev-parse", "main").strip(), self.main)

    def test_a_swift_testing_failure_is_found_by_its_function(self):
        (self.root / "failing.txt").write_text(PASSING.replace("\u2714 Test row() passed", "\u2718 Test row() failed"))
        result = self.train("t3/capture", "t3/docs", STUB_SWIFT_OUTPUT=str(self.root / "failing.txt"), STUB_SWIFT_EXIT="1")
        self.assertEqual(result.returncode, 1)
        self.assertIn("failed: `ReArcTests.TabRowTests`", self.summary())

    def test_a_run_whose_log_has_no_test_is_red_even_at_exit_0(self):
        (self.root / "empty.txt").write_text("Build complete!\n")
        result = self.train("t3/docs", STUB_SWIFT_OUTPUT=str(self.root / "empty.txt"))
        self.assertEqual(result.returncode, 1)
        self.assertIn("FAIL: no test ran", self.summary())

    def test_a_compile_error_points_at_the_branch_that_touched_the_file(self):
        result = self.train("t3/capture", "t3/chromium", STUB_COMPILE_ERROR="Sources/ReArc/Chromium/ChromiumThing.swift")
        self.assertEqual(result.returncode, 1)
        summary = self.summary()
        self.assertIn("error in `shell/Sources/ReArc/Chromium/ChromiumThing.swift`", summary)
        self.assertRegex(summary, r"\| `t3/chromium` \|.*\*\*likely culprit\*\*: error in `shell/Sources/ReArc/Chromium/ChromiumThing.swift`")
        self.assertRegex(summary, r"\| `t3/capture` \|.*\| pass")

    def test_a_failing_release_test_points_at_the_branch_that_changed_its_script(self):
        self.branch("t3/foo", {"shell/scripts/foo-check.sh": "#!/bin/sh\nexit 1\n",
                               "shell/scripts/release/tests/test_foo_check.py": "import unittest\n\nclass T(unittest.TestCase):\n    def test_it(self):\n        self.fail('foo-check.sh')\n"})
        result = self.train("t3/docs", "t3/foo")
        self.assertEqual(result.returncode, 1)
        summary = self.summary()
        self.assertRegex(summary, r"Release-script suite \(exit 1\): 3 tests, FAILED failures=1")
        self.assertRegex(summary, r"\| `t3/foo` \|.*\*\*likely culprit\*\*: `test_foo_check`")
        self.assertRegex(summary, r"\| `t3/docs` \|.*\| pass")

    def test_detach_merges_now_and_the_checks_are_awaited(self):
        result = self.train("--detach", "t3/capture")
        self.assertEqual(result.returncode, 0, result.stderr)
        job = re.search(r"--await (\S+)", result.stdout).group(1)
        self.assertTrue(job.startswith("train-20261214-1530."))
        waited = subprocess.run([str(self.repo / "shell/scripts/heavy-job.sh"), "--await", job], capture_output=True, text=True,
                                timeout=120, env=self.env)
        self.assertEqual(waited.returncode, 0, waited.stdout + waited.stderr)
        self.assertIn("**GREEN**", self.summary())

    def test_the_train_worktree_is_reused_and_must_be_clean(self):
        self.assertEqual(self.train("t3/docs", DARNI_TRAIN_STAMP="20261214-1500").returncode, 0)
        (self.tree / "docs/NOTES.md").write_text("dirty\n")
        result = self.train("t3/capture")
        self.assertEqual(result.returncode, 64)
        self.assertIn("is not clean", result.stderr)
        self.git("checkout", "--", "docs/NOTES.md", cwd=self.tree)
        self.assertEqual(self.train("t3/capture").returncode, 0)
        self.assertEqual(self.git("rev-parse", "--abbrev-ref", "HEAD", cwd=self.tree).strip(), "train/20261214-1530")

    def test_wrong_usage(self):
        self.assertEqual(self.train().returncode, 64)
        self.assertEqual(self.train("no/such-branch").returncode, 64)
        self.assertEqual(self.train("--frob", "t3/docs").returncode, 64)
        self.assertEqual(self.train("t3/docs").returncode, 0)
        self.assertEqual(self.train("t3/docs").returncode, 64, "the same train name twice")
        self.assertIn("Usage: scripts/train.sh", self.train("--help").stdout)


class TrainSafetyTests(TrainCase):
    """A train moves no ref but its own train/<stamp> branch: not main, no tag; and the main
    checkout's HEAD and index stay byte-identical, green, red, conflicting or detached."""

    def refs(self):
        listed = self.git("for-each-ref", "--format=%(refname) %(objectname)").splitlines()
        return [line for line in listed if not line.startswith("refs/heads/train/")]

    def main_checkout_bytes(self):
        git_dir = self.repo / ".git"
        return {name: (git_dir / name).read_bytes() for name in ("HEAD", "index")}

    def test_no_train_writes_main_or_a_tag(self):
        self.branch("t3/capture", {"shell/Sources/ReArc/Capture/CaptureMenu.swift": "struct CaptureMenu { var x = 1 }\n"})
        self.branch("t3/clash", {"shell/Sources/ReArc/Capture/CaptureMenu.swift": "struct CaptureMenu { var y = 2 }\n"})
        (self.root / "failing.txt").write_text(FAILING)
        refs, checkout = self.refs(), self.main_checkout_bytes()
        runs = [("20261214-1601", ["t3/capture"], {}),
                ("20261214-1602", ["t3/capture"], {"STUB_SWIFT_OUTPUT": str(self.root / "failing.txt"), "STUB_SWIFT_EXIT": "1"}),
                ("20261214-1603", ["t3/capture", "t3/clash"], {}),
                ("20261214-1604", ["--detach", "t3/capture"], {})]
        for stamp, arguments, env in runs:
            with self.subTest(stamp):
                result = self.train(*arguments, DARNI_TRAIN_STAMP=stamp, **env)
                job = re.search(r"--await (\S+)", result.stdout)
                if job:
                    subprocess.run([str(self.repo / "shell/scripts/heavy-job.sh"), "--await", job.group(1)], capture_output=True,
                                   timeout=120, env=self.env)
                self.assertEqual(self.refs(), refs, "no ref moved but train/*")
                self.assertEqual(self.git("tag", "--list"), "")
                self.assertEqual(self.git("rev-parse", "main").strip(), self.main)
                self.assertEqual(self.main_checkout_bytes(), checkout, "the main checkout's HEAD and index")
        trains = self.git("for-each-ref", "--format=%(refname)", "refs/heads/train/").split()
        self.assertEqual(trains, [f"refs/heads/train/{stamp}" for stamp, _, _ in runs])


if __name__ == "__main__":
    unittest.main()
