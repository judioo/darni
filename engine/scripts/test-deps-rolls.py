"""deps-rolls.py on DEPS diffs shaped like Chromium's: a `_revision` variable, an inline
Var(...) + '@' + rev entry, and a plain url@rev entry are all listed; an unchanged revision is
not; a revision line with no partner is reported (security PIN-159 addendum 15, 12-03)."""
import importlib.util
from pathlib import Path
import unittest

spec = importlib.util.spec_from_file_location("rolls", Path(__file__).with_name("deps-rolls.py"))
rolls = importlib.util.module_from_spec(spec)
spec.loader.exec_module(rolls)

A, B, C, D, E, F = ("a" * 40, "b" * 40, "c" * 40, "d" * 40, "e" * 40, "f" * 40)
DIFF = f"""diff --git a/DEPS b/DEPS
--- a/DEPS
+++ b/DEPS
@@ -1,9 +1,9 @@
-  'devtools_frontend_revision': '{A}',
+  'devtools_frontend_revision': '{B}',
   'skia_revision': '{E}',
@@ -100,7 +100,7 @@
   'src/third_party/webrtc':
-    Var('webrtc_git') + '/src.git' + '@' + '{C}',
+    Var('webrtc_git') + '/src.git' + '@' + '{D}',
@@ -200,3 +200,3 @@
   'src/third_party/libvpx/source/libvpx': {{
-    'url': Var('chromium_git') + '/webm/libvpx.git' + '@' +  '{E}',
+    'url': Var('chromium_git') + '/webm/libvpx.git' + '@' +  '{F}',
"""


class DepsRollsTests(unittest.TestCase):
    def test_every_changed_revision_is_listed_by_its_name(self):
        found, unpaired = rolls.rolls(DIFF)
        self.assertEqual(unpaired, [])
        self.assertEqual(found, [("chromium/webm/libvpx", E, F), ("devtools_frontend", A, B), ("webrtc/src", C, D)])

    def test_an_unchanged_revision_is_not_a_roll_and_a_lone_line_is_reported(self):
        lone = f"--- a/DEPS\n+++ b/DEPS\n@@ -1 +1 @@\n-  'angle_revision': '{A}',\n   'skia_revision': '{E}',\n"
        found, unpaired = rolls.rolls(lone)
        self.assertEqual(found, [])
        self.assertEqual(unpaired, ["angle"])


if __name__ == "__main__":
    unittest.main()
