"""The summary of a merge train (scripts/train.sh): reads the records folder (train.env,
branches.tsv, the logs and .exit files of the checks) and writes summary.md beside them.

Usage: train_summary.py <records> <train worktree>
Exit status: 0 the train is green; 1 a check failed or a merge conflicted.

On a failure each branch is held against the failing tests: a branch whose affected-tests
mapping (affected_tests.py, its merge's second parent against its first) covers a failing test,
or whose diff touches a file with a compile error, is a likely culprit. Nothing is dropped.
"""
from __future__ import annotations

from pathlib import Path
import re
import subprocess
import sys

import importlib.util

sys.path.insert(0, str(Path(__file__).resolve().parent))
import affected_tests  # noqa: E402


def _rc_tests_summary():
    """release/rc-tests-summary.py, the parser of a `swift test` log that the RC record uses: a
    train and an RC count the same run the same way."""
    path = Path(__file__).resolve().parent / "release" / "rc-tests-summary.py"
    spec = importlib.util.spec_from_file_location("rc_tests_summary", path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


RC = _rc_tests_summary()
SWIFT_ERROR = re.compile(r"(?:^|/)((?:shell/)?(?:Sources|Tests)/[^:\s]+\.swift):\d+:\d+: error", re.M)
RELEASE_RAN = re.compile(r"^Ran (\d+) tests? in", re.M)
RELEASE_RESULT = re.compile(r"^(OK|FAILED)(?: \(([^)]*)\))?$", re.M)
RELEASE_FAILED = re.compile(r"^(?:FAIL|ERROR): \w+ \((\w+)\.[\w.]+\)", re.M)


def text(path: Path) -> str:
    try:
        return path.read_text(errors="replace")
    except OSError:
        return ""


def code(path: Path) -> int | None:
    value = text(path).strip()
    return int(value) if value.lstrip("-").isdigit() else None


def git(tree: Path, *arguments: str) -> str:
    return subprocess.run(["git", "-C", str(tree), *arguments], capture_output=True, text=True).stdout


def swift_results(records: Path, index: affected_tests.TestIndex | None):
    """rc-tests-summary's reading of swift.log: the parsed run, its verdict, the failing (or
    unfinished) tests as (target, test type), and the files with build errors."""
    parsed = RC.parse_log(text(records / "swift.log"))
    verdict_ = RC.verdict(parsed, code(records / "swift.exit"))
    failing = set()
    for name in parsed["failed"] + parsed["unfinished"]:
        parts = name.split(".")
        if len(parts) >= 3:                       # XCTest: Module.Suite.test
            failing.add((parts[0], parts[1]))
            continue
        function = name.split("(")[0]             # Swift Testing names only the function
        found = False
        for target, files in (index.files if index else {}).items():
            for path, source in files.items():
                if re.search(rf"func {re.escape(function)}\s*\(", source):
                    for test in index.types_in.get(path, []):
                        failing.add((target, test))
                        found = True
        if not found:
            failing.add(("?", name))
    errors = sorted({match for line in parsed["errors"] for match in SWIFT_ERROR.findall(line)})
    return parsed, verdict_, sorted(failing), errors


def release_results(records: Path):
    log = text(records / "release.log")
    ran = RELEASE_RAN.findall(log)
    result = RELEASE_RESULT.findall(log)
    return (int(ran[-1]) if ran else None), (" ".join(result[-1]).strip() if result else "no result"), sorted(set(RELEASE_FAILED.findall(log)))


def compile_results(records: Path):
    log = text(records / "compile.log")
    line = next((line for line in log.splitlines() if line.startswith("compile check: ") and "Swift errors" in line), "no result")
    errors = sorted(set(SWIFT_ERROR.findall(log)))
    return line, errors


def normalise(path: str) -> str:
    return path if path.startswith("shell/") else f"shell/{path}"


def main(argv: list[str]) -> int:
    records, tree = Path(argv[0]), Path(argv[1])
    env = dict(line.split("=", 1) for line in text(records / "train.env").splitlines() if "=" in line)
    branches = [line.split("\t") for line in text(records / "branches.tsv").splitlines() if line]
    out: list[str] = [f"# Train {env.get('train', '?')}", ""]
    head = git(tree, "rev-parse", "HEAD").strip()
    out.append(f"From main `{env.get('main', '?')[:10]}`, started {env.get('started', '?')}; train head `{head[:10]}`.")
    out.append("")
    conflict = [branch for branch in branches if branch[3].startswith("conflict")]
    if conflict:
        out += ["**STOPPED: merge conflict.** No check ran.", "", "| Branch | Tip | Result |", "|---|---|---|"]
        out += [f"| `{name}` | `{tip[:10]}` | {state} |" for name, tip, _, state in branches]
        (records / "summary.md").write_text("\n".join(out) + "\n")
        print("\n".join(out))
        return 1

    index = None
    try:
        index = affected_tests.TestIndex(tree, "")
    except Exception as error:   # the summary is still written
        out.append(f"(No test index: {error})")
    exits = {name: code(records / f"{name}.exit") for name in ("swift", "compile", "release")}
    parsed, (swift_state, swift_why), failing, build_errors = swift_results(records, index)
    ran, release_state, release_failing = release_results(records)
    compile_line, compile_errors = compile_results(records)
    green = all(value == 0 for value in exits.values()) and swift_state == "PASS"
    seconds = text(records / "checks.seconds").strip()
    out.append(f"**{'GREEN' if green else 'RED'}**" + (f" — checks took {int(seconds) // 60} min {int(seconds) % 60} s" if seconds.isdigit() else ""))
    if green:
        out.append(f"Fast-forward main with `git merge --ff-only {env.get('train', 'train/?')}` in the main checkout.")
    out += ["", "## Checks", ""]
    counts, testing = parsed["xctestCounts"], parsed["swiftTestingCounts"]
    bundles: dict[str, int] = {}
    for name in parsed["xctest"]:
        bundles[name.split(".")[0]] = bundles.get(name.split(".")[0], 0) + 1
    detail = ", ".join(f"{name} {count}" for name, count in sorted(bundles.items()))
    out.append(f"- `swift test` (exit {exits['swift']}): {swift_state}{': ' + swift_why if swift_why else ''}. "
               f"XCTest {sum(counts.values())} tests ({detail or 'none ran'}), {counts['failed']} failed, {counts['skipped']} skipped, "
               f"{counts['unfinished']} unfinished; Swift Testing {sum(testing.values())} tests, {testing['failed']} failed "
               "(counted by release/rc-tests-summary.py)")
    for target, test in failing:
        out.append(f"  - failed: `{target}.{test}`")
    for path in build_errors:
        out.append(f"  - build error in `{path}`")
    out.append(f"- REARC_CHROMIUM compile check (exit {exits['compile']}): {compile_line}")
    for path in compile_errors:
        out.append(f"  - error in `{path}`")
    out.append(f"- Release-script suite (exit {exits['release']}): {ran if ran is not None else '?'} tests, {release_state}")
    for module in release_failing:
        out.append(f"  - failed: `{module}`")

    out += ["", "## Branches, in merge order", "", "| Branch | Tip | Merge | Result |", "|---|---|---|---|"]
    for name, tip, merge, _ in branches:
        if green:
            result = "pass"
        else:
            result = verdict(tree, merge, failing, build_errors + compile_errors, release_failing)
        out.append(f"| `{name}` | `{tip[:10]}` | `{merge[:10]}` | {result} |")
    if not green:
        out += ["", "A branch is a likely culprit when its affected tests (scripts/affected-tests.sh) cover a failing test "
                "or its diff touches a file with an error. Nothing was dropped: decide, then run a new train."]
    (records / "summary.md").write_text("\n".join(out) + "\n")
    print("\n".join(out))
    return 0 if green else 1


def verdict(tree: Path, merge: str, failing, error_files, release_failing) -> str:
    try:
        plan = affected_tests.classify(tree, f"{merge}^1", f"{merge}^2")
    except Exception as error:
        return f"unknown (no mapping: {error})"
    touched = set(git(tree, "diff", "--name-only", f"{merge}^1...{merge}^2").split())
    hits = []
    for target, test in failing:
        if plan.full or target in plan.whole or f"{target}.{test}/" in plan.swift:
            hits.append(f"`{target}.{test}`")
    hits += [f"error in `{path}`" for path in error_files if normalise(path) in touched]
    hits += [f"`{module}`" for module in release_failing if module in plan.release]
    if hits:
        return "**likely culprit**: " + ", ".join(hits) + (" (its change needs the full suite)" if plan.full else "")
    return "pass (no failing test in its reach)"


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
