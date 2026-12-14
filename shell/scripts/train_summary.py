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

sys.path.insert(0, str(Path(__file__).resolve().parent))
import affected_tests  # noqa: E402

XCTEST_BUNDLE = re.compile(r"Test Suite '(\w+)\.xctest' (passed|failed) at[^\n]*\n\s*Executed (\d+) tests?, with "
                           r"(?:(\d+) tests? skipped and )?(\d+) failures?")
XCTEST_FAILED = re.compile(r"Test Case '-\[(\w+)\.(\w+) (\w+)\]' failed")
TESTING_RUN = re.compile(r"Test run with (\d+) tests?(?: in \d+ suites?)? (passed|failed)")
TESTING_SUITE_FAILED = re.compile(r"Suite \"?(\w+)\"? failed")
TESTING_ISSUE_FILE = re.compile(r"recorded an issue at (\w+)\.swift")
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
    log = text(records / "swift.log")
    bundles = [(name, int(executed), int(skipped or 0), int(failures)) for name, _, executed, skipped, failures in XCTEST_BUNDLE.findall(log)]
    testing = [(int(count), state) for count, state in TESTING_RUN.findall(log)]
    failing = sorted({(target, test) for target, test, _ in XCTEST_FAILED.findall(log)})
    names = sorted(set(TESTING_SUITE_FAILED.findall(log)))
    for file in sorted(set(TESTING_ISSUE_FILE.findall(log))):
        if index:
            for path, types in index.types_in.items():
                if Path(path).stem == file:
                    names += types
    for name in names:
        target = next((target for target, types in (index.types if index else {}).items() if name in types), "?")
        failing.append((target, name))
    errors = sorted(set(SWIFT_ERROR.findall(log)))
    return bundles, testing, sorted(set(failing)), errors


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
    bundles, testing, failing, build_errors = swift_results(records, index)
    ran, release_state, release_failing = release_results(records)
    compile_line, compile_errors = compile_results(records)
    green = all(value == 0 for value in exits.values())
    seconds = text(records / "checks.seconds").strip()
    out.append(f"**{'GREEN' if green else 'RED'}**" + (f" — checks took {int(seconds) // 60} min {int(seconds) % 60} s" if seconds.isdigit() else ""))
    if green:
        out.append(f"Fast-forward main with `git merge --ff-only {env.get('train', 'train/?')}` in the main checkout.")
    out += ["", "## Checks", ""]
    total = sum(executed for _, executed, _, _ in bundles)
    failures = sum(failed for _, _, _, failed in bundles)
    detail = ", ".join(f"{name} {executed}" for name, executed, _, _ in bundles)
    out.append(f"- `swift test` (exit {exits['swift']}): XCTest {total} tests ({detail or 'no bundle ran'}), {failures} failures; "
               f"Swift Testing {sum(count for count, _ in testing)} tests" + (f", {sum(1 for _, state in testing if state == 'failed')} runs failed" if any(state == "failed" for _, state in testing) else ""))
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
