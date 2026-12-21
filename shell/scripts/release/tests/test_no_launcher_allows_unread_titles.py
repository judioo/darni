"""No release or QA launcher passes `--allow-unread-titles` to prompt-window-watch.py (security
MERGE-eae75a852..4dbef5db2-pt-01-prompt-window-guard.md, ruling (c)).

With that option the watch checks windows by owner alone and the title rule (Darni, ReArc)
checks nothing. It may stay as an option of the tool, for a person at the keyboard. No script
may pass it: a look that cannot read titles must stop the run.

Three things are held here:

- every file of this checkout that git tracks, and every file in it that is new and not
  ignored, names the option nowhere, except the watch itself, its tests and Markdown records;
- the launchers in `shell/dist` (untracked, one folder per QA or clip run), in this checkout and
  in the main checkout a worktree belongs to, when such a folder is there to read;
- the watch takes the option from its command line only: no variable in the environment
  switches it on.

Read-only: files are read, nothing is run but git."""
import os
from pathlib import Path
import re
import subprocess
import tempfile
import unittest

import window_fakes

import git_isolation  # first: no GIT_DIR or the like reaches any git these tests run

OPTION = "--allow-unread-titles"
REPO = Path(__file__).resolve().parents[4]
# The watch, and the tests that run it with the option or name it.
ALLOWED = {
    "shell/scripts/release/prompt-window-watch.py",
    "shell/scripts/release/tests/test_prompt_window_watch.py",
    "shell/scripts/release/tests/test_no_launcher_allows_unread_titles.py",
    "shell/scripts/release/tests/test_qa_start_guard.py",
}
# A record says what the option is; it starts nothing.
RECORDS = (".md",)
# What a launcher in shell/dist is written in; a file with no ending is read too (`wl`, `go`).
LAUNCHER_ENDINGS = ("", ".sh", ".zsh", ".bash", ".command", ".py")
# Never looked into: app bundles and their like, a staged copy of the tracked scripts, build output.
PRUNED_NAMES = {".git", ".release-src", "__pycache__", "node_modules", "symbols"}
PRUNED_ENDINGS = (".app", ".bundle", ".dSYM", ".framework", ".xcarchive")
SIZE_LIMIT = 2 * 1024 * 1024


def lines_naming_the_option(path):
    """["LINE: text"] of a file's lines that name the option; [] for a file that cannot be read."""
    try:
        if path.stat().st_size > SIZE_LIMIT:
            return []
        data = path.read_bytes()
    except OSError:
        return []
    if OPTION.encode() not in data:
        return []
    return [f"{number}: {line.strip()[:160]}" for number, line in enumerate(data.decode("utf-8", "replace").splitlines(), 1)
            if OPTION in line]


def git_top(folder):
    result = git_isolation.run(["git", "-C", str(folder), "rev-parse", "--show-toplevel"], capture_output=True, text=True)
    return Path(result.stdout.strip()).resolve() if result.returncode == 0 and result.stdout.strip() else None


def files_of_the_checkout(repo):
    """Every file git tracks in `repo` and every new file it does not ignore, as paths from its top;
    None when `repo` is not the top of a checkout (an exported copy)."""
    if git_top(repo) != Path(repo).resolve():
        return None
    listed = git_isolation.run(["git", "-C", str(repo), "ls-files", "-z", "--cached", "--others", "--exclude-standard"],
                            capture_output=True, check=True)
    return [name for name in listed.stdout.decode("utf-8", "surrogateescape").split("\0") if name]


def walked_files(root, endings=None):
    """Paths from `root` of the files under it, pruned folders left out; only `endings` when given."""
    found = []
    for folder, folders, files in os.walk(root):
        folders[:] = [name for name in folders if name not in PRUNED_NAMES and not name.endswith(PRUNED_ENDINGS)]
        for name in files:
            if endings is None or os.path.splitext(name)[1] in endings:
                found.append(os.path.relpath(os.path.join(folder, name), root))
    return found


def uses(root, names, allowed=frozenset()):
    """["path:LINE: text"] for each line that names the option in a file that may not."""
    found = []
    for name in sorted(names):
        if name in allowed or name.endswith(RECORDS):
            continue
        found += [f"{name}:{line}" for line in lines_naming_the_option(Path(root) / name)]
    return found


def main_checkout(repo):
    """The checkout a worktree belongs to (where shell/dist is kept), or None."""
    result = git_isolation.run(["git", "-C", str(repo), "rev-parse", "--path-format=absolute", "--git-common-dir"],
                            capture_output=True, text=True)
    common = Path(result.stdout.strip()) if result.returncode == 0 and result.stdout.strip() else None
    return common.parent.resolve() if common and common.name == ".git" else None


class NoLauncherAllowsUnreadTitles(unittest.TestCase):
    def test_no_tracked_or_new_file_passes_the_option(self):
        names = files_of_the_checkout(REPO)
        if names is None:
            # An exported copy of the scripts: every file in it is read.
            names = walked_files(REPO)
        self.assertGreater(len(names), 20, "the scripts were found")
        for must in ["release.sh", "check-launch.sh", "bench.sh", "release/qa-start-guard.sh", "release/check-upgrade.sh",
                     "release/check-safe-browsing-lists.sh", "release/check-upgrade-data.py", "release/check-rename-update.sh",
                     "release/screen-run-guard.sh", "release/qa-send-link.sh", "release/prompt-window-watch.py"]:
            if (REPO / "shell" / "scripts" / must).exists():
                self.assertIn(f"shell/scripts/{must}", names, "a script that starts a copy is among the files read")
        self.assertIn("shell/scripts/release/prompt-window-watch.py", names)
        found = uses(REPO, names, ALLOWED)
        self.assertEqual(found, [], f"{OPTION} is passed or named outside the watch and its tests: a look that cannot read "
                                    "titles must stop the run (security PT-01, ruling (c))")

    def test_the_option_is_there_to_be_found(self):
        # The pin above is no pin if the option had another name: the watch itself still takes this one.
        watch = lines_naming_the_option(REPO / "shell" / "scripts" / "release" / "prompt-window-watch.py")
        self.assertTrue(any(f'add_argument("{OPTION}", action="store_true")' in line for line in watch), watch)

    def test_no_launcher_in_shell_dist_passes_the_option(self):
        folders = []
        for checkout in [REPO, main_checkout(REPO)]:
            dist = checkout / "shell" / "dist" if checkout else None
            if dist and dist.is_dir() and os.access(dist, os.R_OK | os.X_OK) and dist.resolve() not in folders:
                folders.append(dist.resolve())
        if not folders:
            self.skipTest("no shell/dist to read, here or in the main checkout")
        for dist in folders:
            names = walked_files(dist, LAUNCHER_ENDINGS)
            found = uses(dist, names)
            self.assertEqual(found, [], f"a launcher in {dist} passes {OPTION} (security PT-01, ruling (c)); take it out, or stop "
                                        "the run when titles cannot be read")

    def test_the_watch_takes_the_option_from_its_command_line_only(self):
        source = window_fakes.WATCH.read_text()
        # The whole of what the watch reads from its environment: the made-up window list, for tests,
        # and whether a first look is there already (reexec_under_watch). Neither is the option.
        read = re.findall(r"os\.environ\.get\(([^)]*)\)|os\.environ\[([^\]]*)\]|os\.getenv\(([^)]*)\)", source)
        self.assertEqual([next(filter(None, groups)) for groups in read], ["ENVIRONMENT_FAKE", "ENVIRONMENT_LOOK"])
        self.assertEqual(re.findall(r'^ENVIRONMENT_\w+ = "(\w+)"$', source, re.M), ["DARNI_PROMPT_WATCH", "DARNI_WINDOW_LIST_FILE"])
        # It is one flag of the command line, read by the looks, and set nowhere else.
        self.assertEqual(source.count(f'sub.add_argument("{OPTION}", action="store_true")'), 1)
        self.assertEqual(re.findall(r"allow_unread_titles\s*=[^=]", source), [], "nothing sets it but the command line")
        # Every look is given the command line's flag, or the flag its caller was given: never a plain yes.
        looks = re.findall(r"\btake\((.*?)\)", source)
        self.assertGreaterEqual(len(looks), 4)
        self.assertEqual(set(looks), {"allow_unread_titles", "arguments.allow_unread_titles"})
        compares = re.findall(r"\bcompare\((.*?)\)", source)
        self.assertEqual({call.rsplit(", ", 1)[-1] for call in compares}, {"allow_unread_titles", "arguments.allow_unread_titles"})


class TheReaders(unittest.TestCase):
    """The pin's own readers find a launcher that passes the option, so an empty result means none does."""

    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(prefix="darni-option-pin-")
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name).resolve()

    def write(self, name, text):
        path = self.root / name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(text)

    def launchers(self):
        watch = "python3 -I scripts/release/prompt-window-watch.py"
        self.write("shell/scripts/release.sh", f"#!/bin/bash\n{watch} snapshot --out look.json\n")
        self.write("shell/scripts/nightly.sh", f"#!/bin/bash\necho start\n{watch} snapshot --out look.json {OPTION}\n")
        self.write("shell/scripts/release/prompt-window-watch.py", f'sub.add_argument("{OPTION}")\n')
        self.write("docs/releases/next/record.md", f"`{OPTION}` runs the owner rule alone.\n")
        self.write("tools/go", f"#!/bin/zsh\nwatch compare --before look.json {OPTION}\n")
        self.write("tools/Darni.app/Contents/Resources/help.sh", f"{OPTION}\n")
        self.write("tools/.release-src/shell/scripts/x.sh", f"{OPTION}\n")
        self.write("tools/notes.txt", f"{OPTION}\n")

    def test_a_walk_finds_the_launchers_that_pass_it(self):
        self.launchers()
        allowed = {"shell/scripts/release/prompt-window-watch.py"}
        self.assertEqual(uses(self.root, walked_files(self.root), allowed),
                         [f"shell/scripts/nightly.sh:3: python3 -I scripts/release/prompt-window-watch.py snapshot --out look.json {OPTION}",
                          f"tools/go:2: watch compare --before look.json {OPTION}", f"tools/notes.txt:1: {OPTION}"])
        # A launcher folder: scripts and files with no ending; bundles and the staged copy are not looked into.
        self.assertEqual(uses(self.root / "tools", walked_files(self.root / "tools", LAUNCHER_ENDINGS)),
                         [f"go:2: watch compare --before look.json {OPTION}"])

    def test_a_checkout_gives_its_tracked_files_and_its_new_ones(self):
        self.launchers()
        self.assertIsNone(files_of_the_checkout(self.root), "no checkout yet")
        git = ["git", "-C", str(self.root), "-c", "user.name=t", "-c", "user.email=t@example.invalid"]
        git_isolation.run([*git, "init", "-q"], check=True, capture_output=True)
        self.write(".gitignore", "tools/Darni.app/\ntools/.release-src/\n")
        git_isolation.run([*git, "add", "shell", "docs", ".gitignore"], check=True, capture_output=True)
        git_isolation.run([*git, "commit", "-q", "-m", "fixture"], check=True, capture_output=True)
        names = files_of_the_checkout(self.root)
        self.assertIn("shell/scripts/nightly.sh", names, "tracked")
        self.assertIn("tools/go", names, "new, not ignored")
        self.assertNotIn("tools/Darni.app/Contents/Resources/help.sh", names, "ignored")
        found = uses(self.root, names, {"shell/scripts/release/prompt-window-watch.py"})
        self.assertEqual([line.split(":")[0] for line in found], ["shell/scripts/nightly.sh", "tools/go", "tools/notes.txt"])
        self.assertIsNone(files_of_the_checkout(self.root / "shell"), "a folder inside a checkout is not its top")


if __name__ == "__main__":
    unittest.main()
