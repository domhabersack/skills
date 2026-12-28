#!/usr/bin/env bash
# Answers one item on a pull request's act list, in the form trusted-threads.sh
# reads. `fixed` names the pushed commit and resolves a thread. `ask` posts a
# question, reasons, or why nothing needs to change, and leaves a thread open.
# The item is its url on the list, which is read again first, so only a write
# user's unanswered item can be answered. Its url changes with each new comment
# in a thread and each edit, so a request the agent hasn't read isn't closed.
#
# Usage: reply.sh <pr> fixed <url> <sha>
#        reply.sh <pr> ask <url> <file with the text>
# Exit codes: 0 answered, 1 refused or gh failed, 2 usage error.
set -euo pipefail

usage() {
  sed -n '2,11s/^# \{0,1\}//p' "$0" >&2
  exit 2
}
refuse() {
  echo "refused: $1"
  exit 1
}

[[ $# == 4 && "$1" =~ ^[0-9]+$ ]] || usage
pr="$1"
url="$3"
case "$2" in
  fixed) [[ "$4" =~ ^[0-9a-f]{7,40}$ ]] || usage ;;
  ask) [[ -f "$4" ]] || usage ;;
  *) usage ;;
esac

repo="$(gh repo view --json nameWithOwner --jq .nameWithOwner)"
item="$("$(dirname "$0")/trusted-threads.sh" "$repo" "$pr" | jq -c --arg url "$url" '[.act[] | select(.url == $url)][0] // empty')"
[[ -n "$item" ]] || refuse "$url isn't on PR #$pr's act list: it's answered already, it isn't from a user with write access, or someone added to or edited it since you read it. Run trusted-threads.sh again."
kind="$(jq -r .kind <<<"$item")"
[[ "$kind" != verdict ]] || refuse "a review-change verdict needs no answer; the next push makes it stale."
[[ "$kind" != review || -n "$(jq -r '.body // ""' <<<"$item")" ]] ||
  refuse "a change request with no text has nothing to answer. The next push closes it; if you push nothing, list it for the owner."

body="$(mktemp)"
trap 'rm -f "$body"' EXIT
if [[ "$2" == fixed ]]; then
  head="$(gh pr view "$pr" --json headRefOid | jq -r .headRefOid)"
  relation="$(gh api "repos/$repo/compare/$4...$head" --jq .status 2>/dev/null || true)"
  [[ "$relation" == ahead || "$relation" == identical ]] ||
    refuse "$4 isn't in PR #$pr on GitHub. Push it first."
  printf 'Fixed in %s.' "$4" >"$body"
else
  grep -q '[^[:space:]]' "$4" || refuse "$4 is empty."
  [[ "$kind" != thread || ! "$(cat "$4")" =~ ^Fixed\ in\ [0-9a-f]{7,40}\. ]] ||
    refuse "the text starts like a fix reply, which would close the thread. Reword it, or use fixed."
  printf '%s' "$(cat "$4")" >"$body"
fi

if [[ "$kind" != thread ]]; then
  printf '\n\n<!-- babysit-pr: answered %s -->\n' "$url" >>"$body"
  # Read as trusted-threads.sh will: the marker must count, or the item stays
  # on the list and the text joins it as a request.
  jq -L "$(dirname "$0")" -Rse 'include "markers";
    (startswith("## Local verification of") | not) and (tail_marker | startswith("<!-- babysit-pr: answered "))' "$body" >/dev/null ||
    refuse "the text would hide the answered marker. Close every code fence, with as many backticks as opened it, and don't start with '## Local verification of'."
  gh pr comment "$pr" --body-file "$body" >/dev/null
  echo "answered $url"
  exit 0
fi

thread="$(jq -r .thread_id <<<"$item")"
gh api "repos/$repo/pulls/$pr/comments/$(jq -r .reply_to <<<"$item")/replies" -F body=@"$body" >/dev/null
if [[ "$2" == fixed ]]; then
  # shellcheck disable=SC2016
  gh api graphql -f query='mutation($id: ID!) { resolveReviewThread(input: {threadId: $id}) { thread { isResolved } } }' -f id="$thread" >/dev/null
  echo "replied and resolved $url"
  exit 0
fi
# A question in a resolved thread is collapsed on GitHub, so open it again.
# shellcheck disable=SC2016
resolved="$(gh api graphql -f query='query($id: ID!) { node(id: $id) { ... on PullRequestReviewThread { isResolved } } }' -f id="$thread" | jq -r .data.node.isResolved)"
if [[ "$resolved" == true ]]; then
  # shellcheck disable=SC2016
  gh api graphql -f query='mutation($id: ID!) { unresolveReviewThread(input: {threadId: $id}) { thread { isResolved } } }' -f id="$thread" >/dev/null
fi
echo "replied, and left $url open"
