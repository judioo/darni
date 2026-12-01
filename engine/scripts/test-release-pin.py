import importlib.util
from pathlib import Path
import tempfile
import unittest

spec = importlib.util.spec_from_file_location("gate", Path(__file__).with_name("check-release-pin.py"))
gate = importlib.util.module_from_spec(spec)
spec.loader.exec_module(gate)


class ReleasePinTests(unittest.TestCase):
    def releases(self):
        return {c: [{"channel": c, "platform": "Mac", "version": v}] for c, v in (
            ("Stable", "157.0.8103.51"), ("Extended", "156.0.8078.96"))}

    def test_latest_extended_is_supported(self):
        gate.check("156.0.8078.96", self.releases())

    def test_security_patch_behind_fails(self):
        with self.assertRaises(ValueError):
            gate.check("156.0.8078.88", self.releases())

    def test_unsupported_milestone_fails(self):
        with self.assertRaises(ValueError):
            gate.check("155.0.8000.999", self.releases())

    def test_latest_stable_is_supported(self):
        gate.check("157.0.8103.51", self.releases())

    def test_missing_or_wrong_platform_fails_closed(self):
        for entries in ([], [{"channel": "Extended", "platform": "Windows", "version": "156.0.8078.96"}]):
            releases = self.releases()
            releases["Extended"] = entries
            with self.assertRaises(ValueError):
                gate.check("156.0.8078.96", releases)

    def test_numeric_version_comparison(self):
        with self.assertRaises(ValueError):
            gate.check("156.0.8078.9", self.releases())


UP = "8a44651c0bbcd79d9909d1f78a5a920659220fdb"
PATCH = "security/015-x.patch"


class AheadOfStableTests(unittest.TestCase):
    """Rule 2 (security PIN-159 Addendum 11 and 12): a pin ahead of Mac Stable and Extended
    passes only with a fix check that locates every change of their newest releases."""

    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.engine = Path(self.tmp.name) / "engine"
        (self.engine / "patches/security").mkdir(parents=True)
        (self.engine / "patches/series").write_text(f"tab/001-a.patch\n{PATCH} # a pick\n")
        (self.engine / "patches" / PATCH).write_text(f"From: x\nSubject: y\n\nUpstream-Commit: {UP}\n---\ndiff --git a/f b/f\n")
        self.obj = Path(self.tmp.name) / "obj"
        (self.obj / "third_party/blink/renderer/core/core").mkdir(parents=True)
        (self.obj / "third_party/blink/renderer/core/core/compiled.o").write_text("")
        self.check = self.engine / "pin-fix-check/159.0.8154.56.txt"
        self.check.parent.mkdir()

    def tearDown(self):
        self.tmp.cleanup()

    def releases(self, stable_time=1796154235205, beta="159.0.8154.33"):
        entry = lambda c, v, t: {"channel": c, "platform": "Mac", "version": v, "time": t}
        return {"Stable": [entry("Stable", "158.0.8127.108", stable_time), entry("Stable", "159.0.8154.34", 1795545167645)],
                "Extended": [entry("Extended", "156.0.8078.129", 1796154228516)],
                "Beta": [entry("Beta", beta, 1795543585169)], "Dev": [], "Canary": []}

    def write(self, lines, written="2026-12-01T23:00:00Z", m158=None):
        changes = [l for l in lines if l.startswith("change: M158")]
        self.check.write_text("\n".join([
            "pin: 159.0.8154.56", f"written: {written}",
            "covers: Stable 158.0.8127.108 a since 158.0.8127.90",
            "covers: Extended 156.0.8078.129 b since 156.0.8078.114",
            f"range: M158 a ^b count {len(changes) if m158 is None else m158}",
            "range: M156 c ^d count 1",
            "change: M156 " + "d" * 40 + " | in the pin | main@{#1} " + "e" * 40 + " | a fix",
        ] + lines) + "\n")

    def ahead(self, pin="159.0.8154.56", releases=None):
        gate.check_ahead(pin, releases or self.releases(), self.check, engine=self.engine, obj=self.obj)

    def test_1_changes_in_the_pin_pass(self):
        self.write(["change: M158 " + "1" * 40 + " | in the pin | M159-pick " + "2" * 40 + " of " + "3" * 40 + " | a fix"])
        self.ahead()

    def test_2_a_matching_overlay_header_passes(self):
        self.write([f"change: M158 {'1' * 40} | overlay patch {PATCH} | upstream {UP} | a pick"])
        self.ahead()

    def test_3_a_mismatched_overlay_hash_fails(self):
        self.write([f"change: M158 {'1' * 40} | overlay patch {PATCH} | upstream {'f' * 40} | a pick"])
        with self.assertRaisesRegex(ValueError, "Upstream-Commit"):
            self.ahead()
        self.write([f"change: M158 {'1' * 40} | overlay patch security/016-not-in-series.patch | upstream {UP} | a pick"])
        with self.assertRaisesRegex(ValueError, "not in engine/patches/series"):
            self.ahead()

    def test_4_no_evidence_fails(self):
        for line in ["change: M158 " + "1" * 40 + " | in the pin |  | a fix",
                     "change: M158 " + "1" * 40 + " | not in the Mac build | it is not | a fix",
                     # a source the release build compiles
                     "change: M158 " + "1" * 40 + " | not in the Mac build | third_party/blink/renderer/core/x/compiled.cc (no .o in obj/) | a fix",
                     # a shipped path called a test
                     "change: M158 " + "1" * 40 + " | not shipped code | content/browser/frame.cc (not shipped) | a fix",
                     "change: M158 " + "1" * 40 + " | reviewed by hand | trust me. approved: NONE YET | a fix",
                     "change: M158 " + "1" * 40 + " | MISSING | orig none | a fix"]:
            self.write([line])
            with self.assertRaises(ValueError, msg=line):
                self.ahead()
        self.write(["change: M158 " + "1" * 40 + " | not in the Mac build | chrome/browser/x_win.cc (path the Mac build never compiles); "
                    "third_party/blink/renderer/core/never.cc (no .o in obj/) | a fix"])
        self.ahead()

    def test_no_code_is_only_translations_versions_and_build_profiles(self):
        # Security PIN-159 addendum 13 item 2: an unanchored "/profiles/" took Chromium's profile code.
        self.write(["change: M158 " + "1" * 40 + " | no code | chrome/browser/profiles/profile_impl.cc (no code) | a change"])
        with self.assertRaisesRegex(ValueError, "is code"):
            self.ahead()
        self.write(["change: M158 " + "1" * 40 + " | no code | chrome/app/resources/generated_resources_ca.xtb (no code); "
                    "chromeos/profiles/atom.afdo.newest.txt (no code); chrome/build/mac-arm.pgo.txt (no code); chrome/VERSION (no code) | a roll"])
        self.ahead()

    def test_a_sub_project_version_commit_is_named_by_its_subject(self):
        # Security PIN-159 addendum 13 item 3: the evidence text alone does not make a version commit.
        def sub(subject):
            text = self.check.read_text().replace("range: M156 c ^d count 1", "range: M156 c ^d count 1\nsub-range: v8 M158_a..b count 1")
            self.check.write_text(text + f"sub: v8 M158_a..b {'4' * 40} | no code | version number commit of the sub-project's release branch | {subject}\n")
        self.write(["change: M158 " + "1" * 40 + " | in the pin | main@{#1} x | a fix"])
        sub("Version 15.9.130.12")
        self.ahead()
        self.write(["change: M158 " + "1" * 40 + " | in the pin | main@{#1} x | a fix"])
        sub("[runtime] Fix a use-after-free")
        with self.assertRaisesRegex(ValueError, "not a version number commit"):
            self.ahead()

    def test_5_a_missing_line_fails(self):
        self.write(["change: M158 " + "1" * 40 + " | in the pin | main@{#1} x | a fix"], m158=2)
        with self.assertRaisesRegex(ValueError, "counts"):
            self.ahead()

    def test_6_a_stale_file_fails(self):
        line = ["change: M158 " + "1" * 40 + " | in the pin | main@{#1} x | a fix"]
        self.write(line, written="2026-12-01T19:00:00Z")  # before the 12-01 19:43 UTC release
        with self.assertRaisesRegex(ValueError, "stale"):
            self.ahead()
        self.write(line)
        later = self.releases()
        later["Stable"].append({"channel": "Stable", "platform": "Mac", "version": "158.0.8127.120", "time": 1796500000000})
        with self.assertRaisesRegex(ValueError, "stale"):
            self.ahead(releases=later)

    def test_a_pin_behind_its_own_milestone_fails(self):
        self.write(["change: M158 " + "1" * 40 + " | in the pin | main@{#1} x | a fix"])
        with self.assertRaisesRegex(ValueError, "newer than the pin"):
            self.ahead(releases=self.releases(beta="159.0.8154.60"))
        with self.assertRaisesRegex(ValueError, "for 159.0.8154.56"):
            self.ahead(pin="159.0.8154.57")

    def test_a_pin_on_a_stable_milestone_is_not_rule_2(self):
        self.write(["change: M158 " + "1" * 40 + " | in the pin | main@{#1} x | a fix"])
        with self.assertRaisesRegex(ValueError, "ahead"):
            self.ahead(pin="158.0.8127.108")

    def test_no_fix_check_fails(self):
        with self.assertRaisesRegex(ValueError, "no fix check"):
            self.ahead()


if __name__ == "__main__":
    unittest.main()
