#!/usr/bin/env python3
"""engine/scripts/subprojects.sh and its two users with an empty and a filled patch list.

After a pin move the sub-project list is usually empty (the new pin has the fixes). macOS's
/bin/bash is 3.2, where "${array[@]}" of an empty array is an unset variable under `set -u`:
fetch.sh --sync and build-engine-release.sh stopped there with an empty list (found at the
Chromium 159 move, 2026-11-29). Nothing is fetched, built or written outside a temporary folder."""
import subprocess
import tempfile
import unittest
from pathlib import Path

SCRIPTS = Path(__file__).resolve().parent
REPO = SCRIPTS.parents[1]
USERS = (SCRIPTS / "fetch.sh", REPO / "shell/scripts/build-engine-release.sh")
# The lines both users run to leave the listed checkouts out of a `git diff` of chromium/src.
SNIPPET = r'''
set -euo pipefail
source "$1"
SUBPROJECTS="$(subproject_entries "$2")"
SUBPROJECT_EXCLUDES=()
while IFS= read -r spec; do [[ -n "$spec" ]] && SUBPROJECT_EXCLUDES+=("$spec"); done < <(subproject_excludes "$SUBPROJECTS")
printf '%s\n' -- . ${SUBPROJECT_EXCLUDES[@]+"${SUBPROJECT_EXCLUDES[@]}"}
while IFS= read -r checkout; do [[ -n "$checkout" ]] && echo "checkout $checkout"; done < <(subproject_checkouts "$SUBPROJECTS")
echo done
'''


class SubprojectListTests(unittest.TestCase):
    def run_snippet(self, text):
        with tempfile.TemporaryDirectory() as folder:
            listing = Path(folder) / "series-subprojects"
            listing.write_text(text)
            return subprocess.run(["/bin/bash", "-c", SNIPPET, "bash", str(SCRIPTS / "subprojects.sh"), str(listing)],
                                  capture_output=True, text=True)

    def test_an_empty_list_is_no_error_under_set_u(self):
        result = self.run_snippet("# Patches for sub-projects.\n#\n# None at this pin.\n")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stdout.split(), ["--", ".", "done"])

    def test_a_filled_list_excludes_each_checkout_once(self):
        result = self.run_snippet("third_party/ffmpeg ffmpeg/001-a.patch\nthird_party/ffmpeg ffmpeg/002-b.patch\nv8 v8/001-c.patch  # note\n")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stdout.splitlines(),
                         ["--", ".", ":(exclude)third_party/ffmpeg", ":(exclude)v8", "checkout third_party/ffmpeg", "checkout v8", "done"])

    def test_a_malformed_line_fails(self):
        self.assertNotEqual(self.run_snippet("third_party/ffmpeg\n").returncode, 0)
        self.assertNotEqual(self.run_snippet("../v8 v8/001-c.patch\n").returncode, 0)

    def test_neither_user_expands_the_exclude_array_bare(self):
        for script in USERS:
            text = script.read_text()
            self.assertIn("SUBPROJECT_EXCLUDES", text, script)
            self.assertNotIn(' "${SUBPROJECT_EXCLUDES[@]}"', text, f"{script}: use ${{SUBPROJECT_EXCLUDES[@]+...}} (bash 3.2, set -u)")

    def test_the_committed_list_parses(self):
        result = subprocess.run(["/bin/bash", "-c", 'set -euo pipefail; source "$1"; subproject_entries "$2"', "bash",
                                 str(SCRIPTS / "subprojects.sh"), str(SCRIPTS.parent / "patches/series-subprojects")],
                                capture_output=True, text=True)
        self.assertEqual(result.returncode, 0, result.stderr)
        for line in result.stdout.splitlines():
            checkout, patch = line.split("\t")
            self.assertTrue((SCRIPTS.parent / "patches/subprojects" / patch).is_file(), patch)


if __name__ == "__main__":
    unittest.main()
