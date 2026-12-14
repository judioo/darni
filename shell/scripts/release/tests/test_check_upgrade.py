"""check-upgrade.sh: which bundles it will launch (security RC-0.1.0-602 T-04). No real app runs."""
import os
from pathlib import Path
import subprocess
import tempfile
import unittest

import window_fakes

SCRIPT = Path(__file__).resolve().parents[1] / "check-upgrade.sh"
PLIST = """<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict><key>ReArcRelease</key><true/><key>CFBundleVersion</key><string>%s</string>%s</dict></plist>
"""
VERIFY = "<key>ReArcReleaseVerification</key><true/>"


class CheckUpgradeTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(prefix="rearc-upgrade-test-")
        self.root = Path(self.temp.name)
        tools = self.root / "bin"
        tools.mkdir()
        self.log = self.root / "calls"
        self.log.touch()
        # `open` and the signer only record what they were asked; nothing launches.
        for name in ["open", "sign"]:
            (tools / name).write_text(f'#!/bin/bash\nprintf "{name}:%s\\n" "$*" >> "$TEST_LOG"\n')
            (tools / name).chmod(0o755)
        (self.root / "tmp").mkdir()
        self.env = dict(os.environ, PATH=f"{tools}:{os.environ['PATH']}", TEST_LOG=str(self.log),
                        TMPDIR=str(self.root / "tmp"), REARC_UPGRADE_SIGN=str(tools / "sign"), REARC_UPGRADE_SETTLE_SECONDS="0",
                        # A first look at the windows, as release.sh has taken one (security PT-01).
                        DARNI_PROMPT_WATCH=window_fakes.first_look(self.root / "prompt-look.json"))

    def tearDown(self):
        self.temp.cleanup()

    def app(self, name, build, extra="", bundle="ReArc.app"):
        app = self.root / name / bundle
        (app / "Contents" / "MacOS").mkdir(parents=True)
        (app / "Contents" / "MacOS" / "ReArc").write_text("#!/bin/bash\n")
        (app / "Contents" / "MacOS" / "ReArc").chmod(0o755)
        (app / "Contents" / "Info.plist").write_text(PLIST % (build, extra))
        return app

    def run_check(self, new, previous):
        return subprocess.run(["bash", SCRIPT, str(new), str(previous)], capture_output=True, text=True, env=self.env, timeout=120)

    def test_a_shipped_new_bundle_is_refused(self):
        result = self.run_check(self.app("new", "700"), self.app("old", "605"))
        self.assertEqual(result.returncode, 1)
        self.assertIn("shipped release bundle", result.stderr)
        self.assertEqual(self.log.read_text(), "")

    def test_an_older_previous_release_is_launched_as_it_is(self):
        # 608, the hotfix, is the last shipped build that honours REARC_DATA_DIR.
        for build in ["564", "605", "608"]:
            self.log.write_text("")
            old = self.app(f"old-{build}", build)
            self.run_check(self.app(f"new-{build}", "700", VERIFY), old)
            calls = self.log.read_text()
            self.assertIn(f"open:-n -g {old} --env REARC_DATA_DIR=", calls, build)
            self.assertNotIn("sign:", calls, build)
            self.assertNotIn("REARC_RELEASE_VERIFICATION", calls, "no self-test or probe here")

    def test_the_cut_off_is_shared_with_the_stored_data_check(self):
        helper = SCRIPT.parent / "upgrade-bundles.sh"
        self.assertIn("LAST_DATA_DIR_BUILD=608", helper.read_text())
        for script in [SCRIPT, SCRIPT.parent / "check-upgrade-data.py"]:
            text = script.read_text()
            self.assertIn("upgrade-bundles.sh", text, script.name)
            self.assertNotRegex(text, r"-gt 6[0-9][0-9]|> 6[0-9][0-9]", f"{script.name} decides no cut-off of its own")

    def test_a_development_bundle_is_launched_as_it_is(self):
        old = self.app("old", "900")
        (old / "Contents" / "Info.plist").write_text(PLIST.replace("<key>ReArcRelease</key><true/>", "") % ("900", ""))
        self.run_check(self.app("new", "901", VERIFY), old)
        self.assertNotIn("sign:", self.log.read_text())

    def test_a_shipped_previous_release_gets_a_signed_verification_copy(self):
        old = self.app("old", "609")
        self.run_check(self.app("new", "700", VERIFY), old)
        calls = self.log.read_text().splitlines()
        sign = next(c for c in calls if c.startswith("sign:"))
        copy = sign[len("sign:"):]
        self.assertNotEqual(copy, str(old))
        self.assertTrue(any(c.startswith(f"open:-n -g {copy} ") for c in calls), calls)
        self.assertNotIn("ReArcReleaseVerification", (old / "Contents" / "Info.plist").read_text(), "the original is untouched")

    # Under screen-run-guard.sh, release.sh names a file for the copies made (REARC_UPGRADE_COPY_LIST):
    # the guard excuses exactly those copies' own windows while they run.

    def test_a_copy_that_is_made_is_named_in_the_list_and_nothing_else_is(self):
        names = self.root / "attempt-1.prompt-own-apps"
        self.env["REARC_UPGRADE_COPY_LIST"] = str(names)
        self.run_check(self.app("new", "2700", VERIFY, bundle="Darni.app"), self.app("old", "2606", bundle="Darni.app"))
        calls = self.log.read_text().splitlines()
        copy = next(c for c in calls if c.startswith("sign:"))[len("sign:"):]
        self.assertEqual(names.read_text(), f"{copy}\n", "the copy that was signed and opened, one line")
        self.assertRegex(copy, r"^/.*/rearc-upgrade\.[^/]+/previous-app-2606/Darni\.app$")
        # From the temporary folder down, the shape screen-run-guard.sh takes: it gives the checks a
        # folder of its own as TMPDIR and excuses a named copy only at <work>/previous-app-<build>/<name>.app in it.
        tmp = str((self.root / "tmp").resolve()) + "/"
        self.assertTrue(copy.startswith(tmp))
        self.assertRegex(copy[len(tmp):], r"^[^/]+/previous-app-[0-9]+/[^/]+\.app$")

    def own_apps(self, names, inside):
        """screen-run-guard.sh's own `own_apps`, taken from the script as it is and run on a list:
        the options it would give the prompt watch, and what it logged."""
        guard = SCRIPT.parent / "screen-run-guard.sh"
        snippet = ('log() { echo "LOG $*"; }\nOWN_APPS=() OWN_APPS_REFUSED=""\n'
                   'body="$(sed -n \'/^own_apps() {$/,/^}$/p\' "$1")"\n[[ -n $body ]] || exit 9\neval "$body"\n'
                   'own_apps "$2" "$3"\n(( ${#OWN_APPS[@]} == 0 )) || printf "%s\\n" "${OWN_APPS[@]}"\n')
        result = subprocess.run(["bash", "-c", snippet, "own-apps", str(guard), str(names), str(inside)],
                                capture_output=True, text=True, timeout=30)
        self.assertEqual(result.returncode, 0, result.stderr)
        return result.stdout.splitlines()

    def test_the_guard_takes_the_copy_upgrade_bundles_makes(self):
        # One folder shape, written in two scripts: where upgrade-bundles.sh puts a copy
        # ("$work/previous-app-$build/<name>") and what screen-run-guard.sh's own_apps takes as a
        # named copy. A copy made by the one goes through the other, so they cannot drift apart
        # (consistency, could 6). Both names an app has had, and both checks' work folders.
        attempt = (self.root / "tmp" / "rearc-guard-upgrade.Ab12Cd").resolve()        # the guard's folder for an attempt
        names = self.root / "attempt-1.prompt-own-apps"
        bundles = SCRIPT.parent / "upgrade-bundles.sh"
        made = []
        for work_name, build, bundle in [("rearc-upgrade.Xy34Zw", "2606", "Darni.app"), ("rearc-upgrade-data.q1w2e3r4", "1053", "ReArc.app")]:
            work = attempt / work_name                    # as check-upgrade.sh and check-upgrade-data.py make theirs in TMPDIR
            work.mkdir(parents=True)
            old = self.app(f"old-{build}", build, bundle=bundle)
            result = subprocess.run(["bash", str(bundles), "previous", str(old), str(work)], capture_output=True, text=True,
                                    env=dict(self.env, REARC_UPGRADE_COPY_LIST=str(names)), timeout=60)
            self.assertEqual(result.returncode, 0, result.stderr)
            copy = result.stdout.strip()
            self.assertTrue(Path(copy, "Contents", "Info.plist").is_file(), "upgrade-bundles.sh made a copy")
            self.assertNotEqual(copy, str(old))
            made.append(copy)
        self.assertEqual(names.read_text().splitlines(), made, "it named exactly the copies it made")
        self.assertEqual(self.own_apps(names, attempt), [word for copy in made for word in ("--own-app", copy)],
                         "screen-run-guard.sh takes each copy upgrade-bundles.sh made, and nothing else")
        # The same list, read for another attempt's folder: none of them is that attempt's.
        other = (self.root / "tmp" / "rearc-guard-upgrade.Other").resolve()
        other.mkdir()
        refused = self.own_apps(names, other)
        self.assertEqual(refused, [f"LOG PROMPT WATCH: not a copy the upgrade checks made (or no longer there), not excused: {copy}" for copy in made])

    def test_a_previous_release_launched_as_it_is_names_no_copy(self):
        names = self.root / "attempt-1.prompt-own-apps"
        self.env["REARC_UPGRADE_COPY_LIST"] = str(names)
        self.run_check(self.app("new", "700", VERIFY), self.app("old", "608"))
        self.assertFalse(names.exists())

    # From build 1054 the new app is Darni.app; the previous release may still be ReArc.app.
    def test_a_rearc_previous_release_and_a_darni_build(self):
        old = self.app("old", "1053")
        new = self.app("new", "1060", VERIFY, bundle="Darni.app")
        self.run_check(new, old)
        calls = self.log.read_text().splitlines()
        copy = next(c for c in calls if c.startswith("sign:"))[len("sign:"):]
        self.assertTrue(copy.endswith("/previous-app-1053/ReArc.app"), "the copy keeps the old name: " + copy)
        self.assertTrue(any(c.startswith(f"open:-n -g {copy} ") for c in calls), calls)

    def test_a_darni_previous_release_and_a_darni_build(self):
        old = self.app("old", "1060", bundle="Darni.app")
        new = self.app("new", "1070", VERIFY, bundle="Darni.app")
        self.run_check(new, old)
        calls = self.log.read_text().splitlines()
        copy = next(c for c in calls if c.startswith("sign:"))[len("sign:"):]
        self.assertTrue(copy.endswith("/previous-app-1060/Darni.app"), copy)
        self.assertNotIn("ReArcReleaseVerification", (old / "Contents" / "Info.plist").read_text(), "the original is untouched")


if __name__ == "__main__":
    unittest.main()
