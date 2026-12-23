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
"$(dirname "$0")/trusted-pr.sh" "$pr" || exit 1
view="$(gh pr view "$pr" --json headRefOid,baseRefName)"
sha="$(jq -r .headRefOid <<<"$view")"
base="$(jq -r .baseRefName <<<"$view")"

# Anyone with push access can post this status, so only this account's counts.
login="$(gh api user | jq -r .login)"
latest="$(gh api "repos/$repo/commits/$sha/statuses" |
  jq -r '[.[] | select(.context == "local-verification")][0] | "\(.state) \(.creator.login)"')"
if [[ "$latest" == "success $login" ]]; then
  echo "already verified: $sha has local-verification success by @$login"
  exit 0
fi

# post_status <state> <description>: GitHub cuts descriptions at 140 characters.
post_status() {
  gh api "repos/$repo/statuses/$sha" -f state="$1" -f context=local-verification \
    -f description="${2:0:140}" >/dev/null
  echo "local-verification $1: $2"
}

# Fetch the base and the PR head into refs of their own, so the base's
# CLAUDE.md is read fresh whatever the clone's fetch refspec covers.
base_ref="refs/verify-local/$pr-base"
head_ref="refs/verify-local/$pr"
delete_refs() { git update-ref -d "$base_ref" 2>/dev/null || true; git update-ref -d "$head_ref" 2>/dev/null || true; }
trap delete_refs EXIT
git fetch -q origin "+refs/heads/$base:$base_ref" "+refs/pull/$pr/head:$head_ref"
if [[ "$(git rev-parse "$head_ref")" != "$sha" ]]; then
  echo "PR #$pr moved past $sha while fetching. Run this again."
  exit 1
fi

# The first inline code span of each top-level item after `Before merging:`,
# inside `## Verifying your work`, up to the next heading outside a fence. An
# item without one comes out marked with \001, so it fails instead of being
# skipped.
commands=()
while IFS= read -r command; do
  commands+=("$command")
done < <(git cat-file -e "$base_ref:CLAUDE.md" 2>/dev/null && git show "$base_ref:CLAUDE.md" | awk '
  fence { if ($0 ~ ("^[[:space:]]*" fence)) fence = ""; next }
  /^[[:space:]]*(```|~~~)/ { match($0, /(```|~~~)/); fence = substr($0, RSTART, 3); next }
  /^##?#?#?#?#?([ \t]|$)/ { list = 0; section = ($0 ~ /^## Verifying your work[[:space:]]*$/); next }
  section && /^Before merging:/ { list = 1; next }
  list && /^([-*+]|[0-9]+[.)])[[:space:]]/ {
    if (match($0, /`[^`]+`/)) print substr($0, RSTART + 1, RLENGTH - 2)
    else print "\001" $0
  }
')

if [[ ${#commands[@]} == 0 ]]; then
  post_status success "no before-merge checks"
  exit 0
fi
for command in "${commands[@]}"; do
  if [[ "$command" == $'\001'* ]]; then
    post_status failure "can't read Before merging command: ${command#$'\001'}"
    exit 1
  elif [[ "$command" =~ \<[A-Za-z][^\<\>]*\> ]]; then
    post_status failure "placeholder in Before merging command: $command"
    exit 1
  fi
done

work="$(mktemp -d)"
cleanup() {
  git worktree remove --force "$work/tree" 2>/dev/null || true
  rm -rf "$work"
  delete_refs
}
trap cleanup EXIT
git worktree add -q --detach "$work/tree" "$sha"

comment="$work/comment.md"
# GitHub rejects comments over 65536 characters, so each command's output gets
# an equal share of 60000 bytes, cut back to whole UTF-8 characters.
share=$((60000 / ${#commands[@]}))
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
    tail -n 50 "$work/output" | tail -c "$share" | { iconv -c -f UTF-8 -t UTF-8 || true; }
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
