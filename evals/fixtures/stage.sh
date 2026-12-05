#!/bin/bash
# Stages a fixture repo in the current directory (the eval workspace).
# Usage: stage.sh [--staged] <fixture> [pointer-file]
#
# The fixture becomes a git repo with a short history on main. A pointer file,
# if given, is appended to the repo's CLAUDE.md before the first commit. Each
# directory under the fixture's branches/ becomes a branch off main with one
# commit, for prompts about feature branches. With --staged, the files under
# the fixture's staged/ directory are added on top of main and left staged, for
# prompts about staged changes.
set -euo pipefail

staged=false
if [[ "${1:-}" == "--staged" ]]; then
  staged=true
  shift
fi

fixtures="$(cd "$(dirname "$0")" && pwd)"
fixture="$fixtures/$1"
pointer="${2:-}"

rsync -a --exclude staged/ --exclude branches/ "$fixture"/ ./
# The fixture keeps its manifest as package.fixture.json, so GitHub doesn't
# treat it as a real dependency manifest (Dependabot alerts and PRs).
if [[ -f package.fixture.json ]]; then
  mv package.fixture.json package.json
fi

if [[ -n "$pointer" ]]; then
  printf '\n' >> CLAUDE.md
  cat "$pointer" >> CLAUDE.md
fi

git init -q -b main
git config user.name "Eval Fixture"
git config user.email "fixture@example.com"
# The runner's global signing or hooks must not break or slow down the fixture.
git config commit.gpgsign false
git config core.hooksPath /dev/null

commit() {
  local message="$1"
  shift
  git add -- "$@"
  git commit -q -m "$message"
}
# A fixture's history comes from <fixture>.history.sh next to it, which calls
# commit; without one, everything is a single initial commit.
if [[ -f "$fixtures/$1.history.sh" ]]; then
  # shellcheck source=/dev/null
  source "$fixtures/$1.history.sh"
else
  commit "Initial commit" .
fi

if [[ -d "$fixture/branches" ]]; then
  for branch_dir in "$fixture/branches"/*/; do
    branch="$(basename "$branch_dir")"
    git switch -q -c "$branch"
    rsync -a "$branch_dir" ./
    git add -A
    git commit -q -m "Add $branch"
    git switch -q main
  done
fi

if [[ "$staged" == true ]]; then
  rsync -a "$fixture/staged"/ ./
  (cd "$fixture/staged" && find . -type f) | git add --pathspec-from-file=-
fi
