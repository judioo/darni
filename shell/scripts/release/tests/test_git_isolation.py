"""The release-script tests keep git to their own repositories (git_isolation.py), and the
pipeline scripts never write main or a tag (security's MUSTs after
security/INCIDENT-2026-12-14-test-loop-git-dir.md).

- Every test module that runs git imports git_isolation and runs git only through it.
- With every git location variable pointing at a sentinel repository, the suites that make
  repositories (the heavy-job wiring, the train, affected-tests) leave the sentinel's refs,
  tags, HEAD and index byte-identical. A control shows the sentinel notices a leak.
- heavy-job.sh runs no git; train.sh and the Python helpers run only the git subcommands
  pinned below, and a train on a made-up repository moves no ref but its own train branch
  (test_train.TrainSafetyTests).
"""
import ast
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile
import unittest

import git_isolation

TESTS = Path(__file__).resolve().parent
SCRIPTS = TESTS.parents[1]


def sentinel_state(git_dir: Path) -> dict:
    """Every byte that says where refs point and what is staged."""
    state = {}
    for path in sorted([git_dir / "HEAD", git_dir / "index", git_dir / "packed-refs", *(git_dir / "refs").rglob("*")]):
        if path.is_file():
            state[str(path.relative_to(git_dir))] = path.read_bytes()
    return state


class StaticTests(unittest.TestCase):
    def test_the_variables_are_securitys_list(self):
        self.assertEqual(set(git_isolation.GIT_LOCATION_VARIABLES),
                         {"GIT_DIR", "GIT_WORK_TREE", "GIT_INDEX_FILE", "GIT_OBJECT_DIRECTORY", "GIT_ALTERNATE_OBJECT_DIRECTORIES",
                          "GIT_COMMON_DIR", "GIT_CEILING_DIRECTORIES"})

    def test_every_module_that_runs_git_runs_it_through_git_isolation(self):
        # subprocess.run(["git", …]) or a ["git", "<not -C>" …] list: both bypass git_isolation.run
        q = "[\"']"
        raw = re.compile(rf"subprocess\.(run|Popen|check_output|check_call|call)\(\s*\[\s*{q}git{q}|\[\s*{q}git{q},\s*{q}(?!-C{q})")
        for path in sorted(TESTS.glob("*.py")):
            if path.name in ("git_isolation.py", Path(__file__).name):   # the helper, and this checker's own pattern text
                continue
            text = path.read_text()
            with self.subTest(path.name):
                self.assertIsNone(raw.search(text), "git only as git_isolation.run([\"git\", \"-C\", <own folder>, …])")
                if '"git"' in text or "'git'" in text:
                    tree = ast.parse(text)   # a module-level import, not text inside a string
                    imported = {alias.name for node in tree.body if isinstance(node, ast.Import) for alias in node.names}
                    self.assertIn("git_isolation", imported)

    def test_run_refuses_git_without_a_folder(self):
        for command in (["git", "status"], ["git", "clone", "a", "b"], ["sh", "-c", "git status"]):
            with self.assertRaises(ValueError):
                git_isolation.run(command)

    def test_outside_a_temporary_folder_only_reads_run(self):
        checkout = TESTS.parents[3]
        self.assertFalse(git_isolation.is_temporary(checkout))
        self.assertEqual(git_isolation.READ_SUBCOMMANDS, ("ls-files", "rev-parse", "show", "log", "cat-file", "grep", "diff"))
        for read in (["rev-parse", "HEAD"], ["-c", "core.quotepath=off", "ls-files", "-z"], ["diff", "--stat", "HEAD"],
                     ["log", "-1"], ["cat-file", "-t", "HEAD"], ["show", "-s", "HEAD"], ["grep", "-q", "heavy-job"]):
            with self.subTest(read):
                git_isolation.run(["git", "-C", str(checkout), *read], capture_output=True)
        for write in (["commit", "-m", "x"], ["tag", "x"], ["update-ref", "refs/heads/x", "HEAD"], ["checkout", "-b", "x"],
                      ["-c", "user.name=t", "commit", "--allow-empty", "-m", "x"], ["init"], ["add", "-A"], ["branch", "x"],
                      ["reset"], ["diff", "--output=/tmp/x", "HEAD"], ["clone", ".", "/tmp/x"], ["worktree", "add", "/tmp/x"]):
            with self.subTest(write), self.assertRaises(ValueError):
                git_isolation.run(["git", "-C", str(checkout), *write], capture_output=True)

    def test_in_a_temporary_folder_writes_run(self):
        with tempfile.TemporaryDirectory(prefix="darni-git-isolation-") as folder:
            self.assertTrue(git_isolation.is_temporary(folder))
            self.assertEqual(git_isolation.run(["git", "-C", folder, "init", "-q"], capture_output=True).returncode, 0)

    def test_importing_it_scrubs_this_process(self):
        for name in git_isolation.GIT_LOCATION_VARIABLES:
            self.assertNotIn(name, os.environ)
        self.assertNotIn("GIT_DIR", git_isolation.scrubbed({"GIT_DIR": "/x", "PATH": "/bin"}))
        self.assertEqual(git_isolation.scrubbed({"GIT_DIR": "/x", "PATH": "/bin"}), {"PATH": "/bin"})


class SentinelTests(unittest.TestCase):
    """A loop that exported GIT_DIR is what wrote main on 2026-12-14. Here every location variable
    points at a sentinel repository while whole test modules run."""

    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(prefix="darni-git-sentinel-")
        self.addCleanup(self.temp.cleanup)
        self.sentinel = Path(self.temp.name) / "sentinel"
        self.sentinel.mkdir()
        git = ["git", "-C", str(self.sentinel), "-c", "user.name=s", "-c", "user.email=s@example.invalid"]
        git_isolation.run([*git, "init", "-q", "-b", "main"], check=True, capture_output=True)
        (self.sentinel / "kept.txt").write_text("kept\n")
        git_isolation.run([*git, "add", "kept.txt"], check=True, capture_output=True)
        git_isolation.run([*git, "commit", "-q", "-m", "sentinel"], check=True, capture_output=True)
        git_isolation.run([*git, "tag", "sentinel-tag"], check=True, capture_output=True)
        (self.sentinel / "staged.txt").write_text("staged\n")
        git_isolation.run([*git, "add", "staged.txt"], check=True, capture_output=True)   # the index holds more than HEAD
        self.git_dir = self.sentinel / ".git"
        self.leak = {**os.environ, "GIT_DIR": str(self.git_dir), "GIT_WORK_TREE": str(self.sentinel),
                     "GIT_INDEX_FILE": str(self.git_dir / "index"), "GIT_COMMON_DIR": str(self.git_dir),
                     "GIT_OBJECT_DIRECTORY": str(self.git_dir / "objects"), "GIT_ALTERNATE_OBJECT_DIRECTORIES": str(self.git_dir / "objects"),
                     "GIT_CEILING_DIRECTORIES": "/"}

    def test_the_sentinel_notices_a_leak(self):
        # The control: what the wiring tests did on 2026-12-14, a commit in a fresh folder with
        # GIT_DIR exported (run through sh on purpose: this is the leak, not a test's git).
        before = sentinel_state(self.git_dir)
        folder = Path(self.temp.name) / "fixture"
        folder.mkdir()
        subprocess.run(["sh", "-c", 'cd "$0" && git init -q && git add -A && git -c user.name=t -c user.email=t@example.invalid '
                        'commit -q --allow-empty -m fixture && git tag leaked', str(folder)],
                       env={**os.environ, "GIT_DIR": str(self.git_dir)}, capture_output=True)
        after = sentinel_state(self.git_dir)
        self.assertNotEqual(before, after)
        self.assertIn("refs/tags/leaked", after)

    def test_the_repository_making_suites_leave_the_sentinel_byte_identical(self):
        before = sentinel_state(self.git_dir)
        self.assertIn("refs/tags/sentinel-tag", before)
        result = subprocess.run([sys.executable, "-B", "-m", "unittest", "test_heavy_job_wiring", "test_train", "test_affected_tests"],
                                cwd=TESTS, env=self.leak, capture_output=True, text=True, timeout=1200)
        self.assertEqual(result.returncode, 0, result.stderr[-3000:])
        self.assertRegex(result.stderr, r"Ran \d+ tests")
        self.assertEqual(sentinel_state(self.git_dir), before, "refs, tags, HEAD and index unchanged")
        log = git_isolation.run(["git", "-C", str(self.sentinel), "log", "--format=%s", "--all"], capture_output=True, text=True).stdout
        self.assertEqual(log, "sentinel\n")


class PipelineScriptsTests(unittest.TestCase):
    """What the pipeline scripts may do with git: read, and on their own train branch merge."""

    @staticmethod
    def code_lines(path: Path):
        return [line for line in path.read_text().splitlines() if line.strip() and not line.lstrip().startswith("#")]

    def test_heavy_job_runs_no_git(self):
        for line in self.code_lines(SCRIPTS / "heavy-job.sh"):
            self.assertIsNone(re.search(r"(^|[\s;(|&`$])git\s", line), line)

    def test_train_runs_only_these_git_commands(self):
        allowed = [
            r'git -C "\$(SCRIPTS|REPO|tree)" rev-parse( --show-toplevel| --verify -q "[^"]+"| "\$branch"| HEAD| --git-common-dir| --abbrev-ref HEAD| --short HEAD)?',
            r'git -C "\$REPO" worktree list --porcelain',
            r'git -C "\$REPO" worktree add -q --detach "\$tree" main',
            r'git -C "\$tree" status --porcelain --untracked-files=no',
            r'git -C "\$tree" checkout -q -b "\$train" main',
            r'git checkout -- shell/Package.resolved',
            r'git diff --quiet -- shell/Package.resolved',
            r'git -C "\$tree" merge -q --no-ff --no-edit -m "Train \$stamp: merge \$branch" "\$branch"',
            r'git -C "\$tree" merge --abort',
            r'git -C "\$tree" diff --name-only --diff-filter=U',
        ]
        found = []
        for line in self.code_lines(SCRIPTS / "train.sh"):
            for match in re.finditer(r'git(?: -C "[^"]+")? [^|;)>&]+', line):
                command = re.sub(r"\s+\d*$", "", match.group(0))   # up to a redirection, a pipe or a ;
                found.append(command)
                with self.subTest(command):
                    self.assertTrue(any(re.fullmatch(pattern, command) for pattern in allowed), command)
        self.assertGreaterEqual(len(found), 10, found)
        joined = "\n".join(found)
        for word in (" tag", " push", " update-ref", " branch", " reset", " fetch", " commit"):
            self.assertNotIn(word, joined)

    def test_the_python_helpers_only_read_git(self):
        for name in ("train_summary.py", "affected_tests.py"):
            text = (SCRIPTS / name).read_text()
            calls = re.findall(r'git\((?:tree|repo|Path\.cwd\(\)), "([a-z-]+)"', text)
            calls += re.findall(r'\["git", "-C", str\(repo\), "([a-z-]+)"', text)
            with self.subTest(name):
                self.assertTrue(calls, "found its git calls")
                self.assertLessEqual(set(calls), {"rev-parse", "diff", "ls-files", "show", "ls-tree", "cat-file"}, calls)


if __name__ == "__main__":
    unittest.main()
