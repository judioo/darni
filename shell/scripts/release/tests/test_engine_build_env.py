"""shell/scripts/engine-build-env.sh: the engine headers and variables for a Chromium build of the
shell, shared by bundle-chromium.sh and chromium-compile-check.sh, and the main checkout."""
from pathlib import Path
import subprocess
import tempfile
import unittest

import git_isolation  # first: no GIT_DIR or the like reaches any git these tests run

SCRIPTS = Path(__file__).resolve().parents[2]
HEADERS = ("rearc_engine_abi.h", "rearc_engine_entry_mac.h", "module.modulemap")


class EngineBuildEnvTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(prefix="darni-engine-env-")
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        self.bridge = self.root / "bridge"
        self.bridge.mkdir()
        for name in HEADERS:
            (self.bridge / name).write_text(f"// {name}\n")

    def bash(self, body):
        return subprocess.run(["bash", "-c", f'. "{SCRIPTS / "engine-build-env.sh"}"\n{body}'], capture_output=True, text=True,
                              env=git_isolation.scrubbed())

    def test_the_headers_are_copied_and_the_two_variables_exported(self):
        result = self.bash(f'engine_build_env "{self.bridge}" /engine/out "{self.root}/scratch" && '
                           'bash -c \'echo "$REARC_CHROMIUM_OUT|$REARC_ENGINE_INCLUDE"\'')
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stdout, f"/engine/out|{self.root}/scratch/include\n")
        self.assertEqual(sorted(path.name for path in (self.root / "scratch/include").iterdir()), sorted(HEADERS))

    def test_a_missing_header_fails_and_names_it(self):
        (self.bridge / "module.modulemap").unlink()
        result = self.bash(f'engine_build_env "{self.bridge}" /engine/out "{self.root}/scratch"')
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("missing", result.stderr)
        self.assertIn("module.modulemap", result.stderr)

    def test_the_main_checkout_is_the_first_working_tree(self):
        main, other = self.root / "main", self.root / "other"
        main.mkdir()
        git = ["git", "-C", str(main), "-c", "user.name=t", "-c", "user.email=t@example.invalid"]
        for arguments in (["init", "-q", "-b", "main"], ["commit", "-q", "--allow-empty", "-m", "one"], ["worktree", "add", "-q", "--detach", str(other)]):
            git_isolation.run([*git, *arguments], check=True, capture_output=True)
        for start in (main, other):
            self.assertEqual(Path(self.bash(f'darni_main_checkout "{start}"').stdout.strip()).resolve(), main.resolve())

    def test_both_builds_source_it(self):
        for name in ("bundle-chromium.sh", "chromium-compile-check.sh"):
            text = (SCRIPTS / name).read_text()
            with self.subTest(name):
                self.assertIn("engine-build-env.sh", text)
                self.assertIn("engine_build_env ", text)
                self.assertIn("heavy-job lock", text)
                self.assertNotIn('cp "$BRIDGE/$header"', text)


if __name__ == "__main__":
    unittest.main()
