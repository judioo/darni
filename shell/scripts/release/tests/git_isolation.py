"""Git in the release-script tests touches only the tests' own repositories.

A variable that says where git's repository is (GIT_DIR and the others below) overrides
`git -C <folder>`: on 2026-12-14 a test loop that exported GIT_DIR made the fixture commits of
test_heavy_job_wiring land on the real main (security/INCIDENT-2026-12-14-test-loop-git-dir.md).

Importing this module removes those variables from this process, so neither the tests' own git
nor a script under test that runs git can see them. Every git command in the tests goes through
`run`, which takes `git -C <folder> …` only and gives it an environment without them.
"""
import os
import subprocess

GIT_LOCATION_VARIABLES = ("GIT_DIR", "GIT_WORK_TREE", "GIT_INDEX_FILE", "GIT_OBJECT_DIRECTORY",
                          "GIT_ALTERNATE_OBJECT_DIRECTORIES", "GIT_COMMON_DIR", "GIT_CEILING_DIRECTORIES")


def scrubbed(env=None):
    """A copy of env (default: this process's) without the git location variables."""
    return {name: value for name, value in (os.environ if env is None else env).items() if name not in GIT_LOCATION_VARIABLES}


def run(command, *arguments, env=None, **options):
    """subprocess.run for `git -C <folder> …` only, with the variables removed."""
    if len(command) < 3 or command[0] != "git" or command[1] != "-C":
        raise ValueError(f"tests run git only as git -C <folder> …: {command}")
    return subprocess.run(command, *arguments, env=scrubbed(env), **options)


for _name in GIT_LOCATION_VARIABLES:
    os.environ.pop(_name, None)
