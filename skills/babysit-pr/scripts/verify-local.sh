#!/usr/bin/env bash
# Runs a pull request's before-merge checks on this machine and records the
# result as the commit status `local-verification` on its head SHA, so branch
# protection can require it. The commands are the `Before merging:` list under
# `## Verifying your work` in the base branch's CLAUDE.md, never the PR's own.
# Refuses PRs from forks and from authors without write access, since it runs
# their code here. No model runs in it.
#
# Usage: verify-local.sh <pr>   (from inside a clone of the repository)
# Exit codes: 0 verified or already verified, 1 failed or refused, 2 usage error.
set -euo pipefail

usage() {
  sed -n '2,10s/^# \{0,1\}//p' "$0" >&2
  exit 2
}

[[ $# == 1 ]] || usage
pr="$1"
repo="$(gh repo view --json nameWithOwner --jq .nameWithOwner)"
view="$(gh pr view "$pr" --json headRefOid,baseRefName,isCrossRepository,author)"
sha="$(jq -r .headRefOid <<<"$view")"
base="$(jq -r .baseRefName <<<"$view")"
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

state="$(gh api "repos/$repo/commits/$sha/statuses" |
  jq -r '[.[] | select(.context == "local-verification")][0].state // ""')"
if [[ "$state" == success ]]; then
  echo "already verified: $sha has local-verification success"
  exit 0
fi

# post_status <state> <description>: GitHub cuts descriptions at 140 characters.
post_status() {
  gh api "repos/$repo/statuses/$sha" -f state="$1" -f context=local-verification \
    -f description="${2:0:140}" >/dev/null
  echo "local-verification $1: $2"
}

git fetch -q origin "$base" "+refs/pull/$pr/head:refs/verify-local/$pr"
if [[ "$(git rev-parse "refs/verify-local/$pr")" != "$sha" ]]; then
  echo "PR #$pr moved past $sha while fetching. Run this again."
  exit 1
fi

# The first inline code span of each top-level item after `Before merging:`,
# inside `## Verifying your work`, up to the next heading outside a fence.
commands=()
while IFS= read -r command; do
  commands+=("$command")
done < <(git show "origin/$base:CLAUDE.md" 2>/dev/null | awk '
  /^[[:space:]]*```/ { fence = !fence; next }
  fence { next }
  /^#/ { list = 0; section = ($0 ~ /^## Verifying your work[[:space:]]*$/); next }
  section && /^Before merging:/ { list = 1; next }
  list && /^- / && match($0, /`[^`]+`/) { print substr($0, RSTART + 1, RLENGTH - 2) }
')

if [[ ${#commands[@]} == 0 ]]; then
  post_status success "no before-merge checks"
  exit 0
fi
for command in "${commands[@]}"; do
  if [[ "$command" =~ \<[^\>]+\> ]]; then
    post_status failure "placeholder in Before merging command: $command"
    exit 1
  fi
done

work="$(mktemp -d)"
cleanup() {
  git worktree remove --force "$work/tree" 2>/dev/null || true
  rm -rf "$work"
}
trap cleanup EXIT
git worktree add -q --detach "$work/tree" "$sha"

comment="$work/comment.md"
printf '## Local verification of %s\n\n' "$sha" >"$comment"
result=success
description="passed: ${#commands[@]} before-merge commands"
for command in "${commands[@]}"; do
  if [[ $result == failure ]]; then
    printf '$ %s\nnot run\n\n' "$command" >>"$comment"
    continue
  fi
  code=0
  (cd "$work/tree" && bash -c "$command") >"$work/output" 2>&1 || code=$?
  {
    printf '$ %s\nexit %s\n\n<details><summary>Last 50 lines of output</summary>\n\n````text\n' "$command" "$code"
    tail -n 50 "$work/output"
    printf '````\n\n</details>\n\n'
  } >>"$comment"
  if [[ $code != 0 ]]; then
    result=failure
    description="failed: $command (exit $code)"
  fi
done

post_status "$result" "$description"
gh pr comment "$pr" --body-file "$comment" >/dev/null
[[ $result == success ]]
