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
        for source in [owner, prompt]:
            self.assertEqual(source.count("private_file.write_private("), 1)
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


if __name__ == "__main__":
    unittest.main()
