#!/usr/bin/env bash
# The tests that cover what a branch changed, for the branch gate (docs/process/PIPELINE.md).
#
# Usage: scripts/affected-tests.sh [--head REV] [base]          print them (base: main)
#        scripts/affected-tests.sh --run [--detach LOG] [base]  run exactly them, in ONE heavy job
#
# From `git diff --name-only <base>...<head>` (with no --head: HEAD plus the uncommitted and new
# files), it prints one line per filter:
#   swift <Target>.                 a whole test target (a model module changed: its own target
#                                   is cheap; or ReArc changed where no test names the file)
#   swift <Target>.<TestType>/      a test class or suite: its file changed, its name holds the
#                                   touched file's stem (BrowserViewModel+Sidebar.swift: "Sidebar"),
#                                   or it uses a type the touched file declares
#   release test_<module>           a release-script unittest module that names a changed script
#                                   in shell/scripts (all of them when a shell/scripts/release file
#                                   has no test that names it)
#   compile REARC_CHROMIUM          a changed file has REARC_CHROMIUM code, which swift test never
#                                   compiles: run scripts/chromium-compile-check.sh. A file that is
#                                   all REARC_CHROMIUM (most of Sources/ReArc/Chromium) gets no
#                                   swift filter: no swift test, the full one neither, runs it.
#   note …                          what no test here covers (ios/)
# The first line says about how many swift tests that is, of how many.
# Conservative: Package.swift or Package.resolved, a C header or module map (the C ABI), engine/
# (its patches and the rearc_bridge), a path with no mapping, or a change that runs SidebarModelTests
# and ReArcTests whole anyway (a shared model: a type used by more than 25 test files of a target
# runs that target whole): it prints "FULL SUITE NEEDED: <why>" and exits 3.
#
# swift test builds every target whatever the filters, so a compile break anywhere still fails
# the gate; what the filters leave out is other tests' behaviour, which the train's full run
# covers (scripts/train.sh).
#
# --run: one heavy-job.sh job named affected-<branch> runs `swift test --filter …` in shell/,
# `python3 -B -m unittest <modules>` in shell/scripts/release/tests and the compile check, each
# even when one before it failed; Package.resolved is put back when swift test changed it. With --detach LOG it returns at once (heavy-job.sh --detach);
# wait with the --await line it prints.
# Exit status: 0; 3 full suite needed (nothing is run); 64 wrong usage; with --run, the job's.
set -euo pipefail
exec python3 -I -B "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/affected_tests.py" "$@"
