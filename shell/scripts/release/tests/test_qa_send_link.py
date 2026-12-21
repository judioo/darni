"""qa-send-link.sh (security QD-02): a link goes to a test copy only after a look that the copy is
running, is the copy, and is the app LaunchServices will choose; otherwise `open` is never run.
On 2026-12-06 `open -g -a <copy> <link>` with no copy running opened the link in the person's
own Darni, which has the same bundle identifier.

The copy here is a stand-in: a few lines of C that sleep, built once as
`Darni.app/Contents/MacOS/ReArc` and run (a copy of `/bin/sleep` is killed at once: macOS runs
its own programs only from where it put them). `open` and `lsappinfo` are stubs first on PATH, so nothing reaches LaunchServices and no Darni
is started or sent anything. Also: no tracked script hands an app to `open` without `-n`
(a new instance, which LaunchServices never swaps for one that is running) except this one."""
import os
from pathlib import Path
import plistlib
import re
import shutil
import signal
import subprocess
import tempfile
import time
import unittest

import git_isolation  # first: no GIT_DIR or the like reaches any git these tests run

SCRIPTS = Path(__file__).resolve().parents[2]
SCRIPT = SCRIPTS / "release" / "qa-send-link.sh"

# Records its words. FAKE_OPEN_KILLS=<pid>: the copy ends during the send.
# FAKE_OPEN_UNLISTS=1: LaunchServices stops listing every app after the first send.
FAKE_OPEN = r"""#!/bin/bash
printf '%s\n' "$*" >> "$FAKE_OPEN_LOG"
if [[ -n ${FAKE_OPEN_KILLS:-} ]]; then
  kill -KILL "$FAKE_OPEN_KILLS" 2>/dev/null
  for _ in $(seq 1 100); do kill -0 "$FAKE_OPEN_KILLS" 2>/dev/null || break; sleep 0.05; done
fi
[[ -z ${FAKE_OPEN_UNLISTS:-} ]] || : > "$FAKE_LS_TABLE"
exit "${FAKE_OPEN_STATUS:-0}"
"""

# `lsappinfo find pid=N` and `lsappinfo info -only bundlepath ASN`, from a table of "pid path" lines.
FAKE_LSAPPINFO = r"""#!/bin/bash
if [[ $1 == find ]]; then
  pid="${2#pid=}"
  grep -q "^$pid " "$FAKE_LS_TABLE" 2>/dev/null && printf 'ASN:0x0-0x%s-"Darni":\n' "$pid"
  exit 0
fi
if [[ $1 == info ]]; then
  asn="$4"; pid="${asn#ASN:0x0-0x}"; pid="${pid%%-*}"
  printf '[ NULL ]  %s \n    bundle path="%s"\n' "$asn" "$(sed -n "s/^$pid //p" "$FAKE_LS_TABLE")"
fi
"""


# The stand-in copy's program: it waits, as a running app does.
STAND_IN = "#include <unistd.h>\nint main(void) { sleep(600); return 0; }\n"


class SendLinkTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.built = tempfile.TemporaryDirectory(prefix="darni-send-link-program-")
        cls.addClassCleanup(cls.built.cleanup)
        cls.program = Path(cls.built.name) / "ReArc"
        made = subprocess.run(["cc", "-x", "c", "-", "-o", str(cls.program)], input=STAND_IN, capture_output=True, text=True, timeout=120)
        if made.returncode != 0:
            raise unittest.SkipTest(f"no C compiler for the stand-in copy: {made.stderr.strip()}")

    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(prefix="darni-send-link-")
        self.addCleanup(self.temp.cleanup)
        self.root = Path(os.path.realpath(self.temp.name))
        tools = self.root / "bin"
        tools.mkdir()
        (tools / "open").write_text(FAKE_OPEN)
        (tools / "lsappinfo").write_text(FAKE_LSAPPINFO)
        for tool in ["open", "lsappinfo"]:
            (tools / tool).chmod(0o755)
        self.opened = self.root / "opened.txt"
        self.table = self.root / "launchservices.txt"
        self.table.write_text("")
        self.env = dict(os.environ, PATH=f"{tools}:{os.environ['PATH']}", FAKE_OPEN_LOG=str(self.opened),
                        FAKE_LS_TABLE=str(self.table), HOME=str(self.root / "home"))
        self.app = self.make_app(self.root / "qa" / "Darni.app")
        self.copy = self.start(self.app)
        self.list(self.copy.pid, self.app)

    def make_app(self, app, info=None):
        (app / "Contents" / "MacOS").mkdir(parents=True)
        shutil.copy(self.program, app / "Contents" / "MacOS" / "ReArc")
        with open(app / "Contents" / "Info.plist", "wb") as handle:
            plistlib.dump({"CFBundleExecutable": "ReArc", "CFBundleIdentifier": "com.rearc.browser", **(info or {})}, handle)
        return app

    def start(self, app):
        process = subprocess.Popen([str(app / "Contents" / "MacOS" / "ReArc")])
        self.addCleanup(self.end, process)
        return process

    def end(self, process):
        if process.poll() is None:
            process.kill()
        process.wait(timeout=10)

    def list(self, pid, app):
        with open(self.table, "a") as handle:
            handle.write(f"{pid} {app}\n")

    def send(self, *words, **env):
        return subprocess.run(["bash", str(SCRIPT), *words], capture_output=True, text=True, timeout=60,
                              env={**self.env, **{key: str(value) for key, value in env.items()}})

    def sends(self):
        return self.opened.read_text().splitlines() if self.opened.exists() else []

    # The copy is running, is the copy, and is listed: each link goes to it.

    def test_links_go_to_the_running_copy_and_the_line_names_its_process(self):
        result = self.send("--pid", str(self.copy.pid), "--app", str(self.app), "http://127.0.0.1:9/a", "http://127.0.0.1:9/b?x=1")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(self.sends(), [f"-g -a {self.app} http://127.0.0.1:9/a", f"-g -a {self.app} http://127.0.0.1:9/b?x=1"])
        self.assertEqual(result.stdout.count(f"to process {self.copy.pid} ({self.app})"), 2)
        self.assertEqual(result.stderr, "")

    def test_a_symlinked_path_to_the_copy_is_the_copy(self):
        link = self.root / "by-link.app"
        link.symlink_to(self.app)
        result = self.send("--pid", str(self.copy.pid), "--app", str(link), "http://127.0.0.1:9/a")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(self.sends(), [f"-g -a {self.app} http://127.0.0.1:9/a"])

    # The 2026-12-06 case: no copy is running.

    def test_no_copy_running_sends_nothing(self):
        self.end(self.copy)
        result = self.send("--pid", str(self.copy.pid), "--app", str(self.app), "https://example.com/")
        self.assertEqual(result.returncode, 69)
        self.assertIn(f"process {self.copy.pid} is not running", result.stderr)
        self.assertIn("nothing sent", result.stderr)
        self.assertEqual(self.sends(), [], "open was never run, so no other Darni got the link")
        self.assertEqual(result.stdout, "")

    def test_a_copy_that_never_started_sends_nothing(self):
        """The launcher refused, and the caller passed on a process number that was never the copy's."""
        other = subprocess.Popen(["/bin/sleep", "600"])
        self.addCleanup(self.end, other)
        result = self.send("--pid", str(other.pid), "--app", str(self.app), "https://example.com/")
        self.assertEqual(result.returncode, 69)
        self.assertIn("not the copy's", result.stderr)
        self.assertEqual(self.sends(), [])

    def test_another_darnis_process_is_never_taken_for_the_copy(self):
        """A process of another Darni (the person's has the same identifier and another path)."""
        theirs = self.make_app(self.root / "elsewhere" / "Darni.app")
        owner = self.start(theirs)
        self.list(owner.pid, theirs)
        result = self.send("--pid", str(owner.pid), "--app", str(self.app), "https://example.com/")
        self.assertEqual(result.returncode, 69)
        self.assertIn(f"process {owner.pid} runs {theirs}/Contents/MacOS/ReArc, not the copy's", result.stderr)
        self.assertEqual(self.sends(), [])

    # Running is not enough: LaunchServices must list it, since `open -a` goes by that list.

    def test_a_copy_launchservices_does_not_list_yet_sends_nothing(self):
        self.table.write_text("")
        result = self.send("--pid", str(self.copy.pid), "--app", str(self.app), "https://example.com/")
        self.assertEqual(result.returncode, 69)
        self.assertIn("LaunchServices does not list", result.stderr)
        self.assertEqual(self.sends(), [])

    def test_a_copy_listed_at_another_path_sends_nothing(self):
        self.table.write_text(f"{self.copy.pid} /Applications/Darni.app\n")
        result = self.send("--pid", str(self.copy.pid), "--app", str(self.app), "https://example.com/")
        self.assertEqual(result.returncode, 69)
        self.assertIn("LaunchServices lists", result.stderr)
        self.assertEqual(self.sends(), [])

    # The look is made before every link.

    def test_the_look_is_made_again_before_each_link(self):
        result = self.send("--pid", str(self.copy.pid), "--app", str(self.app), "http://127.0.0.1:9/1", "http://127.0.0.1:9/2",
                           "http://127.0.0.1:9/3", FAKE_OPEN_UNLISTS=1)
        self.assertEqual(result.returncode, 69)
        self.assertEqual(self.sends(), [f"-g -a {self.app} http://127.0.0.1:9/1"], "the second and third links went to nobody")
        self.assertIn("1 of 3 links were sent before this", result.stderr)

    def test_a_copy_that_ends_during_a_send_is_reported_and_nothing_more_is_sent(self):
        result = self.send("--pid", str(self.copy.pid), "--app", str(self.app), "http://127.0.0.1:9/1", "http://127.0.0.1:9/2",
                           FAKE_OPEN_KILLS=self.copy.pid)
        self.assertEqual(result.returncode, 70)
        self.assertEqual(len(self.sends()), 1)
        self.assertIn("ended during the send", result.stderr)
        self.assertIn("tell the owner", result.stderr)
        self.assertNotIn("sent http", result.stdout, "a link that may have gone elsewhere is not reported as sent")

    def test_a_failed_open_stops_with_its_own_status(self):
        result = self.send("--pid", str(self.copy.pid), "--app", str(self.app), "http://127.0.0.1:9/1", "http://127.0.0.1:9/2", FAKE_OPEN_STATUS=3)
        self.assertEqual(result.returncode, 1)
        self.assertEqual(len(self.sends()), 1)

    # Never the person's own Darni as the target.

    def test_a_shipped_bundle_is_refused(self):
        shipped = self.make_app(self.root / "shipped" / "Darni.app", {"ReArcRelease": True})
        process = self.start(shipped)
        self.list(process.pid, shipped)
        result = self.send("--pid", str(process.pid), "--app", str(shipped), "https://example.com/")
        self.assertEqual(result.returncode, 69)
        self.assertIn("shipped release bundle", result.stderr)
        self.assertEqual(self.sends(), [])

    def test_the_bundle_release_sh_is_verifying_is_a_test_copy(self):
        verifying = self.make_app(self.root / "verify" / "Darni.app", {"ReArcRelease": True, "ReArcReleaseVerification": True})
        process = self.start(verifying)
        self.list(process.pid, verifying)
        result = self.send("--pid", str(process.pid), "--app", str(verifying), "http://127.0.0.1:9/a")
        self.assertEqual(result.returncode, 0, result.stderr)

    def test_a_bundle_in_an_applications_folder_is_refused(self):
        installed = self.make_app(self.root / "home" / "Applications" / "Darni.app")
        process = self.start(installed)
        self.list(process.pid, installed)
        result = self.send("--pid", str(process.pid), "--app", str(installed), "https://example.com/")
        self.assertEqual(result.returncode, 69)
        self.assertIn("Applications folder", result.stderr)
        self.assertEqual(self.sends(), [])

    # Usage.

    def test_wrong_usage_sends_nothing(self):
        app, pid = str(self.app), str(self.copy.pid)
        for words in [
            ["--app", app, "https://example.com/"],                    # no process number
            ["--pid", "0", "--app", app, "https://example.com/"],
            ["--pid", "abc", "--app", app, "https://example.com/"],
            ["--pid", pid, "https://example.com/"],                    # no copy
            ["--pid", pid, "--app", app],                              # no link
            ["--pid", pid, "--app", app, "example.com"],               # not a link
            ["--pid", pid, "--app", str(self.root / "none.app"), "https://example.com/"],
            ["--pid", pid, "--app", app, "--background", "https://example.com/"],
        ]:
            result = self.send(*words)
            self.assertEqual(result.returncode, 64, f"{words}: {result.stderr}")
            self.assertEqual(self.sends(), [], f"{words}")

    def test_help_is_the_header(self):
        result = self.send("--help")
        self.assertEqual(result.returncode, 0)
        self.assertIn("Usage: scripts/release/qa-send-link.sh --pid PID --app", result.stdout)
        self.assertNotIn("set -euo pipefail", result.stdout)


class NoScriptLetsLaunchServicesChooseTests(unittest.TestCase):
    """`open <app>` without `-n` goes to a running app with the same bundle identifier when the
    copy named is not running. Every script that hands an app to `open` starts a new instance."""

    # A command word `open` followed by an option or a quoted variable (not `spctl -t open --context`,
    # not Python's `open(`), and Python's `["open", …]` argument lists.
    SHELL = re.compile(r"""(?<![\w./-])open\s+(-[A-Za-z]|"\$)""")
    PYTHON = re.compile(r"""\[\s*["']open["']\s*,""")
    # relative path -> why it may run `open` without -n.
    EXCEPTIONS = {
        "release/qa-send-link.sh": "the checked send itself: its three looks come first",
        "bundle-webkit-dev.sh": "--open, a developer starting their own WebKit build by hand; no link is sent",
    }

    def tracked(self):
        listed = git_isolation.run(["git", "-C", str(SCRIPTS), "ls-files", "-z", "--", "*.sh", "*.py", "*.zsh"],
                                capture_output=True, text=True, check=True).stdout
        return sorted(path for path in listed.split("\0") if path and "/tests/" not in f"/{path}")

    def opens(self, path):
        pattern = self.PYTHON if path.endswith(".py") else self.SHELL
        for number, line in enumerate((SCRIPTS / path).read_text(encoding="utf-8").splitlines(), 1):
            if not line.lstrip().startswith("#") and pattern.search(line):
                yield number, line.strip()

    def test_every_open_of_an_app_starts_a_new_instance(self):
        found = 0
        for path in self.tracked():
            for number, line in self.opens(path):
                found += 1
                if path in self.EXCEPTIONS:
                    continue
                with self.subTest(script=path, line=number):
                    self.assertRegex(line, r"""(\s|["'])-n(\s|["'])""",
                                     f"{path}:{number} runs open without -n: with no copy running at that path, "
                                     "LaunchServices chooses another Darni (use release/qa-send-link.sh to send a link)")
        self.assertGreaterEqual(found, 7, "the scripts' open calls were read")

    def test_the_exceptions_still_exist(self):
        for path in self.EXCEPTIONS:
            self.assertTrue(list(self.opens(path)), f"{path} no longer runs open: take it off the list")

    def test_the_checked_send_looks_before_its_only_open(self):
        code = [line for line in SCRIPT.read_text().splitlines() if not line.lstrip().startswith("#")]
        opens = [index for index, line in enumerate(code) if self.SHELL.search(line)]
        self.assertEqual(len(opens), 1, "one place sends")
        loop = max(index for index, line in enumerate(code[:opens[0]]) if line.startswith("for link in"))
        between = code[loop:opens[0]]
        self.assertTrue(any('reason="$(why_not)"' in line for line in between), "the look is inside the loop, before the send")
        self.assertTrue(any("refuse" in line for line in between))
        after = code[opens[0] + 1:opens[0] + 3]
        self.assertTrue(any("still_the_copy" in line for line in after), "the copy is looked at again right after the send")


if __name__ == "__main__":
    unittest.main()
