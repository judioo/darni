"""release.sh reads the engine's source tree only through ENGINE_SRC, the tree its out dir was built
from (consistency should 1, REVIEW-561c4c611-3b4e4cb09-engine-1216.md).

With --engine-out naming another checkout (a clone with a patched engine), the overlay stamped as
ReArcEngineRevision, the testing config, the gates' --src trees and the bridge headers must all be
that checkout's, never what engine/chromium happens to point at. The behaviour is tested with a
fake engine tree in test_heavy_job_wiring (ReleaseTests); this test keeps a new line from going
around ENGINE_SRC.
"""

from pathlib import Path
import re
import unittest

RELEASE = Path(__file__).resolve().parents[2] / "release.sh"


def code_lines():
    for number, line in enumerate(RELEASE.read_text().splitlines(), 1):
        if not line.lstrip().startswith("#"):
            yield number, line


class EngineSourceTests(unittest.TestCase):
    def test_engine_chromium_src_is_named_only_as_the_default_out_dir(self):
        named = [line.strip() for _, line in code_lines() if "engine/chromium/src" in line]
        self.assertEqual(named, ['OUT="$REPO/engine/chromium/src/out/ReArc-release-arm64"'])

    def test_the_out_dirs_tree_is_found_once(self):
        found = [line.strip() for _, line in code_lines() if re.search(r"\$OUT/\.\./\.\.|\$\{OUT\}/\.\./\.\.", line)]
        self.assertEqual(found, ['ENGINE_SRC="$(cd "$OUT/../.." && pwd)"'])

    def test_engine_src_is_set_before_it_is_read(self):
        lines = list(code_lines())
        set_at = next(number for number, line in lines if line.startswith("ENGINE_SRC="))
        read_at = [number for number, line in lines if "$ENGINE_SRC" in line]
        self.assertTrue(read_at)
        self.assertLess(set_at, min(read_at))
        # It is set after the out dir is final and checked (--engine-out, then the Chromium.app check).
        checked = next(number for number, line in lines if 'no release engine at $OUT' in line)
        self.assertLess(checked, set_at)

    def test_every_reader_of_the_tree_uses_it(self):
        text = "\n".join(line for _, line in code_lines())
        self.assertEqual(text.count('--src "$ENGINE_SRC"'), 3, "check_disabled_features_exist, check_feature_names, list_country_features")
        self.assertIn('"$ENGINE_SRC/testing/variations/fieldtrial_testing_config.json"', text)
        self.assertIn('ENGINE_OVERLAY="$(git -C "$ENGINE_SRC" rev-parse HEAD)"', text)
        self.assertIn('\nOVERLAY="$ENGINE_OVERLAY"\n', text, "the stamp is the checked overlay")
        self.assertIn('BUILT_OVERLAY="$(cat "$OUT/rearc-engine-overlay" 2>/dev/null)"', text)
        self.assertIn('[[ "$BUILT_OVERLAY" == "$ENGINE_OVERLAY" ]]', text)
        self.assertIn('REARC_ENGINE_BRIDGE="${REARC_ENGINE_BRIDGE:-$ENGINE_SRC/chrome/browser/rearc_bridge}"', text)


if __name__ == "__main__":
    unittest.main()
