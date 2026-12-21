"""The heavy-job lock in perf-check.sh, release.sh and build-engine-release.sh: each script runs
in a throwaway checkout where every tool it calls is a stub that notes whether the lock was held
when it ran. No build, no measurement, no app, no signing; the lock is a temporary path.
(check-webkit.sh's part is in test_check_webkit.py.)"""
import json
import re
import os
from pathlib import Path
import plistlib
import shutil
import subprocess
import tempfile
import unittest

import git_isolation  # first: no GIT_DIR or the like reaches any git these tests run

import window_fakes

SCRIPTS = Path(__file__).resolve().parents[2]
# release.sh's own default, read as SelfTestWatchdogTests reads it (consistency could 2).
SELFTEST_TIMEOUT = int(re.search(r"^SELFTEST_TIMEOUT=(\d+)$", (SCRIPTS / "release.sh").read_text(), re.M).group(1))

# A stub's first lines: "<what> held=<the nesting variable> owner=<who has the lock>".
NOTE = '''echo "{what} held=${{DARNI_HEAVY_JOB_HELD-none}} owner=$(sed -n 's/^name=//p' "$DARNI_HEAVY_JOB_LOCK/owner" 2>/dev/null)" >> "$STUB_CALLS"\n'''


def stub(path, what, body=""):
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text("#!/bin/bash\n" + NOTE.format(what=what) + body)
    path.chmod(0o755)


class Wiring(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(prefix="darni-heavy-wiring-")
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        self.repo = self.root / "repo"
        self.scripts = self.repo / "shell" / "scripts"
        self.scripts.mkdir(parents=True)
        shutil.copy(SCRIPTS / "heavy-job.sh", self.scripts / "heavy-job.sh")
        self.bin = self.root / "bin"
        self.bin.mkdir()
        self.calls = self.root / "calls.txt"
        self.calls.write_text("")
        self.lock = self.root / "heavy.lock"
        (self.root / "tmp").mkdir()
        self.env = git_isolation.scrubbed({**os.environ, "PATH": f"{self.bin}:{os.environ['PATH']}", "STUB_CALLS": str(self.calls),
                    "DARNI_HEAVY_JOB_LOCK": str(self.lock), "DARNI_HEAVY_JOB_POLL": "0.05", "TMPDIR": str(self.root / "tmp")})
        self.env.pop("DARNI_HEAVY_JOB_HELD", None)

    def git(self, *arguments, cwd=None):
        git_isolation.run(["git", "-C", str(cwd or self.repo), "-c", "user.name=t", "-c", "user.email=t@example.invalid", *arguments],
                       check=True, capture_output=True)

    def seen(self):
        return self.calls.read_text().splitlines()

    def seen_by(self, what):
        return [line.split(" ", 1)[1] for line in self.seen() if line.split(" ", 1)[0] == what]

    def heavy(self, *arguments):
        return subprocess.run([str(self.scripts / "heavy-job.sh"), *arguments], capture_output=True, text=True, env=self.env, timeout=20)


FAKE_PERF = '''import os, sys
from pathlib import Path
what = sys.argv[1]
owner = ""
try:
    for line in Path(os.environ["DARNI_HEAVY_JOB_LOCK"], "owner").read_text().splitlines():
        if line.startswith("name="):
            owner = line[5:]
except OSError:
    pass
with open(os.environ["STUB_CALLS"], "a") as calls:
    calls.write(f"{what} held={os.environ.get('DARNI_HEAVY_JOB_HELD', 'none')} owner={owner}\\n")
if what == "measure":
    if os.environ.get("STUB_MEASURE_FAILS"):
        sys.exit(3)
    Path(sys.argv[sys.argv.index("--out") + 1]).write_text("{}")
if what == "gate":
    print("gate: PASS")
'''


class PerfCheckTests(Wiring):
    """perf-check.sh --weekly: the probe build and the measurement hold the lock; the gate after them does not."""

    def setUp(self):
        super().setUp()
        shutil.copy(SCRIPTS / "perf-check.sh", self.scripts / "perf-check.sh")
        package = self.repo / "perf" / "darni_perf"
        package.mkdir(parents=True)
        (package / "__init__.py").write_text("HARNESS = 2\n")
        (package / "__main__.py").write_text(FAKE_PERF)
        (self.repo / "shell" / "Package.resolved").write_text('{"pins": []}\n')
        qa = self.repo / "shell" / "dist" / "perf-7" / "Darni.app" / "Contents"
        qa.mkdir(parents=True)
        (qa / "Info.plist").write_bytes(plistlib.dumps({"ReArcReleaseVerification": True}))
        stub(self.bin / "swift", "swift")
        self.git("init", "-q")
        self.git("commit", "-q", "--allow-empty", "-m", "fixture")
        self.git("tag", "v0.1.0-7")
        home = self.root / "home"
        (home / "Library" / "Caches").mkdir(parents=True)
        (home / "Library" / "Caches" / "rearc-input-allowed").touch()   # the screen, lent
        self.env["HOME"] = str(home)
        self.data = self.root / "data"

    def perf(self, *arguments, **env):
        return subprocess.run([str(self.scripts / "perf-check.sh"), *arguments, "--no-rotation", "--no-commit", "--no-guards",
                               "--data", str(self.data)], capture_output=True, text=True, env={**self.env, **env}, timeout=60)

    def test_the_weekly_measurement_holds_the_lock_and_the_gate_does_not(self):
        result = self.perf("--weekly")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual(self.seen_by("swift"), ["held=perf owner=perf"], "the probe build")
        self.assertEqual(self.seen_by("measure"), ["held=perf owner=perf"])
        self.assertEqual(self.seen_by("gate"), ["held=none owner="])
        self.assertEqual(self.seen_by("chart"), ["held=none owner="])
        self.assertFalse(self.lock.exists())

    def test_a_measurement_that_fails_frees_the_lock(self):
        result = self.perf("--weekly", STUB_MEASURE_FAILS="1")
        self.assertEqual(result.returncode, 3)
        self.assertEqual(self.seen_by("measure"), ["held=perf owner=perf"])
        self.assertEqual(self.seen_by("gate"), [])
        self.assertFalse(self.lock.exists())

    def test_a_build_measured_by_number_takes_the_lock_too(self):
        # Every measurement is a heavy job (perf/lock-every-measurement), not only --weekly.
        result = self.perf("--build", "7")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual(self.seen_by("measure"), ["held=perf owner=perf"])
        self.assertFalse(self.lock.exists())

    def test_the_weekly_measurement_runs_inside_a_perf_hold(self):
        self.assertEqual(self.heavy("--hold", "perf", "60").returncode, 0)
        self.addCleanup(self.heavy, "--release", "perf")
        result = self.perf("--weekly")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual(self.seen_by("measure"), ["held=perf owner=perf"])
        self.assertTrue(self.heavy("--status").stdout.startswith("held by perf (a hold"), "the window stays open")

    def test_what_is_due_is_answered_without_the_lock(self):
        self.assertEqual(self.heavy("--hold", "engine-build", "60").returncode, 0)
        self.addCleanup(self.heavy, "--release", "engine-build")
        result = self.perf("--weekly", "--check-due")
        self.assertEqual(result.returncode, 10, result.stdout + result.stderr)
        self.assertEqual(self.seen_by("measure"), [])


# The app a bundle stub makes: a launch probe answers ready, anything else is the self-test.
# Each notes the bundle identifier it ran under and the bundle's path ("probe-app ID PATH").
BUNDLE = '''echo "bundle-bridge ${REARC_ENGINE_BRIDGE:-}" >> "$STUB_CALLS"
dist=""
while [[ $# -gt 0 ]]; do [[ $1 == --dist ]] && dist="$2"; shift; done
app="$dist/Darni.app/Contents"
mkdir -p "$app/MacOS" "$app/Resources/Blocklists"
plutil -create xml1 "$app/Info.plist"
plutil -insert CFBundleIdentifier -string com.rearc.browser "$app/Info.plist"
plutil -insert ReArcRelease -bool true "$app/Info.plist"
cat > "$app/MacOS/ReArc" <<'APP'
#!/bin/bash
bundle="$(cd "$(dirname "$0")/../.." && pwd)"
id="$(plutil -extract CFBundleIdentifier raw "$bundle/Contents/Info.plist")"
for arg in "$@"; do
  if [[ $arg == --rearc-launch-probe=* ]]; then
    echo "probe-app $id $bundle" >> "$STUB_CALLS"
    [[ -z ${STUB_PROBE_RAISES:-} ]] || python3 -I "$STUB_ADD_WINDOW" "$DARNI_WINDOW_LIST_FILE" "$STUB_PROBE_RAISES"
    [[ -n ${STUB_PROBE_FAILS:-} ]] || echo "ready=1 engine=chromium" > "${arg#*=}"
    exit "${STUB_PROBE_EXIT:-0}"
  fi
done
echo "selftest-app $id $bundle" >> "$STUB_CALLS"
''' + NOTE.format(what="selftest") + '''[[ -z ${STUB_SELFTEST_WRITES:-} ]] || echo "a line" >> "$STUB_SELFTEST_WRITES"
[[ -z ${STUB_SELFTEST_RAISES:-} ]] || python3 -I "$STUB_ADD_WINDOW" "$DARNI_WINDOW_LIST_FILE" "$STUB_SELFTEST_RAISES"
echo "selftest-arguments $*" >> "$STUB_CALLS"
echo "selftest-environment ${REARC_SELFTEST_OPENAI_HOST_HOME:-}" >> "$STUB_CALLS"
[[ -z ${STUB_SELFTEST_SAYS:-} ]] || echo "[selftest  1.00s] $STUB_SELFTEST_SAYS"
echo "[selftest] passed"
exit "${STUB_SELFTEST_STATUS:-0}"
APP
chmod +x "$app/MacOS/ReArc"
'''
# Notes the identifier and the path of the bundle a script was given as its last argument.
APP_NOTE = '''app="${{@: -1}}"; echo "{what}-app $(plutil -extract CFBundleIdentifier raw "$app/Contents/Info.plist") $app" >> "$STUB_CALLS"\n'''


class ReleaseHarness(Wiring):
    """release.sh in a throwaway checkout: the bundle, signing and check scripts are stubs; the
    verify copy's own script (release/verify-bundle.sh) is the real one, with a stub
    lsregister and defaults and a throwaway home. (test_release_verify_copy.py uses it too.)"""

    def setUp(self):
        super().setUp()
        shutil.copy(SCRIPTS / "release.sh", self.scripts / "release.sh")
        (self.scripts / "release").mkdir()
        shutil.copy(SCRIPTS / "release" / "version.py", self.scripts / "release" / "version.py")
        # The start guard and the watch of the person's data folder (security QD-01), and the watch
        # of this Mac's windows (security PT-01), as they are. The window list is made up: the
        # person's Local Network prompt from before the run, and nothing else asking.
        for name in ["qa-start-guard.sh", "owner-data-watch.py", "prompt-window-watch.py", "private_file.py", "running_program.py"]:
            shutil.copy(SCRIPTS / "release" / name, self.scripts / "release" / name)
        self.windows = window_fakes.write_list(self.root / "windows.json", window_fakes.desktop() + [window_fakes.local_network_prompt()])
        self.env[window_fakes.ENVIRONMENT_LIST] = str(self.windows)
        self.env.pop(window_fakes.ENVIRONMENT_LOOK, None)
        add = self.root / "add-window.py"
        add.write_text("import json, sys\nd = json.load(open(sys.argv[1]))\nd['windows'].append(json.loads(sys.argv[2]))\n"
                       "json.dump(d, open(sys.argv[1], 'w'))\n")
        self.env["STUB_ADD_WINDOW"] = str(add)
        # The verify copy's own script (release/verify-bundle.sh) is the real one, with a stub
        # lsregister and defaults and a throwaway home: its cleanup removes folders under HOME.
        # Its cleanup removes the domain through the defaults guard beside it (security QD-06).
        for name in ("verify-bundle.sh", "defaults_guard.sh", "real-id-exceptions.txt"):
            shutil.copy(SCRIPTS / "release" / name, self.scripts / "release" / name)
        (self.scripts / "release" / "check-verify-bundle.py").write_text(
            "import os, sys\nopen(os.environ['STUB_CALLS'], 'a').write('verify-check ' + sys.argv[1] + '\\n')\n")
        for tool in ("lsregister", "defaults"):
            stub(self.bin / tool, tool, 'echo "' + tool + '-call $*" >> "$STUB_CALLS"\n')
        home = self.root / "home"
        (home / "Library").mkdir(parents=True)
        self.env.update(HOME=str(home), REARC_LSREGISTER=str(self.bin / "lsregister"), REARC_CODE_SIGN_CLONE_DIR=str(self.root / "X"))
        self.owner = self.root / "owner-data"
        self.env["DARNI_OWNER_DATA_FOLDER"] = str(self.owner)
        (self.scripts / "release" / "signing-env.sh").write_text('load_signing_env() { :; }\nrelease_identity() { printf "Test Identity"; }\n')
        stub(self.scripts / "bundle-chromium.sh", "bundle", BUNDLE)
        stub(self.scripts / "release" / "check-rename.sh", "rename-gate")
        stub(self.scripts / "sign-release.sh", "sign", APP_NOTE.format(what="sign"))
        stub(self.scripts / "check-launch.sh", "launch-check", APP_NOTE.format(what="launch-check") + 'echo "launch-check-look ${DARNI_PROMPT_WATCH:-none}" >> "$STUB_CALLS"\n'
             'echo "launch-check-real-id ${DARNI_REAL_ID_FOR-unset}" >> "$STUB_CALLS"\n'
             '[[ -z ${STUB_LAUNCH_RAISES:-} ]] || python3 -I "$STUB_ADD_WINDOW" "$DARNI_WINDOW_LIST_FILE" "$STUB_LAUNCH_RAISES"\n'
             '[[ -z ${STUB_LAUNCH_FAILS:-} ]] || exit 1\n')
        # The self-test's fixture host (release/selftest-openai-host.sh): "<home folder><TAB><cdhash>".
        # STUB_FIXTURE_LINGERS: it goes on for that long after its line (its output closed), then
        # notes its end. STUB_FIXTURE_SAYS: another line. STUB_FIXTURE_FAILS: its status.
        stub(self.scripts / "release" / "selftest-openai-host.sh", "fixture-host",
             'if [[ -n ${STUB_FIXTURE_SAYS+set} ]]; then printf "%s" "$STUB_FIXTURE_SAYS"\n'
             'else printf "%s\\t%s\\n" "$1/home" "0000000000000000000000000000000000000000"; fi\n'
             'if [[ -n ${STUB_FIXTURE_LINGERS:-} ]]; then exec >&-; sleep "$STUB_FIXTURE_LINGERS"; echo "fixture-host-ended" >> "$STUB_CALLS"; fi\n'
             'exit "${STUB_FIXTURE_FAILS:-0}"\n')
        # The keychain access group gate of the bundle as it ships (python3 -I, so a Python stub).
        (self.scripts / "release" / "check-keychain-groups.py").write_text(
            "import sys\nsys.argv[1:] = ['keychain-groups-' + sys.argv[1]]\n" + FAKE_PERF.replace("import os, sys\n", "import os\n"))
        # The gate against the test-only pasteboard guard (test_check_no_test_guard covers it).
        (self.scripts / "release" / "check-no-test-guard.py").write_text('print("no-test-guard")\n')
        blocklists = self.scripts / "blocklists" / "build-blocklists.py"
        blocklists.parent.mkdir()
        blocklists.write_text('print("packed")\n')
        stub(self.bin / "swift", "swift", 'echo "/nowhere"\n')
        (self.repo / "engine" / "chromium" / "src").mkdir(parents=True)
        (self.repo / "engine" / "chromium" / "src" / "keep").touch()
        self.git("init", "-q")
        self.git("add", "-A")
        self.git("commit", "-q", "-m", "fixture")
        # The engine out dir sits in its own source tree (out/<dir> under src), as a clone's does,
        # with a commit of its own: release.sh reads that tree, not the repo's engine/chromium.
        self.engine_src = self.root / "engine-src"
        self.engine = self.engine_src / "out" / "ReArc-codecs-arm64"
        (self.engine / "Chromium.app" / "Contents").mkdir(parents=True)
        (self.engine_src / "keep").touch()
        self.git("init", "-q", cwd=self.engine_src)
        self.git("add", "keep", cwd=self.engine_src)
        self.git("commit", "-q", "-m", "engine fixture", cwd=self.engine_src)
        # What build-engine-release.sh writes after a build: the overlay the engine was built from.
        self.engine_head = git_isolation.run(["git", "-C", str(self.engine_src), "rev-parse", "HEAD"], capture_output=True,
                                             text=True, check=True).stdout.strip()
        (self.engine / "rearc-engine-overlay").write_text(self.engine_head + "\n")
        (self.engine / "Chromium.app" / "Contents" / "Info.plist").write_bytes(plistlib.dumps({"CFBundleShortVersionString": "156.0.1.2"}))
        self.dist = self.root / "dist"

    def release(self, *arguments, **env):
        return subprocess.run([str(self.scripts / "release.sh"), "--worktree", "--engine-out", str(self.engine), "--dist", str(self.dist),
                               *arguments], capture_output=True, text=True, env={**self.env, **env}, timeout=120)


class ReleaseTests(ReleaseHarness):
    """release.sh: the lock from the bundle build to the end of the checks, not for what follows."""

    def test_the_build_and_the_checks_hold_the_lock_and_the_shipped_signing_does_not(self):
        result = self.release()
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        held, free = "held=release owner=release", "held=none owner="
        self.assertEqual(self.seen_by("bundle"), [held])
        self.assertEqual(self.seen_by("launch-check"), [held])
        self.assertEqual(self.seen_by("selftest"), [held])
        self.assertEqual(self.seen_by("sign"), [held, held, free], "the bundle that will ship, its verify copy for the checks, then the one that ships")
        self.assertEqual(self.seen_by("lsregister"), [held], "the verify copy is unregistered while the lock is held")
        self.assertEqual(self.seen_by("rename-gate"), [held, free])
        self.assertEqual(self.seen_by("keychain-groups-gate"), [free], "once, on the bundle that ships")
        self.assertFalse(self.lock.exists())

    def test_the_persons_data_folder_is_looked_at_around_the_starts(self):
        self.owner.mkdir()
        (self.owner / "sidebar.json").write_text("{}")
        result = self.release()
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        log = (self.dist / "owner-data-watch.log").read_text()
        for what in ["launch check", "self-test"]:
            self.assertIn(f"[{what}] owner data: first look at {self.owner}: 1 name(s), 1 file(s)", log)
            self.assertIn(f"[{what}] owner data: PASS {self.owner}", log)
        self.assertIn("before and after the copy had gone", log)
        self.assertEqual(list((self.root / "tmp").glob("rearc-owner-watch.*")), [], "the first looks, with their digests, are gone")

    def test_a_write_to_the_persons_data_folder_stops_the_release(self):
        self.owner.mkdir()
        (self.owner / "debugger.log").write_text("the person's own line\n")
        result = self.release(STUB_SELFTEST_WRITES=str(self.owner / "debugger.log"))
        self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
        self.assertIn("the person's data folder changed during the self-test", result.stderr)
        self.assertIn('[self-test] owner data: FAIL', result.stdout)
        self.assertIn('"debugger.log" has other contents', result.stdout)
        self.assertEqual(self.seen_by("selftest"), ["held=release owner=release"])
        self.assertFalse(self.lock.exists())

    # This Mac's windows around the starts (security PT-01).

    KNOWN = 'prompt windows: known: UserNotificationCenter "" layer 8 at 682,100 410x400 id 511995 pid 10245 (on screen)'

    def test_the_windows_are_looked_at_around_the_starts(self):
        result = self.release()
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        log = (self.dist / "prompt-window-watch.log").read_text()
        self.assertEqual(log.count("first look: 5 window(s)"), 1, "one first look, before the first start")
        # The first start is the launch probe of the signature that ships (the product's identifier).
        self.assertIn(f"[launch probe] prompt windows: first look: 5 window(s), every layer, on screen and off, titles read; 1 known", log)
        for what in ["launch probe", "launch check", "self-test"]:
            self.assertIn(f"[{what}] {self.KNOWN}", log)
            self.assertIn(f"[{what}] prompt windows: PASS: no new prompt window", log)
        # Before the build, the run says whether it can look at all.
        self.assertLess(result.stdout.index("prompt windows: a look now: 5 window(s)"), result.stdout.index("==> version"))
        self.assertLess(result.stdout.index("==> version"), result.stdout.index("prompt windows: first look: 5 window(s)"))
        # The launch check found the first look in its environment; the look is gone at the end.
        look = self.seen_by("launch-check-look")
        self.assertEqual(len(look), 1)
        self.assertIn("rearc-prompt-watch.", look[0])
        self.assertEqual(list((self.root / "tmp").glob("rearc-prompt-watch.*")), [], "the first look is removed")

    def test_under_the_screen_guard_the_first_look_goes_where_the_guard_reads_it(self):
        look = self.root / "attempt-1.prompt-look.json"
        result = self.release(SCREEN_RUN_PROMPT_LOOK=str(look))
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual(self.seen_by("launch-check-look"), [str(look)], "the look the checks ran under is the guard's file")
        self.assertIn(f"(kept in {look})", (self.dist / "prompt-window-watch.log").read_text())
        self.assertFalse(look.exists(), "removed after the last start, which ends the guard's looks")
        self.assertEqual(list((self.root / "tmp").glob("rearc-prompt-watch.*")), [])
        # And a release that stops removes it too.
        result = self.release(SCREEN_RUN_PROMPT_LOOK=str(look), STUB_SELFTEST_RAISES=json.dumps(window_fakes.local_network_prompt(number=512400)))
        self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
        self.assertFalse(look.exists())

    def test_a_prompt_the_self_test_raised_stops_the_release_and_is_named(self):
        raised = window_fakes.local_network_prompt(number=512400)
        result = self.release(STUB_SELFTEST_RAISES=json.dumps(raised))
        self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
        self.assertIn("[self-test] prompt windows: FAIL new window: UserNotificationCenter", result.stdout)
        self.assertIn("id 512400 pid 10245 (on screen): owned by UserNotificationCenter", result.stdout)
        self.assertIn(f"[self-test] {self.KNOWN}", result.stdout, "the person's own prompt is known, not failed")
        self.assertIn("release: a prompt window appeared during the self-test", result.stderr)
        self.assertIn("answer none of them", result.stderr)
        self.assertNotIn("self-test passed", result.stdout)
        self.assertEqual(self.seen_by("sign"), ["held=release owner=release"] * 2, "the bundle and its verify copy; nothing is signed to ship")
        self.assertEqual(list((self.root / "tmp").glob("rearc-prompt-watch.*")), [])
        self.assertFalse(self.lock.exists())

    def test_a_prompt_is_said_before_a_self_test_that_failed(self):
        raised = window_fakes.window(700, "Little Snitch Agent", layer=1490)
        result = self.release(STUB_SELFTEST_RAISES=json.dumps(raised), STUB_SELFTEST_STATUS="1")
        self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
        self.assertIn("release: a prompt window appeared during the self-test", result.stderr)
        self.assertNotIn("self-test failed with status", result.stderr)

    def test_a_prompt_the_launch_check_raised_stops_the_release_before_the_self_test(self):
        raised = window_fakes.window(701, "SecurityAgent", "Darni wants to use the “ReArc Safe Storage” keychain")
        result = self.release(STUB_LAUNCH_RAISES=json.dumps(raised))
        self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
        self.assertIn("[launch check] prompt windows: FAIL new window: SecurityAgent", result.stdout)
        self.assertIn("release: a prompt window appeared during the launch check", result.stderr)
        self.assertEqual(self.seen_by("selftest"), [], "the self-test never started")
        self.assertFalse(self.lock.exists())

    def test_a_new_window_that_names_darni_stops_the_release_and_any_other_does_not(self):
        other = window_fakes.window(702, "Finder", "Downloads")
        self.assertEqual(self.release(STUB_SELFTEST_RAISES=json.dumps(other)).returncode, 0)
        window_fakes.write_list(self.windows, window_fakes.desktop())
        named = window_fakes.window(703, "SomeAgent", "Allow “Darni” to find devices on local networks?")
        result = self.release(STUB_SELFTEST_RAISES=json.dumps(named))
        self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
        self.assertIn("its title names Darni", result.stdout)

    def test_windows_that_cannot_be_looked_at_stop_the_release_before_the_build(self):
        window_fakes.write_list(self.windows, window_fakes.desktop(), titles_readable=False)
        result = self.release()
        self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
        self.assertIn("the title rule would check nothing", result.stderr)
        self.assertIn("this Mac's windows cannot be looked at", result.stderr)
        self.assertEqual(self.seen_by("bundle"), [], "nothing was built")
        self.assertEqual(self.seen_by("selftest"), [])

    def test_a_build_that_starts_nothing_looks_at_no_window(self):
        window_fakes.write_list(self.windows, [])
        result = self.release("--no-verify")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertFalse((self.dist / "prompt-window-watch.log").exists())

    def test_the_qa_launch_probe_runs_between_two_looks(self):
        result = self.release("--qa", "--no-verify")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        log = (self.dist / "prompt-window-watch.log").read_text()
        self.assertIn("[qa launch probe] prompt windows: first look: 5 window(s)", log)
        self.assertIn("[qa launch probe] prompt windows: PASS", log)

    # The self-test's fixture host: built by a script whose output release.sh captures.

    def test_the_fixture_script_has_ended_before_the_release_goes_on(self):
        # Read through a process substitution, its line was enough to go on, and its end came at
        # any moment after: among the next echoes, where it can interrupt a write to a pipe
        # ("echo: write error: Interrupted system call", 2026-12-14).
        result = self.release(STUB_FIXTURE_LINGERS="1.5")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        calls = [line.split(" ", 1)[0] for line in self.seen()]
        self.assertIn("fixture-host-ended", calls)
        self.assertLess(calls.index("fixture-host-ended"), calls.index("selftest"), "the self-test started while the script was still running")
        self.assertIn("==> self-test fixture host: cdhash 0000000000000000000000000000000000000000", result.stdout)
        home = next(line for line in self.seen_by("selftest-environment"))
        self.assertTrue(home.endswith("/fixture/home"), home)

    def test_the_overlay_and_the_bridge_are_the_engine_out_dirs_tree(self):
        # Consistency should 1 (REVIEW-561c4c611-3b4e4cb09-engine-1216.md): --engine-out naming
        # another checkout stamps that checkout's overlay and builds against its bridge headers.
        result = self.release()
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        head = lambda tree: git_isolation.run(["git", "-C", str(tree), "rev-parse", "HEAD"], capture_output=True, text=True,
                                              check=True).stdout.strip()
        self.assertIn(f"overlay {head(self.engine_src)[:10]}", result.stdout)
        self.assertNotIn(f"overlay {head(self.repo)[:10]}", result.stdout)
        self.assertEqual(self.seen_by("bundle-bridge"), [str(self.engine_src / "chrome/browser/rearc_bridge")])
        stamped = plistlib.loads((self.dist / "Darni.app" / "Contents" / "Info.plist").read_bytes())
        self.assertEqual(stamped["ReArcEngineRevision"], head(self.engine_src))

    def test_an_engine_built_from_another_overlay_is_refused(self):
        # Security's should (MERGE-561c4c611..3b4e4cb09): the stamp is the overlay the engine was built from.
        (self.engine / "rearc-engine-overlay").write_text("0" * 40 + "\n")
        result = self.release()
        self.assertNotEqual(result.returncode, 0)
        self.assertIn(f"was built from overlay 0000000000, but its source tree {self.engine_src} is at {self.engine_head[:10]}",
                      result.stdout + result.stderr)
        self.assertEqual(self.seen_by("bundle"), [], "refused before the bundle is built")

    def test_an_engine_without_its_overlay_record_is_refused(self):
        (self.engine / "rearc-engine-overlay").unlink()
        result = self.release()
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("has no rearc-engine-overlay", result.stdout + result.stderr)
        self.assertEqual(self.seen_by("bundle"), [])

    def test_a_bridge_the_caller_names_is_kept(self):
        result = self.release(REARC_ENGINE_BRIDGE="/somewhere/rearc_bridge")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual(self.seen_by("bundle-bridge"), ["/somewhere/rearc_bridge"])

    def test_release_sh_reads_no_process_substitution(self):
        # Every shell script under shell/scripts (release.sh runs most of them with their output in
        # a pipe; the screen guard's probe runs every second for hours).
        scripts = sorted(SCRIPTS.rglob("*.sh"))
        self.assertIn(SCRIPTS / "release" / "screen-run-guard.sh", scripts)
        for script in scripts:
            code = [line for line in script.read_text().splitlines() if not line.lstrip().startswith("#")]
            self.assertEqual([line.strip() for line in code if "<(" in line or ">(" in line], [],
                             f"{script.name}: a child that ends by itself can interrupt a later write of the script")

    def test_a_fixture_script_that_fails_stops_the_release_whatever_it_printed(self):
        for env in [{"STUB_FIXTURE_FAILS": "1"}, {"STUB_FIXTURE_FAILS": "3", "STUB_FIXTURE_SAYS": ""}]:
            result = self.release(**env)
            self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
            self.assertIn("the self-test's OpenAI host fixture did not build", result.stderr)
            self.assertEqual(self.seen_by("selftest"), [], "the self-test never started")
            self.assertFalse(self.lock.exists())

    def test_a_fixture_script_that_prints_no_home_and_cdhash_stops_the_release(self):
        for says in ["", "\n", "/only/a/home\n", "/a/home\t\n"]:
            result = self.release(STUB_FIXTURE_SAYS=says)
            self.assertEqual(result.returncode, 1, f"{says!r}: {result.stdout + result.stderr}")
            self.assertIn("printed no home folder and cdhash", result.stderr)
            self.assertEqual(self.seen_by("selftest"), [])

    def test_a_self_test_start_without_its_mode_is_refused(self):
        script = self.scripts / "release.sh"
        text = script.read_text()
        flag = '--rearc-selftest --user-data-dir="$PROFILE" --rearc-selftest-clear-of-notifications)'
        self.assertEqual(text.count(flag), 1)
        script.write_text(text.replace(flag, '--user-data-dir="$PROFILE" --rearc-selftest-clear-of-notifications)'))
        result = self.release()
        self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
        self.assertIn("qa-start-guard: refused", result.stderr)
        self.assertIn("the self-test was not started", result.stderr)
        self.assertEqual(self.seen_by("selftest"), [], "the copy never ran on the person's data")
        self.assertFalse(self.lock.exists())

    # --private-return-loop N (security RC-2026.1206.2299; docs/releases/next/private-return-focus.md)

    LOOP_FLAG = "--rearc-selftest-private-return-loop="

    def test_one_time_of_the_private_return_step_passes_no_flag(self):
        result = self.release()
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertNotIn(self.LOOP_FLAG, self.seen_by("selftest-arguments")[0])
        self.assertNotIn("private Return loop", result.stdout)
        self.assertIn(f"watchdog {SELFTEST_TIMEOUT}s", result.stdout)

    def test_the_private_return_loop_is_passed_on_and_its_count_said(self):
        result = self.release("--private-return-loop", "20", STUB_SELFTEST_SAYS="private Return loop: 20/20 passed")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        arguments = self.seen_by("selftest-arguments")[0].split()
        self.assertIn(self.LOOP_FLAG + "20", arguments)
        self.assertIn("--rearc-selftest", arguments, "in the one start the guard checked")
        self.assertIn("==> private Return loop: 20/20 passed", result.stdout)
        self.assertIn(f"watchdog {SELFTEST_TIMEOUT + 19 * 8}s", result.stdout, "8 s more for each of the 19 times after the first")

    def test_a_private_return_loop_that_failed_says_its_count(self):
        result = self.release("--private-return-loop", "20", STUB_SELFTEST_SAYS="private Return loop: 18/20 passed", STUB_SELFTEST_STATUS="1")
        self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
        self.assertIn("==> private Return loop: 18/20 passed", result.stdout)
        self.assertIn("self-test failed with status 1", result.stderr)
        self.assertFalse(self.lock.exists())

    def test_a_pass_without_the_loops_whole_count_stops_the_release(self):
        # A bundle that does not know the flag runs the step once and passes.
        result = self.release("--private-return-loop", "20")
        self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
        self.assertIn("==> private Return loop: 0/20 passed (the step was not reached)", result.stdout)
        self.assertIn("the self-test passed without the private Return loop's count of 20/20", result.stderr)
        # A self-test that passed with some of them failed cannot be: said all the same.
        self.calls.write_text("")
        result = self.release("--private-return-loop", "20", STUB_SELFTEST_SAYS="private Return loop: 19/20 passed")
        self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
        self.assertIn("==> private Return loop: 19/20 passed", result.stdout)
        self.assertFalse(self.lock.exists())

    def test_the_private_return_loop_takes_a_count_from_1_to_100(self):
        for bad in ["0", "101", "twenty", "-1", "2.5", ""]:
            result = self.release("--private-return-loop", bad)
            self.assertEqual(result.returncode, 1, bad)
            self.assertIn("--private-return-loop needs a number from 1 to 100", result.stderr, bad)
        self.assertEqual(self.seen_by("bundle"), [], "nothing was built")

    def test_a_failed_check_frees_the_lock(self):
        result = self.release(STUB_LAUNCH_FAILS="1")
        self.assertEqual(result.returncode, 1)
        self.assertIn("launch check failed", result.stderr)
        self.assertEqual(self.seen_by("launch-check"), ["held=release owner=release"])
        self.assertEqual(self.seen_by("selftest"), [])
        self.assertFalse(self.lock.exists())

    def test_a_gate_that_stops_the_release_is_recorded_with_its_status(self):
        # Security R1: the EXIT trap cleans up after the verify copy first; the job's record
        # (its .done file and the history, which `heavy-job.sh --await` reads) must still hold
        # the run's status, not the cleanup's 0.
        result = self.release(STUB_LAUNCH_FAILS="1")
        self.assertEqual(result.returncode, 1)
        jobs = self.root / "heavy.jobs"
        done = sorted(jobs.glob("release.*.done"))
        self.assertEqual(len(done), 1, sorted(p.name for p in jobs.iterdir()))
        self.assertEqual(done[0].read_text().strip(), "1")
        history = (self.root / "heavy.history.tsv").read_text().splitlines()
        self.assertEqual(history[-1].split("\t")[0], "release")
        self.assertEqual(history[-1].split("\t")[-1], "1")
        # And a release that passes records 0.
        self.assertEqual(self.release().returncode, 0)
        done = sorted(jobs.glob("release.*.done"), key=lambda p: p.stat().st_mtime)
        self.assertEqual(done[-1].read_text().strip(), "0")

    def test_inside_a_heavy_job_the_release_does_not_wait_for_itself(self):
        self.assertEqual(self.heavy("--hold", "nightly", "60").returncode, 0)
        self.addCleanup(self.heavy, "--release", "nightly")
        result = self.release(DARNI_HEAVY_JOB_HELD="nightly")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual(self.seen_by("bundle"), ["held=nightly owner=nightly"])
        self.assertTrue(self.heavy("--status").stdout.startswith("held by nightly"), "the outer job's lock stays")


SUBPROJECTS = '''subproject_entries() { printf 'sub\\tfix.patch\\n'; }
subproject_excludes() { echo ':(exclude)sub'; }
subproject_checkouts() { echo sub; }
subproject_verify() { return 0; }
'''
AUTONINJA = '''[[ -z ${STUB_BUILD_FAILS:-} ]] || exit 1
mkdir -p "$2/Chromium Framework.framework/Versions/1.2.3.4/Helpers"
'''


class EngineBuildTests(Wiring):
    """build-engine-release.sh: the build itself holds the lock; the checks and gn before it do not."""

    def setUp(self):
        super().setUp()
        shutil.copy(SCRIPTS / "build-engine-release.sh", self.scripts / "build-engine-release.sh")
        (self.scripts / "release").mkdir()
        (self.scripts / "release" / "BRANDING").write_text("MAC_BUNDLE_ID=test.bundle\n")
        engine = self.repo / "engine"
        (engine / "scripts").mkdir(parents=True)
        (engine / "scripts" / "subprojects.sh").write_text(SUBPROJECTS)
        (engine / "scripts" / "google-api-keys.py").write_text("")
        (engine / "CHROMIUM_PIN").write_text("1.2.3.4\n")
        src = engine / "chromium" / "src"
        for path, text in (("chrome/VERSION", "MAJOR=1\nMINOR=2\nBUILD=3\nPATCH=4\n"),
                           ("chrome/app/theme/chromium/BRANDING", "MAC_BUNDLE_ID=test.bundle\n"),
                           ("chrome/browser/rearc_bridge/rearc_engine_abi.h", "\n"),
                           ("chrome/browser/rearc_bridge/rearc_engine_entry_mac.h", "\n"),
                           ("sub/file", "\n"), (".gitignore", "out/\n")):
            (src / path).parent.mkdir(parents=True, exist_ok=True)
            (src / path).write_text(text)
        self.git("init", "-q", cwd=src)
        self.git("add", "-A", cwd=src)
        self.git("commit", "-q", "-m", "pin", cwd=src)
        self.git("tag", "1.2.3.4", cwd=src)
        base = git_isolation.run(["git", "-C", str(src), "rev-parse", "HEAD"], capture_output=True, text=True).stdout.strip()
        (engine / "chromium" / ".rearc-hooks-complete").write_text(base + "\n")
        for tool in ("xcodebuild", "xcrun", "nm"):
            stub(self.bin / tool, tool)
        stub(self.bin / "gn", "gn")
        stub(self.bin / "autoninja", "autoninja", AUTONINJA)
        self.env.update(REARC_DEPOT_TOOLS=str(self.bin), REARC_TEAM_ID="ABCDE12345")
        self.env.pop("REARC_RELEASE_OUT", None)

    def build(self, *arguments, **env):
        return subprocess.run([str(self.scripts / "build-engine-release.sh"), *arguments], capture_output=True, text=True,
                              env={**self.env, **env}, timeout=60)

    def test_the_build_holds_the_lock_and_gn_does_not(self):
        result = self.build()
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn("Release engine built", result.stdout)
        self.assertEqual(self.seen_by("gn"), ["held=none owner="])
        self.assertEqual(self.seen_by("autoninja"), ["held=engine-build owner=engine-build"])
        self.assertFalse(self.lock.exists())

    def test_gen_only_takes_no_lock(self):
        self.assertEqual(self.heavy("--hold", "perf", "60").returncode, 0)
        self.addCleanup(self.heavy, "--release", "perf")
        result = self.build("--gen-only")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual(self.seen_by("gn"), ["held=none owner=perf"], "it ran beside the holder")
        self.assertEqual(self.seen_by("autoninja"), [])

    def test_a_failed_build_frees_the_lock_and_fails(self):
        result = self.build(STUB_BUILD_FAILS="1")
        self.assertEqual(result.returncode, 1)
        self.assertNotIn("Release engine built", result.stdout)
        self.assertEqual(self.seen_by("autoninja"), ["held=engine-build owner=engine-build"])
        self.assertFalse(self.lock.exists())

    def overlay_record(self):
        src = self.repo / "engine" / "chromium" / "src"
        outs = list(src.glob("out/ReArc-release-*/rearc-engine-overlay"))
        head = git_isolation.run(["git", "-C", str(src), "rev-parse", "HEAD"], capture_output=True, text=True).stdout.strip()
        return outs, head

    def test_the_build_records_the_overlay_it_was_built_from(self):
        # release.sh checks ReArcEngineRevision against it (security's should, MERGE-561c4c611..3b4e4cb09).
        result = self.build()
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        outs, head = self.overlay_record()
        self.assertEqual(len(outs), 1, outs)
        self.assertEqual(outs[0].read_text(), head + "\n")

    def test_a_failed_build_leaves_no_overlay_record(self):
        self.assertEqual(self.build().returncode, 0)
        result = self.build(STUB_BUILD_FAILS="1")
        self.assertEqual(result.returncode, 1)
        outs, _ = self.overlay_record()
        self.assertEqual(outs, [], "the record of the earlier build is gone with the failed one")

    def test_the_job_count_reaches_the_build(self):
        stub(self.bin / "autoninja", "autoninja", 'echo "args $*" >> "$STUB_CALLS"\n' + AUTONINJA.replace("$2", "$4"))
        result = self.build("--jobs=3")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertTrue(any(line.startswith("args -j 3 -C out/ReArc-release-") and line.endswith(" chrome_framework chrome")
                            for line in self.seen()), self.seen())


if __name__ == "__main__":
    unittest.main()
