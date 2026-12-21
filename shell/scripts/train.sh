#!/usr/bin/env bash
# The merge train: several reviewed branches merged on one train branch from main and checked
# ONCE, instead of a full suite per branch (docs/process/PIPELINE.md).
#
# Usage: scripts/train.sh [--detach] [--worktree DIR] <branch>…
#
#  1. Makes train/<YYYYMMDD-HHMM> from the local main in the train worktree (DIR, default
#     $DARNI_TRAIN_WORKTREE or <main checkout>/../darni-train; made with `git worktree add` the
#     first time, then reused so its shell/.build stays warm; it must be clean).
#  2. Merges the branches in the order given (--no-ff, one merge commit each). On a conflict it
#     aborts that merge, names the branch and its files in the summary and exits 2: the train
#     keeps the merges before it. Nothing else runs.
#  3. Runs, in ONE heavy-job.sh job named train-<YYYYMMDD-HHMM>: the full `swift test` in shell/,
#     the REARC_CHROMIUM compile check (scripts/chromium-compile-check.sh) and the release-script
#     suite (`python3 -B -m unittest discover -s tests -p 'test_*.py'` in shell/scripts/release).
#     All three run even when one fails. Package.resolved is kept as it was (package-resolved.sh).
#  4. Writes the summary, summary.md, beside the logs in $DARNI_TRAIN_RECORDS/<stamp> (default
#     ~/Library/Caches/darni-trains/<stamp>): the totals, each branch's result, and on a
#     failure, for each branch, the failing tests its affected-tests mapping covers (the likely
#     culprit). It reports; it drops no branch.
#
# It never touches main and never pushes: the orchestrator fast-forwards main to a green train
# (`git merge --ff-only train/<stamp>` in the main checkout), or drops the culprit and runs a new
# train. With --detach, steps 1 and 2 run at once and step 3 starts in the background
# (heavy-job.sh --detach); the last line printed is the one --await to make.
#
# Environment: DARNI_TRAIN_WORKTREE, DARNI_TRAIN_RECORDS (above); DARNI_TRAIN_STAMP (tests).
# Exit status: 0 green; 1 a check failed; 2 a merge conflict; 64 wrong usage or a worktree that
# is not clean. With --detach: 0 once the checks are started.
set -uo pipefail
SELF="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/$(basename "${BASH_SOURCE[0]}")"
SCRIPTS="$(dirname "$SELF")"
say() { echo "train: $*" >&2; }
# shellcheck source=package-resolved.sh
. "$SCRIPTS/package-resolved.sh"
# shellcheck source=engine-build-env.sh
. "$SCRIPTS/engine-build-env.sh"

# --checks <records> <worktree>: step 3 and 4, run by heavy-job.sh inside the lock.
if [[ ${1:-} == --checks ]]; then
  RECORDS="$2" TREE="$3"
  cd "$TREE" || exit 1
  keep_package_resolved "$TREE" "$RECORDS"
  began=$(date +%s)
  (cd shell && swift test) >"$RECORDS/swift.log" 2>&1
  echo $? >"$RECORDS/swift.exit"
  put_back_package_resolved
  DARNI_SHELL_DIR="$TREE/shell" "$SCRIPTS/chromium-compile-check.sh" "$RECORDS/compile-build.log" >"$RECORDS/compile.log" 2>&1
  echo $? >"$RECORDS/compile.exit"
  (cd shell/scripts/release && python3 -B -m unittest discover -s tests -p 'test_*.py') >"$RECORDS/release.log" 2>&1
  echo $? >"$RECORDS/release.exit"
  echo $(( $(date +%s) - began )) >"$RECORDS/checks.seconds"
  python3 -I -B "$SCRIPTS/train_summary.py" "$RECORDS" "$TREE"
  exit $?
fi

detach=0 tree="${DARNI_TRAIN_WORKTREE:-}"
branches=()
while [[ $# -gt 0 ]]; do
  case "$1" in
    --detach) detach=1 ;;
    --worktree) tree="${2:-}"; [[ -n $tree ]] || { say "--worktree needs a directory"; exit 64; }; shift ;;
    -h|--help) awk 'NR > 1 { if ($0 !~ /^#/) exit; sub(/^# ?/, ""); print }' "$SELF"; exit 0 ;;
    -*) say "unknown option: $1"; exit 64 ;;
    *) branches+=("$1") ;;
  esac
  shift
done
(( ${#branches[@]} > 0 )) || { say "name the branches to merge, in order"; exit 64; }

REPO="$(git -C "$SCRIPTS" rev-parse --show-toplevel)" || exit 64
MAIN_TREE="$(darni_main_checkout "$REPO")"
tree="${tree:-$(dirname "$MAIN_TREE")/darni-train}"
stamp="${DARNI_TRAIN_STAMP:-$(date +%Y%m%d-%H%M)}"
train="train/$stamp"
RECORDS="${DARNI_TRAIN_RECORDS:-$HOME/Library/Caches/darni-trains}/$stamp"

for branch in "${branches[@]}"; do
  git -C "$REPO" rev-parse --verify -q "$branch^{commit}" >/dev/null || { say "no branch $branch"; exit 64; }
done
git -C "$REPO" rev-parse --verify -q "refs/heads/$train" >/dev/null && { say "$train is there already"; exit 64; }

if [[ ! -e $tree ]]; then
  git -C "$REPO" worktree add -q --detach "$tree" main || { say "could not make the train worktree $tree"; exit 64; }
fi
[[ "$(git -C "$tree" rev-parse --git-common-dir 2>/dev/null)" -ef "$(git -C "$REPO" rev-parse --git-common-dir)" ]] \
  || { say "$tree is not a worktree of this repository"; exit 64; }
[[ -z "$(git -C "$tree" status --porcelain --untracked-files=no)" ]] || { say "the train worktree $tree is not clean"; exit 64; }
[[ "$(git -C "$tree" rev-parse --abbrev-ref HEAD)" != main ]] || { say "the train worktree $tree has main checked out"; exit 64; }
git -C "$tree" checkout -q -b "$train" main || { say "could not make $train"; exit 64; }

mkdir -p "$RECORDS"
{
  printf 'train=%s\n' "$train"
  printf 'tree=%s\n' "$tree"
  printf 'main=%s\n' "$(git -C "$tree" rev-parse HEAD)"
  printf 'started=%s\n' "$(date '+%Y-%m-%d %H:%M:%S')"
} >"$RECORDS/train.env"
: >"$RECORDS/branches.tsv"
for branch in "${branches[@]}"; do
  tip="$(git -C "$tree" rev-parse "$branch")"
  if git -C "$tree" merge -q --no-ff --no-edit -m "Train $stamp: merge $branch" "$branch" >"$RECORDS/merge.log" 2>&1; then
    printf '%s\t%s\t%s\tmerged\n' "$branch" "$tip" "$(git -C "$tree" rev-parse HEAD)" >>"$RECORDS/branches.tsv"
    say "merged $branch"
  else
    conflicts="$(git -C "$tree" diff --name-only --diff-filter=U | tr '\n' ' ')"
    git -C "$tree" merge --abort 2>/dev/null
    printf '%s\t%s\t-\tconflict: %s\n' "$branch" "$tip" "${conflicts% }" >>"$RECORDS/branches.tsv"
    say "CONFLICT merging $branch: ${conflicts:-see $RECORDS/merge.log}"
    python3 -I -B "$SCRIPTS/train_summary.py" "$RECORDS" "$tree" >/dev/null
    say "summary: $RECORDS/summary.md"
    exit 2
  fi
done
say "$train is at $(git -C "$tree" rev-parse --short HEAD); the checks run in the heavy job train-$stamp"

if [[ $detach == 1 ]]; then
  exec "$SCRIPTS/heavy-job.sh" --detach "$RECORDS/checks.log" "train-$stamp" -- "$SELF" --checks "$RECORDS" "$tree"
fi
"$SCRIPTS/heavy-job.sh" "train-$stamp" -- "$SELF" --checks "$RECORDS" "$tree"
status=$?
say "summary: $RECORDS/summary.md"
exit "$status"
