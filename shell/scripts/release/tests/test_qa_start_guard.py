"""qa-start-guard.sh (security QD-01): a script never starts a test copy with no mode and no data
folder, since that copy would run on the person's own data. The guard by itself, the three scripts
that must use it (release.sh, check-launch.sh, bench.sh), and check-launch.sh run with its mode
taken out: it refuses, and the stub app is never started.

And (security PT-01) never without a first look at this Mac's windows: the guard refuses a start
with none, every script that starts a copy takes one or runs itself under the watch, and
check-launch.sh run by itself stops with status 77 when its probe raised a prompt. The window
lists are made up (window_fakes.py)."""
import json
import os
from pathlib import Path
import plistlib
import re
import shutil
import subprocess
import tempfile
import unittest

import test_check_launch as launch
import window_fakes

SCRIPTS = Path(__file__).resolve().parents[2]
GUARD = SCRIPTS / "release" / "qa-start-guard.sh"
DATA_FOLDER_START = ["open", "-n", "-g", "--env", "REARC_DATA_DIR=/tmp/data", "-a", "/tmp/Darni.app"]


class GuardTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(prefix="darni-start-guard-")
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        # A first look at the windows is in the environment, as after `prompt-window-watch.py snapshot`.
        self.look = window_fakes.first_look(self.root / "prompt-look.json")

    def guard(self, *words, look="as taken", shell="bash"):
        env = {**os.environ, window_fakes.ENVIRONMENT_LOOK: self.look if look == "as taken" else look}
        if look is None:
            del env[window_fakes.ENVIRONMENT_LOOK]
        if shell == "zsh":
            return subprocess.run(["zsh", "-c", 'source "$0"; qa_start_guard "$@"', str(GUARD), *words],
                                  capture_output=True, text=True, env=env, timeout=20)
        return subprocess.run(["bash", str(GUARD), *words], capture_output=True, text=True, env=env, timeout=20)

    def test_a_start_with_no_first_look_at_the_windows_is_refused(self):
        not_a_look = self.root / "notes.json"
        not_a_look.write_text('{"windows": []}')
        empty = self.root / "empty.json"
        empty.touch()
        for look in [None, "", str(self.root / "nothing-here.json"), str(not_a_look), str(empty)]:
            for shell in ["bash", "zsh"]:
                result = self.guard(*DATA_FOLDER_START, look=look, shell=shell)
                self.assertEqual(result.returncode, 64, f"{shell}, DARNI_PROMPT_WATCH={look!r}")
                self.assertIn("refused: no first look at this Mac's windows", result.stderr)
                self.assertIn("security PT-01", result.stderr)
                self.assertEqual(result.stdout, "")

    def test_what_a_first_look_is_is_the_watchs_to_say(self):
        # The guard asks `prompt-window-watch.py check-look`: the same look written another way
        # (other spacing, other key order) is still a look, and the mark alone in a file is none.
        look = json.loads(Path(self.look).read_text())
        spaced = self.root / "spaced.json"
        spaced.write_text(json.dumps(dict(reversed(list(look.items()))), indent=4))
        self.assertEqual(self.guard(*DATA_FOLDER_START, look=str(spaced)).returncode, 0)
        mark_only = self.root / "mark-only.json"
        mark_only.write_text('"darni prompt window look"')
        half = self.root / "half.json"
        half.write_text(Path(self.look).read_text()[:40])
        for none in [mark_only, half]:
            result = self.guard(*DATA_FOLDER_START, look=str(none))
            self.assertEqual(result.returncode, 64, none.name)
            self.assertIn("refused: no first look at this Mac's windows", result.stderr)
        code = (SCRIPTS / "release" / "qa-start-guard.sh").read_text()
        self.assertIn('prompt-window-watch.py" check-look "$DARNI_PROMPT_WATCH"', code)
        self.assertNotIn("darni prompt window look", code, "the mark is written once, in the watch")

    def test_a_first_look_passes_in_bash_and_in_zsh(self):
        for shell in ["bash", "zsh"]:
            result = self.guard(*DATA_FOLDER_START, shell=shell)
            self.assertEqual(result.returncode, 0, f"{shell}: {result.stderr}")
            self.assertEqual(result.stderr, "")

    def test_the_first_look_the_watch_writes_is_the_one_the_guard_takes(self):
        windows = window_fakes.write_list(self.root / "windows.json", window_fakes.desktop())
        look = self.root / "before.json"
        taken = subprocess.run(["python3", "-I", str(window_fakes.WATCH), "snapshot", "--out", str(look)], capture_output=True,
                               text=True, env={**os.environ, window_fakes.ENVIRONMENT_LIST: str(windows)}, timeout=60)
        self.assertEqual(taken.returncode, 0, taken.stderr)
        self.assertEqual(self.guard(*DATA_FOLDER_START, look=str(look)).returncode, 0)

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
            result = self.guard(*words)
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
            result = self.guard(*words)
            self.assertEqual(result.returncode, 64, f"{words}")
            self.assertIn("refused", result.stderr)
            self.assertIn("the person's own data", result.stderr)
            self.assertEqual(result.stdout, "")

    # Rule 3 (security/PRE-verify-bundle-identifier.md, QD-05): a release copy that keeps the
    # product's identifier starts only for a step on real-id-exceptions.txt.

    def bundle(self, name, identifier, release=True, verification=True):
        app = self.root / name / "Darni.app"
        (app / "Contents" / "MacOS").mkdir(parents=True)
        info = {"CFBundleIdentifier": identifier} if identifier is not None else {}
        if release:
            info["ReArcRelease"] = True
        if verification:
            info["ReArcReleaseVerification"] = True
        (app / "Contents" / "Info.plist").write_bytes(plistlib.dumps(info))
        return app

    def starts_of(self, app):
        return [
            ["env", "REARC_RELEASE_VERIFICATION=1", f"{app}/Contents/MacOS/ReArc", "--rearc-selftest", "--user-data-dir=/tmp/p"],
            ["open", "-n", str(app), "--env", "CFFIXED_USER_HOME=/tmp/home", "--env", "REARC_DATA_DIR=/tmp/data"],   # a clip launcher's
            ["open", "-n", "-W", "--env", "REARC_DATA_DIR=/tmp/x.app", "-a", f"{app}/", "--args", "--no-onboarding"],
        ]

    def guard_for(self, words, named=None, shell="bash"):
        env = {**os.environ, window_fakes.ENVIRONMENT_LOOK: self.look}
        env.pop("DARNI_REAL_ID_FOR", None)
        if named is not None:
            env["DARNI_REAL_ID_FOR"] = named
        if shell == "zsh":
            return subprocess.run(["zsh", "-c", 'source "$0"; qa_start_guard "$@"', str(GUARD), *words],
                                  capture_output=True, text=True, env=env, timeout=20)
        return subprocess.run(["bash", str(GUARD), *words], capture_output=True, text=True, env=env, timeout=20)

    def test_a_verify_copy_starts_and_a_copy_with_the_products_identifier_does_not(self):
        verify = self.bundle("verify", "com.rearc.browser.verify")
        real = self.bundle("real", "com.rearc.browser")
        for shell in ["bash", "zsh"]:
            for words in self.starts_of(verify):
                result = self.guard_for(words, shell=shell)
                self.assertEqual((result.returncode, result.stderr), (0, ""), f"{shell}: {words}")
            for words in self.starts_of(real):
                result = self.guard_for(words, shell=shell)
                self.assertEqual(result.returncode, 64, f"{shell}: {words}")
                self.assertIn(f"refused: {real} has the bundle identifier 'com.rearc.browser', not a verify copy's", result.stderr)
                self.assertIn("security QD-05", result.stderr)
                self.assertEqual(result.stdout, "")

    def test_an_open_start_that_names_no_app_is_refused(self):
        # Security S2: `open -b` or `open -a NAME` finds an app by identifier or name, the
        # person's own Darni among them, and no bundle can be judged.
        for shell in ["bash", "zsh"]:
            for words in [["open", "-b", "com.rearc.browser", "--env", "REARC_DATA_DIR=/tmp/data"],
                          ["open", "-n", "-a", "Darni", "--args", "--rearc-selftest"],
                          ["env", "A=1", "/usr/bin/open", "-b", "com.rearc.browser.verify", "--args", "--rearc-bench"]]:
                result = self.guard_for(words, shell=shell)
                self.assertEqual(result.returncode, 64, f"{shell}: {words}")
                self.assertIn("refused: this start goes through open and none of its words names an .app", result.stderr)
            # A path is judged as before; a program started directly is not an open start.
            verify = self.bundle(f"verify-{shell}", "com.rearc.browser.verify")
            self.assertEqual(self.guard_for(["open", "-n", "-a", str(verify), "--env", "REARC_DATA_DIR=/tmp/d"], shell=shell).returncode, 0)
            self.assertEqual(self.guard_for(["/tmp/somewhere/ReArc", "--rearc-selftest"], shell=shell).returncode, 0)

    def test_a_copy_with_the_products_identifier_starts_only_for_a_step_on_the_exceptions_list(self):
        real = self.bundle("real", "com.rearc.browser")
        names = [line.split()[0] for line in (SCRIPTS / "release" / "real-id-exceptions.txt").read_text().splitlines()
                 if line.strip() and not line.startswith("#")]
        self.assertEqual(names, ["shipped", "upgrade", "rename-update", "onscreen-check", "cloudkit-dev", "perf"])
        words = self.starts_of(real)[1]
        for shell in ["bash", "zsh"]:
            for name in names:
                result = self.guard_for(words, named=name, shell=shell)
                self.assertEqual(result.returncode, 0, f"{shell}: {name}")
                # The name it accepted, in the run's log (security's condition).
                self.assertEqual(result.stderr, f"qa-start-guard: NOTE: {real} keeps the product's identifier, com.rearc.browser, "
                                                f"for the listed step '{name}' (scripts/release/real-id-exceptions.txt)\n")
                self.assertEqual(result.stdout, "")
            # Not a name on the list: nothing near one, no list of names, no empty word, no clip.
            for name in ["", "clip", "qa", "Shipped", "shipped upgrade", "shipped\nupgrade", "ship", "#", "name", "*", ".*"]:
                result = self.guard_for(words, named=name, shell=shell)
                self.assertEqual(result.returncode, 64, f"{shell}: {name!r}")
                self.assertIn("DARNI_REAL_ID_FOR=NAME", result.stderr)

    def test_any_other_identifier_on_a_release_copy_is_refused_and_a_development_bundle_is_not_judged(self):
        for identifier in ["com.rearc.browser.verify2", "com.rearc.browser.preview", "com.example.other", "COM.REARC.BROWSER.VERIFY", "", None]:
            app = self.bundle(f"other-{identifier}", identifier)
            self.assertEqual(self.guard_for(self.starts_of(app)[0]).returncode, 64, repr(identifier))
            # A name on the list is for the product's identifier, and for no other.
            self.assertEqual(self.guard_for(self.starts_of(app)[0], named="shipped").returncode, 64, repr(identifier))
        # No ReArcRelease: a development bundle (bundle-chromium.sh without --release), as before.
        development = self.bundle("development", "com.rearc.browser", release=False, verification=False)
        self.assertEqual(self.guard_for(self.starts_of(development)[0]).returncode, 0)
        # A bundle that is not there cannot be read: the start fails by itself (the paths of the tests above).
        self.assertEqual(self.guard_for(["env", "REARC_DATA_DIR=/tmp/data", "/tmp/no-such-darni/Darni.app/Contents/MacOS/ReArc"]).returncode, 0)

    def test_the_first_two_rules_come_first_for_a_verify_copy_too(self):
        verify = self.bundle("verify", "com.rearc.browser.verify")
        result = self.guard_for(["open", "-n", "-a", str(verify)])
        self.assertEqual(result.returncode, 64)
        self.assertIn("the person's own data", result.stderr)

    def test_a_data_folder_only_in_the_scripts_own_environment_does_not_count(self):
        result = subprocess.run(["bash", str(GUARD), "open", "-n", "-a", "/tmp/Darni.app"], capture_output=True, text=True,
                                env={**os.environ, "REARC_DATA_DIR": "/tmp/data", window_fakes.ENVIRONMENT_LOOK: self.look}, timeout=20)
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

    # Security PT-01: every script that starts a copy does it between two looks at the windows.

    def test_a_script_that_starts_a_copy_runs_itself_under_the_watch(self):
        for name in ["check-launch.sh", "bench.sh", "release/check-upgrade.sh", "release/check-safe-browsing-lists.sh"]:
            code = self.code(name)
            wraps = [index for index, line in enumerate(code) if re.match(r'qa_under_prompt_watch "\$0" ', line)]
            self.assertEqual(len(wraps), 1, f"{name} runs itself under the watch, at its top level")
            sourced = [index for index, line in enumerate(code) if "qa-start-guard.sh" in line and "source" in line]
            starts = [index for index, line in enumerate(code) if re.search(r"\bopen -n\b", line) or re.match(r'\s*"\$\{start\[@\]\}"', line)]
            self.assertTrue(starts, f"{name} starts a copy")
            self.assertTrue(sourced and sourced[0] < wraps[0] < min(starts), f"{name}: the watch comes before every start")
        data = self.code("release/check-upgrade-data.py")
        self.assertTrue(any(line.strip() == "prompt_window_watch.reexec_under_watch()" for line in data),
                        "check-upgrade-data.py runs itself under the watch, by the watch's own function")
        self.assertFalse(any("os.execv" in line for line in data), "one re-run, written once, in the watch")

    def test_release_sh_looks_at_the_windows_after_every_group_of_starts(self):
        code = self.code("release.sh")
        text = "\n".join(code)
        # Each look of the person's data folder has a look at the windows beside it.
        # The two launch probes (a --qa bundle's, and the one of the signature that ships) are one
        # function, called with its label.
        for label in ["qa launch probe", "launch probe"]:
            self.assertEqual(len([line for line in code if re.search(rf'\blaunch_probe "[^"]+" "{label}" ', line)]), 1, label)
        for what in ["$label", "launch check", "self-test"]:
            self.assertEqual(text.count(f'owner_watch_begin "{what}"'), 1, what)
            self.assertIn(f'prompt_watch_begin "{what}"' if what != "self-test" else 'prompt_watch_check "self-test"', text)
            ended = next(index for index, line in enumerate(code) if f'owner_watch_end "{what}"' in line)
            self.assertTrue(any(f'prompt_watch_check "{what}"' in line for line in code[ended:ended + 6]),
                            f"the windows are looked at once the {what}'s copy has gone")
        # The checks that start the copy with a data folder (steps 5b and 5c): a look before, a look
        # after, and a look before the release stops on the check's own failure.
        for script, what in [("check-safe-browsing-lists.sh", "Safe Browsing lists check"), ("check-upgrade.sh", "upgrade check"),
                             ("check-upgrade-data.py", "upgrade check")]:
            runs = [index for index, line in enumerate(code) if f'scripts/release/{script}"' in line and "--keychain-groups" not in line]
            self.assertTrue(runs, script)
            for run in runs:
                self.assertTrue(any(f'|| die_after_look "{what}"' in line for line in code[run:run + 3]), f"{script}: its failure")
            self.assertTrue(any(f'prompt_watch_begin "{what}"' in line for line in code[:runs[0]]), f"{script}: the first look")
            self.assertTrue(any(f'prompt_watch_check "{what}" || prompt_watch_failed "{what}"' in line for line in code[runs[-1]:]),
                            f"{script}: the last look")
        # No start of the copy after the first look is given up.
        end = next(index for index, line in enumerate(code) if line.strip() == "prompt_watch_end")
        self.assertFalse([line for line in code[end + 1:] if self.STARTS.search(line) or "check-launch.sh" in line])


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
                        REARC_CRASHPAD_DIRS=str(root / "Crashpad"),
                        DARNI_PROMPT_WATCH=window_fakes.first_look(root / "prompt-look.json"))
        self.baseline = root / "baseline.txt"
        # Run by itself (no first look in the environment), the script runs again under the watch,
        # which reads this made-up window list.
        for name in ["prompt-window-watch.py", "private_file.py", "running_program.py"]:
            shutil.copy(window_fakes.WATCH.with_name(name), scripts / "release" / name)
        self.windows = window_fakes.write_list(root / "windows.json", window_fakes.desktop() + [window_fakes.local_network_prompt()])
        self.alone = {key: value for key, value in self.env.items() if key != "DARNI_PROMPT_WATCH"}
        self.alone[window_fakes.ENVIRONMENT_LIST] = str(self.windows)
        self.root = root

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

    # Security PT-01.

    def run_alone(self, text=None):
        self.script.write_text(text or self.original)
        return subprocess.run(["bash", str(self.script), "--crash-baseline", str(self.baseline), str(self.app)],
                              capture_output=True, text=True, env=self.alone, timeout=120)

    def test_by_itself_it_runs_between_two_looks_at_the_windows(self):
        result = self.run_alone()
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertTrue(self.started.exists(), "the stub app ran")
        lines = result.stdout.splitlines()
        first = next(index for index, line in enumerate(lines) if line.startswith("prompt windows: first look: 5 window(s)"))
        passed = next(index for index, line in enumerate(lines) if line.startswith("check-launch: PASS"))
        last = next(index for index, line in enumerate(lines) if line.startswith("prompt windows: PASS: no new prompt window"))
        self.assertTrue(first < passed < last, result.stdout)
        self.assertIn("prompt windows: known: UserNotificationCenter", result.stdout)
        self.assertEqual(list((self.root / "tmp").glob("darni-prompt-watch.*")), [], "the first look is removed")

    def test_by_itself_a_prompt_its_probe_raised_is_status_77_and_named(self):
        raised = json.dumps(window_fakes.local_network_prompt(number=512400))
        add = self.root / "add-window.py"
        add.write_text("import json, sys\nd = json.load(open(sys.argv[1]))\nd['windows'].append(json.loads(sys.argv[2]))\n"
                       "json.dump(d, open(sys.argv[1], 'w'))\n")
        stub = self.app / "Contents" / "MacOS" / "ReArc"
        stub.write_text(stub.read_text().replace("#!/bin/bash\n", f"#!/bin/bash\npython3 -I '{add}' '{self.windows}' '{raised}'\n", 1))
        result = self.run_alone()
        self.assertEqual(result.returncode, 77, result.stdout + result.stderr)
        self.assertIn("check-launch: PASS", result.stdout, "the probes themselves passed")
        self.assertIn("prompt windows: FAIL new window: UserNotificationCenter", result.stdout)
        self.assertIn("id 512400", result.stdout)
        self.assertNotIn("FAIL new window: UserNotificationCenter \"\" layer 8 at 682,100 410x400 id 511995", result.stdout)
        self.assertIn("Answer none of them", result.stderr)

    def test_by_itself_with_windows_that_cannot_be_looked_at_it_starts_nothing(self):
        Path(self.windows).write_text("{")
        result = self.run_alone()
        self.assertEqual(result.returncode, 2, result.stdout + result.stderr)
        self.assertFalse(self.started.exists())

    def test_by_itself_with_titles_that_cannot_be_read_it_starts_nothing(self):
        # Security's ruling (c): fail closed. No script passes --allow-unread-titles
        # (test_no_launcher_allows_unread_titles.py), so the look stops the run.
        window_fakes.write_list(self.windows, window_fakes.desktop(), titles_readable=False)
        result = self.run_alone()
        self.assertEqual(result.returncode, 3, result.stdout + result.stderr)
        self.assertIn("the title rule would check nothing", result.stderr)
        self.assertNotIn("OWNER ONLY", result.stdout)
        self.assertFalse(self.started.exists(), "a copy was started with titles unread")


if __name__ == "__main__":
    unittest.main()
