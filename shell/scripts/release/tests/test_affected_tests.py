"""scripts/affected-tests.sh on a made-up repository laid out like this one: which swift test
filters and release-script test modules a change maps to, when it says FULL SUITE NEEDED, and
--run through heavy-job.sh with a stub `swift` (nothing is built). The lock is a temporary path."""
import os
from pathlib import Path
import re
import shutil
import subprocess
import tempfile
import textwrap
import unittest

import git_isolation  # first: no GIT_DIR or the like reaches any git these tests run

SCRIPTS = Path(__file__).resolve().parents[2]

FILES = {
    "shell/Package.swift": "// swift-tools-version: 5.10\n",
    "shell/Package.resolved": '{ "pins": ["sparkle"] }\n',
    "shell/Sources/SidebarModel/Tab.swift": "public struct Tab {}\n",
    "shell/Sources/SidebarModel/LexoRank.swift": "public enum LexoRank {}\n",
    "shell/Sources/ReArc/Capture/CaptureMenu.swift": "struct CaptureMenu {}\nfinal class CaptureMenuModel {}\n",
    "shell/Sources/ReArc/BrowserViewModel+Sidebar.swift": "extension BrowserViewModel { func toggleSidebar() {} }\n",
    "shell/Sources/ReArc/Lonely.swift": "struct LonelyView {}\n",
    "shell/Sources/ReArc/Chromium/ChromiumThing.swift": "// The engine side.\n#if REARC_CHROMIUM\nimport ReArcEngine\nstruct ChromiumThing {}\n#endif\n",
    "shell/Sources/ReArc/Printing/Printer.swift": "struct Printer {}\n#if REARC_CHROMIUM\nimport ReArcEngine\n#endif\n",
    "shell/Sources/ReArc/Resources/Reader/Readability.js": "// js\n",
    "shell/Sources/Onboarding/Sunrise.swift": "public struct Sunrise {}\n",
    "shell/Tests/ReArcTests/CaptureMenuTests.swift": "import XCTest\n@testable import ReArc\n\n@MainActor\nfinal class CaptureMenuTests: XCTestCase {\n    func testOne() { _ = CaptureMenu() }\n    func testTwo() {}\n}\n",
    "shell/Tests/ReArcTests/CaptureModelUseTests.swift": "import XCTest\n\nfinal class ModelUseTests: ShellTestCase {\n    func testIt() { _ = CaptureMenuModel() }\n}\n",
    "shell/Tests/ReArcTests/ShellTestCase.swift": "import XCTest\n\nclass ShellTestCase: XCTestCase {}\nfinal class HelperThing {}\n",
    "shell/Tests/ReArcTests/SidebarShellTests.swift": "import XCTest\n\nfinal class SidebarShellTests: XCTestCase {\n    func testToggle() {}\n}\n",
    "shell/Tests/ReArcTests/TabRowTests.swift": "import Testing\n\n@MainActor\nstruct TabRowTests {\n    @Test func row() { _ = Tab() }\n}\n",
    "shell/Tests/ReArcTests/Fixtures/page.html": "<p>\n",
    "shell/Tests/SidebarModelTests/TabTests.swift": "import XCTest\n\nfinal class TabTests: XCTestCase {\n    func testTab() { _ = Tab() }\n}\n",
    "shell/Tests/OnboardingTests/SunriseTests.swift": "import XCTest\n\nfinal class SunriseTests: XCTestCase {\n    func testSun() {}\n}\n",
    "shell/scripts/foo-check.sh": "#!/bin/sh\n",
    "shell/scripts/lonely.sh": "#!/bin/sh\n",
    "shell/scripts/release/bar.py": "x = 1\n",
    "shell/scripts/release/unnamed.sh": "#!/bin/sh\n",
    "shell/scripts/release/tests/fakes.py": "FAKE = 1\n",
    "shell/scripts/release/tests/test_foo_check.py": 'import unittest\n\nclass T(unittest.TestCase):\n    def test_it(self):\n        self.assertIn("foo-check.sh", "runs scripts/foo-check.sh")\n',
    "shell/scripts/release/tests/test_bar.py": "import unittest\nimport fakes\nimport bar\n\nclass T(unittest.TestCase):\n    def test_it(self):\n        pass\n",
    "shell/scripts/release/tests/test_other.py": "import unittest\n\nclass T(unittest.TestCase):\n    def test_it(self):\n        pass\n",
    "docs/NOTES.md": "notes\n",
    "engine/README.md": "engine\n",
    "engine/patches/a.patch": "patch\n",
    "ios/App/View.swift": "struct V {}\n",
}


class AffectedTestsCase(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(prefix="darni-affected-")
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        self.repo = self.root / "repo"
        for path, text in FILES.items():
            self.write(path, text)
        for name in ("affected-tests.sh", "affected_tests.py", "heavy-job.sh", "package-resolved.sh"):
            shutil.copy(SCRIPTS / name, self.repo / "shell/scripts" / name)
        self.git("init", "-q", "-b", "main")
        self.git("add", ".")
        self.git("commit", "-q", "-m", "base")
        self.git("checkout", "-q", "-b", "topic")
        self.env = git_isolation.scrubbed({**os.environ, "DARNI_HEAVY_JOB_LOCK": str(self.root / "heavy.lock"), "DARNI_HEAVY_JOB_POLL": "0.05"})
        self.env.pop("DARNI_HEAVY_JOB_HELD", None)

    def write(self, path, text):
        target = self.repo / path
        target.parent.mkdir(parents=True, exist_ok=True)
        target.write_text(text)

    def git(self, *arguments):
        return git_isolation.run(["git", "-C", str(self.repo), "-c", "user.name=t", "-c", "user.email=t@example.invalid", *arguments],
                              check=True, capture_output=True, text=True).stdout

    def change(self, *paths, commit=True):
        for path in paths:
            target = self.repo / path
            if target.exists():
                target.write_text(target.read_text() + "// changed\n")
            else:
                self.write(path, "// new\n")
        if commit:
            self.git("add", *paths)
            self.git("commit", "-q", "-m", "change")

    def affected(self, *arguments, env=None):
        return subprocess.run([str(self.repo / "shell/scripts/affected-tests.sh"), *arguments], cwd=self.repo, capture_output=True,
                              text=True, timeout=60, env={**self.env, **(env or {})})

    def lines(self, result, kind):
        return [line.split("\t")[0].split(" ", 1)[1] for line in result.stdout.splitlines() if line.startswith(kind + " ")]


class MappingTests(AffectedTestsCase):
    def test_a_rearc_source_maps_to_the_tests_named_after_it_and_those_using_its_types(self):
        self.change("shell/Sources/ReArc/Capture/CaptureMenu.swift")
        result = self.affected()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(self.lines(result, "swift"), ["ReArcTests.CaptureMenuTests/", "ReArcTests.ModelUseTests/"])
        self.assertIn("# about 3 of 7 swift tests", result.stdout)

    def test_an_extension_file_matches_by_the_part_after_the_plus(self):
        self.change("shell/Sources/ReArc/BrowserViewModel+Sidebar.swift")
        self.assertEqual(self.lines(self.affected(), "swift"), ["ReArcTests.SidebarShellTests/"])

    def test_a_rearc_source_no_test_names_runs_rearc_tests_whole(self):
        self.change("shell/Sources/ReArc/Lonely.swift")
        result = self.affected()
        self.assertEqual(self.lines(result, "swift"), ["ReArcTests."])
        self.assertIn("no test names it", result.stdout)

    def test_a_model_source_runs_its_own_target_whole_and_the_shell_tests_that_use_it(self):
        self.change("shell/Sources/SidebarModel/Tab.swift")
        result = self.affected()
        self.assertEqual(self.lines(result, "swift"), ["SidebarModelTests.", "ReArcTests.TabRowTests/"])

    def test_a_model_type_used_all_over_the_shell_tests_needs_the_full_suite(self):
        for number in range(26):
            self.write(f"shell/Tests/ReArcTests/Use{number}Tests.swift",
                       f"import XCTest\n\nfinal class Use{number}Tests: XCTestCase {{\n    func testIt() {{ _ = Tab() }}\n}}\n")
        self.git("add", ".")
        self.git("commit", "-q", "-m", "many users")
        self.git("branch", "-f", "main")
        self.change("shell/Sources/SidebarModel/Tab.swift")
        result = self.affected()
        self.assertEqual(result.returncode, 3)
        self.assertIn("FULL SUITE NEEDED: the change reaches both big targets whole (a shared model)", result.stdout)
        self.assertIn("Tab is used by 27 test files of ReArcTests", result.stdout)
        self.assertEqual(self.lines(result, "swift"), [])

    def test_onboarding_runs_its_target_whole(self):
        self.change("shell/Sources/Onboarding/Sunrise.swift")
        self.assertEqual(self.lines(self.affected(), "swift"), ["OnboardingTests."])

    def test_a_chromium_only_file_needs_the_compile_check_and_no_swift_test(self):
        self.change("shell/Sources/ReArc/Chromium/ChromiumThing.swift")
        result = self.affected()
        self.assertEqual(result.returncode, 0)
        self.assertEqual(self.lines(result, "swift"), [])
        self.assertEqual(self.lines(result, "compile"), ["REARC_CHROMIUM"])

    def test_a_file_with_some_chromium_code_gets_both(self):
        self.change("shell/Sources/ReArc/Printing/Printer.swift")
        result = self.affected()
        self.assertEqual(self.lines(result, "compile"), ["REARC_CHROMIUM"])
        self.assertEqual(self.lines(result, "swift"), ["ReArcTests."])

    def test_a_resource_runs_the_modules_tests_whole(self):
        self.change("shell/Sources/ReArc/Resources/Reader/Readability.js")
        self.assertEqual(self.lines(self.affected(), "swift"), ["ReArcTests."])

    def test_a_changed_test_file_runs_its_own_types(self):
        self.change("shell/Tests/ReArcTests/TabRowTests.swift", "shell/Tests/ReArcTests/CaptureModelUseTests.swift")
        self.assertEqual(sorted(self.lines(self.affected(), "swift")), ["ReArcTests.ModelUseTests/", "ReArcTests.TabRowTests/"])

    def test_test_support_or_a_fixture_runs_its_target_whole(self):
        self.change("shell/Tests/ReArcTests/ShellTestCase.swift")
        self.assertEqual(self.lines(self.affected(), "swift"), ["ReArcTests."])
        self.git("reset", "-q", "--hard", "main")
        self.change("shell/Tests/ReArcTests/Fixtures/page.html")
        self.assertEqual(self.lines(self.affected(), "swift"), ["ReArcTests."])

    def test_the_manifest_a_header_and_the_engine_need_the_full_suite(self):
        for path in ("shell/Package.swift", "shell/Package.resolved", "engine/patches/a.patch", "shell/Sources/ReArc/include/abi.h",
                     "shell/Sources/Unknown/Thing.swift", "Makefile"):
            with self.subTest(path):
                self.git("reset", "-q", "--hard", "main")
                self.change(path)
                result = self.affected()
                self.assertEqual(result.returncode, 3, result.stdout)
                self.assertRegex(result.stdout, rf"FULL SUITE NEEDED: {re.escape(path)}: ")

    def test_docs_and_ios_run_nothing(self):
        self.change("docs/NOTES.md", "engine/README.md", "ios/App/View.swift")
        result = self.affected()
        self.assertEqual(result.returncode, 0)
        self.assertIn("note ios/ changed: swift test does not cover the iOS apps", result.stdout)
        self.assertIn("none: no test covers this change", result.stdout)

    def test_a_deleted_source_still_maps_by_what_it_declared(self):
        self.git("rm", "-q", "shell/Sources/ReArc/Capture/CaptureMenu.swift")
        self.git("commit", "-q", "-m", "delete")
        self.assertEqual(self.lines(self.affected(), "swift"), ["ReArcTests.CaptureMenuTests/", "ReArcTests.ModelUseTests/"])

    def test_uncommitted_and_new_files_count_without_head_and_not_with_it(self):
        self.change("shell/Sources/ReArc/BrowserViewModel+Sidebar.swift", commit=False)
        self.write("shell/Tests/ReArcTests/NewThingTests.swift", "import XCTest\n\nfinal class NewThingTests: XCTestCase {\n    func testNew() {}\n}\n")
        self.assertEqual(self.lines(self.affected(), "swift"), ["ReArcTests.SidebarShellTests/", "ReArcTests.NewThingTests/"])
        self.assertEqual(self.lines(self.affected("--head", "HEAD"), "swift"), [])

    def test_head_and_base_read_another_range(self):
        self.change("shell/Sources/ReArc/BrowserViewModel+Sidebar.swift")
        head = self.git("rev-parse", "HEAD").strip()
        self.git("checkout", "-q", "main")
        result = self.affected("--head", head, "main")
        self.assertEqual(self.lines(result, "swift"), ["ReArcTests.SidebarShellTests/"])
        self.assertIn(f"# affected tests for main...{head}", result.stdout)

    # Release scripts

    def test_a_script_maps_to_the_release_tests_that_name_it(self):
        self.change("shell/scripts/foo-check.sh")
        self.assertEqual(self.lines(self.affected(), "release"), ["test_foo_check"])

    def test_a_python_script_maps_to_the_tests_that_import_it(self):
        self.change("shell/scripts/release/bar.py")
        self.assertEqual(self.lines(self.affected(), "release"), ["test_bar"])

    def test_a_shared_fake_maps_to_its_importers_and_a_test_to_itself(self):
        self.change("shell/scripts/release/tests/fakes.py", "shell/scripts/release/tests/test_other.py")
        self.assertEqual(self.lines(self.affected(), "release"), ["test_bar", "test_other"])

    def test_a_release_script_no_test_names_runs_every_release_test(self):
        self.change("shell/scripts/release/unnamed.sh")
        self.assertEqual(sorted(self.lines(self.affected(), "release")), ["test_bar", "test_foo_check", "test_other"])

    def test_another_script_no_test_names_is_a_note(self):
        self.change("shell/scripts/lonely.sh")
        result = self.affected()
        self.assertEqual(self.lines(result, "release"), [])
        self.assertIn("note shell/scripts/lonely.sh: no release-script test names it", result.stdout)


class RunTests(AffectedTestsCase):
    def setUp(self):
        super().setUp()
        self.bin = self.root / "bin"
        self.bin.mkdir()
        self.calls = self.root / "calls.txt"
        stub = self.bin / "swift"
        # A stub swift: notes its arguments and whether the lock was held, drops the pin as
        # swift test does.
        stub.write_text(textwrap.dedent(f'''\
            #!/bin/bash
            echo "swift $* held=${{DARNI_HEAVY_JOB_HELD-none}}" >> "{self.calls}"
            echo '{{}}' > Package.resolved
            exit ${{STUB_SWIFT_EXIT:-0}}
            '''))
        stub.chmod(0o755)
        check = self.repo / "shell/scripts/chromium-compile-check.sh"
        check.write_text(f'#!/bin/bash\necho "compile held=$DARNI_HEAVY_JOB_HELD" >> "{self.calls}"\n')
        check.chmod(0o755)
        self.git("add", ".")
        self.git("commit", "-q", "-m", "stub check")
        self.git("branch", "-f", "main")
        self.env["PATH"] = f"{self.bin}:{os.environ['PATH']}"

    def calls_made(self):
        return self.calls.read_text().splitlines() if self.calls.exists() else []

    def test_run_runs_exactly_the_filters_and_modules_in_one_heavy_job(self):
        self.change("shell/Sources/ReArc/Capture/CaptureMenu.swift", "shell/scripts/foo-check.sh",
                    "shell/Sources/ReArc/Chromium/ChromiumThing.swift")
        result = self.affected("--run")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual(self.calls_made(), [
            "swift test --filter ReArcTests.CaptureMenuTests/ --filter ReArcTests.ModelUseTests/ held=affected-topic",
            "compile held=affected-topic"])
        self.assertIn("Ran 1 test", result.stderr)
        self.assertEqual(self.git("status", "--porcelain"), "", "Package.resolved is put back")
        history = (self.root / "heavy.history.tsv").read_text().splitlines()
        self.assertEqual(history[1].split("\t")[0], "affected-topic")

    def test_run_fails_when_a_part_fails_and_still_runs_the_rest(self):
        self.change("shell/Sources/ReArc/Capture/CaptureMenu.swift", "shell/scripts/foo-check.sh")
        result = self.affected("--run", env={"STUB_SWIFT_EXIT": "1"})
        self.assertEqual(result.returncode, 1)
        self.assertIn("Ran 1 test", result.stderr, "the release tests ran after the swift failure")

    def test_run_runs_nothing_when_the_full_suite_is_needed(self):
        self.change("shell/Package.swift")
        result = self.affected("--run")
        self.assertEqual(result.returncode, 3)
        self.assertEqual(self.calls_made(), [])

    def test_run_detached_prints_the_await_line_and_await_gives_the_status(self):
        self.change("shell/Sources/ReArc/Capture/CaptureMenu.swift")
        log = self.root / "affected.log"
        result = self.affected("--run", "--detach", str(log), "--name", "gate", env={"STUB_SWIFT_EXIT": "4"})
        self.assertEqual(result.returncode, 0, result.stderr)
        job = re.search(r"--await (\S+)", result.stdout).group(1)
        waited = subprocess.run([str(self.repo / "shell/scripts/heavy-job.sh"), "--await", job], capture_output=True, text=True,
                                timeout=60, env=self.env)
        self.assertEqual(waited.returncode, 1, waited.stdout + waited.stderr)
        self.assertIn("swift test --filter ReArcTests.CaptureMenuTests/", self.calls.read_text())

    def test_run_refuses_head(self):
        self.change("shell/Sources/ReArc/Capture/CaptureMenu.swift")
        self.assertEqual(self.affected("--run", "--head", "HEAD").returncode, 64)


class OnThisRepositoryTests(unittest.TestCase):
    """The mapping reads this repository's real layout: the targets and a known test."""

    def test_the_real_test_targets_are_indexed(self):
        import sys
        sys.path.insert(0, str(SCRIPTS))
        try:
            import affected_tests
        finally:
            sys.path.pop(0)
        repo = SCRIPTS.parents[1]
        index = affected_tests.TestIndex(repo, "")
        self.assertTrue({"SidebarModelTests", "ReArcTests", "OnboardingTests", "ArcBenchCoreTests"} <= set(index.types))
        self.assertIn("LexoRankBetweenTests", index.types["SidebarModelTests"])
        self.assertGreater(index.total(), 4000)
        modules = (repo / "shell/Package.swift").read_text()
        for module in affected_tests.DOWNSTREAM:
            self.assertIn(f'name: "{module}"', modules, "every module the mapping knows is in Package.swift")


if __name__ == "__main__":
    unittest.main()
