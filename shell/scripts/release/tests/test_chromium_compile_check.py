"""scripts/chromium-compile-check.sh with a stub `swift` and a made-up engine checkout: the
headers it copies, the variables it builds with, what counts as a Swift error, and that
Package.resolved is put back. Nothing is built."""
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import textwrap
import unittest

import git_isolation  # first: no GIT_DIR or the like reaches any git these tests run

SCRIPTS = Path(__file__).resolve().parents[2]


class CompileCheckTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(prefix="darni-compile-check-")
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        self.repo = self.root / "repo"
        (self.repo / "shell/scripts").mkdir(parents=True)
        for name in ("chromium-compile-check.sh", "engine-build-env.sh", "package-resolved.sh"):
            shutil.copy(SCRIPTS / name, self.repo / "shell/scripts/")
        (self.repo / "shell/Package.resolved").write_text('{ "pins": ["sparkle"] }\n')
        for arguments in (["init", "-q", "-b", "main"], ["add", "."], ["commit", "-q", "-m", "base"]):
            git_isolation.run(["git", "-C", str(self.repo), "-c", "user.name=t", "-c", "user.email=t@example.invalid", *arguments],
                           check=True, capture_output=True)
        self.main = self.root / "main"
        self.bridge = self.main / "engine/chromium/src/chrome/browser/rearc_bridge"
        self.bridge.mkdir(parents=True)
        for name in ("rearc_engine_abi.h", "rearc_engine_entry_mac.h", "module.modulemap"):
            (self.bridge / name).write_text(f"// {name}\n")
        (self.main / "engine/chromium/src/out/ReArc-codecs-arm64/Chromium.app").mkdir(parents=True)
        self.bin = self.root / "bin"
        self.bin.mkdir()
        self.calls = self.root / "calls.txt"
        swift = self.bin / "swift"
        swift.write_text(textwrap.dedent(f'''\
            #!/bin/bash
            echo "$PWD|$*|$REARC_CHROMIUM_OUT|$REARC_ENGINE_INCLUDE" >> "{self.calls}"
            echo '{{}}' > Package.resolved
            printf '%b' "${{STUB_OUTPUT:-Build complete!\\n}}"
            exit ${{STUB_EXIT:-0}}
            '''))
        swift.chmod(0o755)
        self.env = git_isolation.scrubbed({**os.environ, "PATH": f"{self.bin}:{os.environ['PATH']}", "DARNI_MAIN_CHECKOUT": str(self.main)})

    def check(self, **env):
        return subprocess.run([str(self.repo / "shell/scripts/chromium-compile-check.sh")], capture_output=True, text=True, timeout=30,
                              env={**self.env, **env})

    def test_a_clean_build_passes_against_the_main_checkouts_engine(self):
        result = self.check()
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        shell = self.repo / "shell"
        include = shell / ".build-chromium/include"
        self.assertEqual(self.calls.read_text().strip(), f"{shell}|build --scratch-path {shell}/.build-chromium --target ReArc|"
                         f"{self.main}/engine/chromium/src/out/ReArc-codecs-arm64|{include}")
        self.assertEqual(sorted(path.name for path in include.iterdir()), ["module.modulemap", "rearc_engine_abi.h", "rearc_engine_entry_mac.h"])
        self.assertIn("compile check: 0 Swift errors, swift build exit 0", result.stdout)
        self.assertEqual((shell / "Package.resolved").read_text(), '{ "pins": ["sparkle"] }\n', "put back")

    def test_swift_errors_fail_and_are_listed_and_the_link_error_does_not(self):
        output = ("/x/shell/Sources/ReArc/Chromium/A.swift:3:5: error: cannot find 'x' in scope\\n"
                  "/x/shell/Sources/ReArc/Chromium/A.swift:3:5: error: cannot find 'x' in scope\\n"
                  "ld: framework 'Chromium Framework' not found\\nerror: link command failed\\n")
        result = self.check(STUB_OUTPUT=output, STUB_EXIT="1")
        self.assertEqual(result.returncode, 1)
        self.assertIn("compile check: 1 Swift errors, swift build exit 1", result.stdout)
        self.assertIn("A.swift:3:5: error: cannot find 'x' in scope", result.stdout)
        result = self.check(STUB_OUTPUT="ld: framework 'Chromium Framework' not found\\n", STUB_EXIT="1")
        self.assertEqual(result.returncode, 0, "only the link failed")

    def test_another_shell_and_another_engine(self):
        other = self.root / "other"
        (other / "Chromium.app").mkdir(parents=True)
        shell = self.root / "train/shell"
        shell.mkdir(parents=True)
        self.assertEqual(self.check(DARNI_SHELL_DIR=str(shell), REARC_CHROMIUM_OUT=str(other)).returncode, 0)
        self.assertTrue(self.calls.read_text().startswith(f"{shell}|build --scratch-path {shell}/.build-chromium"))
        self.assertIn(f"|{other}|", self.calls.read_text())

    def test_no_engine_is_2(self):
        (self.bridge / "module.modulemap").unlink()
        self.assertEqual(self.check().returncode, 2)
        self.assertFalse(self.calls.exists(), "nothing was built")


if __name__ == "__main__":
    unittest.main()
