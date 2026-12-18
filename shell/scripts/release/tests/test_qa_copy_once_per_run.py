"""One ad-hoc QA copy per run of each engine check release.sh starts, and none inside a watched
step (security, 2026-12-14: the addendum "Gatekeeper's Verifying panel" in
MERGE-eae75a852..4dbef5db2-pt-01-prompt-window-guard.md, (ii)).

macOS assesses every fresh ad-hoc copy at its first start (syspolicyd, "GK evaluateScanResult")
and CoreServicesUIAgent shows its "Verifying…" progress panel for it: an untitled window, about
400x70, that can stay in the window list off screen. To the prompt watch
(prompt-window-watch.py) that is a prompt owner's new window, and a strict step-end compare in
release.sh stops the run on it (77). What keeps the panel out of those compares:

  1. a check makes ONE copy per run and starts it as often as it needs, each start on its own
     profile, so there is one assessment per check and not one per launch;
  2. every check that makes a QA copy runs BEFORE release.sh's first look at the windows, which
     is taken just before the first start of the bundle. A panel such a check leaves is then in
     the first look (a known window) or gone, never a new window at a step's end.

Nothing here starts an engine: the scripts are read, and check-no-ai-components.py's `main` runs
with the launcher's copy and the probe replaced."""
import ast
import importlib.util
from pathlib import Path
import re
import tempfile
import unittest
from unittest import mock

HERE = Path(__file__).resolve().parent
SCRIPTS = HERE.parents[1]
REPO = SCRIPTS.parents[1]
RELEASE = SCRIPTS / "release.sh"
NO_AI = SCRIPTS / "release/check-no-ai-components.py"
AUTOFILL = SCRIPTS / "check-autofill-server-egress.py"
PRECONNECT = SCRIPTS / "check-search-preconnect-egress.py"
COMPONENTS = SCRIPTS / "check-component-update-egress.py"
SWIFT = SCRIPTS.parent / "Sources/ReArc/Engine/ChromiumLaunchArguments.swift"
# The checks release.sh starts that make a QA copy (engine_probe.qa_copy), by the name release.sh
# calls them with. A new one is added here once it is known to make one copy per run.
QA_COPY_CHECKS = {
    "scripts/release/check-no-ai-components.py",
    "scripts/check-autofill-server-egress.py",
    "scripts/check-search-preconnect-egress.py",
    "scripts/check-component-update-egress.py",
    "engine/tests/run_c_abi.py",
}
COPY_MAKER = re.compile(r"engine_probe\.qa_copy\(|\bqa_engine\(|engine_probe(?:\.py)?\"? +copy\b|\"\$ENGINE_PROBE\" copy\b")


def load(name, path):
    spec = importlib.util.spec_from_file_location(name, path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def code_lines(text):
    """release.sh without its comment lines, each line with its offset in the file."""
    offset = 0
    for line in text.splitlines(keepends=True):
        if not line.lstrip().startswith("#"):
            yield offset, line
        offset += len(line)


def started_scripts(text):
    """{script as release.sh names it: offset of its first start}, comments left out."""
    found = {}
    for offset, line in code_lines(text):
        for match in re.finditer(r"\"\$(?:SHELL_DIR|LIVE_SHELL|REPO)/((?:scripts|engine)/[\w./-]+\.(?:py|sh))\"", line):
            found.setdefault(match.group(1), offset + match.start())
    return found


def source_of(name):
    path = (SCRIPTS.parent if name.startswith("scripts/") else REPO) / name
    return path.read_text(encoding="utf-8") if path.is_file() else ""


def first_look_offset(text):
    """Where release.sh first takes the look: the first call of prompt_watch_begin (not its definition)."""
    for offset, line in code_lines(text):
        if re.match(r"\s*prompt_watch_begin \"", line):
            return offset
    raise AssertionError("release.sh takes no first look (prompt_watch_begin)")


def late_copy_makers(text):
    """The scripts this release.sh starts at or after its first look that make a QA copy."""
    look = first_look_offset(text)
    late = set()
    for offset, line in code_lines(text):
        if offset < look:
            continue
        for match in re.finditer(r"/((?:scripts|engine)/[\w./-]+\.(?:py|sh))\"", line):
            if COPY_MAKER.search(source_of(match.group(1))):
                late.add(match.group(1))
    return sorted(late)


def calls(tree, name):
    """Every call of `<anything>.name(…)` or `name(…)` in the tree, with the loops around it."""
    found = []

    def walk(node, loops):
        if isinstance(node, ast.Call):
            target = node.func
            called = target.attr if isinstance(target, ast.Attribute) else getattr(target, "id", None)
            if called == name:
                found.append((node, loops))
        inner = loops + 1 if isinstance(node, (ast.For, ast.While, ast.AsyncFor, ast.ListComp, ast.GeneratorExp, ast.SetComp, ast.DictComp)) else loops
        for child in ast.iter_child_nodes(node):
            walk(child, inner)

    walk(tree, 0)
    return found


class OneCopyPerRunTests(unittest.TestCase):
    def test_the_no_ai_check_makes_one_copy_and_probes_that_copy(self):
        check = load("check_no_ai_components_once", NO_AI)
        made, probed, cleaned = [], [], []
        with tempfile.TemporaryDirectory() as folder:
            app = Path(folder) / "Chromium.app"
            (app / "Contents").mkdir(parents=True)
            (app / "Contents/Info.plist").write_text("")
            scratch = Path(folder) / "scratch"
            scratch.mkdir()

            def qa_copy(source, into, name):
                made.append((Path(source), Path(into), name))
                return Path(into) / "Chromium.app"

            def probe(engine, where, source, wait):
                probed.append((Path(engine), Path(where)))
                return {}

            with mock.patch.object(check.engine_probe, "scratch", lambda name: scratch), \
                    mock.patch.object(check.engine_probe, "qa_copy", qa_copy), \
                    mock.patch.object(check.engine_probe, "cleanup", lambda where, keep=False: cleaned.append(Path(where))), \
                    mock.patch.object(check, "probe", probe), \
                    mock.patch("sys.stdout"), mock.patch("sys.stderr"):
                status = check.main(["--engine-app", str(app), "--swift", str(SWIFT)])
        self.assertEqual(status, 1, "empty results are a failure of the gate, not a pass")
        self.assertEqual(made, [(app, scratch, check.QA_NAME)], "one ad-hoc copy per run")
        self.assertEqual(probed, [(scratch / "Chromium.app", scratch)], "the probe starts that copy, in the run's scratch folder")
        self.assertEqual(cleaned, [scratch], "and the run removes it")

    def test_the_no_ai_check_starts_its_copy_once(self):
        # One launch answers every question (six pages in one engine): no second start, so no
        # second copy is ever wanted. A second launch belongs on the same copy, with its own profile.
        tree = ast.parse(NO_AI.read_text(encoding="utf-8"))
        self.assertEqual([loops for _, loops in calls(tree, "qa_copy")], [0])
        self.assertEqual([loops for _, loops in calls(tree, "Popen")], [0])

    def test_the_autofill_check_makes_one_copy_for_both_launches(self):
        text = AUTOFILL.read_text(encoding="utf-8")
        tree = ast.parse(text)
        self.assertEqual([loops for _, loops in calls(tree, "qa_copy")], [0], "one copy, made outside every loop")
        # Both launches (the shell's lists, and the control) are `run(name, copy, scratch, …)`: the
        # one copy, and a folder per launch for its profile.
        self.assertIn("run(name, copy, scratch, server.server_address[1], options.seconds, source, drop)", text)
        self.assertIn('engine_probe.command(copy, os.path.join(folder, "profile"), [', text)
        self.assertIn("folder = os.path.join(scratch, name)", text)

    def test_the_search_preconnect_check_makes_one_copy_for_both_launches(self):
        text = PRECONNECT.read_text(encoding="utf-8")
        tree = ast.parse(text)
        self.assertEqual([loops for _, loops in calls(tree, "qa_copy")], [0], "one copy, made outside every loop")
        # Both launches are the Autofill check's `run(name, copy, scratch, …)` on that one copy,
        # each in its own folder of the scratch folder (the test above).
        self.assertIn("egress.run(name, copy, scratch, server.server_address[1], options.seconds, source, drop,", text)
        self.assertNotIn("Popen", text)

    def test_the_component_update_check_makes_one_copy_for_its_one_launch(self):
        # Security NA-02 and NA-05: one headless launch on one copy, kept in --scratch for --reuse.
        text = COMPONENTS.read_text(encoding="utf-8")
        tree = ast.parse(text)
        self.assertEqual([loops for _, loops in calls(tree, "qa_copy")], [0], "one copy, made outside every loop")
        self.assertIn("engine_probe.command(copy, profile, [", text)
        self.assertEqual(text.count("subprocess.Popen("), 1, "one launch")

    def test_no_python_check_under_scripts_makes_a_copy_in_a_loop(self):
        for path in sorted(SCRIPTS.rglob("*.py")):
            if "tests" in path.parts:
                continue
            text = path.read_text(encoding="utf-8")
            if "qa_copy" not in text:
                continue
            with self.subTest(script=path.name):
                looped = [node.lineno for node, loops in calls(ast.parse(text), "qa_copy") if loops]
                self.assertEqual(looped, [], "a copy per turn of a loop is an assessment (and a panel) per turn")


class BeforeTheFirstLookTests(unittest.TestCase):
    def setUp(self):
        self.release = RELEASE.read_text(encoding="utf-8")
        self.started = started_scripts(self.release)

    def test_the_reader_finds_what_release_starts(self):
        for name in ("scripts/release/check-no-ai-components.py", "scripts/check-launch.sh", "scripts/release/check-upgrade.sh",
                     "scripts/release/check-upgrade-data.py", "scripts/release/check-safe-browsing-lists.sh",
                     "engine/tests/run_c_abi.py"):
            self.assertIn(name, self.started)
        self.assertGreater(len(self.started), 15)

    def test_the_copy_makers_are_the_reviewed_ones(self):
        makers = {name for name in self.started if COPY_MAKER.search(source_of(name))}
        self.assertEqual(makers, QA_COPY_CHECKS,
                         "a check release.sh starts makes a QA copy and is not in QA_COPY_CHECKS (or one no longer does)")

    def test_every_copy_maker_runs_before_the_first_look(self):
        # After the first look every start is inside a watched step or between two of them: a
        # copy made there would have its Verifying panel be a new window at a step-end compare.
        self.assertEqual(late_copy_makers(self.release), [])

    def test_the_watched_steps_are_read(self):
        look = first_look_offset(self.release)
        end = max(offset for offset, line in code_lines(self.release) if re.match(r"prompt_watch_end\s*$", line))
        self.assertLess(look, end)
        watched = {name for name, _ in self.started.items()
                   if any(look <= offset < end and "/" + name + '"' in line for offset, line in code_lines(self.release))}
        for name in ("scripts/check-launch.sh", "scripts/release/check-safe-browsing-lists.sh",
                     "scripts/release/check-upgrade.sh", "scripts/release/check-upgrade-data.py"):
            self.assertIn(name, watched)

    def test_a_copy_maker_moved_into_a_watched_step_is_caught(self):
        # The same reading on a release.sh with the no-AI check moved to the upgrade check.
        line = next(line for _, line in code_lines(self.release) if "check-no-ai-components.py" in line)
        marker = '    prompt_watch_check "upgrade check"'
        self.assertIn(marker, self.release)
        moved = self.release.replace(line, "", 1).replace(marker, line + marker, 1)
        self.assertEqual(late_copy_makers(moved), ["scripts/release/check-no-ai-components.py"])
        # And a copy a watched script would make itself (the launcher's `copy` from bash).
        self.assertTrue(COPY_MAKER.search('COPY="$(python3 -I "$ENGINE_PROBE" copy --app "$ENGINE_APP" --name x --into "$SCRATCH")"'))
        self.assertTrue(COPY_MAKER.search("copy = str(engine_probe.qa_copy(app, scratch, QA_NAME))"))
        self.assertFalse(COPY_MAKER.search("if not engine_probe.is_qa_copy(copy):"))


if __name__ == "__main__":
    unittest.main()
