#!/usr/bin/env bash
# Lists what /babysit-pr may act on in a pull request, from users with write,
# maintain, or admin permission: unresolved review threads, change requests and
# PR comments made since the last push, and the latest review-change verdict if
# it requested changes on the current head. Everything else that is open goes
# under not_acted_on with its URL and author only, so text from untrusted users
# never reaches the agent. changes_requested says whether a write user's latest
# review still requests changes, for the pr:changes-requested label.
#
# Usage: trusted-threads.sh <owner/repo> <pr>
# Prints: {"act": [{kind, thread_id?, path?, line?, author, body, url}],
#          "not_acted_on": [{kind, author, url}], "changes_requested": bool}
#          kind is thread, review, comment, or verdict.
# Exit codes: 0 listed, 1 gh failed, 2 usage error.
set -euo pipefail

usage() {
  sed -n '2,15s/^# \{0,1\}//p' "$0" >&2
  exit 2
}

[[ $# == 2 ]] || usage
repo="$1"
pr="$2"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

graphql() {
  gh api graphql -f query="$1" -F owner="${repo%%/*}" -F name="${repo#*/}" -F number="$pr" "${@:2}"
}

graphql 'query($owner: String!, $name: String!, $number: Int!) {
  repository(owner: $owner, name: $name) { pullRequest(number: $number) {
    headRefOid commits(last: 1) { nodes { commit { committedDate } } }
  } } }' >"$tmp/head.json"

# paginate <connection> <node fields>: every node of the PR's connection, as
# one JSON array, following endCursor until the last page.
paginate() {
  local query after="" page="$tmp/page.json" next
  query='query($owner: String!, $name: String!, $number: Int!, $after: String) {
    repository(owner: $owner, name: $name) { pullRequest(number: $number) {
      '"$1"'(first: 100, after: $after) { pageInfo { hasNextPage endCursor } nodes { '"$2"' } }
    } } }'
  : >"$tmp/$1.jsonl"
  while :; do
    if [[ -n "$after" ]]; then graphql "$query" -f after="$after" >"$page"; else graphql "$query" >"$page"; fi
    jq -c ".data.repository.pullRequest.$1.nodes // [] | .[]" "$page" >>"$tmp/$1.jsonl"
    [[ "$(jq -r ".data.repository.pullRequest.$1.pageInfo.hasNextPage // false" "$page")" == true ]] || break
    next="$(jq -r ".data.repository.pullRequest.$1.pageInfo.endCursor // empty" "$page")"
    if [[ -z "$next" || "$next" == "$after" ]]; then
      echo "trusted-threads: GitHub returned the same page of $1 twice" >&2
      exit 1
    fi
    after="$next"
  done
  jq -s . "$tmp/$1.jsonl" >"$tmp/$1.json"
}

paginate reviewThreads 'id isResolved path line comments(first: 100) { nodes { author { login } body url } }'
paginate reviews 'author { login } state body url submittedAt'
paginate comments 'author { login } body url createdAt'

# Every login that wrote something, and whether it may be trusted. A 404 means
# the user isn't a collaborator; any other failure stops the script, so a rate
# limit never turns the owner into a stranger.
trusted='[]'
while IFS= read -r login; do
  if permission="$(gh api "repos/$repo/collaborators/$login/permission" --jq .permission 2>"$tmp/err")"; then
    :
  elif grep -q 'HTTP 404' "$tmp/err"; then
    permission=none
  else
    echo "trusted-threads: couldn't check $login's permission: $(cat "$tmp/err")" >&2
    exit 1
  fi
  case "$permission" in
    admin | maintain | write) trusted="$(jq -c --arg l "$login" '. + [$l]' <<<"$trusted")" ;;
  esac
done < <(jq -rn --slurpfile t "$tmp/reviewThreads.json" --slurpfile r "$tmp/reviews.json" --slurpfile c "$tmp/comments.json" '
  [$t[0][] | select(.isResolved | not) | .comments.nodes[].author.login]
  + [$r[0][].author.login] + [$c[0][].author.login]
  | map(select(. != null)) | unique | .[]')

jq -n --argjson trusted "$trusted" --slurpfile head "$tmp/head.json" \
  --slurpfile t "$tmp/reviewThreads.json" --slurpfile r "$tmp/reviews.json" --slurpfile c "$tmp/comments.json" '
  def ok: . as $l | $l != null and ($trusted | index($l) != null);
  def verdict_marker: contains("<!-- review-change:");
  $head[0].data.repository.pullRequest as $pr
  | ($pr.commits.nodes[0].commit.committedDate // "") as $pushed
  | [$t[0][] | select(.isResolved | not)] as $threads
  # The latest approving, requesting, or dismissed review of each reviewer.
  | [$r[0][] | select(.state == "APPROVED" or .state == "CHANGES_REQUESTED" or .state == "DISMISSED")]
    | group_by(.author.login) | map(max_by(.submittedAt)) | map(select(.state == "CHANGES_REQUESTED")) as $requests
  | [$requests[] | select(.submittedAt > $pushed)] as $new_requests
  | [$c[0][] | select(.createdAt > $pushed)
      | select((.body | verdict_marker) or (.body | startswith("## Local verification of")) | not)] as $new_comments
  | [$c[0][] | select(.body | verdict_marker)
      | .tally = (try (.body | capture("<!-- review-change: (?<t>\\{.*\\}) -->").t | fromjson) catch null)] as $verdicts
  | {
      act: (
        [$threads[] | select(.comments.nodes[0].author.login | ok)
          | {kind: "thread", thread_id: .id, path, line,
             author: .comments.nodes[0].author.login,
             body: ([.comments.nodes[] | select(.author.login | ok) | "\(.author.login): \(.body)"] | join("\n\n")),
             url: .comments.nodes[0].url}]
        + [$new_requests[] | select(.author.login | ok) | {kind: "review", author: .author.login, body, url}]
        + [$new_comments[] | select(.author.login | ok) | {kind: "comment", author: .author.login, body, url}]
        + ([$verdicts[] | select(.author.login | ok)] | if length > 0 then [last
            | select(.tally.sha == $pr.headRefOid and .tally.verdict == "changes-requested")
            | {kind: "verdict", author: .author.login, body, url}] else [] end)
      ),
      not_acted_on: (
        [$threads[] | select(.comments.nodes[0].author.login | ok | not)
          | {kind: "thread", author: .comments.nodes[0].author.login, url: .comments.nodes[0].url}]
        + [$new_requests[] | select(.author.login | ok | not) | {kind: "review", author: .author.login, url}]
        + [$new_comments[] | select(.author.login | ok | not) | {kind: "comment", author: .author.login, url}]
        + [$verdicts[] | select(.author.login | ok | not) | {kind: "verdict", author: .author.login, url}]
      ),
      changes_requested: ([$requests[] | select(.author.login | ok)] | length > 0)
    }'
