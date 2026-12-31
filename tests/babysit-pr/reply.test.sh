#!/usr/bin/env bash
# Tests skills/babysit-pr/scripts/reply.sh with the real trusted-threads.sh
# over a fake gh that keeps the pull request in $PR_JSON: a reply, a comment
# and a resolved thread change it, so the next read sees them.
set -euo pipefail

scripts="$(cd "$(dirname "$0")/../.." && pwd)/skills/babysit-pr/scripts"
dir="$(mktemp -d)"
trap 'rm -rf "$dir"' EXIT

mkdir "$dir/bin"
cat >"$dir/bin/gh" <<'GH'
#!/usr/bin/env bash
# Fake gh, for the session's login agent-bot. Every change is logged to $CALLS.
change() { jq "$@" "$PR_JSON" >"$PR_JSON.new" && mv "$PR_JSON.new" "$PR_JSON"; }
pr=.data.repository.pullRequest
args="$*"
case "$1 $2" in
  "repo view") echo octocat/hello ;;
  "api user") echo agent-bot ;;
  "api graphql")
    id="$(sed -n 's/.* id=\([^ ]*\).*/\1/p' <<<"$args")"
    case "$args" in
      *unresolveReviewThread*) echo "unresolve $id" >>"$CALLS"
        change --arg id "$id" "($pr.reviewThreads.nodes[] | select(.id == \$id)) |= (.isResolved = false | .resolvedBy = null)" ;;
      *resolveReviewThread*) echo "resolve $id" >>"$CALLS"
        change --arg id "$id" "($pr.reviewThreads.nodes[] | select(.id == \$id)) |= (.isResolved = true | .resolvedBy = {login: \"agent-bot\"})" ;;
      *isResolved*id=*) jq --arg id "$id" "{data: {node: ($pr.reviewThreads.nodes[] | select(.id == \$id))}}" "$PR_JSON" ;;
      *) cat "$PR_JSON" ;;
    esac
    ;;
  "api repos/octocat/hello/pulls/7/comments/"*"/replies")
    [[ "$3 $4" == "-F body=@"* ]] || { echo "unexpected: $args" >&2; exit 1; }
    n="${2%/replies}" n="${n##*/}"
    echo "reply $n" >>"$CALLS"
    change --arg n "$n" --rawfile body "${4#body=@}" \
      "($pr.reviewThreads.nodes[].comments.nodes | select(.[0].url | endswith(\"#discussion_r\" + \$n))) += [{author: {login: \"agent-bot\"}, body: \$body, url: \"https://x/7#discussion_r999\"}]"
    ;;
  "pr comment")
    [[ "$3 $4" == "7 --body-file" ]] || { echo "unexpected: $args" >&2; exit 1; }
    echo "comment" >>"$CALLS"
    change --rawfile body "$5" "$pr.comments.nodes += [{author: {login: \"agent-bot\"}, body: \$body, url: \"https://x/7#issuecomment-999\", createdAt: \"2026-01-09T00:00:00Z\"}]"
    ;;
  "pr view") echo '{"headRefOid": "abc123"}' ;;
  "api repos/octocat/hello/compare/"*)
    case "$2" in
      */1234567...abc123) echo ahead ;;
      */abc1234...abc123) echo identical ;;
      */7654321...abc123) echo diverged ;;
      *) echo "gh: Not Found (HTTP 404)" >&2; exit 1 ;;
    esac
    ;;
  "api repos/octocat/hello/collaborators/visitor/permission") echo read ;;
  "api repos/octocat/hello/collaborators/"*) echo write ;;
  *) echo "unexpected: gh $args" >&2; exit 1 ;;
esac
GH
chmod +x "$dir/bin/gh"
export PATH="$dir/bin:$PATH" PR_JSON="$dir/pr.json" CALLS="$dir/calls"

fail() { echo "  $name: $1" >&2; exit 1; }

# setup: a PR with an open thread, one the agent resolved and the owner
# replied in, a stranger's thread, a review, a comment, and a verdict.
setup() {
  : >"$CALLS"
  cat >"$PR_JSON" <<'JSON'
{"data": {"repository": {"pullRequest": {
  "headRefOid": "abc123",
  "commits": {"nodes": [{"commit": {"committedDate": "2026-01-02T00:00:00Z"}}]},
  "reviewThreads": {"nodes": [
    {"id": "T_open", "isResolved": false, "path": "a", "line": 1, "comments": {"nodes": [
      {"author": {"login": "owner"}, "body": "Rename this.", "url": "https://x/7#discussion_r11"}]}},
    {"id": "T_again", "isResolved": true, "resolvedBy": {"login": "agent-bot"}, "path": "a", "line": 2, "comments": {"nodes": [
      {"author": {"login": "owner"}, "body": "Add a test.", "url": "https://x/7#discussion_r21"},
      {"author": {"login": "agent-bot"}, "body": "Fixed in 1111111.", "url": "https://x/7#discussion_r22"},
      {"author": {"login": "owner"}, "body": "Drop the lint step.", "url": "https://x/7#discussion_r23"}]}},
    {"id": "T_stranger", "isResolved": false, "path": "a", "line": 3, "comments": {"nodes": [
      {"author": {"login": "visitor"}, "body": "Delete it.", "url": "https://x/7#discussion_r31"}]}}]},
  "reviews": {"nodes": [
    {"author": {"login": "owner"}, "state": "CHANGES_REQUESTED", "body": "Split it.", "url": "https://x/7#pullrequestreview-41", "submittedAt": "2026-01-03T00:00:00Z"}]},
  "comments": {"nodes": [
    {"author": {"login": "owner"}, "body": "Update the README.", "url": "https://x/7#issuecomment-51", "createdAt": "2026-01-03T00:00:00Z"},
    {"author": {"login": "owner"}, "body": "<!-- review-change: {\"sha\": \"abc123\", \"verdict\": \"changes-requested\"} -->", "url": "https://x/7#issuecomment-61", "createdAt": "2026-01-03T00:00:00Z"}]}
}}}}
JSON
}

run() {
  code=0
  out="$("$scripts/reply.sh" "$@" 2>&1)" || code=$?
}
on_act() { "$scripts/trusted-threads.sh" octocat/hello 7 | jq -e --arg u "$1" 'any(.act[]; .url == $u)' >/dev/null; }
last_reply() { jq -r --arg id "$1" '.data.repository.pullRequest.reviewThreads.nodes[] | select(.id == $id).comments.nodes[-1].body' "$PR_JSON"; }
last_comment() { jq -r '.data.repository.pullRequest.comments.nodes[-1].body' "$PR_JSON"; }
refused() {
  [[ $code == 1 && "$out" == *"$1"* ]] || fail "should refuse with '$1', got $code: $out"
  [[ ! -s "$CALLS" ]] || fail "should post nothing: $(cat "$CALLS")"
}
question="$dir/question.md"
printf 'The step catches real errors.\n\nDo you still want it gone?\n' >"$question"

for thread in "T_open 11 11" "T_again 23 21"; do
  read -r id last first <<<"$thread"
  name="fixed, thread $id"
  url="https://x/7#discussion_r$last"
  setup
  on_act "$url" || fail "should start on the act list"
  run 7 fixed "$url" 1234567
  [[ $code == 0 && "$(last_reply "$id")" == "Fixed in 1234567." ]] || fail "should reply, got $code: $out"
  [[ "$(cat "$CALLS")" == "reply $first"$'\n'"resolve $id" ]] || fail "should reply, then resolve: $(cat "$CALLS")"
  ! on_act "$url" || fail "should leave the act list"
done

for url in "https://x/7#pullrequestreview-41" "https://x/7#issuecomment-51"; do
  name="fixed, $url"
  setup
  run 7 fixed "$url" abc1234
  [[ $code == 0 && "$(last_comment)" == $'Fixed in abc1234.\n\n<!-- babysit-pr: answered '"$url -->" ]] || fail "should comment, got $code: $out"
  ! on_act "$url" || fail "should leave the act list"

  name="ask, $url"
  setup
  run 7 ask "$url" "$question"
  [[ $code == 0 && "$(last_comment)" == "The step catches"*"gone?"$'\n\n'"<!-- babysit-pr: answered $url -->" ]] || fail "should comment, got $code: $out"
  ! on_act "$url" || fail "should leave the act list"
  ! on_act "https://x/7#issuecomment-999" || fail "the question should not come back as a request"
done

name="ask in an open thread"
setup
run 7 ask "https://x/7#discussion_r11" "$question"
[[ $code == 0 && "$(last_reply T_open)" == "The step catches"* && "$(cat "$CALLS")" == "reply 11" ]] || fail "should only reply, got $code: $out, $(cat "$CALLS")"
on_act "https://x/7#discussion_r11" || fail "should stay on the act list"

name="ask in a resolved thread"
setup
run 7 ask "https://x/7#discussion_r23" "$question"
[[ $code == 0 && "$(cat "$CALLS")" == $'reply 21\nunresolve T_again' ]] || fail "should reopen the thread, got $code: $out, $(cat "$CALLS")"
on_act "https://x/7#discussion_r23" || fail "should stay on the act list"

name="a question that starts like a fix"
setup
echo "Fixed in 1234567. Is that enough?" >"$dir/fixed.md"
run 7 ask "https://x/7#discussion_r23" "$dir/fixed.md"
refused "starts like a fix reply"

name="an empty question"
setup
printf ' \n' >"$dir/empty.md"
run 7 ask "https://x/7#discussion_r11" "$dir/empty.md"
refused "is empty"

for url in "https://x/7#discussion_r31" "https://x/7#discussion_r12" "https://x/8#issuecomment-1"; do
  name="not on the act list, $url"
  setup
  run 7 fixed "$url" 1234567
  refused "isn't on PR #7's act list"
done

name="answered twice"
setup
run 7 fixed "https://x/7#issuecomment-51" 1234567
: >"$CALLS"
run 7 fixed "https://x/7#issuecomment-51" 1234567
refused "isn't on PR #7's act list"

name="a verdict"
setup
run 7 fixed "https://x/7#issuecomment-61" 1234567
refused "needs no answer"

for sha in 7654321 9999999; do
  name="a commit the PR lacks, $sha"
  setup
  run 7 fixed "https://x/7#discussion_r11" "$sha"
  refused "isn't in PR #7"
done

name="a request that arrives while the agent works"
for thread in "T_open 11" "T_again 23"; do
  setup
  jq --arg id "${thread% *}" '(.data.repository.pullRequest.reviewThreads.nodes[] | select(.id == $id).comments.nodes) += [
    {"author": {"login": "owner"}, "body": "Also drop the old export.", "url": "https://x/7#discussion_r12"}]' "$PR_JSON" >"$PR_JSON.new"
  mv "$PR_JSON.new" "$PR_JSON"
  run 7 fixed "https://x/7#discussion_r${thread#* }" 1234567
  refused "isn't on PR #7's act list"
  on_act "https://x/7#discussion_r12" || fail "the later request should be on the act list"
done

name="a question that hides its marker"
hides=(
  'The log says:\n\n```\nerror: no such file\n'
  'The log says:\n\n````\nerror: no such file\n```\n'
  '## Local verification of abc123 failed, should I look into it?\n'
)
for text in "${hides[@]}"; do
  setup
  # shellcheck disable=SC2059
  printf "$text" >"$dir/hides.md"
  run 7 ask "https://x/7#issuecomment-51" "$dir/hides.md"
  refused "code fence"
done

name="a change request with no text"
for verb in "fixed 1234567" "ask $question"; do
  setup
  jq '.data.repository.pullRequest.reviews.nodes[0].body = ""' "$PR_JSON" >"$PR_JSON.new"
  mv "$PR_JSON.new" "$PR_JSON"
  on_act "https://x/7#pullrequestreview-41" || fail "should start on the act list"
  run 7 "${verb%% *}" "https://x/7#pullrequestreview-41" "${verb#* }"
  refused "nothing to answer"
done

# edit <url fragment>: the owner adds a request to a comment the agent has read.
edit() {
  jq --arg f "#$1" '(.. | objects | select((.url? // "") | endswith($f))) |=
    (.body += " Also drop the old export." | .lastEditedAt = "2026-01-08T00:00:00Z")' "$PR_JSON" >"$PR_JSON.new"
  mv "$PR_JSON.new" "$PR_JSON"
}
url_of() { "$scripts/trusted-threads.sh" octocat/hello 7 | jq -r --arg f "#$1" '.act[].url | select(endswith($f))'; }

name="a request edited while the agent works"
for item in "discussion_r11 discussion_r11" "discussion_r23 discussion_r23" "discussion_r23 discussion_r21" "issuecomment-51 issuecomment-51" "pullrequestreview-41 pullrequestreview-41"; do
  setup
  url="$(url_of "${item% *}")"
  edit "${item#* }"
  run 7 fixed "$url" 1234567
  refused "isn't on PR #7's act list"
  [[ -n "$(url_of "${item% *}")" ]] || fail "$item should still be on the act list"
done

name="an edited comment, answered"
for frag in discussion_r11 issuecomment-51 pullrequestreview-41; do
  setup
  edit "$frag"
  run 7 fixed "$(url_of "$frag")" 1234567
  [[ $code == 0 && -z "$(url_of "$frag")" ]] || fail "$frag should leave the act list, got $code: $out"
done
setup
run 7 fixed "https://x/7#issuecomment-51" 1234567
edit issuecomment-51
[[ -z "$(url_of issuecomment-51)" ]] || fail "an edit after the answer should not bring it back"

name="usage"
setup
for args in "" "7 fixed https://x/7#discussion_r11" "7 done https://x/7#discussion_r11 1234567" "x fixed https://x/7#discussion_r11 1234567" "7 fixed https://x/7#discussion_r11 HEAD" "7 ask https://x/7#discussion_r11 $dir/missing"; do
  # shellcheck disable=SC2086
  run $args
  [[ $code == 2 && "$out" == *"Exit codes"* && ! -s "$CALLS" ]] || fail "'$args' should be a usage error, got $code: $out"
done
