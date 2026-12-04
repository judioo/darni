"""qa-start-guard.sh (security QD-01): a script never starts a test copy with no mode and no data
folder, since that copy would run on the person's own data. The guard by itself, the three scripts
that must use it (release.sh, check-launch.sh, bench.sh), and check-launch.sh run with its mode
taken out: it refuses, and the stub app is never started."""
import os
from pathlib import Path
import re
import shutil
import subprocess
import tempfile
import unittest

import test_check_launch as launch

SCRIPTS = Path(__file__).resolve().parents[2]
GUARD = SCRIPTS / "release" / "qa-start-guard.sh"


def guard(*words):
    return subprocess.run(["bash", str(GUARD), *words], capture_output=True, text=True, timeout=20)


class GuardTests(unittest.TestCase):
    def test_a_mode_or_a_data_folder_passes(self):
        app = "/tmp/Darni.app/Contents/MacOS/ReArc"
        for words in [
            ["env", "REARC_RELEASE_VERIFICATION=1", app, "--rearc-selftest", "--user-data-dir=/tmp/p"],
            [app, "--rearc-launch-probe=/tmp/result", "--user-data-dir=/tmp/p"],
            [app, "--rearc-bench=ui,page", "--user-data-dir=/tmp/p"],
            [app, "--rearc-bench"],
            ["open", "-n", "-W", "--env", "REARC_RELEASE_VERIFICATION=1", "-a", "/tmp/Darni.app", "--args", "--rearc-launch-probe=/tmp/r"],
            ["open", "-n", "-g", "--env", "REARC_DATA_DIR=/tmp/data", "-a", "/tmp/Darni.app", "--args", "--no-onboarding"],
            ["env", "REARC_DATA_DIR=/tmp/data", app],
        ]:
            result = guard(*words)
            self.assertEqual(result.returncode, 0, f"{words}: {result.stderr}")
            self.assertEqual(result.stderr, "")

    def test_a_start_on_the_persons_data_is_refused(self):
        app = "/tmp/Darni.app/Contents/MacOS/ReArc"
        for words in [
            [app],
            [app, "--no-onboarding", "https://example.com/"],
            [app, "--user-data-dir=/tmp/p"],                      # the engine's folder only
            ["open", "-n", "-a", "/tmp/Darni.app"],
            ["env", "REARC_DATA_DIR=", app],                      # an empty folder name is none
            [app, "--rearc-launch-probe="],
            [app, "--rearc-benchmark"],
            [app, "--rearc-selftest-cold-blocking"],              # the cold launch's flag is not the mode
            ["env", "REARC_RELEASE_VERIFICATION=1", app, "--user-data-dir=/tmp/p"],
        ]:
            result = guard(*words)
            self.assertEqual(result.returncode, 64, f"{words}")
            self.assertIn("refused", result.stderr)
            self.assertIn("the person's own data", result.stderr)
            self.assertEqual(result.stdout, "")

    def test_a_data_folder_only_in_the_scripts_own_environment_does_not_count(self):
        result = subprocess.run(["bash", str(GUARD), "open", "-n", "-a", "/tmp/Darni.app"], capture_output=True, text=True,
                                env={**os.environ, "REARC_DATA_DIR": "/tmp/data"}, timeout=20)
        self.assertEqual(result.returncode, 64, "`open` does not pass the script's environment on")


class WiringTests(unittest.TestCase):
    """Every start in the three scripts is built as `start=(…)`, checked, and run as that array."""

    STARTS = re.compile(r"--rearc-selftest|--rearc-launch-probe=|--rearc-bench=|--user-data-dir=")

    def code(self, name):
        lines = (SCRIPTS / name).read_text().splitlines()
        return [line for line in lines if not line.lstrip().startswith("#")]

    def check(self, name, starts):
        code = self.code(name)
        self.assertTrue(any("release/qa-start-guard.sh" in line and "source" in line for line in code), f"{name} sources the guard")
        runs = [index for index, line in enumerate(code) if re.match(r'\s*"\$\{start\[@\]\}"', line)]
        self.assertEqual(len(runs), starts, f"{name}: the starts of the copy")
        for run in runs:
            defined = max(index for index, line in enumerate(code[:run]) if re.search(r"\bstart=\(", line))
            between = code[defined:run]
            self.assertTrue(any(re.search(r'qa_start_guard "\$\{start\[@\]\}"', line) for line in between),
                            f"{name}: line '{code[run].strip()}' runs a start that was not checked")
        # Nothing starts the copy another way: the flags of a start appear only in a start array.
        inside = False
        for line in code:
            if re.search(r"\bstart=\(", line):
                inside = True
            if self.STARTS.search(line) and not inside:
                stripped = line.strip()
                self.assertTrue(stripped.startswith(("echo ", "die ", "[[")) or "sed -n" in stripped or "pgrep" in stripped,
                                f"{name}: a start outside the checked array: {stripped}")
            if inside and line.rstrip().endswith(")"):
                inside = False

    def test_release_sh(self):
        self.check("release.sh", 2)

    def test_check_launch_sh(self):
        self.check("check-launch.sh", 1)

    def test_bench_sh(self):
        self.check("bench.sh", 2)


class CheckLaunchWithoutItsModeTests(unittest.TestCase):
    """check-launch.sh with `--rearc-launch-probe` taken out of its start: refused, nothing started."""

    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(prefix="darni-start-guard-")
        self.addCleanup(self.temp.cleanup)
        root = Path(self.temp.name)
        scripts = root / "shell" / "scripts"
        (scripts / "release").mkdir(parents=True)
        shutil.copy(GUARD, scripts / "release" / "qa-start-guard.sh")
        self.script = scripts / "check-launch.sh"
        self.original = (SCRIPTS / "check-launch.sh").read_text()
        tools = root / "bin"
        tools.mkdir()
        self.started = root / "started.txt"
        (tools / "open").write_text(launch.FAKE_OPEN)
        self.app = root / "ReArc.app"
        (self.app / "Contents" / "MacOS").mkdir(parents=True)
        (self.app / "Contents" / "MacOS" / "ReArc").write_text(
            launch.STUB_APP.replace("#!/bin/bash\n", f'#!/bin/bash\necho started >> "{self.started}"\n', 1))
        for path in [tools / "open", self.app / "Contents" / "MacOS" / "ReArc"]:
            path.chmod(0o755)
        (root / "reports").mkdir()
        (root / "tmp").mkdir()
        self.env = dict(os.environ, PATH=f"{tools}:{os.environ['PATH']}", TMPDIR=str(root / "tmp"),
                        REARC_CRASH_REPORTS=str(root / "reports"), REARC_TEST_REPORTS=str(root / "reports"),
                        REARC_CRASHPAD_DIRS=str(root / "Crashpad"))
        self.baseline = root / "baseline.txt"

    def run_check(self, text):
        self.script.write_text(text)
        return subprocess.run(["bash", str(self.script), "--crash-baseline", str(self.baseline), str(self.app)],
                              capture_output=True, text=True, env=self.env, timeout=120)

    def test_as_written_it_starts_its_probes(self):
        result = self.run_check(self.original)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertTrue(self.started.exists(), "the stub app ran")

    def test_without_its_mode_it_refuses_and_starts_nothing(self):
        flag = '--rearc-launch-probe="$result" '
        self.assertEqual(self.original.count(flag), 1)
        result = self.run_check(self.original.replace(flag, ""))
        self.assertEqual(result.returncode, 64, result.stdout + result.stderr)
        self.assertIn("qa-start-guard: refused", result.stderr)
        self.assertFalse(self.started.exists(), "the copy was started on the person's data")


if __name__ == "__main__":
    unittest.main()
