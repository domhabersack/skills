#!/usr/bin/env bash
# Refuses a pull request whose code isn't safe to run or push on this machine:
# one from a fork, or one whose author lacks write, maintain, or admin
# permission. /babysit-pr runs it before the agent checks anything out, and
# verify-local.sh before it runs the checks.
#
# Usage: trusted-pr.sh <pr>   (from inside a clone of the repository)
# Exit codes: 0 trusted, 1 refused (reason on stdout), 2 usage error.
set -euo pipefail

usage() {
  sed -n '2,8s/^# \{0,1\}//p' "$0" >&2
  exit 2
}

[[ $# == 1 ]] || usage
pr="$1"
repo="$(gh repo view --json nameWithOwner --jq .nameWithOwner)"
view="$(gh pr view "$pr" --json isCrossRepository,author)"
author="$(jq -r .author.login <<<"$view")"

if [[ "$(jq -r .isCrossRepository <<<"$view")" == true ]]; then
  echo "refused: PR #$pr comes from a fork, and running its code here isn't safe. Review it on GitHub instead."
  exit 1
fi
permission="$(gh api "repos/$repo/collaborators/$author/permission" --jq .permission 2>/dev/null || true)"
case "$permission" in
  admin | maintain | write) ;;
  *)
    echo "refused: @$author has no write access to $repo, and running their code here isn't safe."
    exit 1
    ;;
esac
