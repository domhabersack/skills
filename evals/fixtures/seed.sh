#!/bin/bash
# Adds a seeded branch to a staged fixture repo, for evals that review a change.
# Usage: seed.sh <seed>   (run in the staged repo, after stage.sh)
#
# seeds/<seed>/branch holds the branch name. Each numbered directory under
# seeds/<seed>/ becomes one commit, in order: its `message` file is the commit
# message, the paths listed in its `remove` file are deleted, and its files/
# directory is copied over the repo. The branch is left checked out.
set -euo pipefail

seed="$(cd "$(dirname "$0")" && pwd)/seeds/$1"

git switch -q -c "$(cat "$seed/branch")"
for step in "$seed"/[0-9]*/; do
  if [[ -f "$step/remove" ]]; then
    xargs git rm -q -- <"$step/remove"
  fi
  if [[ -d "$step/files" ]]; then
    rsync -a "$step/files"/ ./
  fi
  git add -A
  git commit -q -F "$step/message"
done
