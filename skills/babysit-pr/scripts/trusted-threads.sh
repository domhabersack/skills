#!/usr/bin/env bash
# Lists what /babysit-pr may act on in a pull request, from users with write,
# maintain, or admin permission: unresolved review threads, and threads this
# gh account resolved whose last write user's comment isn't its own `Fixed in
# <sha>.` reply; reviews of any state but a dismissed change request, and PR
# comments, that no write user has answered (with a comment whose last line
# is `<!-- babysit-pr: answered <url> -->`, or the one-line `Fixed in <sha>.`
# form of it at the top or after a blank line, outside any open code fence);
# change requests with no body made since the last push; and the latest
# review-change verdict if it requested changes on the current head. A
# reviewer's approval, dismissed by a push or not, supersedes their earlier
# reviews. Everyone else's open threads, thread replies, and unanswered reviews
# and comments go under not_acted_on with their URL and author only, so text
# from untrusted users never reaches the agent. changes_requested says whether
# a write user's latest review still requests changes (pr:changes-requested).
#
# Usage: trusted-threads.sh <owner/repo> <pr>
# Prints: {"act": [{kind, thread_id?, path?, line?, reply_to?, author, body,
#          url}],
#          "not_acted_on": [{kind, author, url}], "changes_requested": bool}
#          kind is thread, review, comment, or verdict.
# Exit codes: 0 listed, 1 gh failed, 2 usage error.
set -euo pipefail

usage() {
  sed -n '2,22s/^# \{0,1\}//p' "$0" >&2
  exit 2
}

[[ $# == 2 ]] || usage
repo="$1"
pr="$2"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

graphql() {
  gh api graphql -f query="$1" -f owner="${repo%%/*}" -f name="${repo#*/}" -F number="$pr" "${@:2}"
}

graphql 'query($owner: String!, $name: String!, $number: Int!) {
  repository(owner: $owner, name: $name) { pullRequest(number: $number) {
    headRefOid commits(last: 1) { nodes { commit { committedDate } } }
  } } }' >"$tmp/head.json"

# The session's login, which resolves a thread after its fix reply.
me="$(gh api user --jq .login)"

# paginate <connection> <node fields> [<arguments>]: every node of the PR's
# connection, as one JSON array, following endCursor until the last page.
paginate() {
  local query after="" page="$tmp/page.json" next
  query='query($owner: String!, $name: String!, $number: Int!, $after: String) {
    repository(owner: $owner, name: $name) { pullRequest(number: $number) {
      '"$1"'(first: 100, after: $after'"${3:+, $3}"') { pageInfo { hasNextPage endCursor } nodes { '"$2"' } }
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

paginate reviewThreads 'id isResolved resolvedBy { login } path line comments(first: 100) { pageInfo { hasNextPage endCursor } nodes { author { login } body url } }'

# A thread's comments come 100 to a page too, so each longer thread is read
# to its last page, and its comments joined into one list.
thread_query='query($id: ID!, $after: String) { node(id: $id) { ... on PullRequestReviewThread {
  comments(first: 100, after: $after) { pageInfo { hasNextPage endCursor } nodes { author { login } body url } } } } }'
while read -r id after; do
  : >"$tmp/more.jsonl"
  while :; do
    gh api graphql -f query="$thread_query" -f id="$id" -f after="$after" >"$tmp/page.json"
    jq -c '.data.node.comments.nodes // [] | .[]' "$tmp/page.json" >>"$tmp/more.jsonl"
    [[ "$(jq -r '.data.node.comments.pageInfo.hasNextPage // false' "$tmp/page.json")" == true ]] || break
    next="$(jq -r '.data.node.comments.pageInfo.endCursor // empty' "$tmp/page.json")"
    if [[ -z "$next" || "$next" == "$after" ]]; then
      echo "trusted-threads: GitHub returned the same page of thread $id twice" >&2
      exit 1
    fi
    after="$next"
  done
  jq --arg id "$id" --slurpfile more "$tmp/more.jsonl" \
    'map(if .id == $id then .comments.nodes += $more else . end)' "$tmp/reviewThreads.json" >"$tmp/joined.json"
  mv "$tmp/joined.json" "$tmp/reviewThreads.json"
done < <(jq -r '.[] | select(.comments.pageInfo.hasNextPage == true) | "\(.id) \(.comments.pageInfo.endCursor)"' "$tmp/reviewThreads.json")
paginate reviews 'author { login } state body url submittedAt'
paginate comments 'author { login } body url createdAt'
paginate timelineItems '... on ReviewDismissedEvent { previousReviewState review { url } }' 'itemTypes: [REVIEW_DISMISSED_EVENT]'

# Every login that wrote something, and whether it may be trusted. A 404 means
# the user isn't a collaborator; any other failure stops the script, so a rate
# limit never turns the owner into a stranger.
trusted='[]'
while IFS= read -r login; do
  if ! permission="$(gh api "repos/$repo/collaborators/$login/permission" --jq .permission 2>"$tmp/err")"; then
    if ! grep -q 'HTTP 404' "$tmp/err"; then
      echo "trusted-threads: couldn't check $login's permission: $(cat "$tmp/err")" >&2
      exit 1
    fi
    continue
  fi
  case "$permission" in
    admin | maintain | write) trusted="$(jq -c --arg l "$login" '. + [$l]' <<<"$trusted")" ;;
  esac
done < <(jq -rn --slurpfile t "$tmp/reviewThreads.json" --slurpfile r "$tmp/reviews.json" --slurpfile c "$tmp/comments.json" '
  [$t[0][].comments.nodes[].author.login]
  + [$r[0][].author.login] + [$c[0][].author.login]
  | map(select(. != null)) | unique | .[]')

jq -n --argjson trusted "$trusted" --arg me "$me" --slurpfile head "$tmp/head.json" \
  --slurpfile t "$tmp/reviewThreads.json" --slurpfile r "$tmp/reviews.json" --slurpfile c "$tmp/comments.json" \
  --slurpfile d "$tmp/timelineItems.json" '
  def ok: . as $l | $l != null and ($trusted | index($l) != null);
  # GitHub leaves a thread resolved when someone replies in it, so a thread
  # this account resolved stays closed only while the last write user to
  # comment in it is this account, with its "Fixed in <sha>." reply. A
  # new request from a write user, or a question from the agent, opens it
  # again; a reply from a stranger does not.
  def fixed_by_me: [.comments.nodes[] | select(.author.login | ok)] | last
    | . != null and .author.login == $me and ((.body // "") | test("^Fixed in [0-9a-f]{7,40}\\."));
  def open_thread: select((.isResolved | not) or (.resolvedBy.login == $me and (fixed_by_me | not)));
  # A thread goes by its last comment from a write user other than this
  # account, so reply.sh refuses an answer to a thread someone has added to
  # since the list was read.
  def last_request: [.comments.nodes[] | select(.author.login | ok)]
    | ([.[] | select(.author.login != $me)] | last) // last | .url;
  # A comment is named by the part of its URL after "#", which a rename or a
  # transfer of the repository leaves as it is.
  def key: (. // "") | if test("#") then split("#") | last else . end;
  # Each PR comment is classified once, by its last non-blank line, where
  # review-change writes its tally and the agent its answered marker. A comment
  # that only mentions either is an ordinary comment. The comment verify-local.sh
  # posts is mostly command output, so one from a write user is never a marker.
  # A marker counts only in two forms, and never inside a fence as this pass
  # reads fences, which is line by line rather than as Markdown does, so a
  # layout it misreads can go either way (spec Concerns): its line is the
  # marker alone after up to three spaces, or, for an answer, the agent
  # one-line "Fixed in <sha>." form at the top of the comment or after a blank
  # line. A fence opened above it and never closed makes it code. One pass
  # over the lines, so a long comment costs no more than reading it.
  # An open fence is kept as its opening run, which a closing run starts with,
  # so each line is tested against fixed patterns only. A backtick run followed
  # by another backtick on its line is inline code, not a fence. A fence may
  # start a list item, after its bullet or number.
  def fence_open: reduce .[] as $x (null; . as $f
      | if $f == null then
          [$x | capture("^ {0,3}(?:(?:[-+*]|[0-9]{1,9}[.)]) +)?(?:(?<b>`{3,})[^`]*|(?<t>~{3,}).*)$")] | .[0] | .b // .t
        elif [$x | capture("^ {0,3}(?<r>`+|~+)\\s*$")] | .[0].r // "" | startswith($f) then null
        else $f end);
  def tail_marker: [split("\n")[] | rtrimstr("\r")] as $ls
    | ([range($ls | length) | select($ls[.] | test("\\S"))] | last) as $i
    | if $i == null or ($ls[:$i] | fence_open) != null then ""
      else $ls[$i] as $l
      | if $l | test("^ {0,3}<!-- ") then $l | sub("^ +"; "")
        elif ($i == 0 or ($ls[$i - 1] | test("\\S") | not))
          and ($l | test("^Fixed in [0-9a-f]{7,40}\\. <!-- babysit-pr: answered [^>]* -->\\s*$"))
        then "<!-- " + ($l | split("<!-- ") | last)
        else "" end
      end;
  def marker: (.body // "") as $b | ($b | tail_marker) as $m
    | if (.author.login | ok) and ($b | startswith("## Local verification of")) then "local"
      elif $m | test("^<!-- review-change: \\{.*\\} -->\\s*$") then "verdict"
      elif $m | test("^<!-- babysit-pr: answered [^>]* -->\\s*$") then "answer"
      else "none" end;
  $head[0].data.repository.pullRequest as $pr
  | ($pr.commits.nodes[0].commit.committedDate // "") as $pushed
  | [$t[0][] | open_thread] as $threads
  | [$c[0][] | .marker = marker] as $comments
  # URLs a write user answered with `<!-- babysit-pr: answered <url>... -->`.
  | [$comments[] | select((.author.login | ok) and .marker == "answer")
      | .body | tail_marker | capture("<!-- babysit-pr: answered (?<u>[^>]*?) -->").u | splits("\\s+") | select(. != "") | key] as $answered
  | def unanswered: .url | key | IN($answered[]) | not;
  # A dismissed review keeps the state its dismissal event names. A push
  # dismisses only approvals, which still count as approvals; a dismissed
  # change request was withdrawn by hand.
  ([$d[0][] | select(.review.url != null) | {key: (.review.url | key), value: .previousReviewState}]
      | from_entries) as $was
  | [$r[0][] | (if .state == "DISMISSED" then $was[.url | key] else null end) as $w
      | .approval = (.state == "APPROVED" or $w == "APPROVED") | .withdrawn = ($w == "CHANGES_REQUESTED")] as $reviews
  # Each reviewer'"'"'s latest approval supersedes their earlier reviews. A review
  # with a body counts whatever its state: a push dismisses stale approvals,
  # including one that asks for something nobody has answered.
  | ([$reviews[] | select(.approval and .author != null)] | group_by(.author.login)
      | map({key: .[0].author.login, value: (map(.submittedAt) | max)}) | from_entries) as $approved_at
  | [$reviews[] | select((.body // "") != "" and (.withdrawn | not))
      | select((.author.login | ok) and unanswered
      and (.approval or .submittedAt > ($approved_at[.author.login] // "")))] as $open_reviews
  # Write users whose latest approving, requesting, or dismissed review requests changes.
  | [$r[0][] | select(.state == "APPROVED" or .state == "CHANGES_REQUESTED" or .state == "DISMISSED")]
    | group_by(.author.login) | map(max_by(.submittedAt)) | map(select(.state == "CHANGES_REQUESTED" and (.author.login | ok))) as $requests
  # A change request with no body has nothing to answer: a push closes it.
  | [$requests[] | select((.body // "") == "" and .submittedAt > $pushed)] as $new_bare_requests
  | [$comments[] | select((.author.login | ok) and .marker == "none" and unanswered)] as $open_comments
  | [$comments[] | select(.marker == "verdict")
      | .tally = (try (.body | tail_marker | capture("<!-- review-change: (?<t>\\{.*\\}) -->").t | fromjson) catch null)] as $verdicts
  | {
      act: (
        [$threads[] | select(.comments.nodes[0].author.login | ok)
          | {kind: "thread", thread_id: .id, path, line,
             author: .comments.nodes[0].author.login,
             body: ([.comments.nodes[] | select(.author.login | ok) | "\(.author.login): \(.body)"] | join("\n\n")),
             url: last_request, reply_to: (.comments.nodes[0].url | key | ltrimstr("discussion_r"))}]
        + [$open_reviews[], $new_bare_requests[]
            | {kind: "review", author: .author.login, body, url}]
        + [$open_comments[] | {kind: "comment", author: .author.login, body, url}]
        + [[$verdicts[] | select(.author.login | ok)][-1:][]
            | select(.tally.sha == $pr.headRefOid and .tally.verdict == "changes-requested")
            | {kind: "verdict", author: .author.login, body, url}]
      ),
      # Strangers'"'"' reviews and comments stay listed until a write user answers them.
      not_acted_on: (
        [$threads[] | select(.comments.nodes[0].author.login | ok | not)
          | {kind: "thread", author: .comments.nodes[0].author.login, url: .comments.nodes[0].url}]
        # A stranger'"'"'s reply in a write user'"'"'s thread stays out of its body.
        + [$threads[] | select(.comments.nodes[0].author.login | ok) | .comments.nodes[1:][]
            | select(.author.login | ok | not) | {kind: "thread", author: .author.login, url}]
        # So does one after the agent'"'"'s fix in a thread it resolved.
        + [$t[0][] | select(.isResolved and .resolvedBy.login == $me and fixed_by_me)
            | .comments.nodes as $n | ([range($n | length) | select($n[.].author.login | ok)] | last) as $i
            | $n[$i + 1:][] | {kind: "thread", author: .author.login, url}]
        + [$reviews[] | select((.author.login | ok | not) and unanswered and (.withdrawn | not)
            and (.state == "CHANGES_REQUESTED" or (.body // "") != ""))
            | {kind: "review", author: .author.login, url}]
        + [$comments[] | select((.author.login | ok | not) and unanswered and .marker != "verdict")
            | {kind: "comment", author: .author.login, url}]
        + [$verdicts[] | select((.author.login | ok | not) and unanswered) | {kind: "verdict", author: .author.login, url}]
      ),
      changes_requested: ($requests | length > 0)
    }'
