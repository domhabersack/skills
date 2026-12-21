#!/usr/bin/env bash
# Lists what /babysit-pr may act on in a pull request: unresolved review
# threads, changes-requested reviews, and the latest review-change verdict,
# from users with write, maintain, or admin permission. Everything else that is
# unresolved goes under not_acted_on with its URL and author only, so text
# from untrusted users never reaches the agent.
#
# Usage: trusted-threads.sh <owner/repo> <pr>
# Prints: {"act": [{kind, thread_id?, path?, line?, author, body, url}],
#          "not_acted_on": [{kind, author, url}]}
# Exit codes: 0 listed, 1 gh failed, 2 usage error.
set -euo pipefail

usage() {
  sed -n '2,12s/^# \{0,1\}//p' "$0" >&2
  exit 2
}

[[ $# == 2 ]] || usage
repo="$1"
pr="$2"

query='query($owner: String!, $name: String!, $number: Int!) {
  repository(owner: $owner, name: $name) { pullRequest(number: $number) {
    headRefOid
    reviewThreads(first: 100) { nodes { id isResolved path line
      comments(first: 50) { nodes { author { login } body url } } } }
    reviews(last: 100) { nodes { author { login } state body url } }
    comments(last: 100) { nodes { author { login } body url } }
  } } }'
data="$(gh api graphql -f query="$query" -F owner="${repo%%/*}" -F name="${repo#*/}" -F number="$pr")"

# Every login that wrote something unresolved, and whether it may be trusted.
trusted='[]'
while IFS= read -r login; do
  [[ -n "$login" ]] || continue
  permission="$(gh api "repos/$repo/collaborators/$login/permission" --jq .permission 2>/dev/null || true)"
  case "$permission" in
    admin | maintain | write) trusted="$(jq -c --arg l "$login" '. + [$l]' <<<"$trusted")" ;;
  esac
done < <(jq -r '.data.repository.pullRequest
  | ([.reviewThreads.nodes[] | select(.isResolved | not) | .comments.nodes[].author.login]
    + [.reviews.nodes[].author.login] + [.comments.nodes[].author.login])
  | unique | .[]' <<<"$data")

jq --argjson trusted "$trusted" '
  def ok: . as $l | $trusted | index($l) != null;
  .data.repository.pullRequest as $pr
  | [$pr.reviewThreads.nodes[] | select(.isResolved | not)] as $threads
  | [$pr.reviews.nodes[] | select(.state == "CHANGES_REQUESTED" and .body != "")] as $reviews
  | [$pr.comments.nodes[] | select(.body | contains("<!-- review-change:"))] as $verdicts
  | {
      act: (
        [$threads[] | select(.comments.nodes[0].author.login | ok)
          | {kind: "thread", thread_id: .id, path, line,
             author: .comments.nodes[0].author.login,
             body: ([.comments.nodes[] | select(.author.login | ok) | "\(.author.login): \(.body)"] | join("\n\n")),
             url: .comments.nodes[0].url}]
        + [$reviews[] | select(.author.login | ok) | {kind: "review", author: .author.login, body, url}]
        + ([$verdicts[] | select(.author.login | ok)] | if length > 0 then [last
            | {kind: "verdict", author: .author.login, body, url}] else [] end)
      ),
      not_acted_on: (
        [$threads[] | select(.comments.nodes[0].author.login | ok | not)
          | {kind: "thread", author: .comments.nodes[0].author.login, url: .comments.nodes[0].url}]
        + [$reviews[] | select(.author.login | ok | not) | {kind: "review", author: .author.login, url}]
        + [$verdicts[] | select(.author.login | ok | not) | {kind: "verdict", author: .author.login, url}]
      )
    }' <<<"$data"
