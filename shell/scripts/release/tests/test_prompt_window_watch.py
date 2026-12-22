"""prompt-window-watch.py (security PT-01) on made-up window lists: a prompt window that is new
since the first look fails and is named; one that was already there is known; a new window that
names Darni or ReArc fails; any other new window passes. The real window list is never read
here: every run names a list file (window_fakes.py)."""
import importlib.util
import json
import os
from pathlib import Path
import stat
import subprocess
import sys
import tempfile
import unittest
from unittest import mock

import window_fakes as fakes

spec = importlib.util.spec_from_file_location("prompt_window_watch", fakes.WATCH)
watch = importlib.util.module_from_spec(spec)
spec.loader.exec_module(watch)

COPY = "/private/tmp/qa/Darni.app"
COPY_PROGRAM = f"{COPY}/Contents/MacOS/ReArc"
PERSONS_PROGRAM = "/Applications/ReArc.app/Contents/MacOS/ReArc"


class Lists(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(prefix="darni-prompt-watch-")
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name).resolve()
        self.list = self.root / "windows.json"
        self.before = self.root / "before.json"
        (self.root / "tmp").mkdir()
        self.env = {**os.environ, fakes.ENVIRONMENT_LIST: str(self.list), "TMPDIR": str(self.root / "tmp")}
        self.env.pop(fakes.ENVIRONMENT_LOOK, None)

    def windows(self, windows, titles_readable=True):
        fakes.write_list(self.list, windows, titles_readable)

    def run_watch(self, *arguments, env=None):
        return subprocess.run([sys.executable, "-I", str(fakes.WATCH), *arguments], capture_output=True, text=True,
                              env=env or self.env, timeout=60)

    def snapshot(self, *more):
        result = self.run_watch("snapshot", "--out", str(self.before), *more)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        return result

    def compare(self, *more):
        return self.run_watch("compare", "--before", str(self.before), *more)

    def passes(self, result):
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn("prompt windows: PASS: no new prompt window", result.stdout)
        self.assertNotIn("FAIL", result.stdout + result.stderr)

    def fails(self, result, *named):
        self.assertEqual(result.returncode, fakes.STATUS_PROMPT, result.stdout + result.stderr)
        for text in named:
            self.assertIn(text, result.stdout)
        self.assertIn("Answer none of them", result.stderr)
        self.assertNotIn("PASS", result.stdout)


class NotificationCentreAlerts(Lists):
    """Security N2: a new alert row inside Notification Centre's existing window is a prompt."""

    def notification_centre(self):
        return fakes.window(90, "Notification Center", "", pid=700, layer=23, bounds=(1368, 0, 360, 1117),
                            exe="/System/Library/CoreServices/NotificationCenter.app/Contents/MacOS/NotificationCenter")

    def test_a_new_alert_in_notification_centre_fails(self):
        # The negative control: the window list is the same at both looks; only the row is new.
        windows = fakes.desktop() + [self.notification_centre()]
        fakes.write_list(self.list, windows)
        self.snapshot()
        fakes.add_alert(self.list, fakes.notification_alert("NCAlert-darni"))
        self.fails(self.compare(), "prompt windows: FAIL new alert in Notification Centre's window (identifier NCAlert-darni)")

    def test_it_fails_at_the_first_sight_with_twice_too(self):
        windows = fakes.desktop() + [self.notification_centre()]
        fakes.write_list(self.list, windows)
        self.snapshot()
        fakes.add_alert(self.list, fakes.notification_alert())
        result = self.compare("--keep", "--twice", str(self.root / "once.json"))
        self.fails(result, "FAIL new alert in Notification Centre's window")
        self.assertNotIn("ONCE", result.stdout)

    def test_an_alert_that_was_there_is_known_and_one_gone_is_no_failure(self):
        windows = fakes.desktop() + [self.notification_centre()]
        fakes.write_list(self.list, windows, alerts=[fakes.notification_alert("a"), fakes.notification_alert("b")])
        first = self.snapshot()
        self.assertIn("2 Notification Centre alert(s)", first.stdout)
        fakes.write_list(self.list, windows, alerts=[fakes.notification_alert("a")])
        result = self.compare("--keep")
        self.passes(result)
        self.assertIn("1 Notification Centre alert(s), none new", result.stdout)
        # Two rows with one identifier are two: a second "a" is new.
        fakes.write_list(self.list, windows, alerts=[fakes.notification_alert("a"), fakes.notification_alert("a")])
        self.fails(self.compare("--keep"), "new alert in Notification Centre's window (identifier a)")
        # A row with no identifier is counted too.
        fakes.write_list(self.list, windows, alerts=[fakes.notification_alert("a"), fakes.notification_alert("b"),
                                                     fakes.notification_alert("")])
        self.fails(self.compare(), "new alert in Notification Centre's window (identifier none)")

    def test_alerts_that_cannot_be_read_stop_the_look(self):
        fakes.write_list(self.list, fakes.desktop(), alerts_readable=False)
        result = self.run_watch("snapshot", "--out", str(self.before))
        self.assertEqual(result.returncode, 4, result.stdout + result.stderr)
        self.assertIn("Notification Centre's alerts cannot be read", result.stderr)
        self.assertFalse(self.before.exists())

    def test_the_reader_reads_no_text_and_presses_nothing(self):
        source = fakes.WATCH.read_text()
        body = source[source.index("def read_notification_alerts"):source.index("def programs():")]
        for attribute in ("AXTitle", "AXDescription", "AXValue", "AXAttributedDescription", "AXUIElementPerformAction"):
            self.assertNotIn(attribute, body)
        self.assertIn('("AXSubrole", "AXChildren", "AXIdentifier")', body)
        self.assertIn("AXIsProcessTrusted", body)
        self.assertNotIn("AXIsProcessTrustedWithOptions", body, "no prompt for the permission")


class NewWindows(Lists):
    def test_nothing_new_passes(self):
        self.windows(fakes.desktop())
        self.snapshot()
        self.passes(self.compare())

    def test_a_new_prompt_fails_and_is_named(self):
        self.windows(fakes.desktop())
        self.snapshot()
        self.windows(fakes.desktop() + [fakes.local_network_prompt()])
        self.fails(self.compare(),
                   'prompt windows: FAIL new window: UserNotificationCenter "" layer 8 at 682,100 410x400 id 511995 pid 10245 '
                   "(on screen): owned by UserNotificationCenter")

    def test_every_prompt_owner_fails(self):
        for owner in ["UserNotificationCenter", "CoreServicesUIAgent", "SecurityAgent", "coreautha", "universalAccessAuthWarn",
                      "Little Snitch Agent", "Little Snitch Network Monitor", "securityagent"]:
            self.windows(fakes.desktop())
            self.snapshot()
            self.windows(fakes.desktop() + [fakes.window(900, owner)])
            self.fails(self.compare(), "FAIL new window: " + owner, "owned by ")

    def test_a_prompt_owner_is_known_by_its_program_when_its_name_is_another(self):
        # The owner's name is the one macOS shows, in the person's language; the program's is not.
        self.windows(fakes.desktop())
        self.snapshot()
        program = "/System/Library/Frameworks/Security.framework/Versions/A/MachServices/SecurityAgent.bundle/Contents/MacOS/SecurityAgent"
        self.windows(fakes.desktop() + [fakes.window(901, "Sicherheitsagent", exe=program)])
        self.fails(self.compare(), "FAIL new window: Sicherheitsagent (program SecurityAgent)", "owned by SecurityAgent")

    def test_a_new_prompt_that_is_off_screen_or_on_another_layer_fails(self):
        self.windows(fakes.desktop())
        self.snapshot()
        self.windows(fakes.desktop() + [fakes.local_network_prompt(onscreen=False), fakes.window(902, "coreautha", layer=1490)])
        result = self.compare()
        self.fails(result, "id 511995 pid 10245 (off screen): owned by UserNotificationCenter", "layer 1490")
        self.assertIn("2 prompt window(s) appeared", result.stderr)

    def test_a_new_window_that_names_darni_or_rearc_fails(self):
        for title, word in [("Allow “Darni” to find devices on local networks?", "Darni"),
                            ("ReArc wants to use your confidential information", "ReArc"),
                            ("darni would like to access the microphone", "Darni"),
                            ("REARC SAFE STORAGE", "ReArc")]:
            self.windows(fakes.desktop())
            self.snapshot()
            self.windows(fakes.desktop() + [fakes.window(903, "SomeNewAgent", title)])
            self.fails(self.compare(), f"FAIL new window: SomeNewAgent {json.dumps(title, ensure_ascii=False)}", f"its title names {word}")

    def test_an_unrelated_new_window_passes(self):
        self.windows(fakes.desktop())
        self.snapshot()
        self.windows(fakes.desktop() + [fakes.window(904, "Finder", "Downloads"), fakes.window(905, "Notification Centre", layer=23),
                                        fakes.window(906, "Preview", "Rear arc of the bridge.pdf")])
        self.passes(self.compare())

    def test_a_window_number_another_process_took_is_new(self):
        self.windows(fakes.desktop() + [fakes.window(950, "Finder", "Desktop", pid=400)])
        self.snapshot()
        self.windows(fakes.desktop() + [fakes.window(950, "SecurityAgent", pid=401)])
        self.fails(self.compare(), "FAIL new window: SecurityAgent")


class KnownWindows(Lists):
    def test_a_prompt_from_before_the_run_is_known_and_passes(self):
        self.windows(fakes.desktop() + [fakes.local_network_prompt()])
        first = self.snapshot()
        known = ('prompt windows: known: UserNotificationCenter "" layer 8 at 682,100 410x400 id 511995 pid 10245 (on screen): '
                 "owned by UserNotificationCenter")
        self.assertIn("1 known prompt or Darni-titled window(s)", first.stdout)
        self.assertIn(known, first.stdout)
        result = self.compare()
        self.passes(result)
        self.assertIn(known, result.stdout)
        self.assertIn("1 known since the first look", result.stdout)

    def test_a_new_prompt_beside_a_known_one_fails(self):
        self.windows(fakes.desktop() + [fakes.local_network_prompt()])
        self.snapshot()
        self.windows(fakes.desktop() + [fakes.local_network_prompt(), fakes.local_network_prompt(number=512400)])
        result = self.compare()
        self.fails(result, "FAIL new window: UserNotificationCenter", "id 512400")
        self.assertIn("known: UserNotificationCenter", result.stdout)
        self.assertNotIn("FAIL new window: UserNotificationCenter \"\" layer 8 at 682,100 410x400 id 511995", result.stdout)

    def test_a_known_window_that_names_darni_passes_whatever_its_title_becomes(self):
        self.windows(fakes.desktop() + [fakes.window(30, "T3 Code", "darni-browser / Darni-Orchestrator")])
        self.snapshot()
        self.windows(fakes.desktop() + [fakes.window(30, "T3 Code", "darni-browser / another thread about Darni")])
        result = self.compare()
        self.passes(result)
        self.assertIn('known: T3 Code "darni-browser / another thread about Darni"', result.stdout)

    def test_a_known_prompt_that_is_gone_is_said_and_passes(self):
        self.windows(fakes.desktop() + [fakes.local_network_prompt()])
        self.snapshot()
        self.windows(fakes.desktop())
        result = self.compare()
        self.passes(result)
        self.assertIn("NOTE: a known window is gone (closed or answered since the first look, not by this check): UserNotificationCenter", result.stdout)

    def test_a_known_prompt_owners_window_that_comes_on_screen_fails(self):
        # A prompt owner can keep a window off screen and show its next prompt in it.
        self.windows(fakes.desktop() + [fakes.local_network_prompt(number=511994, onscreen=False)])
        self.snapshot()
        self.windows(fakes.desktop() + [fakes.local_network_prompt(number=511994, onscreen=True)])
        self.fails(self.compare(), "FAIL a known window that was off screen is on screen: UserNotificationCenter")

    def test_a_known_prompt_with_another_size_fails(self):
        self.windows(fakes.desktop() + [fakes.local_network_prompt()])
        self.snapshot()
        self.windows(fakes.desktop() + [fakes.local_network_prompt(bounds=(682, 100, 410, 520))])
        self.fails(self.compare(), "FAIL a known window has another size (was 410x400): UserNotificationCenter")

    def test_a_known_prompt_that_moved_is_said_and_passes(self):
        self.windows(fakes.desktop() + [fakes.local_network_prompt()])
        self.snapshot()
        self.windows(fakes.desktop() + [fakes.local_network_prompt(bounds=(900, 300, 410, 400))])
        result = self.compare()
        self.passes(result)
        self.assertIn("NOTE: a known window moved or left the screen (was at 682,100, on screen)", result.stdout)


class TwoLooksInARow(Lists):
    """`compare --twice FILE`: the look screen-run-guard.sh repeats every few seconds while a copy
    runs (security MERGE-eae75a852..4dbef5db2-pt-01-prompt-window-guard.md, addendum 2 (c)). A new
    window of a prompt owner fails at the second look in a row that finds it. The windows are the
    two the trial run of 2026-12-14 saw for a fraction of a second, each when a newly signed copy
    of the previous release was first started (docs/releases/next/guard-trial-1214.md)."""

    def setUp(self):
        super().setUp()
        self.memory = self.root / "seen-once.json"
        self.windows(fakes.desktop() + [fakes.local_network_prompt()])
        self.snapshot()

    def flash(self, number=516323, **more):
        return fakes.window(number, "CoreServicesUIAgent", "", pid=19848, layer=3, bounds=(-1142, -474, 8, 2), **more)

    def look(self, *new, more=()):
        self.windows(fakes.desktop() + [fakes.local_network_prompt(), *new])
        return self.compare("--keep", "--twice", str(self.memory), *more)

    def seen_once(self, result, *named):
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertNotIn("FAIL", result.stdout + result.stderr)
        self.assertIn(f"prompt windows: PASS for now: {len(named)} new window(s) of a prompt owner seen at this look only", result.stdout)
        self.assertNotIn("PASS: no new prompt window", result.stdout, "a look that saw one does not say it saw none")
        once = [line for line in result.stdout.splitlines() if line.startswith("prompt windows: ONCE new window: ")]
        self.assertEqual(len(once), len(named), result.stdout)
        for text in named:
            self.assertTrue(any(text in line for line in once), f"{text!r} in none of {once}")

    def test_a_prompt_owners_window_that_is_gone_at_the_next_look_never_fails(self):
        self.seen_once(self.look(self.flash()),
                       'CoreServicesUIAgent "" layer 3 at -1142,-474 8x2 id 516323 pid 19848 (on screen): owned by CoreServicesUIAgent: '
                       "seen at this look and not at the one before; it fails if it is still there at the next look")
        after = self.look()
        self.passes(after)
        self.assertNotIn("ONCE", after.stdout)

    def test_the_same_window_at_the_next_look_fails(self):
        self.seen_once(self.look(self.flash()), "CoreServicesUIAgent")
        result = self.look(self.flash())
        self.fails(result, 'prompt windows: FAIL new window: CoreServicesUIAgent "" layer 3 at -1142,-474 8x2 id 516323 pid 19848 '
                           "(on screen): owned by CoreServicesUIAgent, seen at two looks in a row (")
        self.assertNotIn("ONCE", result.stdout)

    def test_every_prompt_owner_waits_one_look_and_no_more(self):
        number = 900
        for owner in ["UserNotificationCenter", "CoreServicesUIAgent", "SecurityAgent", "coreautha", "universalAccessAuthWarn",
                      "Little Snitch Agent", "Little Snitch Network Monitor", "securityagent"]:
            number += 1
            self.seen_once(self.look(fakes.window(number, owner)), owner)
            self.fails(self.look(fakes.window(number, owner)), "FAIL new window: " + owner, "seen at two looks in a row")

    def test_a_prompt_that_stays_fails_whatever_else_comes_and_goes(self):
        prompt = fakes.local_network_prompt(number=512400)
        self.seen_once(self.look(prompt, self.flash()), "UserNotificationCenter", "CoreServicesUIAgent")
        result = self.look(prompt, self.flash(number=516330))
        self.assertEqual(result.returncode, fakes.STATUS_PROMPT, result.stdout + result.stderr)
        self.assertIn("FAIL new window: UserNotificationCenter", result.stdout)
        self.assertIn("id 512400", result.stdout)
        self.assertIn("ONCE new window: CoreServicesUIAgent", result.stdout)
        self.assertIn("id 516330", result.stdout)
        self.assertNotIn("id 516323", result.stdout)
        self.assertIn("1 prompt window(s) appeared", result.stderr)

    def test_two_looks_in_a_row_are_two_looks_next_to_each_other(self):
        # Seen, gone at the next look, seen again: that is once, twice over. Then it stays.
        self.seen_once(self.look(self.flash()), "CoreServicesUIAgent")
        self.passes(self.look())
        self.seen_once(self.look(self.flash()), "CoreServicesUIAgent")
        self.fails(self.look(self.flash()), "seen at two looks in a row")

    def test_a_window_is_the_same_by_its_number_and_its_owners_process(self):
        self.seen_once(self.look(self.flash()), "id 516323 pid 19848")
        # The same number in another process, and another number in the same process: each is new.
        self.seen_once(self.look(self.flash() | {"pid": 20001}, self.flash(number=516324)), "id 516323 pid 20001", "id 516324 pid 19848")

    def test_a_new_window_that_names_darni_fails_at_the_first_look(self):
        result = self.look(fakes.window(903, "SomeNewAgent", "Allow “Darni” to find devices on local networks?"))
        self.fails(result, "FAIL new window: SomeNewAgent", "its title names Darni")
        self.assertNotIn("ONCE", result.stdout)
        self.assertNotIn("two looks", result.stdout)

    def test_another_darnis_window_fails_at_the_first_look_and_the_copys_own_passes(self):
        own = fakes.window(910, "Darni", "Little Darni", exe=COPY_PROGRAM)
        self.passes(self.look(own, more=["--own-app", COPY]))
        result = self.look(own, fakes.window(911, "Darni", "Little Darni", exe=PERSONS_PROGRAM), more=["--own-app", COPY])
        self.fails(result, "id 911", "its title names Darni")
        self.assertNotIn("ONCE", result.stdout)

    def test_a_prompt_owners_window_in_the_copy_waits_a_look_and_is_never_excused(self):
        inside = fakes.window(912, "SecurityAgent", "", exe=f"{COPY}/Contents/Helpers/SecurityAgent")
        self.seen_once(self.look(inside, more=["--own-app", COPY]), "SecurityAgent")
        self.fails(self.look(inside, more=["--own-app", COPY]), "owned by SecurityAgent, seen at two looks in a row")

    def test_a_known_prompt_owners_window_that_comes_on_screen_or_changes_size_fails_at_the_first_look(self):
        self.windows(fakes.desktop() + [fakes.local_network_prompt(number=511994, onscreen=False), fakes.local_network_prompt()])
        self.snapshot()
        self.windows(fakes.desktop() + [fakes.local_network_prompt(number=511994, onscreen=True), fakes.local_network_prompt()])
        result = self.compare("--keep", "--twice", str(self.memory))
        self.fails(result, "FAIL a known window that was off screen is on screen: UserNotificationCenter")
        self.assertNotIn("ONCE", result.stdout)
        self.windows(fakes.desktop() + [fakes.local_network_prompt(number=511994, onscreen=False),
                                        fakes.local_network_prompt(bounds=(682, 100, 410, 520))])
        result = self.compare("--keep", "--twice", str(self.memory))
        self.fails(result, "FAIL a known window has another size (was 410x400): UserNotificationCenter")
        self.assertNotIn("ONCE", result.stdout)

    def test_a_look_without_twice_fails_at_the_first_sight(self):
        # release.sh's look after each step, and every launcher's: as before.
        self.windows(fakes.desktop() + [fakes.local_network_prompt(), self.flash()])
        result = self.compare("--keep")
        self.fails(result, "FAIL new window: CoreServicesUIAgent")
        self.assertNotIn("two looks", result.stdout)
        self.assertFalse(self.memory.exists())
        # And a window the repeated look has seen once is no more known to it than any other.
        self.seen_once(self.look(self.flash(number=516330)), "id 516330")
        self.fails(self.compare("--keep"), "FAIL new window: CoreServicesUIAgent", "id 516330")

    def test_titles_that_cannot_be_read_fail_the_look_as_before(self):
        self.windows(fakes.desktop() + [fakes.local_network_prompt()], titles_readable=False)
        result = self.compare("--keep", "--twice", str(self.memory))
        self.assertEqual(result.returncode, 3, result.stdout + result.stderr)
        self.assertFalse(self.memory.exists())

    def test_a_memory_that_is_none_makes_the_look_as_strict_as_one_without(self):
        elsewhere = self.root / "elsewhere.json"
        for what, make in [("not JSON", lambda: self.memory.write_text("{")),
                           ("a first look", lambda: self.memory.write_text(self.before.read_text())),
                           ("windows that are no numbers", lambda: self.memory.write_text(json.dumps(
                               {"what": watch.MARK_ONCE, "version": 1, "time": 0, "fake": "x", "windows": [["a", "b"]]}))),
                           ("no time", lambda: self.memory.write_text(json.dumps(
                               {"what": watch.MARK_ONCE, "version": 1, "fake": "x", "windows": []}))),
                           ("a link to a memory", lambda: self.memory.symlink_to(elsewhere))]:
            with self.subTest(what):
                if self.memory.is_symlink() or self.memory.exists():
                    self.memory.unlink()
                elsewhere.write_text(json.dumps({"what": watch.MARK_ONCE, "version": 1, "time": 0, "fake": "x", "windows": []}))
                kept = elsewhere.read_text()
                make()
                result = self.look(self.flash())
                self.fails(result, "FAIL new window: CoreServicesUIAgent")
                self.assertIn("is no memory of the look before", result.stdout)
                self.assertIn("this look fails at the first sight", result.stdout)
                self.assertNotIn("ONCE", result.stdout)
                self.assertEqual(elsewhere.read_text(), kept, "nothing is written through a link")
                self.assertFalse(self.memory.is_symlink(), "the look's own memory takes the link's place")

    def test_a_memory_of_a_made_up_list_is_none_for_a_look_at_the_window_server(self):
        self.seen_once(self.look(self.flash()), "CoreServicesUIAgent")
        identities, apart = watch.read_seen_once(str(self.memory), str(self.list))
        self.assertEqual(identities, {(516323, 19848)})
        self.assertGreaterEqual(apart, 0)
        self.assertEqual(watch.read_seen_once(str(self.memory), None), (None, "one look read the window server and the other a file"))
        self.assertEqual(watch.read_seen_once(str(self.root / "none.json"), None), (set(), 0.0))

    def test_the_memory_holds_numbers_only_and_is_the_owners_alone(self):
        os.umask(0o022)
        titled = self.flash() | {"title": "Verifying “Darni”…"}
        self.seen_once(self.look(titled), "CoreServicesUIAgent")
        kept = json.loads(self.memory.read_text())
        self.assertEqual(sorted(kept), ["fake", "time", "version", "what", "windows"])
        self.assertEqual(kept["windows"], [[516323, 19848]])
        self.assertNotIn("Verifying", self.memory.read_text())
        self.assertNotIn("CoreServicesUIAgent", self.memory.read_text())
        self.assertEqual(stat.S_IMODE(self.memory.stat().st_mode), 0o600)
        # A look that saw none says so to the next.
        self.passes(self.look())
        self.assertEqual(json.loads(self.memory.read_text())["windows"], [])

    def test_a_memory_that_cannot_be_written_fails_the_look(self):
        # The next look would know nothing of this one, and a prompt would be seen once at every look.
        self.memory = self.root / "no-such-folder" / "seen-once.json"
        result = self.look(self.flash())
        self.assertEqual(result.returncode, fakes.STATUS_PROMPT, result.stdout + result.stderr)
        self.assertIn("could not be kept for the next look", result.stdout)
        self.assertNotIn("PASS", result.stdout)

    def test_only_the_guards_look_is_given_twice(self):
        # The step-end looks stay strict (security's ruling): release.sh, the checks that run
        # themselves under the watch and the start guard never pass the option.
        scripts = fakes.WATCH.parents[1]
        named = sorted(str(path.relative_to(scripts)) for path in scripts.rglob("*")
                       if path.is_file() and path.suffix in ("", ".sh", ".py", ".zsh", ".bash") and "tests" not in path.parts
                       and "__pycache__" not in path.parts and b"--twice" in path.read_bytes())
        self.assertEqual(named, ["release/prompt-window-watch.py", "release/screen-run-guard.sh"])
        release = (scripts / "release.sh").read_text()
        # (Both of the run's bundles are its own since the verify copy: `own` holds the --own-app words.)
        self.assertIn('prompt_watch compare --before "$PROMPT_WATCH_LOOK" --keep "${own[@]}" 2>&1', release)
        self.assertIn('own=(--own-app "$APP")\n  [[ -z $VERIFY_APP ]] || own+=(--own-app "$VERIFY_APP")\n', release)
        # `compare` alone takes it: `run`, the two looks around a command, has no such option.
        source = fakes.WATCH.read_text()
        self.assertEqual(source.count('add_argument("--twice"'), 1)
        self.assertIn('comparison.add_argument("--twice", metavar="FILE")', source)
        self.assertEqual(source.count("arguments.twice"), 1)


class TheRunsOwnCopy(Lists):
    def titled(self, number, program, owner="Darni"):
        return fakes.window(number, owner, "Darni: Field Notes", exe=program)

    def test_the_copys_own_window_is_no_prompt(self):
        self.windows(fakes.desktop())
        self.snapshot()
        self.windows(fakes.desktop() + [self.titled(960, COPY_PROGRAM)])
        self.passes(self.compare("--keep", "--own-app", COPY))
        self.fails(self.compare(), "FAIL new window: Darni (program ReArc)", "its title names Darni")

    def test_another_darnis_new_window_fails(self):
        # The person's own Darni opening a window in the run: a link that went to it (QD-02), or the person.
        self.windows(fakes.desktop())
        self.snapshot()
        self.windows(fakes.desktop() + [self.titled(961, PERSONS_PROGRAM), self.titled(962, COPY + ".old/Contents/MacOS/ReArc")])
        result = self.compare("--own-app", COPY)
        self.fails(result, "id 961", "id 962")

    def test_a_prompt_owner_is_never_excused(self):
        self.windows(fakes.desktop())
        self.snapshot()
        self.windows(fakes.desktop() + [fakes.window(963, "SecurityAgent", "Darni", exe=f"{COPY}/Contents/Helpers/SecurityAgent")])
        self.fails(self.compare("--own-app", COPY), "owned by SecurityAgent")

    def test_a_first_look_excuses_no_copy(self):
        self.windows(fakes.desktop() + [self.titled(964, COPY_PROGRAM)])
        first = self.snapshot()
        self.assertIn("1 known prompt or Darni-titled window(s)", first.stdout)


class AProcessThatEnded(Lists):
    """Security fc8968773 (RC 2926, attempt 2): the run's own copy quit at the moment of a look, and its
    windows outlived it by an instant, so its program could no longer be read. A window whose program
    cannot be read is looked at again, at most twice; it passes only when its process answers ESRCH and
    no window of it remains. A live process that cannot be read still fails; nothing is excused by a
    name or a path; a prompt owner's window and a Notification Centre alert never are."""

    def quitting(self, number, pid=38843, ps_name="(ReArc)"):
        return {**fakes.window(number, "Darni", "Little Darni", pid=pid, exe=""), "ps_name": ps_name}

    def setUp(self):
        super().setUp()
        self.windows(fakes.desktop())
        self.snapshot()

    def test_an_ended_process_whose_windows_left_with_it_passes(self):
        # The 2926 attempt-2 case: both windows of pid 38843, program unread, ps "(ReArc)".
        self.windows(fakes.desktop() + [self.quitting(81711), self.quitting(81710)])
        fakes.gone(self.list, [38843])
        fakes.then(self.list, fakes.desktop(), gone_pids=[38843])
        result = self.compare("--own-app", COPY)
        self.passes(result)
        self.assertIn("NOTE: a window of a process that has ended", result.stdout)
        self.assertIn("pid 38843", result.stdout)

    def test_it_also_passes_when_the_windows_leave_at_the_second_look_again(self):
        self.windows(fakes.desktop() + [self.quitting(81711)])
        fakes.then(self.list, fakes.desktop() + [self.quitting(81711)], gone_pids=[38843])
        fakes.then(self.list, fakes.desktop(), gone_pids=[38843])
        self.passes(self.compare())

    def test_an_ended_process_whose_window_remains_fails(self):
        self.windows(fakes.desktop() + [self.quitting(81711)])
        fakes.then(self.list, fakes.desktop() + [self.quitting(81711)], gone_pids=[38843])
        self.fails(self.compare("--own-app", COPY), "its title names Darni", "program unread", "pid 38843")

    def test_an_ended_process_with_another_window_left_fails(self):
        self.windows(fakes.desktop() + [self.quitting(81711), self.quitting(81710)])
        fakes.then(self.list, fakes.desktop() + [self.quitting(81799)], gone_pids=[38843])
        self.fails(self.compare(), "its title names Darni")

    def test_a_live_process_that_cannot_be_read_fails(self):
        # Its windows even leave: the process does not answer ESRCH, so nothing is excused.
        self.windows(fakes.desktop() + [self.quitting(81711)])
        fakes.then(self.list, fakes.desktop(), gone_pids=[])
        self.fails(self.compare("--own-app", COPY), "its title names Darni", "program unread")

    def test_a_name_or_a_path_excuses_nothing(self):
        # ps names the copy's own program, and the process lives on: it fails as before.
        window = self.quitting(81711, ps_name=COPY_PROGRAM)
        self.windows(fakes.desktop() + [window])
        fakes.then(self.list, fakes.desktop() + [window])
        self.fails(self.compare("--own-app", COPY), "its title names Darni")

    def test_a_prompt_owners_window_is_never_looked_at_again(self):
        prompt = {**fakes.window(81712, "UserNotificationCenter", "", pid=38844, exe="", layer=8), "ps_name": "(UserNotificationCenter)"}
        self.windows(fakes.desktop() + [prompt])
        fakes.gone(self.list, [38844])
        fakes.then(self.list, fakes.desktop(), gone_pids=[38844])
        self.fails(self.compare(), "owned by UserNotificationCenter")

    def test_a_notification_centre_alert_is_never_excused(self):
        nc = fakes.window(90, "Notification Center", "", pid=700, layer=23, bounds=(1368, 0, 360, 1117),
                          exe="/System/Library/CoreServices/NotificationCenter.app/Contents/MacOS/NotificationCenter")
        fakes.write_list(self.list, fakes.desktop() + [nc])
        self.snapshot()
        fakes.write_list(self.list, fakes.desktop() + [nc, self.quitting(81711)], alerts=[fakes.notification_alert("NCAlert-x")])
        fakes.then(self.list, fakes.desktop() + [nc], gone_pids=[38843], alerts=[fakes.notification_alert("NCAlert-x")])
        self.fails(self.compare(), "new alert in Notification Centre's window (identifier NCAlert-x)")

    def test_the_guards_repeated_look_follows_the_same_rule(self):
        twice = self.root / "seen-once.json"
        self.windows(fakes.desktop() + [self.quitting(81711)])
        fakes.then(self.list, fakes.desktop(), gone_pids=[38843])
        self.passes(self.compare("--keep", "--twice", str(twice)))


class ProcessGone(unittest.TestCase):
    """The ESRCH test on real processes of this test: a reaped child is gone, a running one is not."""

    def test_a_reaped_child_is_gone_and_a_running_one_is_not(self):
        running = subprocess.Popen(["/bin/sleep", "30"])
        try:
            self.assertFalse(watch.process_gone(running.pid))
        finally:
            running.kill()
            running.wait()
        self.assertTrue(watch.process_gone(running.pid))

    def test_a_process_of_another_user_is_not_gone(self):
        # launchd (pid 1) answers EPERM, not ESRCH: it is there.
        self.assertFalse(watch.process_gone(1))


class WhatIsKept(Lists):
    def test_no_other_windows_title_is_kept_or_printed(self):
        self.windows(fakes.desktop() + [fakes.local_network_prompt()])
        first = self.snapshot()
        self.windows(fakes.desktop() + [fakes.local_network_prompt(), fakes.window(970, "Mail", "Re: the contract with Imara")])
        result = self.compare("--keep")
        for text in [first.stdout, first.stderr, result.stdout, result.stderr, self.before.read_text()]:
            for private in ["Shopping list", "nightly", "contract"]:
                self.assertNotIn(private, text)
        kept = json.loads(self.before.read_text())
        self.assertEqual(kept["what"], "darni prompt window look")
        self.assertEqual(len(kept["windows"]), 5)
        self.assertEqual([entry["id"] for entry in kept["named"]], [511995])

    def test_the_first_look_is_the_owners_alone_and_compare_removes_it(self):
        self.windows(fakes.desktop())
        self.snapshot()
        self.assertEqual(stat.S_IMODE(self.before.stat().st_mode), 0o600)
        self.passes(self.compare("--keep"))
        self.assertTrue(self.before.exists())
        self.passes(self.compare())
        self.assertFalse(self.before.exists())

    # The look holds prompt windows' titles: written as owner-data-watch.py writes its look
    # (private_file.py; consistency REVIEW-eae75a852-4dbef5db2, should 1).

    def test_a_link_at_the_looks_path_is_not_followed(self):
        self.windows(fakes.desktop() + [fakes.local_network_prompt()])
        elsewhere = self.root / "someone-elses-file.txt"
        elsewhere.write_text("not ours to write\n")
        self.before.symlink_to(elsewhere)
        self.snapshot()
        self.assertEqual(elsewhere.read_text(), "not ours to write\n", "the look was written through the link")
        self.assertFalse(self.before.is_symlink(), "the link is replaced by the look itself")
        self.assertEqual(json.loads(self.before.read_text())["what"], "darni prompt window look")
        self.assertEqual(stat.S_IMODE(self.before.lstat().st_mode), 0o600)
        # A link to nothing, and a link to a folder, are replaced the same way.
        for target in [self.root / "nothing-here", self.root]:
            self.before.unlink()
            self.before.symlink_to(target)
            self.snapshot()
            self.assertFalse(self.before.is_symlink())
        self.passes(self.compare())

    def test_an_older_file_at_the_looks_path_does_not_keep_its_mode(self):
        self.windows(fakes.desktop() + [fakes.local_network_prompt()])
        self.before.write_text("an older look")
        self.before.chmod(0o644)
        older = self.before.stat().st_ino
        self.snapshot()
        self.assertEqual(stat.S_IMODE(self.before.stat().st_mode), 0o600, "everyone could read the titles")
        self.assertNotEqual(self.before.stat().st_ino, older, "a new file, not the older one written again")
        self.assertEqual(len(json.loads(self.before.read_text())["named"]), 1)

    def test_a_look_that_cannot_be_written_fails(self):
        self.windows(fakes.desktop())
        result = self.run_watch("snapshot", "--out", str(self.root / "no-such-folder" / "before.json"))
        self.assertEqual(result.returncode, 2, result.stdout + result.stderr)
        self.assertIn("the first look could not be written", result.stderr)
        self.assertNotIn("first look: 4 window(s)", result.stdout, "no look is said to be taken")

    def test_both_watches_write_their_look_with_the_same_function(self):
        owner = fakes.WATCH.with_name("owner-data-watch.py").read_text()
        prompt = fakes.WATCH.read_text()
        # The prompt watch writes two files: its first look, and what one repeated look tells the
        # next (`compare --twice`). Neither is written any other way.
        for source, writes in [(owner, 1), (prompt, 2)]:
            self.assertEqual(source.count("private_file.write_private("), writes)
            self.assertNotIn('"w"', source)
            self.assertNotIn("O_TRUNC", source)
            self.assertNotIn("def write_private", source)
        shared = fakes.WATCH.with_name("private_file.py").read_text()
        self.assertIn("os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW, 0o600", shared)
        self.assertEqual(watch.private_file.write_private.__module__, "darni_private_file")
    def test_the_first_look_is_written_whole_or_not_at_all(self):
        # screen-run-guard.sh reads a run's first look while the run goes on.
        self.windows(fakes.desktop())
        looks = self.root / "looks"
        looks.mkdir()
        result = self.run_watch("snapshot", "--out", str(looks / "before.json"))
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual([path.name for path in looks.iterdir()], ["before.json"], "nothing is left beside it")
        self.assertEqual(json.loads((looks / "before.json").read_text())["what"], "darni prompt window look")
        # A second look onto the same path takes its place.
        self.windows(fakes.desktop() + [fakes.local_network_prompt()])
        self.assertEqual(self.run_watch("snapshot", "--out", str(looks / "before.json")).returncode, 0)
        self.assertEqual(len(json.loads((looks / "before.json").read_text())["named"]), 1)
        self.assertEqual(stat.S_IMODE((looks / "before.json").stat().st_mode), 0o600)
        result = self.run_watch("snapshot", "--out", str(self.root / "no-such-folder" / "before.json"))
        self.assertEqual(result.returncode, 2, result.stdout + result.stderr)
        self.assertIn("could not be written", result.stderr)

    def test_a_reader_never_finds_part_of_a_look(self):
        # The file is moved into place whole: a reader that opens it again and again while it is
        # written again and again finds one whole text or the other, and never none.
        import threading
        path = self.root / "look.json"
        texts = [json.dumps({"what": "a", "fill": "x" * 200_000}), json.dumps({"what": "b", "fill": "y" * 300_000})]
        watch.private_file.write_private(str(path), texts[0])
        seen, stop = [], threading.Event()

        def read():
            while not stop.is_set():
                try:
                    seen.append(path.read_text())
                except OSError as error:
                    seen.append(error)

        reader = threading.Thread(target=read)
        reader.start()
        try:
            for turn in range(200):
                watch.private_file.write_private(str(path), texts[turn % 2])
        finally:
            stop.set()
            reader.join()
        self.assertGreater(len(seen), 50)
        self.assertEqual({text if isinstance(text, str) and text in texts else repr(text)[:80] for text in seen} - set(texts), set())
        self.assertEqual([entry.name for entry in self.root.iterdir() if entry.name.startswith(".look.json")], [], "nothing left beside it")
        self.assertEqual(stat.S_IMODE(path.stat().st_mode), 0o600)

    def test_a_made_up_list_says_so_at_every_look(self):
        self.windows(fakes.desktop())
        line = f"prompt windows: FAKE window list from {self.list} (DARNI_WINDOW_LIST_FILE): a test, not a check"
        self.assertIn(line, self.snapshot().stdout)
        self.assertIn(line, self.compare().stdout)

    def test_a_look_at_a_file_is_not_compared_with_a_look_at_the_window_server(self):
        self.windows(fakes.desktop())
        self.snapshot()
        kept = json.loads(self.before.read_text())
        kept["fake"] = None
        self.before.write_text(json.dumps(kept))
        result = self.compare()
        self.assertEqual(result.returncode, fakes.STATUS_PROMPT, result.stdout + result.stderr)
        self.assertIn("they cannot be compared", result.stdout)

    def test_list_prints_the_known_windows_and_writes_nothing(self):
        self.windows(fakes.desktop() + [fakes.local_network_prompt()])
        result = self.run_watch("list")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("prompt windows: a look now: 5 window(s), every layer, on screen and off, titles read; 1 known", result.stdout)
        self.assertIn("known: UserNotificationCenter", result.stdout)
        self.assertEqual(sorted(path.name for path in self.root.iterdir()), ["tmp", "windows.json"])
        self.assertEqual(list((self.root / "tmp").iterdir()), [])


class LooksThatCannotBeTaken(Lists):
    def test_an_empty_window_list_is_no_look(self):
        self.windows([])
        result = self.run_watch("snapshot", "--out", str(self.before))
        self.assertEqual(result.returncode, 2, result.stdout + result.stderr)
        self.assertIn("the window list is empty: nothing was looked at", result.stderr)
        self.assertFalse(self.before.exists())

    def test_a_list_that_cannot_be_read_is_no_look(self):
        self.list.write_text("{")
        self.assertEqual(self.run_watch("snapshot", "--out", str(self.before)).returncode, 2)
        self.windows(fakes.desktop())
        self.snapshot()
        self.list.unlink()
        result = self.compare("--keep")
        self.assertEqual(result.returncode, 2, result.stdout + result.stderr)
        self.assertNotIn("PASS", result.stdout)

    def test_a_first_look_that_is_missing_or_is_none_fails(self):
        self.windows(fakes.desktop())
        self.assertEqual(self.compare().returncode, 2)
        self.before.write_text('{"windows": [], "named": []}')
        result = self.compare()
        self.assertEqual(result.returncode, 2, result.stdout + result.stderr)
        self.assertIn("could not be read", result.stderr)

    def test_titles_that_cannot_be_read_fail_the_look(self):
        self.windows(fakes.desktop(), titles_readable=False)
        result = self.run_watch("snapshot", "--out", str(self.before))
        self.assertEqual(result.returncode, 3, result.stdout + result.stderr)
        self.assertIn("the title rule would check nothing", result.stderr)
        self.assertFalse(self.before.exists())
        self.windows(fakes.desktop())
        self.snapshot()
        self.windows(fakes.desktop(), titles_readable=False)
        self.assertEqual(self.compare("--keep").returncode, 3)

    def test_by_owner_alone_when_asked_and_it_says_so(self):
        self.windows(fakes.desktop(), titles_readable=False)
        first = self.snapshot("--allow-unread-titles")
        self.assertIn("checked by OWNER ONLY, the title rule (Darni, ReArc) was NOT checked", first.stdout)
        self.assertIn("titles NOT read", first.stdout)
        result = self.compare("--keep", "--allow-unread-titles")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn("titles NOT read", result.stdout)
        self.windows(fakes.desktop() + [fakes.local_network_prompt()], titles_readable=False)
        self.fails(self.compare("--allow-unread-titles"), "owned by UserNotificationCenter")

    def test_wrong_usage(self):
        self.assertEqual(self.run_watch().returncode, 64)
        self.assertEqual(self.run_watch("snapshot").returncode, 64)
        self.assertEqual(self.run_watch("run").returncode, 64)


class Run(Lists):
    """`run -- COMMAND…`: the first look, the command with the look in its environment, the last look."""

    def script(self, body):
        path = self.root / "command.sh"
        path.write_text("#!/bin/bash\n" + body)
        path.chmod(0o755)
        return str(path)

    def test_the_commands_status_when_no_prompt_appeared(self):
        self.windows(fakes.desktop())
        for status in [0, 1, 64]:
            result = self.run_watch("run", "--", self.script(f"echo ran; exit {status}\n"))
            self.assertEqual(result.returncode, status, result.stdout + result.stderr)
            self.assertIn("ran", result.stdout)
            self.assertIn("prompt windows: first look: 4 window(s)", result.stdout)
            self.assertIn("prompt windows: PASS", result.stdout)

    def test_the_command_finds_the_first_look_and_the_start_guard_takes_it(self):
        self.windows(fakes.desktop())
        guard = fakes.WATCH.parent / "qa-start-guard.sh"
        seen = self.root / "seen.txt"
        result = self.run_watch("run", "--", self.script(
            f'cp "${fakes.ENVIRONMENT_LOOK}" "{seen}"\nsource "{guard}"\nqa_start_guard env REARC_DATA_DIR=/tmp/d /tmp/Darni.app/x\n'))
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual(json.loads(seen.read_text())["what"], "darni prompt window look")
        self.assertEqual(list((self.root / "tmp").iterdir()), [], "the first look is removed")

    def test_a_prompt_the_command_raised_is_status_77_whatever_the_commands_own(self):
        self.windows(fakes.desktop() + [fakes.local_network_prompt()])
        raised = json.dumps(fakes.local_network_prompt(number=512400))
        add = (f"import json, sys\nd = json.load(open(sys.argv[1]))\nd['windows'].append(json.loads(sys.argv[2]))\n"
               f"json.dump(d, open(sys.argv[1], 'w'))\n")
        (self.root / "add.py").write_text(add)
        for status in [0, 1]:
            self.windows(fakes.desktop() + [fakes.local_network_prompt()])
            result = self.run_watch("run", "--", self.script(
                f"python3 -I '{self.root / 'add.py'}' '{self.list}' '{raised}'\nexit {status}\n"))
            self.assertEqual(result.returncode, fakes.STATUS_PROMPT, result.stdout + result.stderr)
            self.assertIn("FAIL new window: UserNotificationCenter", result.stdout)
            self.assertIn("id 512400", result.stdout)
            self.assertIn("known: UserNotificationCenter", result.stdout)
            self.assertIn(f"the command ended with status {status}; this run's status is 77", result.stderr)

    def test_nothing_is_run_when_the_first_look_cannot_be_taken(self):
        self.windows(fakes.desktop(), titles_readable=False)
        ran = self.root / "ran"
        result = self.run_watch("run", "--", self.script(f'touch "{ran}"\n'))
        self.assertEqual(result.returncode, 3, result.stdout + result.stderr)
        self.assertFalse(ran.exists())

    def test_the_runs_own_copy_is_excused_in_the_last_look(self):
        self.windows(fakes.desktop())
        own = json.dumps(fakes.window(960, "Darni", "Darni: Field Notes", exe=COPY_PROGRAM))
        (self.root / "add.py").write_text("import json, sys\nd = json.load(open(sys.argv[1]))\nd['windows'].append(json.loads(sys.argv[2]))\n"
                                          "json.dump(d, open(sys.argv[1], 'w'))\n")
        command = self.script(f"python3 -I '{self.root / 'add.py'}' '{self.list}' '{own}'\n")
        self.assertEqual(self.run_watch("run", "--own-app", COPY, "--", command).returncode, 0)
        self.windows(fakes.desktop())
        self.assertEqual(self.run_watch("run", "--", command).returncode, fakes.STATUS_PROMPT)

    def test_a_command_that_is_no_program(self):
        self.windows(fakes.desktop())
        self.assertEqual(self.run_watch("run", "--", str(self.root / "nothing-here")).returncode, 64)


class Questions(Lists):
    """`check-look` and `is-prompt-owner`: what other scripts ask, with no window read."""

    def setUp(self):
        super().setUp()
        self.env.pop(fakes.ENVIRONMENT_LIST)      # a look here would fail: there is no list

    def test_check_look(self):
        look = fakes.first_look(self.root / "look.json")
        result = self.run_watch("check-look", look)
        self.assertEqual((result.returncode, result.stdout, result.stderr), (0, "", ""))
        missing = self.root / "nothing-here.json"
        empty = self.root / "empty.json"
        empty.touch()
        other = self.root / "other.json"
        other.write_text('{"windows": [], "named": []}')
        a_list = self.root / "list.json"
        a_list.write_text('["darni prompt window look"]')
        no_windows = self.root / "no-windows.json"
        no_windows.write_text('{"what": "darni prompt window look", "named": []}')
        for none in [missing, empty, other, a_list, no_windows, self.root]:
            result = self.run_watch("check-look", str(none))
            self.assertEqual(result.returncode, 2, none.name)
            self.assertIn("is no first look", result.stderr)
            self.assertEqual(result.stdout, "")

    def test_a_look_the_watch_wrote_is_a_look(self):
        self.env[fakes.ENVIRONMENT_LIST] = str(self.list)
        self.windows(fakes.desktop() + [fakes.local_network_prompt()])
        self.snapshot()
        self.assertEqual(self.run_watch("check-look", str(self.before)).returncode, 0)

    def test_is_prompt_owner(self):
        for owner in [*watch.PROMPT_OWNERS, "securityagent", "Little Snitch", "Little Snitch Network Monitor"]:
            result = self.run_watch("is-prompt-owner", owner)
            self.assertEqual(result.returncode, 0, owner)
            self.assertTrue(result.stdout.strip(), owner)
        for other in ["Terminal", "Darni", "loginwindow", "ScreenSaverEngine", "SecurityAgentHelper", "My coreautha", ""]:
            result = self.run_watch("is-prompt-owner", other)
            self.assertEqual((result.returncode, result.stdout), (1, ""), other)
        # The app's name as macOS shows it, and its program's: one of them is enough.
        result = self.run_watch("is-prompt-owner", "Sicherheitsagent", "SecurityAgent")
        self.assertEqual((result.returncode, result.stdout), (0, "SecurityAgent\n"))
        self.assertEqual(self.run_watch("is-prompt-owner").returncode, 64)

    def test_the_window_rule_and_the_question_are_one_rule(self):
        for name in [*watch.PROMPT_OWNERS, "Little Snitch Agent", "Finder", "Darni"]:
            self.assertEqual(watch.prompt_owner(fakes.window(1, name, exe="/x/other")), watch.prompt_owner_named([name]), name)


class ReRun(unittest.TestCase):
    """`reexec_under_watch()`, for a Python check that starts a copy."""

    def test_with_a_first_look_in_the_environment_it_returns(self):
        with mock.patch.dict(os.environ, {fakes.ENVIRONMENT_LOOK: "/tmp/look.json"}), mock.patch.object(os, "execv") as execv:
            watch.reexec_under_watch()
        execv.assert_not_called()

    def test_with_none_the_check_runs_again_under_the_watch_both_isolated(self):
        environment = {key: value for key, value in os.environ.items() if key != fakes.ENVIRONMENT_LOOK}
        with mock.patch.dict(os.environ, environment, clear=True), mock.patch.object(os, "execv") as execv, \
                mock.patch.object(sys, "argv", ["/x/check-upgrade-data.py", "--profile", "/p", "/a/Darni.app"]):
            watch.reexec_under_watch()
        execv.assert_called_once_with(sys.executable, [sys.executable, "-I", str(fakes.WATCH), "run", "--", sys.executable, "-I",
                                                       "/x/check-upgrade-data.py", "--profile", "/p", "/a/Darni.app"])


class Rules(unittest.TestCase):
    """The rules by themselves, on the lists the commands read."""

    def test_the_owners_security_named(self):
        self.assertEqual(sorted(watch.PROMPT_OWNERS), sorted(["UserNotificationCenter", "CoreServicesUIAgent", "SecurityAgent",
                                                              "coreautha", "universalAccessAuthWarn", "Little Snitch Agent"]))
        self.assertEqual(watch.TITLE_WORDS, ("Darni", "ReArc"))

    def test_why(self):
        self.assertEqual(watch.why(fakes.local_network_prompt()), "owned by UserNotificationCenter")
        self.assertEqual(watch.why(fakes.window(1, "Finder", "about rearc")), "its title names ReArc")
        self.assertIsNone(watch.why(fakes.window(1, "Finder", "Downloads")))
        self.assertIsNone(watch.why(fakes.window(1, "Darni", "Darni", exe=COPY_PROGRAM), [os.path.realpath(COPY)]))
        self.assertEqual(watch.why(fakes.window(1, "Darni", "Darni", exe=COPY_PROGRAM), []), "its title names Darni")

    def test_a_long_title_is_cut(self):
        line = watch.describe(fakes.window(1, "Finder", "Darni " + "x" * 400))
        self.assertLess(len(line), 260)
        self.assertIn("…", line)


class VerifiedProgram(unittest.TestCase):
    """The run's own copy is known by the program the system says it runs (proc_pidpath), never
    by `ps`'s name, which is the name the process was started under (argv[0]) and reads "(ReArc)"
    when its arguments cannot be read (the 2819 nightly's false alarm 2, GATE-FIX-BRIEF.md).
    The copy's main program also has a second name, a hard link in Chromium's code-sign clone
    folder, and the system may give that one. Then the copy is known only when that path is the
    same file as an own app's main program and the kernel's CDHash is that file's (security b)."""

    CDHASH = "12021a672434141206c0a393082460c0767d25c4"
    OTHER_CDHASH = "9f0c1b2a3d4e5f60718293a4b5c6d7e8f9001122"
    PID = 70356

    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(prefix="darni-prompt-program-")
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name).resolve()
        self.attempt = self.root / "attempt-1"
        self.app = self.bundle(self.attempt / "Darni.app")
        self.program = self.app / "Contents" / "MacOS" / "ReArc"
        self.clone = self.root / "X" / "com.rearc.browser.code_sign_clone" / "code_sign_clone.Ab12Cd" / "Darni.app.bundle" / "Contents" / "MacOS" / "ReArc"
        self.clone.parent.mkdir(parents=True)
        os.link(self.program, self.clone)
        # The person's own Darni, of the same build: the same code in another file, and its clone.
        self.persons = self.bundle(self.root / "Applications" / "ReArc.app") / "Contents" / "MacOS" / "ReArc"
        self.persons_clone = self.root / "X" / "com.rearc.browser.code_sign_clone" / "code_sign_clone.Zz98Yy" / "ReArc.app.bundle" / "Contents" / "MacOS" / "ReArc"
        self.persons_clone.parent.mkdir(parents=True)
        os.link(self.persons, self.persons_clone)
        self.sleeps = []

    def bundle(self, app):
        (app / "Contents" / "MacOS").mkdir(parents=True)
        (app / "Contents" / "Info.plist").write_bytes(
            b'<?xml version="1.0" encoding="UTF-8"?>\n<plist version="1.0"><dict>'
            b"<key>CFBundleExecutable</key><string>ReArc</string></dict></plist>\n")
        (app / "Contents" / "MacOS" / "ReArc").write_bytes(b"program")
        return app

    def look(self, paths, ps, title="Little Darni", owner="Darni", running=None, on_disk=None):
        """watch.look() at the window server, with the server, ps, proc_pidpath and the CDHashes faked."""
        server = [{"id": 900, "pid": self.PID, "owner": owner, "title": title, "layer": 0, "bounds": [0, 0, 400, 300], "onscreen": True}]
        environment = {key: value for key, value in os.environ.items() if key != fakes.ENVIRONMENT_LIST}
        patches = [mock.patch.dict(os.environ, environment, clear=True),
                   mock.patch.object(watch, "read_window_server", return_value=(server, True)),
                   mock.patch.object(watch, "programs", return_value={self.PID: ps} if ps is not None else {}),
                   mock.patch.object(watch, "program_path", side_effect=lambda pid: paths.pop(0) if len(paths) > 1 else paths[0]),
                   mock.patch.object(watch.time, "sleep", side_effect=self.sleeps.append),
                   mock.patch.object(watch, "running_cdhash", side_effect=lambda pid: running),
                   mock.patch.object(watch, "cdhashes_on_disk", side_effect=lambda path: frozenset(on_disk or ()))]
        for patch in patches:
            patch.start()
            self.addCleanup(patch.stop)
        return watch.look()["windows"][0]

    def own(self, *apps):
        return [os.path.realpath(app) for app in apps]

    def test_the_copys_window_named_ReArc_in_parentheses_by_ps_is_known_by_its_path(self):
        window = self.look([str(self.program)], "(ReArc)")
        self.assertEqual(window["exe"], str(self.program), "the program, as the system says it")
        self.assertEqual(window["ps_name"], "(ReArc)", "ps's name is kept apart")
        self.assertIsNone(watch.why(window, self.own(self.app)))
        self.assertIsNone(watch.why(window, self.own(self.attempt)), "the guard names the attempt folder")

    def test_the_copys_window_on_its_clone_path_with_its_cdhash_is_known(self):
        window = self.look([str(self.clone)], "(ReArc)", running=self.CDHASH, on_disk=[self.CDHASH])
        self.assertEqual(window["exe"], str(self.clone))
        self.assertIsNone(watch.why(window, self.own(self.app)), "the bundle (release.sh's --own-app $APP)")
        self.assertIsNone(watch.why(window, self.own(self.attempt)), "the attempt folder (the guard's --own-app $dir)")
        previous = self.bundle(self.root / "upgrade" / "w" / "previous-app-2768" / "Darni.app")
        self.assertIsNone(watch.why(window, self.own(previous, self.app)), "one own app among others")

    def test_the_clone_path_with_another_cdhash_or_none_is_not_known(self):
        for running, on_disk in ((self.OTHER_CDHASH, [self.CDHASH]), (None, [self.CDHASH]), (self.CDHASH, []), (None, [])):
            with self.subTest(running=running, on_disk=on_disk):
                window = self.look([str(self.clone)], "(ReArc)", running=running, on_disk=on_disk)
                self.assertEqual(watch.why(window, self.own(self.app)), "its title names Darni")

    def test_a_program_path_that_cannot_be_read_is_never_known(self):
        for read in (None, ""):
            for ps in ("(ReArc)", str(self.program), "", None):
                with self.subTest(read=read, ps=ps):
                    self.sleeps.clear()
                    window = self.look([read], ps, running=self.CDHASH, on_disk=[self.CDHASH])
                    self.assertEqual(window["exe"], "")
                    self.assertEqual(self.sleeps, [0.05, 0.05, 0.05], "read again 3 times, 50 ms apart")
                    self.assertEqual(watch.why(window, self.own(self.app)), "its title names Darni")
                    self.assertEqual(watch.why(window, self.own(self.attempt)), "its title names Darni")
        # Read again: empty, then the copy's path.
        self.sleeps.clear()
        window = self.look([None, None, str(self.program)], "(ReArc)")
        self.assertEqual(window["exe"], str(self.program))
        self.assertEqual(self.sleeps, [0.05, 0.05])
        self.assertIsNone(watch.why(window, self.own(self.app)))

    def test_a_foreign_darni_started_under_a_name_inside_the_attempt_folder_is_not_known(self):
        """Security b: argv[0] is the process's own choice."""
        for path, running in ((str(self.persons), self.OTHER_CDHASH),          # another build
                              (str(self.persons), self.CDHASH),                # the same build (the person updated to the RC)
                              (str(self.persons_clone), self.CDHASH),          # the same build, named by its own clone
                              ("/usr/local/bin/other", self.CDHASH)):
            with self.subTest(path=path, running=running):
                window = self.look([path], str(self.program), running=running, on_disk=[self.CDHASH])
                self.assertEqual(window["exe"], path)
                self.assertEqual(window["ps_name"], str(self.program))
                self.assertEqual(watch.why(window, self.own(self.app)), "its title names Darni")
                self.assertEqual(watch.why(window, self.own(self.attempt)), "its title names Darni")

    def test_a_link_in_the_attempt_folder_names_no_own_app(self):
        (self.root / "elsewhere").mkdir()
        os.rename(self.app, self.root / "elsewhere" / "Darni.app")
        (self.attempt / "Darni.app").symlink_to(self.root / "elsewhere" / "Darni.app")
        window = self.look([str(self.clone)], "(ReArc)", running=self.CDHASH, on_disk=[self.CDHASH])
        self.assertEqual(watch.why(window, self.own(self.attempt)), "its title names Darni")

    def test_a_prompt_owner_named_only_by_its_ps_name_is_still_caught(self):
        agent = "/System/Library/Frameworks/Security.framework/Versions/A/MachServices/SecurityAgent.bundle/Contents/MacOS/SecurityAgent"
        for path, ps in ((None, agent), (None, "(SecurityAgent)"), ("/private/var/tmp/x/Helper", agent), (str(self.program), "(SecurityAgent)")):
            with self.subTest(path=path, ps=ps):
                window = self.look([path], ps, title="", owner="Sicherheitsagent", running=self.CDHASH, on_disk=[self.CDHASH])
                self.assertEqual(watch.why(window, self.own(self.app)), "owned by SecurityAgent", "a name may name an owner")
                self.assertIn("pid 70356", watch.describe(window))

    def test_an_unread_program_is_described_as_unread(self):
        window = self.look([None], "(ReArc)")
        line = watch.describe(window)
        self.assertIn("program unread", line)
        self.assertIn("(ReArc)", line)


class VerifiedProgramFromAList(Lists):
    """The same through the command, on a made-up list: "exe" stands for proc_pidpath, "ps_name"
    for ps's name, and "cdhash" for the kernel's CDHash (no process of this Mac is read)."""

    def setUp(self):
        super().setUp()
        self.attempt = self.root / "attempt-1"
        self.app = self.attempt / "Darni.app"
        (self.app / "Contents" / "MacOS").mkdir(parents=True)
        (self.app / "Contents" / "Info.plist").write_bytes(
            b'<?xml version="1.0" encoding="UTF-8"?>\n<plist version="1.0"><dict>'
            b"<key>CFBundleExecutable</key><string>ReArc</string></dict></plist>\n")
        # A signed program to read the CDHashes of: a copy of /bin/sleep, never started.
        self.program = self.app / "Contents" / "MacOS" / "ReArc"
        self.program.write_bytes(Path("/bin/sleep").read_bytes())
        self.clone = self.root / "X" / "com.rearc.browser.code_sign_clone" / "code_sign_clone.Ab12Cd" / "Darni.app.bundle" / "Contents" / "MacOS" / "ReArc"
        self.clone.parent.mkdir(parents=True)
        os.link(self.program, self.clone)
        sleep = subprocess.run(["/usr/bin/codesign", "-dvvv", "/bin/sleep"], capture_output=True, text=True).stderr
        self.cdhash = next(line[7:] for line in sleep.splitlines() if line.startswith("CDHash="))
        self.windows(fakes.desktop())
        self.snapshot()

    def titled(self, number, exe, **more):
        return {**fakes.window(number, "Darni", "Little Darni", pid=70356, exe=exe), **more}

    def test_the_copy_named_by_ps_alone_fails(self):
        self.windows(fakes.desktop() + [self.titled(970, "", ps_name=str(self.program), cdhash=self.cdhash)])
        self.fails(self.compare("--own-app", str(self.app)), "its title names Darni", "program unread")

    def test_the_copy_on_its_clone_with_its_cdhash_passes(self):
        self.windows(fakes.desktop() + [self.titled(971, str(self.clone), ps_name="(ReArc)", cdhash=self.cdhash)])
        self.passes(self.compare("--keep", "--own-app", str(self.app)))
        self.passes(self.compare("--keep", "--own-app", str(self.attempt)))
        self.windows(fakes.desktop() + [self.titled(971, str(self.clone), ps_name="(ReArc)", cdhash="0" * 39 + "1")])
        self.fails(self.compare("--own-app", str(self.app)), "its title names Darni")

    def test_a_list_window_without_a_cdhash_reads_no_process_of_this_mac(self):
        self.windows(fakes.desktop() + [self.titled(972, str(self.clone), ps_name="(ReArc)")])
        with mock.patch.object(watch, "running_cdhash", side_effect=AssertionError("read a real process")):
            self.fails(self.compare("--own-app", str(self.app)), "its title names Darni")


if __name__ == "__main__":
    unittest.main()
