"""engine_probe.py, the one engine launcher (security ruling 2026-12-05), and the guard that no
script under shell/scripts or engine/tests starts an out dir's Chromium.app, or a copy of it,
without it.

The launcher's own behaviour is checked on a fake app bundle in a temporary home (no engine, no
Keychain, no real LaunchServices or defaults call: those are recorded, not run)."""
import importlib.util
import os
from pathlib import Path
import plistlib
import re
import shutil
import subprocess
import sys
import tempfile
import unittest
from unittest import mock

HERE = Path(__file__).resolve().parent
SCRIPTS = HERE.parents[1]
REPO = SCRIPTS.parents[1]
SWIFT = SCRIPTS.parent / "Sources/ReArc/Engine/ChromiumLaunchArguments.swift"
PROBE = SCRIPTS / "engine_probe.py"

spec = importlib.util.spec_from_file_location("engine_probe", PROBE)
engine_probe = importlib.util.module_from_spec(spec)
spec.loader.exec_module(engine_probe)


def fake_app(folder, name="Chromium.app", signable=False):
    """An out dir's Chromium.app in miniature: Darni's identifiers on the app, framework and helpers.
    signable: the app and one helper with executables only (codesign refuses a framework without
    its binary)."""
    app = Path(folder) / name
    if signable:
        for bundle, ident, executable in ((app, "com.rearc.browser", "Chromium"),
                                          (app / "Contents/Frameworks/Chromium Helper.app", "com.rearc.browser.helper", "Chromium Helper")):
            (bundle / "Contents/MacOS").mkdir(parents=True)
            (bundle / "Contents/Info.plist").write_bytes(plistlib.dumps({"CFBundleIdentifier": ident, "CFBundleExecutable": executable}))
            shutil.copy("/usr/bin/true", bundle / "Contents/MacOS" / executable)
        return app
    plists = {
        "Contents/Info.plist": {"CFBundleIdentifier": "com.rearc.browser", "CFBundleExecutable": "Chromium"},
        "Contents/Frameworks/Chromium Framework.framework/Versions/1/Resources/Info.plist":
            {"CFBundleIdentifier": "com.rearc.browser.framework"},
        "Contents/Frameworks/Chromium Framework.framework/Versions/1/Helpers/Chromium Helper (Renderer).app/Contents/Info.plist":
            {"CFBundleIdentifier": "com.rearc.browser.helper.renderer"},
        "Contents/Frameworks/Chromium Framework.framework/Versions/1/Helpers/Chromium Helper (Alerts).app/Contents/Info.plist":
            {"CFBundleIdentifier": "com.rearc.browser.framework.AlertNotificationService"},
    }
    for path, data in plists.items():
        (app / path).parent.mkdir(parents=True, exist_ok=True)
        (app / path).write_bytes(plistlib.dumps(data))
    (app / "Contents/MacOS").mkdir(parents=True)
    shutil.copy("/usr/bin/true", app / "Contents/MacOS/Chromium")
    return app


class LauncherCase(unittest.TestCase):
    def setUp(self):
        self.home = Path(tempfile.mkdtemp(prefix="engine-probe-test.")).resolve()
        self.addCleanup(shutil.rmtree, self.home, True)
        self.root = self.home / "Library/Caches/rearc-qa"
        patcher = mock.patch.object(engine_probe, "SCRATCH_ROOT", self.root)
        patcher.start()
        self.addCleanup(patcher.stop)
        # No route out, unless a test says otherwise (the guard's own tests below).
        route = mock.patch.object(engine_probe, "has_ipv6_route", return_value=False)
        self.route = route.start()
        self.addCleanup(route.stop)
        self.out = self.home / "out"
        self.out.mkdir()
        self.app = fake_app(self.out)

    def copy(self, name="test"):
        scratch = engine_probe.scratch(name)
        return scratch, engine_probe.qa_copy(self.app, scratch, name, sign=False)


class QACopyTests(LauncherCase):
    def test_every_identifier_is_rewritten_to_the_qa_ones(self):
        _, copy = self.copy()
        ids = sorted(engine_probe.bundle_ids(copy).values())
        self.assertEqual(ids, ["com.rearc.qa.noai", "com.rearc.qa.noai.framework",
                               "com.rearc.qa.noai.framework.AlertNotificationService", "com.rearc.qa.noai.helper.renderer"])
        self.assertEqual(engine_probe.foreign_ids(copy), {})
        self.assertTrue(engine_probe.is_qa_copy(copy))
        # The out dir's app is untouched (a clone, not a move).
        self.assertIn("com.rearc.browser", engine_probe.bundle_ids(self.app).values())
        self.assertFalse(engine_probe.is_qa_copy(self.app))

    def test_the_copy_is_under_the_scratch_root(self):
        scratch, copy = self.copy()
        self.assertTrue(engine_probe.under_scratch_root(copy))
        self.assertEqual(scratch.parent, self.root)
        with self.assertRaises(engine_probe.Refused):
            engine_probe.qa_copy(self.app, self.home / "elsewhere", "test", sign=False)

    def test_a_chromium_identifier_is_rewritten_too(self):
        self.assertEqual(engine_probe.rewritten_id("org.chromium.Chromium.helper", "com.rearc.qa.x"), "com.rearc.qa.x.Chromium.helper")
        self.assertEqual(engine_probe.rewritten_id("com.rearc.browser", "com.rearc.qa.x"), "com.rearc.qa.x")
        self.assertEqual(engine_probe.rewritten_id("com.rearc.browserx", "com.rearc.qa.x"), "com.rearc.browserx")

    def test_a_copy_that_keeps_a_foreign_identifier_is_refused(self):
        stray = self.app / "Contents/Frameworks/Other.framework/Resources/Info.plist"
        stray.parent.mkdir(parents=True)
        stray.write_bytes(plistlib.dumps({"CFBundleIdentifier": "com.example.other"}))
        with self.assertRaises(engine_probe.Refused):
            self.copy()

    def test_the_name_is_checked(self):
        for name in ("", "Upper", "a b", "../x", "com.rearc.browser"):
            with self.assertRaises(engine_probe.Refused, msg=name):
                engine_probe.check_name(name)

    def test_every_copy_has_the_one_fixed_identifier_whatever_its_name(self):
        # A new identifier makes macOS ask for notification permission on the owner's screen.
        self.assertEqual(engine_probe.QA_ID, "com.rearc.qa.noai")
        for name in ("closed-tab", "reader-check", "c-abi"):
            _, copy = self.copy(name)
            self.assertEqual(plistlib.loads((copy / "Contents/Info.plist").read_bytes())["CFBundleIdentifier"], "com.rearc.qa.noai")
            self.assertTrue(all(i == "com.rearc.qa.noai" or i.startswith("com.rearc.qa.noai.")
                                for i in engine_probe.bundle_ids(copy).values()))

    def test_a_copy_with_another_qa_identifier_is_not_a_qa_copy(self):
        scratch, copy = self.copy()
        plist = copy / "Contents/Info.plist"
        plist.write_bytes(plistlib.dumps({"CFBundleIdentifier": "com.rearc.qa.other", "CFBundleExecutable": "Chromium"}))
        self.assertFalse(engine_probe.is_qa_copy(copy))
        with self.assertRaises(engine_probe.Refused):
            engine_probe.command(copy, scratch / "profile")

    def test_a_component_builds_libraries_are_linked_beside_the_copy(self):
        (self.out / "libchrome_dll.dylib").write_bytes(b"")
        scratch, _ = self.copy()
        self.assertTrue((scratch / "libchrome_dll.dylib").is_symlink())

    def test_the_copy_is_signed_ad_hoc_under_its_own_identifiers(self):
        app = fake_app(self.home / "signable", signable=True)
        copy = engine_probe.qa_copy(app, engine_probe.scratch("signed"), "signed")
        for bundle, ident in ((copy, "com.rearc.qa.noai"), (copy / "Contents/Frameworks/Chromium Helper.app", "com.rearc.qa.noai.helper")):
            shown = subprocess.run(["codesign", "-dv", str(bundle)], capture_output=True, text=True).stderr
            self.assertIn(f"Identifier={ident}", shown)
            self.assertIn("Signature=adhoc", shown)


class CommandTests(LauncherCase):
    def test_a_launch_has_the_keychain_switches_the_profile_and_the_shipped_lists(self):
        scratch, copy = self.copy()
        line = engine_probe.command(copy, scratch / "profile", ["--headless=new", "about:blank"], source=SWIFT.read_text())
        enabled, disabled = engine_probe.launch_features.shipped_feature_lists(SWIFT.read_text())
        self.assertEqual(line[0], str(copy / "Contents/MacOS/Chromium"))
        self.assertIn(f"--user-data-dir={(scratch / 'profile').resolve()}", line)
        self.assertIn("--use-mock-keychain", line)
        self.assertIn("--password-store=basic", line)
        self.assertIn("--enable-features=" + ",".join(enabled), line)
        self.assertIn("--disable-features=" + ",".join(disabled + ["SystemNotifications", "NativeNotifications"]), line)
        self.assertEqual(line[-2:], ["--headless=new", "about:blank"])
        self.assertEqual(sum(s.startswith("--disable-features") for s in line), 1)

    def test_the_out_dirs_own_app_is_refused(self):
        scratch, _ = self.copy()
        with self.assertRaises(engine_probe.Refused):
            engine_probe.command(self.app, scratch / "profile")
        with self.assertRaises(engine_probe.Refused):
            engine_probe.executable(self.app)

    def test_a_profile_outside_the_scratch_root_is_refused(self):
        _, copy = self.copy()
        with self.assertRaises(engine_probe.Refused):
            engine_probe.command(copy, self.home / "profile")

    def test_the_launchers_switches_cannot_be_passed_again(self):
        scratch, copy = self.copy()
        for switch in ("--user-data-dir=/x", "--use-mock-keychain", "--password-store=keychain",
                       "--enable-features=A", "--disable-features=B"):
            with self.assertRaises(engine_probe.Refused, msg=switch):
                engine_probe.command(copy, scratch / "profile", [switch])

    def test_a_control_takes_names_out_of_the_off_list_only(self):
        scratch, copy = self.copy()
        _, disabled = engine_probe.launch_features.shipped_feature_lists(SWIFT.read_text())
        line = engine_probe.command(copy, scratch / "profile", drop_disabled=["TransientKeepAlivePolicy"])
        off = next(s for s in line if s.startswith("--disable-features=")).split("=", 1)[1].split(",")
        self.assertEqual(off, [name for name in disabled if name != "TransientKeepAlivePolicy"] + ["SystemNotifications", "NativeNotifications"])
        with self.assertRaises(engine_probe.Refused):
            engine_probe.command(copy, scratch / "profile", drop_disabled=["NotInTheList"])

    def test_every_launch_carries_the_shells_switches_and_only_a_control_leaves_one_out(self):
        scratch, copy = self.copy()
        off = "--disable-stack-profiler"
        self.assertIn(off, engine_probe.command(copy, scratch / "profile"))
        self.assertIn(off, engine_probe.command(copy, scratch / "profile", engine_lists_reason="harness"))
        self.assertNotIn(off, engine_probe.command(copy, scratch / "profile", drop_switches=[off]))
        with self.assertRaises(engine_probe.Refused):
            engine_probe.command(copy, scratch / "profile", drop_switches=["--not-the-shells"])

    def test_the_harness_brings_its_own_lists_but_keeps_the_keychain_and_profile(self):
        scratch, copy = self.copy()
        line = engine_probe.command(copy, scratch / "profile", ["--disable-features=X", "--enable-features=E", "--disable-features=Y"],
                                    engine_lists_reason="harness")
        self.assertEqual([s for s in line if "features" in s],
                         ["--enable-features=E", "--disable-features=X,Y,SystemNotifications,NativeNotifications"])
        self.assertTrue(line[-1].startswith("--disable-features="), "one off list, last")
        self.assertIn("--use-mock-keychain", line)
        self.assertIn("--password-store=basic", line)
        for switch in ("--user-data-dir=/x", "--use-mock-keychain", "--password-store=keychain"):
            with self.assertRaises(engine_probe.Refused, msg=switch):
                engine_probe.command(copy, scratch / "profile", [switch], engine_lists_reason="harness")


class HarnessListTests(LauncherCase):
    """The C ABI harness's own lists never turn on what a shipped Darni turns off (security follow-up)."""

    def test_the_harness_may_not_enable_a_shipped_off_feature(self):
        scratch, copy = self.copy()
        for value in ("Glic", "ApiGlicPrivate:x/1", "A,TransientKeepAlivePolicy<Study", "*AimEnabled", "SystemNotifications"):
            with self.assertRaises(engine_probe.Refused, msg=value):
                engine_probe.command(copy, scratch / "profile", [f"--enable-features={value}"],
                                     source=SWIFT.read_text(), engine_lists_reason="harness")

    def test_a_pinned_lock_check_may_and_still_gets_the_launchers_parts(self):
        scratch, copy = self.copy()
        line = engine_probe.command(copy, scratch / "profile", ["--enable-features=RemoveOldDownloadsFromHistory"],
                                    source=SWIFT.read_text(), engine_lists_reason="harness")
        self.assertEqual(line[0], str(copy / "Contents/MacOS/Chromium"))
        self.assertTrue(engine_probe.is_qa_copy(copy))
        self.assertIn("--use-mock-keychain", line)
        self.assertIn("--password-store=basic", line)
        self.assertIn(f"--user-data-dir={(scratch / 'profile').resolve()}", line)
        self.assertEqual(line[-1], "--disable-features=SystemNotifications,NativeNotifications")

    def test_every_pinned_exception_is_shipped_off_and_used(self):
        _, disabled = engine_probe.launch_features.shipped_feature_lists(SWIFT.read_text())
        enabled_in_tests = set()
        for path in sorted((REPO / "engine/tests").glob("*.py")):
            for value in re.findall(r"--enable-features=([^\"' \]]+)", path.read_text(errors="replace")):
                enabled_in_tests.update(engine_probe.feature_names(value))
        for name, reason in engine_probe.HARNESS_MAY_ENABLE.items():
            self.assertIn(name, disabled, f"{name} is no longer shipped off: take it out of HARNESS_MAY_ENABLE")
            self.assertIn(name, enabled_in_tests, f"no harness turns {name} on: take it out")
            self.assertTrue(reason)

    def test_no_harness_script_turns_on_a_shipped_off_feature(self):
        # Static, for every --enable-features in engine/tests (run_c_abi.py's kinds, the gates'
        # --switch values for run_abi_stress.py): the launcher refuses them at launch too.
        _, disabled = engine_probe.launch_features.shipped_feature_lists(SWIFT.read_text())
        found = {}
        for path in sorted((REPO / "engine/tests").glob("*.py")):
            if path.name.startswith("check_"):
                continue  # the switch checkers' fixtures are text, never launched
            for value in re.findall(r"--enable-features=([^\"' \]]+)", path.read_text(errors="replace")):
                bad = [n for n in engine_probe.feature_names(value) if n in disabled and n not in engine_probe.HARNESS_MAY_ENABLE]
                if bad:
                    found.setdefault(path.name, []).extend(bad)
        self.assertEqual(found, {})


class DefaultRouteGuardTests(LauncherCase):
    """Security option (a): the route guard is on in every launch; an opt-out says why."""

    def test_a_route_refuses_every_launch(self):
        scratch, copy = self.copy()
        self.route.return_value = True
        with self.assertRaises(engine_probe.Refused):
            engine_probe.command(copy, scratch / "profile", ["about:blank"])
        with self.assertRaises(engine_probe.Refused):
            engine_probe.command(copy, scratch / "profile", ["about:blank"], engine_lists_reason="harness")

    def test_an_opt_out_launches_and_says_why(self):
        scratch, copy = self.copy()
        self.route.return_value = True
        with mock.patch("sys.stderr") as err:
            line = engine_probe.command(copy, scratch / "profile", ["about:blank"], allows_network_reason="live pages")
        self.assertIn("--use-mock-keychain", line)
        self.assertIn("may reach the network: live pages", "".join(c.args[0] for c in err.write.call_args_list))

    def test_no_route_launches_without_an_opt_out(self):
        scratch, copy = self.copy()
        self.assertIn("--use-mock-keychain", engine_probe.command(copy, scratch / "profile", ["about:blank"]))
        self.route.assert_called()


class EnvironmentTests(LauncherCase):
    def test_no_keys_crashes_and_home_in_the_scratch_folder(self):
        scratch = engine_probe.scratch("env")
        env = engine_probe.environment(scratch, base={"GOOGLE_API_KEY": "k", "SSLKEYLOGFILE": "/x", "HOME": "/Users/x", "PATH": "/bin"})
        self.assertNotIn("GOOGLE_API_KEY", env)
        self.assertNotIn("SSLKEYLOGFILE", env)
        self.assertEqual(env["CFFIXED_USER_HOME"], str(scratch / "home"))
        self.assertEqual(env["HOME"], str(scratch / "home"))
        self.assertEqual(env["BREAKPAD_DUMP_LOCATION"], str(scratch / "crashes"))
        self.assertEqual(env["PATH"], "/bin")
        kept = engine_probe.environment(scratch, base={"HOME": "/Users/x"}, scratch_home=False)
        self.assertEqual(kept["HOME"], "/Users/x")
        self.assertNotIn("CFFIXED_USER_HOME", kept)
        with self.assertRaises(engine_probe.Refused):
            engine_probe.environment(self.home)


class CleanupTests(LauncherCase):
    def test_cleanup_unregisters_the_copy_and_forgets_only_its_own_defaults(self):
        scratch, copy = self.copy("gone")
        with mock.patch.object(engine_probe.Path, "home", return_value=self.home), \
                mock.patch.object(engine_probe.subprocess, "run") as run:
            engine_probe.cleanup(scratch)
        commands = [call.args[0] for call in run.call_args_list]
        self.assertIn([engine_probe.LSREGISTER, "-u", str(copy)], commands)
        self.assertIn(["defaults", "delete", "com.rearc.qa.noai"], commands)
        self.assertFalse(any("com.rearc.browser" in " ".join(c) for c in commands))
        self.assertFalse(scratch.exists())

    def test_forgetting_removes_the_emptied_file_of_that_domain_only(self):
        preferences = self.home / "Library/Preferences"
        preferences.mkdir(parents=True)
        for name in ("com.rearc.qa.noai.plist", "com.rearc.browser.plist", "com.rearc.qa.other.plist"):
            (preferences / name).write_bytes(plistlib.dumps({}))
        with mock.patch.object(engine_probe.Path, "home", return_value=self.home), \
                mock.patch.object(engine_probe.subprocess, "run") as run:
            engine_probe.forget_defaults("com.rearc.qa.noai")
        self.assertEqual(run.call_args.args[0], ["defaults", "delete", "com.rearc.qa.noai"])
        self.assertEqual(sorted(p.name for p in preferences.iterdir()), ["com.rearc.browser.plist", "com.rearc.qa.other.plist"])

    def test_cleanup_and_forgetting_refuse_what_is_not_theirs(self):
        with self.assertRaises(engine_probe.Refused):
            engine_probe.cleanup(self.out)
        for identifier in ("com.rearc.browser", "com.rearc.browser.verify", "com.rearc.browser.preview", "com.rearc.qa.other",
                           "com.rearc.qa.noai/../../y"):
            with self.assertRaises(engine_probe.Refused):
                engine_probe.forget_defaults(identifier)


class RouteGuardTests(unittest.TestCase):
    """The one route guard: no launch while this Mac has a route to the IPv6 probe's address."""

    @staticmethod
    def answer(text):
        return lambda *args, **kwargs: subprocess.CompletedProcess(args, 0, stdout=text, stderr="")

    def test_no_route_lets_the_launch_go(self):
        no_route = self.answer("route: writing to routing socket: not in table\n")
        self.assertFalse(engine_probe.has_ipv6_route(run=no_route))
        with mock.patch("sys.stdout") as out:
            engine_probe.route_guard("probe", "first", run=no_route)
        self.assertIn('route guard (first): no route to 2001:4860:4860::8888 ("not in table")', "".join(c.args[0] for c in out.write.call_args_list))

    def test_a_route_stops_the_script_before_the_launch(self):
        route = self.answer("   route to: 2001:4860:4860::8888\ngateway: fe80::1\n")
        self.assertTrue(engine_probe.has_ipv6_route(run=route))
        with mock.patch("sys.stderr"), self.assertRaises(SystemExit) as stop:
            engine_probe.route_guard("probe", run=route)
        self.assertEqual(stop.exception.code, 3)

    def test_the_probes_use_the_launchers_guard(self):
        for name in ("check-closed-tab-process.py", "check-no-apps-folder.py", "check-component-update-egress.py",
                     "check-stack-profiler.py"):
            text = (Path(PROBE).parent / name).read_text()
            self.assertIn("engine_probe.route_guard(NAME", text, name)
            self.assertNotIn('"route", "-n", "get"', text, f"{name} asks route itself")
        # The Autofill check's launch is check-search-preconnect-egress.py's too (security EG-04):
        # the guard is asked in the name of the check that launches, the Autofill check's by default.
        autofill = (Path(PROBE).parent / "check-autofill-server-egress.py").read_text()
        self.assertIn("    engine_probe.route_guard(check, name)\n", autofill)
        self.assertIn('drop_disabled=(), check=NAME, page="/form", read=None):', autofill)
        self.assertLess(autofill.index("engine_probe.route_guard(check, name)"), autofill.index("subprocess.Popen("), "before the launch")
        preconnect = (Path(PROBE).parent / "check-search-preconnect-egress.py").read_text()
        self.assertIn("check=NAME, page=PAGE_PATH, read=analyse)", preconnect)
        self.assertNotIn("Popen", preconnect, "its launch is the Autofill check's run, guard and all")
        for name, text in (("check-autofill-server-egress.py", autofill), ("check-search-preconnect-egress.py", preconnect)):
            self.assertNotIn('"route", "-n", "get"', text, f"{name} asks route itself")
        aim = (Path(PROBE).parent / "check-aim-eligibility-egress.sh").read_text()
        self.assertIn('"$ENGINE_PROBE" route-guard --name check-aim-eligibility-egress', aim)
        self.assertNotIn("route -n get", aim)


class CommandLineTests(unittest.TestCase):
    """The bash and node path: scratch, copy, exec --print, cleanup, in a temporary home."""

    def run_probe(self, home, *words):
        env = dict(os.environ, HOME=str(home))
        return subprocess.run([sys.executable, "-I", str(PROBE), *words], capture_output=True, text=True, env=env)

    def test_the_command_line_path(self):
        if engine_probe.has_ipv6_route():
            self.skipTest("this Mac has a route to the IPv6 probe's address: exec refuses (as it should)")
        home = Path(tempfile.mkdtemp(prefix="engine-probe-cli.")).resolve()
        self.addCleanup(shutil.rmtree, home, True)
        app = fake_app(home / "out", signable=True)
        scratch = self.run_probe(home, "scratch", "--name", "cli")
        self.assertEqual(scratch.returncode, 0, scratch.stderr)
        folder = Path(scratch.stdout.strip())
        self.assertEqual(folder.parent, home / "Library/Caches/rearc-qa")
        copied = self.run_probe(home, "copy", "--app", str(app), "--name", "cli", "--into", str(folder))
        self.assertEqual(copied.returncode, 0, copied.stderr)
        copy = Path(copied.stdout.strip())
        printed = self.run_probe(home, "exec", "--print", "--app", str(copy), "--profile", str(folder / "profile"),
                                 "--", "--headless=new", "about:blank")
        self.assertEqual(printed.returncode, 0, printed.stderr)
        line = printed.stdout.splitlines()
        self.assertEqual(line[0], str(copy / "Contents/MacOS/Chromium"))
        self.assertIn("--use-mock-keychain", line)
        self.assertIn("--password-store=basic", line)
        self.assertTrue(any(s.startswith("--disable-features=") and "ApiGlicPrivate" in s and "SystemNotifications" in s for s in line))
        refused = self.run_probe(home, "exec", "--print", "--app", str(app), "--profile", str(folder / "profile"))
        self.assertEqual(refused.returncode, 2)
        self.assertIn("refused", refused.stderr)
        owned = self.run_probe(home, "exec", "--print", "--app", str(copy), "--profile", str(folder / "profile"),
                               "--", "--user-data-dir=/tmp/x")
        self.assertEqual(owned.returncode, 2)
        outside = self.run_probe(home, "copy", "--app", str(app), "--name", "cli", "--into", str(home / "elsewhere"))
        self.assertEqual(outside.returncode, 2)
        allowed = self.run_probe(home, "exec", "--print", "--app", str(copy), "--profile", str(folder / "profile"),
                                 "--allows-network", "a reason", "--", "about:blank")
        self.assertEqual(allowed.returncode, 0, allowed.stderr)
        self.assertIn("may reach the network: a reason", allowed.stderr)
        guard = self.run_probe(home, "route-guard", "--name", "cli", "--label", "one")
        self.assertEqual(guard.returncode, 0, guard.stderr)
        self.assertIn('route guard (one): no route to 2001:4860:4860::8888 ("not in table")', guard.stdout)


# ---- the guard ---------------------------------------------------------------------------------

SCANNED = [SCRIPTS, REPO / "engine/tests"]
SUFFIXES = {".py", ".sh", ".mjs", ".js", ".zsh", ".bash"}
# The engine's executable named, a copy of the app made, the app opened through LaunchServices,
# or the old drivers' raw binary argument: each is a launch, or the start of one.
LAUNCH_SIGNS = {
    "executable": re.compile(r"MacOS/Chromium(?![\w ()]*(?:Framework|Helper))|['\"]MacOS['\"]\s*/\s*['\"]Chromium['\"]"),
    "copy": re.compile(r"\b(?:cp|ditto|rsync)\b[^\n]*Chromium\.app|copytree\([^\n]*Chromium\.app"),
    "open": re.compile(r"\bopen\b[^\n]*Chromium\.app"),
    "raw binary argument": re.compile(r"--chromium\b"),
}
SPAWNS = re.compile(r"subprocess\.|\bPopen\b|\bspawn(?:Sync)?\(|\bexecFile|\bos\.exec|\bos\.spawn")
# Names Chromium.app or its executable and never starts it. The count of signs is pinned so a new
# one is looked at.
NOT_A_LAUNCH = {
    "shell/scripts/bundle-chromium.sh": ({"executable": 1, "copy": 1},
                                        "packages the out dir's app into Darni.app and removes its stock launcher; runs nothing"),
    "shell/scripts/release.sh": ({}, "reads the out dir app's version and passes it to check-no-ai-components.py and bundle-chromium.sh"),
    "engine/tests/check_mac_branding.py": ({}, "reads the out dir app's Info.plist and strings; runs nothing"),
}
# Every script that starts the engine, on the launcher.
ON_THE_LAUNCHER = {
    "shell/scripts/release/check-no-ai-components.py",
    "shell/scripts/check-closed-tab-process.py",
    "shell/scripts/check-no-apps-folder.py",
    "shell/scripts/check-stack-profiler.py",
    "shell/scripts/check-aim-eligibility-egress.sh",
    "shell/scripts/check-autofill-server-egress.py",
    "shell/scripts/check-component-update-egress.py",
    "shell/scripts/check-reader-engine.sh",
    "shell/scripts/check-reader-engine.mjs",
    "shell/scripts/probe-reader-live.sh",
    "shell/scripts/probe-reader-live.mjs",
    "engine/tests/headless_tab_capture.mjs",
    "engine/tests/run_c_abi.py",
    "engine/tests/run_abi_stress.py",
    "engine/tests/run_bulk_extensions.py",
    "engine/tests/run_devtools_docking.py",
    "engine/tests/run_smoke_gate.py",
}
# The launches that bring their own feature lists or keep the real home (the C ABI harness, which
# tests the bridge as built and plants its own fake homes per kind): for security's review.
OPT_OUTS = {"engine_lists_reason=": {"engine/tests/run_c_abi.py"}, "scratch_home=False": {"engine/tests/run_c_abi.py"}}
# Launches that may reach the network (the route guard's opt-out), each with its reason as the
# script gives it. A new opt-out fails until it is listed here (security, option (a)).
ALLOWS_NETWORK = {
    "shell/scripts/probe-reader-live.mjs":
        "live pages by design: the reader on public sites, run only with the owner's knowledge",
}
# Switches only the launcher writes.
LAUNCHER_ONLY = ("--user-data-dir", "--use-mock-keychain", "--password-store")


def scanned_files():
    for root in SCANNED:
        for path in sorted(root.rglob("*")):
            relative = path.relative_to(REPO)
            # Unit tests of the scripts build fake bundles in temporary folders; they have no engine.
            if relative.parts[:2] == ("shell", "scripts") and "tests" in relative.parts:
                continue
            if path.is_file() and path.suffix in SUFFIXES and path != PROBE:
                yield str(relative), path.read_text(errors="replace")


class GuardTests(unittest.TestCase):
    def test_no_script_starts_the_engine_except_through_the_launcher(self):
        found = {}
        for name, text in scanned_files():
            signs = {kind: len(pattern.findall(text)) for kind, pattern in LAUNCH_SIGNS.items() if pattern.findall(text)}
            if signs and NOT_A_LAUNCH.get(name, (None,))[0] != signs:
                found[name] = signs
        self.assertEqual(found, {}, "start Chromium.app through shell/scripts/engine_probe.py (its command or exec); "
                                    "a script that only names it goes in NOT_A_LAUNCH with its reason")

    def test_a_script_that_names_the_app_and_starts_processes_is_on_the_launcher(self):
        off = []
        for name, text in scanned_files():
            if "Chromium.app" in text and SPAWNS.search(text) and name not in NOT_A_LAUNCH and "engine_probe" not in text:
                off.append(name)
        self.assertEqual(off, [], "these name Chromium.app and start processes without engine_probe.py")

    def test_the_scripts_that_start_the_engine_use_it(self):
        texts = dict(scanned_files())
        for name in sorted(ON_THE_LAUNCHER):
            text = texts[name]
            self.assertIn("engine_probe", text, name)
            # A driver script makes the copy and hands it to its node half, which execs it.
            launches = ("engine_probe.command(", "host_command(", '"exec"', "'exec'", " exec ", "qa_engine(", " copy --app ")
            self.assertTrue(any(word in text for word in launches), f"{name} does not start the engine through the launcher")

    def test_no_script_writes_the_launchers_switches(self):
        written = {}
        for name, text in scanned_files():
            if name not in ON_THE_LAUNCHER:
                continue
            hits = [switch for switch in LAUNCHER_ONLY if switch in text]
            if hits:
                written[name] = hits
        self.assertEqual(written, {}, "the launcher passes these; a script's own would be refused or come later and win")

    def test_no_script_names_a_bundle_identifier_of_its_own(self):
        # The launcher's QA_ID is the only one; a script with its own would make macOS ask again.
        # The defaults guard (QD-06) names the QA prefix as a class of domains it may delete, not
        # as an identifier for a copy.
        guard = {"shell/scripts/release/defaults_guard.py", "shell/scripts/release/defaults_guard.sh"}
        own = {name for name, text in scanned_files() if re.search(r"com\.rearc\.qa\.", text) and name not in guard}
        self.assertEqual(own, set(), "QA copies get engine_probe.QA_ID only")

    def test_every_network_opt_out_is_listed_with_its_reason(self):
        users = {name: text for name, text in scanned_files() if "allows_network_reason=" in text or "--allows-network" in text}
        self.assertEqual(set(users), set(ALLOWS_NETWORK), "list a new network opt-out in ALLOWS_NETWORK with its reason")
        for name, reason in ALLOWS_NETWORK.items():
            self.assertIn(reason, users[name], f"{name}: its reason changed; update ALLOWS_NETWORK")

    def test_the_opt_outs_are_the_harness_only(self):
        for marker, expected in OPT_OUTS.items():
            users = {name for name, text in scanned_files() if marker in text}
            self.assertEqual(users, expected, marker)

    def test_the_not_a_launch_entries_exist_and_say_why(self):
        texts = dict(scanned_files())
        for name, (_, reason) in NOT_A_LAUNCH.items():
            self.assertIn(name, texts)
            self.assertTrue(reason)
            self.assertNotIn("engine_probe", texts[name], f"{name} uses the launcher: take it off NOT_A_LAUNCH")

    def test_the_guard_sees_a_bare_launch(self):
        samples = ['"$OUT_DIR/Chromium.app/Contents/MacOS/Chromium" --headless=new about:blank',
                   "app / 'Contents' / 'MacOS' / 'Chromium'",
                   'subprocess.run(["cp", "-cR", str(OUT / "Chromium.app"), str(app)])',
                   'open -a "$OUT/Chromium.app"',
                   'node x.mjs --chromium "$CHROMIUM"']
        for sample in samples:
            self.assertTrue(any(p.search(sample) for p in LAUNCH_SIGNS.values()), sample)
        for harmless in ["Chromium.app/Contents/Frameworks/Chromium Framework.framework/Versions",
                         "Helpers/Chromium Helper.app/Contents/MacOS/Chromium Helper"]:
            self.assertFalse(any(p.search(harmless) for p in LAUNCH_SIGNS.values()), harmless)


class LauncherSourceTests(unittest.TestCase):
    def test_the_rulings_parts_are_in_the_launcher(self):
        self.assertEqual(engine_probe.SCRATCH_ROOT, Path.home() / "Library/Caches/rearc-qa")
        self.assertEqual(engine_probe.KEYCHAIN_SWITCHES, ("--use-mock-keychain", "--password-store=basic"))
        self.assertFalse(engine_probe.QA_PREFIX.startswith("com.rearc.browser"))
        self.assertTrue(engine_probe.QA_ID.startswith("com.rearc.qa."))
        self.assertEqual(engine_probe.NO_NOTIFICATION_FEATURES, ("SystemNotifications", "NativeNotifications"))
        self.assertIn("shipped_feature_lists", PROBE.read_text())


if __name__ == "__main__":
    unittest.main()
