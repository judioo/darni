"""Git in the release-script tests touches only the tests' own repositories.

A variable that says where git's repository is (GIT_DIR and the others below) overrides
`git -C <folder>`: on 2026-12-14 a test loop that exported GIT_DIR made the fixture commits of
test_heavy_job_wiring land on the real main (security/INCIDENT-2026-12-14-test-loop-git-dir.md).

Importing this module removes those variables from this process, so neither the tests' own git
nor a script under test that runs git can see them. Every git command in the tests goes through
`run`, which takes `git -C <folder> …` only and gives it an environment without them. In a
folder that is not temporary (the checkout under test) it allows only reads: ls-files,
rev-parse, show, log, cat-file, grep, and diff without --output.
"""
import os
from pathlib import Path
import subprocess
import tempfile

GIT_LOCATION_VARIABLES = ("GIT_DIR", "GIT_WORK_TREE", "GIT_INDEX_FILE", "GIT_OBJECT_DIRECTORY",
                          "GIT_ALTERNATE_OBJECT_DIRECTORIES", "GIT_COMMON_DIR", "GIT_CEILING_DIRECTORIES")


def scrubbed(env=None):
    """A copy of env (default: this process's) without the git location variables."""
    return {name: value for name, value in (os.environ if env is None else env).items() if name not in GIT_LOCATION_VARIABLES}


# What a test may run in a folder that is not temporary (this checkout itself): reads only
# (security's condition, 2026-12-14). Anything else only in a temporary folder.
READ_SUBCOMMANDS = ("ls-files", "rev-parse", "show", "log", "cat-file", "grep", "diff")
TEMPORARY_ROOTS = tuple(sorted({str(Path(root).resolve()) for root in (tempfile.gettempdir(), "/tmp", "/private/tmp", "/var/folders")}))


def is_temporary(folder):
    resolved = str(Path(folder).resolve())
    return any(resolved == root or resolved.startswith(root + "/") for root in TEMPORARY_ROOTS)


def subcommand(command):
    """The git subcommand after `git -C <folder>` and any `-c name=value`."""
    at = 3
    while at + 1 < len(command) and command[at] == "-c":
        at += 2
    return command[at] if at < len(command) else "", command[at + 1:]


def run(command, *arguments, env=None, **options):
    """subprocess.run for `git -C <folder> …` only, with the variables removed; outside a
    temporary folder, reads only."""
    if len(command) < 3 or command[0] != "git" or command[1] != "-C":
        raise ValueError(f"tests run git only as git -C <folder> …: {command}")
    name, rest = subcommand(command)
    if not is_temporary(command[2]):
        writes = name not in READ_SUBCOMMANDS or (name == "diff" and any(str(part).startswith("--output") for part in rest))
        if writes:
            raise ValueError(f"outside a temporary folder tests only read with git ({', '.join(READ_SUBCOMMANDS)}): {command}")
    return subprocess.run(command, *arguments, env=scrubbed(env), **options)


for _name in GIT_LOCATION_VARIABLES:
    os.environ.pop(_name, None)
