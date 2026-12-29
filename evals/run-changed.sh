#!/usr/bin/env bash
# Runs the evals of the skills and agents that the commits since <base> affect,
# or none if there are none.
#
# Usage: evals/run-changed.sh <base>
set -euo pipefail

if [[ $# != 1 ]]; then
  sed -n '2,5s/^# \{0,1\}//p' "$0" >&2
  exit 2
fi
cd "$(dirname "$0")/.."

list="$(evals/changed.sh "$1")"
# run.sh without names would run every eval.
if [[ -z "$list" ]]; then
  echo "no skill or agent changes since $1"
  exit 0
fi
names=()
while IFS= read -r name; do names+=("$name"); done <<<"$list"

# verify-local.sh runs this in a worktree that it deletes afterwards. In the
# main clone, the results outlive a usage limit, so the next run resumes.
if [[ -z "${EVAL_RESULTS_DIR:-}" ]]; then
  git_dir="$(git rev-parse --path-format=absolute --git-common-dir)"
  export EVAL_RESULTS_DIR="${git_dir%/.git}/evals/results/cases"
fi
exec evals/run.sh "${names[@]}"
