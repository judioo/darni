"""defaults_guard.py and defaults_guard.sh (security QD-06): the one guard for deleting or importing
a defaults domain, the same answers from both, and a scan that no tracked script deletes or imports
a defaults domain without it.

No real `defaults` command runs here: the Python guard gets a recording `run`, the bash guard a
stand-in tool through DEFAULTS_GUARD_DEFAULTS, and both a made-up Preferences folder."""
import git_isolation  # first: no GIT_DIR or the like reaches any git these tests run
import importlib.util
import os
from pathlib import Path
import plistlib
import re
import subprocess
import tempfile
import unittest

HERE = Path(__file__).resolve().parent
RELEASE = HERE.parent
REPO = RELEASE.parents[2]
GUARD_SH = RELEASE / "defaults_guard.sh"

spec = importlib.util.spec_from_file_location("defaults_guard", RELEASE / "defaults_guard.py")
guard = importlib.util.module_from_spec(spec)
spec.loader.exec_module(guard)

REFUSED = ["com.rearc.browser", "", "com.rearc.browser.other", "com.rearc.browserx", "com.rearc.browser.verify2",
           "NSGlobalDomain", "-g", "-globalDomain", "com.apple.Safari", "dev.serafim.fast", "company.thebrowser.Browser",
           "com.rearc.qa.", "com.rearc.qa", "darni-x/../com.rearc.browser", "rearc-a b", "../com.rearc.browser",
           "rearc-..", " com.rearc.browser", "com.rearc.browser ", "PageToolbarColorTests"]
ALLOWED = ["com.rearc.browser.verify", "com.rearc.browser.preview", "com.rearc.qa.noai", "com.rearc.qa.noai.helper",
           "darni-selftest-settings-0F1E", "rearc-bench-suggestions-123"]


def sh_refusal(domain):
    done = subprocess.run(["/bin/bash", "-c", 'source "$0"; defaults_guard_refusal "$1"', str(GUARD_SH), domain],
                          capture_output=True, text=True)
    return done.stdout.strip() if done.returncode else None


class Rules(unittest.TestCase):
    def test_the_persons_domain_and_unlisted_names_are_refused(self):
        for domain in REFUSED:
            with self.subTest(domain=domain):
                self.assertIsNotNone(guard.refusal(domain))
                with self.assertRaises(guard.Refused):
                    guard.check_domain(domain)
                with self.assertRaises(guard.Refused):
                    guard.delete_domain(domain, run=self.fail_run)
                with self.assertRaises(guard.Refused):
                    guard.import_domain(domain, "/dev/null", run=self.fail_run)

    def test_the_allowlist_passes(self):
        for domain in ALLOWED:
            with self.subTest(domain=domain):
                self.assertIsNone(guard.refusal(domain))

    def test_python_and_bash_give_the_same_answer(self):
        for domain in REFUSED + ALLOWED:
            with self.subTest(domain=domain):
                self.assertEqual(sh_refusal(domain) is None, guard.refusal(domain) is None)
        self.assertIn("person's own Darni settings", sh_refusal("com.rearc.browser"))
        self.assertIn("empty", sh_refusal(""))

    @staticmethod
    def fail_run(*args, **kwargs):
        raise AssertionError(f"ran {args}")


class Commands(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory(prefix="darni-defaults-guard-")
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        self.preferences = self.root / "Preferences"
        self.preferences.mkdir()
        for name in ("com.rearc.qa.noai", "com.rearc.browser", "darni-other"):
            (self.preferences / f"{name}.plist").write_bytes(plistlib.dumps({}))
        self.calls = []

    def run_(self, args, **kwargs):
        self.calls.append(list(args))

    def test_deleting_an_allowed_domain_removes_its_emptied_file_only(self):
        guard.delete_domain("com.rearc.qa.noai", run=self.run_, preferences=self.preferences)
        self.assertEqual(self.calls, [["defaults", "delete", "com.rearc.qa.noai"]])
        self.assertEqual(sorted(p.name for p in self.preferences.iterdir()), ["com.rearc.browser.plist", "darni-other.plist"])

    def test_one_key_of_the_persons_domain_is_put_back_from_an_export(self):
        export = self.root / "export.plist"
        export.write_bytes(plistlib.dumps({"ReArcExternalLinkDestination": "littleArc", "Flag": True, "Size": 5}))
        for key in ("ReArcExternalLinkDestination", "Flag", "Size", "Absent"):
            guard.restore_key("com.rearc.browser", key, export, run=self.run_)
        self.assertEqual(self.calls, [
            ["defaults", "write", "com.rearc.browser", "ReArcExternalLinkDestination", "-string", "littleArc"],
            ["defaults", "write", "com.rearc.browser", "Flag", "-bool", "true"],
            ["defaults", "write", "com.rearc.browser", "Size", "-int", "5"],
            ["defaults", "delete", "com.rearc.browser", "Absent"],
        ])

    def test_a_key_change_needs_a_plain_key_and_a_known_domain(self):
        for domain, key in (("com.rearc.browser", ""), ("com.rearc.browser", "-g"), ("dev.serafim.fast", "k"), ("", "k")):
            with self.subTest(domain=domain, key=key), self.assertRaises(guard.Refused):
                guard.delete_key(domain, key, run=self.run_)
        self.assertEqual(self.calls, [])

    def test_the_command_line_refuses_the_persons_domain(self):
        done = subprocess.run(["python3", "-I", "-B", str(RELEASE / "defaults_guard.py"), "delete-domain", "com.rearc.browser"],
                              capture_output=True, text=True)
        self.assertEqual(done.returncode, 3)
        self.assertIn("person's own Darni settings", done.stderr)

    def bash(self, script, *args):
        tool = self.root / "defaults"
        log = self.root / "log"
        tool.write_text(f'#!/bin/sh\necho "$*" >> "{log}"\n')
        tool.chmod(0o755)
        env = dict(os.environ, DEFAULTS_GUARD_DEFAULTS=str(tool), DEFAULTS_GUARD_PREFERENCES=str(self.preferences))
        done = subprocess.run(["/bin/bash", "-c", f'source "$0"; {script}', str(GUARD_SH), *args],
                              capture_output=True, text=True, env=env)
        return done, (log.read_text().splitlines() if log.exists() else [])

    def test_bash_deletes_an_allowed_domain_and_refuses_the_persons(self):
        done, ran = self.bash('defaults_guard_delete_domain "$1"', "com.rearc.qa.noai")
        self.assertEqual((done.returncode, ran), (0, ["delete com.rearc.qa.noai"]))
        self.assertFalse((self.preferences / "com.rearc.qa.noai.plist").exists())
        for script in ('defaults_guard_delete_domain "$1"', 'defaults_guard_import_domain "$1" /dev/null'):
            for domain in ("com.rearc.browser", ""):
                with self.subTest(script=script, domain=domain):
                    done, ran = self.bash(script, domain)
                    self.assertEqual(done.returncode, 3)
                    self.assertIn("defaults guard: refused", done.stderr)
        self.assertEqual(ran, ["delete com.rearc.qa.noai"], "nothing else reached the tool")
        self.assertTrue((self.preferences / "com.rearc.browser.plist").exists())

    def test_bash_changes_one_key_of_the_persons_domain(self):
        done, ran = self.bash('defaults_guard_delete_key com.rearc.browser K && defaults_guard_write_key com.rearc.browser K -bool YES')
        self.assertEqual(done.returncode, 0, done.stderr)
        self.assertEqual(ran, ["delete com.rearc.browser K", "write com.rearc.browser K -bool YES"])
        done, ran = self.bash('defaults_guard_delete_key com.rearc.browser ""')
        self.assertEqual(done.returncode, 3)


# ---- the scan ------------------------------------------------------------------------------------

# A `defaults delete` or `defaults import` command, as bash writes it or as a Python argument list.
SHELL_COMMAND = re.compile(r"(?<![\w.-])defaults\s+(?:-currentHost\s+|-host\s+\S+\s+)?(?:delete|import)\b")
PYTHON_LIST = re.compile(r"""["']defaults["']\s*,\s*["'](?:delete|import)["']""")
SKIPPED_TREES = ("engine/chromium/", "engine/depot_tools/", "vendor/")
SCRIPT_SUFFIXES = (".sh", ".bash", ".zsh", ".command", ".py")
# Files allowed to spell such a command, each with why. Anything else goes through the guard.
EXEMPT = {
    "shell/scripts/release/defaults_guard.py": "the guard itself",
    "shell/scripts/release/tests/test_defaults_guard.py": "this scan, and the guard's own tests (stand-in tool only)",
    "shell/scripts/release/tests/test_engine_probe.py": "compares the commands a mocked subprocess.run recorded",
    "perf/tests/test_measure_parts.py": "a stand-in `defaults` tool and the commands it recorded",
}


def tracked_scripts():
    names = git_isolation.run(["git", "-C", str(REPO), "ls-files", "-z"], capture_output=True, text=True, check=True).stdout
    for name in filter(None, names.split("\0")):
        if name.startswith(SKIPPED_TREES):
            continue
        path = REPO / name
        if not path.is_file():
            continue
        if not name.endswith(SCRIPT_SUFFIXES):
            try:
                with open(path, "rb") as handle:
                    if handle.read(2) != b"#!":
                        continue
            except OSError:
                continue
        yield name, path


def raw_commands(text):
    """Line numbers of `defaults delete|import` commands, comments left out."""
    hits = []
    for number, line in enumerate(text.splitlines(), 1):
        code = line.split("#", 1)[0] if not line.lstrip().startswith(("'", '"')) else line
        if SHELL_COMMAND.search(code) or PYTHON_LIST.search(code):
            hits.append(number)
    return hits


class Scan(unittest.TestCase):
    def test_the_patterns_find_what_they_are_for(self):
        self.assertEqual(raw_commands('defaults delete "$DOMAIN" "$KEY"\n# defaults delete x\n'), [1])
        self.assertEqual(raw_commands('run(["defaults", "import", D, f])\nrun(["defaults", "write", D])\n'), [1])
        self.assertEqual(raw_commands("/usr/bin/defaults -currentHost delete com.x\n"), [1])
        self.assertEqual(raw_commands("rebrand_defaults delete\nuser-defaults import\n"), [])

    def test_no_raw_domain_delete_or_import(self):
        """Every `defaults delete` or `defaults import` in a tracked script goes through
        defaults_guard (QD-06: perf's `defaults import com.rearc.browser` replaced the owner's
        whole domain)."""
        found = []
        for name, path in tracked_scripts():
            if name in EXEMPT:
                continue
            text = path.read_text(errors="replace")
            found += [f"{name}:{line}" for line in raw_commands(text)]
        self.assertEqual(found, [], "use defaults_guard.py / defaults_guard.sh for these")

    def test_every_exemption_is_still_needed(self):
        for name in EXEMPT:
            with self.subTest(name=name):
                self.assertTrue(raw_commands((REPO / name).read_text()), f"{name} no longer needs its exemption")


if __name__ == "__main__":
    unittest.main()
