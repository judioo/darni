"""The tests that cover a branch's change: the engine of scripts/affected-tests.sh (see its header).

Reads `git diff --name-status <base>...<head>` (plus the uncommitted changes when <head> is the
work tree) and maps each path to swift test filters and release-script test modules. When a path
has no clear mapping, or the change reaches so far that the filters would be the whole suite
anyway, it says FULL SUITE NEEDED instead (exit 3). Conservative on purpose: a filter too many
costs minutes, a filter too few lets a regression through to the train.
"""
from __future__ import annotations

import argparse
import os
from pathlib import Path
import re
import shlex
import subprocess
import sys

FULL = 3

# Which test targets build on which module (Package.swift). The module's own target runs whole
# when it is cheap (pure model code, or small); the downstream targets get matching classes only.
DOWNSTREAM = {
    "SidebarModel": ["ReArcTests", "OnboardingTests"],
    "Onboarding": ["ReArcTests"],
    "ReArc": [],
    "ArcBenchCore": [],
    "ArcBench": [],
    "SunrisePrototype": [],
}
OWN_WHOLE = {
    "SidebarModel": "SidebarModelTests",
    "Onboarding": "OnboardingTests",
    "ArcBenchCore": "ArcBenchCoreTests",
    "ArcBench": "ArcBenchCoreTests",
    "SunrisePrototype": "OnboardingTests",
}
# ReArc's own tests are the slow half of the suite (windows, WebKit): matching classes only, and
# the whole target when nothing matches.
OWN_CLASSES = {"ReArc": "ReArcTests"}
BIG_TARGETS = ("SidebarModelTests", "ReArcTests")   # both whole is the full suite
# A type used by more test files than this in one target is a shared model for that target.
BROAD = 25

# Paths that only a full run covers.
FULL_PATHS = [
    (re.compile(r"^shell/Package\.(swift|resolved)$"), "the package manifest"),
    (re.compile(r"\.(h|hpp|modulemap)$"), "a C header or module map (the engine's C ABI)"),
    (re.compile(r"^engine/(?!.*\.md$)"), "the engine (its patches, the rearc_bridge, the C ABI)"),
]
# Paths no test run covers: said, and skipped.
NO_TESTS = [
    (re.compile(r"(^|/)[^/]+\.md$"), None),
    (re.compile(r"^(docs|assets|brand|security|perf)/"), None),
    (re.compile(r"^(LICENSE|NOTICE)$"), None),
    (re.compile(r"^ios/"), "ios/ changed: swift test does not cover the iOS apps (build them)"),
    (re.compile(r"^shell/(cloudkit|bench)/"), None),
    (re.compile(r"^shell/signing\.example\.env$"), None),
]

DECL = re.compile(r"^(?:@\w+(?:\([^)]*\))?\s+)*(?:(?:public|open|internal|package|final|indirect)\s+)*"
                  r"(class|struct|enum|actor|protocol|typealias)\s+(\w+)", re.M)
TEST_CLASS = re.compile(r"^(?:@\w+(?:\([^)]*\))?\s+)*(?:final\s+)?class\s+(\w+)\s*:\s*([\w, ]+)", re.M)
TEST_STRUCT = re.compile(r"^(?:@\w+(?:\([^)]*\))?\s+)*(?:final\s+)?(?:struct|class|actor)\s+(\w+)", re.M)


def git(repo: Path, *arguments: str) -> str:
    return subprocess.run(["git", "-C", str(repo), *arguments], check=True, capture_output=True, text=True).stdout


def changed_paths(repo: Path, base: str, head: str | None) -> list[str]:
    """Every path the change touches; both sides of a rename."""
    out = git(repo, "diff", "--name-status", "-M", f"{base}...{head or 'HEAD'}")
    paths: list[str] = []
    for line in out.splitlines():
        fields = line.split("\t")
        paths.extend(fields[1:])
    if head is None:
        paths.extend(git(repo, "diff", "--name-only", "HEAD").splitlines())
        paths.extend(git(repo, "ls-files", "--others", "--exclude-standard", "--", "shell/Sources", "shell/Tests",
                         "shell/scripts").splitlines())
    seen: dict[str, None] = {}
    for path in paths:
        if path:
            seen.setdefault(path, None)
    return list(seen)


def read(repo: Path, path: str, revisions: list[str]) -> str:
    """A file's text in the work tree (or at head), else at the first revision that has it (a
    deleted file's declarations still name what its tests were)."""
    for revision in revisions:
        try:
            if revision == "":
                return (repo / path).read_text(errors="replace")
            return git(repo, "show", f"{revision}:{path}")
        except (OSError, subprocess.CalledProcessError):
            continue
    return ""


def read_many(repo: Path, revision: str, paths: list[str]) -> dict[str, str]:
    """Many files at one revision in one `git cat-file --batch`."""
    if not paths:
        return {}
    request = "".join(f"{revision}:{path}\n" for path in paths).encode()
    out = subprocess.run(["git", "-C", str(repo), "cat-file", "--batch"], input=request, capture_output=True, check=True).stdout
    texts: dict[str, str] = {}
    at = 0
    for path in paths:
        end = out.index(b"\n", at)
        header = out[at:end].split()
        at = end + 1
        if len(header) == 3 and header[1] == b"blob":
            size = int(header[2])
            texts[path] = out[at:at + size].decode(errors="replace")
            at += size + 1
    return texts


def listing(repo: Path, revision: str, folder: str, suffix: str) -> dict[str, str]:
    """path → text of the files under folder, at revision ("" the work tree)."""
    if not revision:
        return {str(path.relative_to(repo)): path.read_text(errors="replace")
                for path in sorted((repo / folder).rglob(f"*{suffix}")) if path.is_file()}
    names = [path for path in git(repo, "ls-tree", "-r", "--name-only", revision, "--", folder).splitlines() if path.endswith(suffix)]
    return read_many(repo, revision, names)


class TestIndex:
    """The test types of each target, the text of each test file."""

    def __init__(self, repo: Path, revision: str):
        self.files: dict[str, dict[str, str]] = {}        # target → path → text
        self.types: dict[str, dict[str, str]] = {}        # target → type → path
        self.types_in: dict[str, list[str]] = {}          # path → its test types
        for path, text in listing(repo, revision, "shell/Tests", ".swift").items():
            parts = path.split("/")
            if len(parts) >= 4:
                self.files.setdefault(parts[2], {})[path] = text
        for target, files in self.files.items():
            classes: dict[str, str] = {}
            bases: dict[str, list[str]] = {}
            for path, text in files.items():
                for match in TEST_CLASS.finditer(text):
                    bases[match.group(1)] = [base.strip() for base in match.group(2).split(",")]
                    classes[match.group(1)] = path
            # XCTestCase subclasses, also through a test base class of their own.
            tests: set[str] = set()
            changed = True
            while changed:
                changed = False
                for name, its_bases in bases.items():
                    if name not in tests and any(base == "XCTestCase" or base in tests for base in its_bases):
                        tests.add(name)
                        changed = True
            found = {name: classes[name] for name in tests}
            for path, text in files.items():
                if re.search(r"^\s*@Test\b", text, re.M):   # Swift Testing: the top-level types of the file
                    for match in TEST_STRUCT.finditer(text):
                        found.setdefault(match.group(1), path)
            self.types[target] = found
            for name, path in found.items():
                self.types_in.setdefault(path, []).append(name)
        # About how many tests each type holds: the test functions between its declaration and the
        # next top-level declaration (extensions elsewhere are missed: an estimate for the report).
        self.counts: dict[str, dict[str, int]] = {}
        top = re.compile(r"^(?:@\w+(?:\([^)]*\))?\s+)*(?:(?:final|private|fileprivate|public)\s+)*(?:class|struct|enum|actor|extension)\s+(\w+)", re.M)
        for target, files in self.files.items():
            counts = self.counts.setdefault(target, {})
            for path, text in files.items():
                starts = [(match.start(), match.group(1)) for match in top.finditer(text)]
                for number, (start, name) in enumerate(starts):
                    if self.types[target].get(name) != path:
                        continue
                    end = starts[number + 1][0] if number + 1 < len(starts) else len(text)
                    region = text[start:end]
                    counts[name] = counts.get(name, 0) + len(re.findall(r"\bfunc test\w*\s*\(", region)) + len(re.findall(r"@Test\b", region))

    def total(self, target: str | None = None) -> int:
        return sum(sum(counts.values()) for name, counts in self.counts.items() if target in (None, name))

    def using(self, target: str, word: str) -> list[str]:
        pattern = re.compile(rf"\b{re.escape(word)}\b")
        return [path for path, text in self.files.get(target, {}).items() if pattern.search(text)]


class Plan:
    def __init__(self):
        self.swift: dict[str, str] = {}      # filter → why
        self.whole: dict[str, str] = {}      # target → why
        self.release: dict[str, str] = {}    # module → why
        self.full: list[str] = []
        self.compile: dict[str, str] = {}   # REARC_CHROMIUM files: path → why
        self.notes: list[str] = []
        self.estimate: tuple[int, int] | None = None

    def add_swift(self, target: str, name: str, why: str):
        self.swift.setdefault(f"{target}.{name}/", why)

    def add_whole(self, target: str, why: str):
        self.whole.setdefault(target, why)

    def filters(self) -> list[str]:
        out = [f"{target}." for target in self.whole]
        out += [name for name in self.swift if name.split(".", 1)[0] not in self.whole]
        return out


def stems(path: str) -> list[str]:
    """CaptureResultMenu.swift → [CaptureResultMenu]; BrowserViewModel+Sidebar.swift → [Sidebar]."""
    stem = Path(path).stem
    if "+" in stem:
        return [part for part in stem.split("+")[1:] if part]
    return [stem]


def chromium_only(text: str) -> bool:
    """The whole file is inside #if REARC_CHROMIUM … #endif: swift test never sees it."""
    lines = [line.strip() for line in text.splitlines() if line.strip() and not line.strip().startswith("//")]
    return bool(lines) and lines[0] == "#if REARC_CHROMIUM" and lines[-1].startswith("#endif")


def map_source(plan: Plan, index: TestIndex, path: str, text: str):
    parts = path.split("/")
    module = parts[2]
    if module not in DOWNSTREAM:
        plan.full.append(f"{path}: a module with no test mapping")
        return
    if module in OWN_WHOLE:
        plan.add_whole(OWN_WHOLE[module], f"{module} changed")
    targets = list(DOWNSTREAM[module])
    if module in OWN_CLASSES:
        targets.insert(0, OWN_CLASSES[module])
    if not path.endswith(".swift"):
        for target in targets:
            if target in OWN_CLASSES.values():
                plan.add_whole(target, f"{path}: a resource of {module}")
        return
    if "REARC_CHROMIUM" in text:
        plan.compile.setdefault(path, "REARC_CHROMIUM code: swift test does not compile it")
        if chromium_only(text):
            return
    declared = [name for kind, name in DECL.findall(text) if not name.startswith("_")]
    for target in targets:
        matched = False
        for stem in stems(path):
            if len(stem) < 4:
                continue
            for name in index.types.get(target, {}):
                if stem in name:
                    plan.add_swift(target, name, f"name of {path}")
                    matched = True
        for name in declared:
            users = index.using(target, name)
            if len(users) > BROAD:
                plan.add_whole(target, f"{path}: {name} is used by {len(users)} test files of {target}")
                matched = True
                continue
            for user in users:
                for test in index.types_in.get(user, []):
                    plan.add_swift(target, test, f"uses {name} ({path})")
                    matched = True
        if not matched and target == OWN_CLASSES.get(module):
            plan.add_whole(target, f"{path}: no test names it")


def map_test(plan: Plan, index: TestIndex, path: str):
    target = path.split("/")[2]
    if not path.endswith(".swift"):
        plan.add_whole(target, f"{path}: a test fixture")
        return
    names = index.types_in.get(path, [])
    counts = index.counts.get(target, {})
    if not any(counts.get(name, 0) for name in names):   # helpers or a base class with no tests
        plan.add_whole(target, f"{path}: test support")
    for name in names:
        plan.add_swift(target, name, "changed")


def release_tests(repo: Path, revision: str) -> dict[str, str]:
    files = listing(repo, revision, "shell/scripts/release/tests", ".py")
    return {Path(path).stem: text for path, text in files.items()
            if Path(path).parent.name == "tests" and Path(path).name.startswith("test_")}


def map_script(plan: Plan, tests: dict[str, str], path: str):
    name = Path(path).name
    module = Path(path).stem
    in_release = path.startswith("shell/scripts/release/")
    if path.startswith("shell/scripts/release/tests/"):
        if name.startswith("test_") and name.endswith(".py"):
            if module in tests:
                plan.release.setdefault(module, "changed")
            return
        if name.endswith(".py"):   # a shared fake: the modules that import it
            users = [test for test, text in tests.items() if re.search(rf"^\s*(import|from)\s+{re.escape(module)}\b", text, re.M)]
        else:                      # a fixture: the modules that name it
            users = [test for test, text in tests.items() if name in text]
        for test in users:
            plan.release.setdefault(test, f"uses {name}")
        if not users:
            plan.release.setdefault("*", f"{path}: no test names it")
        return
    words = {name}
    if name.endswith(".py"):   # also imported by its module name
        words.add(module.replace("-", "_"))
    users = [test for test, text in tests.items() if any(re.search(rf"(?<![\w-]){re.escape(word)}(?![\w-])", text) for word in words)]
    users += [f"test_{module.replace('-', '_')}"] if f"test_{module.replace('-', '_')}" in tests else []
    for test in users:
        plan.release.setdefault(test, f"names {name}")
    if not users:
        if in_release:
            plan.release.setdefault("*", f"{path}: no test names it")
        else:
            plan.notes.append(f"{path}: no release-script test names it")


def classify(repo: Path, base: str, head: str | None) -> Plan:
    plan = Plan()
    paths = changed_paths(repo, base, head)
    revisions = [""] if head is None else [head]
    revisions.append(base)
    index = TestIndex(repo, "" if head is None else head)
    scripts = release_tests(repo, "" if head is None else head)
    for path in paths:
        full = next((why for pattern, why in FULL_PATHS if pattern.search(path)), None)
        if full:
            plan.full.append(f"{path}: {full}")
            continue
        skipped = next((pattern for pattern in NO_TESTS if pattern[0].search(path)), None)
        if skipped:
            if skipped[1] and skipped[1] not in plan.notes:
                plan.notes.append(skipped[1])
            continue
        if path.startswith("shell/Sources/") and path.count("/") >= 3:
            map_source(plan, index, path, read(repo, path, revisions))
        elif path.startswith("shell/Tests/") and path.count("/") >= 3:
            map_test(plan, index, path)
        elif path.startswith("shell/scripts/"):
            map_script(plan, scripts, path)
        else:
            plan.full.append(f"{path}: no test mapping")
    if not plan.full and all(target in plan.whole for target in BIG_TARGETS):
        plan.full.append("the change reaches both big targets whole (a shared model): "
                         + "; ".join(f"{target}: {plan.whole[target]}" for target in BIG_TARGETS))
    plan.estimate = estimate(plan, index)
    if "*" in plan.release:
        why = plan.release.pop("*")
        plan.release = {test: why for test in scripts}
    return plan


def estimate(plan: Plan, index: TestIndex) -> tuple[int, int]:
    """About how many swift tests the filters run, of how many."""
    chosen = sum(index.total(target) for target in plan.whole)
    for name in plan.swift:
        target, test = name.rstrip("/").split(".", 1)
        if target not in plan.whole:
            chosen += index.counts.get(target, {}).get(test, 0)
    return chosen, index.total()


def report(plan: Plan, base: str, head: str | None, out=sys.stdout):
    print(f"# affected tests for {base}...{head or 'HEAD (and uncommitted changes)'}", file=out)
    if plan.estimate and not plan.full:
        chosen, total = plan.estimate
        print(f"# about {chosen} of {total} swift tests ({100 * chosen // max(total, 1)}%)", file=out)
    for line in plan.full:
        print(f"FULL SUITE NEEDED: {line}", file=out)
    if plan.full:
        return
    for target, why in plan.whole.items():
        print(f"swift {target}.\t# whole target: {why}", file=out)
    for name, why in plan.swift.items():
        if name.split(".", 1)[0] not in plan.whole:
            print(f"swift {name}\t# {why}", file=out)
    for test, why in plan.release.items():
        print(f"release {test}\t# {why}", file=out)
    for path, why in plan.compile.items():
        print(f"compile REARC_CHROMIUM\t# {path}: {why}", file=out)
    for note in plan.notes:
        print(f"note {note}", file=out)
    if not plan.whole and not plan.swift and not plan.release and not plan.compile:
        print("none: no test covers this change", file=out)


def runner(repo: Path, plan: Plan) -> str:
    """One bash script for one heavy job: the swift filters, then the release modules."""
    lines = ["set -u", "status=0", f"cd {shlex.quote(str(repo))}",
             "resolved_clean=0; git diff --quiet -- shell/Package.resolved && resolved_clean=1"]
    filters = plan.filters()
    if filters:
        arguments = " ".join(f"--filter {shlex.quote(name)}" for name in filters)
        lines += ["(cd shell && swift test " + arguments + ") || status=1",
                  # swift test drops the Sparkle pin; never leave Package.resolved changed
                  "[ $resolved_clean = 0 ] || git checkout -- shell/Package.resolved"]
    if plan.release:
        modules = " ".join(shlex.quote(test) for test in plan.release)
        lines += [f"(cd shell/scripts/release/tests && python3 -B -m unittest {modules}) || status=1"]
    if plan.compile:
        lines += ["shell/scripts/chromium-compile-check.sh || status=1"]
    lines += ["exit $status"]
    return "\n".join(lines) + "\n"


def main(argv: list[str]) -> int:
    parser = argparse.ArgumentParser(prog="affected-tests.sh", description=__doc__.split("\n")[0])
    parser.add_argument("base", nargs="?", default="main")
    parser.add_argument("--head", help="a commit to look at instead of the work tree (no uncommitted changes then)")
    parser.add_argument("--run", action="store_true", help="run exactly these tests in one heavy job")
    parser.add_argument("--detach", metavar="LOG", help="with --run: start the job detached (heavy-job.sh --detach)")
    parser.add_argument("--name", help="the heavy job's name (default affected-<branch>)")
    parser.add_argument("--repo", default=None, help=argparse.SUPPRESS)
    options = parser.parse_args(argv)
    repo = Path(options.repo or git(Path.cwd(), "rev-parse", "--show-toplevel").strip())
    plan = classify(repo, options.base, options.head)
    report(plan, options.base, options.head)
    if plan.full:
        return FULL
    if not options.run:
        return 0
    if options.head:
        print("affected-tests: --run tests the work tree; leave out --head", file=sys.stderr)
        return 64
    if not plan.filters() and not plan.release and not plan.compile:
        return 0
    branch = git(repo, "rev-parse", "--abbrev-ref", "HEAD").strip()
    name = options.name or "affected-" + re.sub(r"[^A-Za-z0-9._-]+", "-", branch)
    heavy = [str(repo / "shell/scripts/heavy-job.sh")]
    if options.detach:
        heavy += ["--detach", options.detach]
    command = heavy + [name, "--", "bash", "-c", runner(repo, plan)]
    sys.stdout.flush()
    os.execvp(command[0], command)
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
