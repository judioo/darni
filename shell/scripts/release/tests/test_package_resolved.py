"""shell/scripts/package-resolved.sh: shell/Package.resolved comes back exactly as it was before a
build, a change that was not committed included (moved here with the functions from
ios/scripts/test-build-helpers.sh), and every user sources it instead of a copy of its own."""
from pathlib import Path
import subprocess
import tempfile
import unittest

import git_isolation  # first: no GIT_DIR or the like reaches any git these tests run

SCRIPTS = Path(__file__).resolve().parents[2]
REPO = SCRIPTS.parents[1]


class PackageResolvedTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(prefix="darni-resolved-")
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        self.repo = self.root / "repo"
        (self.repo / "shell").mkdir(parents=True)
        (self.root / "keep").mkdir()
        self.file = self.repo / "shell/Package.resolved"
        self.file.write_text('{ "pins": ["committed"] }\n')
        git = ["git", "-C", str(self.repo), "-c", "user.name=t", "-c", "user.email=t@example.invalid"]
        for arguments in (["init", "-q"], ["add", "-A"], ["commit", "-q", "-m", "one"]):
            git_isolation.run([*git, *arguments], check=True, capture_output=True)

    def around(self, build):
        """keep, the build (shell), put back."""
        script = f'. "{SCRIPTS / "package-resolved.sh"}"; keep_package_resolved "{self.repo}" "{self.root / "keep"}"; {build}; put_back_package_resolved'
        subprocess.run(["bash", "-c", script], check=True, cwd=self.repo)
        return self.file.read_text() if self.file.exists() else None

    def test_a_clean_file_the_build_deleted_comes_back(self):
        self.assertEqual(self.around("rm shell/Package.resolved"), '{ "pins": ["committed"] }\n')

    def test_a_change_not_committed_comes_back_after_a_delete_or_a_rewrite(self):
        for build in ("rm shell/Package.resolved", "echo rewritten > shell/Package.resolved"):
            with self.subTest(build):
                self.file.write_text('{ "pins": ["not committed"] }\n')
                self.assertEqual(self.around(build), '{ "pins": ["not committed"] }\n')

    def test_a_file_the_build_left_alone_is_not_written(self):
        before = self.file.stat().st_mtime_ns
        self.around("sleep 1")
        self.assertEqual(self.file.stat().st_mtime_ns, before)

    def test_with_no_file_before_nothing_is_put_back(self):
        self.file.unlink()
        self.assertEqual(self.around("echo made by the build > shell/Package.resolved"), "made by the build\n")

    def test_every_user_sources_it_and_none_checks_the_file_out(self):
        users = ["ios/scripts/build-helpers.sh", "shell/scripts/chromium-compile-check.sh", "shell/scripts/train.sh",
                 "shell/scripts/affected_tests.py"]
        for user in users:
            text = (REPO / user).read_text()
            with self.subTest(user):
                self.assertIn("package-resolved.sh", text)
                self.assertNotIn("checkout -- shell/Package.resolved", text)
                self.assertNotIn("resolved_clean", text)
        self.assertNotIn("_darni_resolved_copy=", (REPO / "ios/scripts/build-helpers.sh").read_text(), "no copy of the functions")


if __name__ == "__main__":
    unittest.main()
