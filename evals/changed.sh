#!/usr/bin/env bash
# Prints the skills and agents whose evals the commits since <base> affect, one
# name per line. Changes that aren't committed don't count.
#
# Usage: evals/changed.sh <base>
set -euo pipefail

if [[ $# != 1 ]]; then
  sed -n '2,5s/^# \{0,1\}//p' "$0" >&2
  exit 2
fi
cd "$(dirname "$0")/.."

fork="$(git merge-base "$1" HEAD)" || {
  echo "can't compare HEAD with $1: unknown, or no commit in common" >&2
  exit 1
}
paths="$(mktemp)"
trap 'rm -f "$paths"' EXIT
# Without renames, a file that moves between skills counts for both.
git diff --name-only --no-renames -z "$fork" HEAD >"$paths"

names=()
while IFS= read -r -d '' path; do
  case "$path" in
    evals/fixtures/* | evals/scripts/* | evals/run.sh)
      # Every eval runs on these, so every skill and agent counts.
      while IFS= read -r path; do
        path="${path#*/}"
        names+=("${path%.md}")
      done < <(git ls-tree --name-only HEAD skills/ agents/)
      ;;
    skills/*/* | evals/*/*)
      path="${path#*/}"
      names+=("${path%%/*}")
      ;;
    agents/*.md)
      path="${path#*/}"
      names+=("${path%.md}")
      ;;
  esac
done <"$paths"

# A deleted skill or agent has no evals to run.
for name in ${names[@]+"${names[@]}"}; do
  if [[ "$(git cat-file -t "HEAD:skills/$name" 2>/dev/null)" == tree ]] ||
    git cat-file -e "HEAD:agents/$name.md" 2>/dev/null; then
    echo "$name"
  fi
done | LC_ALL=C sort -u
