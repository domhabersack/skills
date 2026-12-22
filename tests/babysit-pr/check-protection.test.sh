#!/usr/bin/env bash
# Tests skills/babysit-pr/scripts/check-protection.sh against a fake gh that
# answers each API endpoint from a fixture file in $FIX.
set -euo pipefail

script="$(cd "$(dirname "$0")/../.." && pwd)/skills/babysit-pr/scripts/check-protection.sh"
dir="$(mktemp -d)"
trap 'rm -rf "$dir"' EXIT

mkdir "$dir/bin"
cat >"$dir/bin/gh" <<'GH'
#!/usr/bin/env bash
# Fake gh api. A missing fixture fails like GitHub's 404, and a fixture
# path with .502 appended fails like a server error: exit 1, with the error
# JSON on stdout and the status on stderr, as the real gh does.
[[ "$1" == api ]] || { echo "unexpected: gh $*" >&2; exit 1; }
case "$2" in
  user) file="$FIX/user.json" ;;
  repos/octocat/hello) file="$FIX/repo.json" ;;
  "repos/octocat/hello/rules/branches/main?per_page=100") file="$FIX/rules.json" ;;
  repos/octocat/hello/rulesets/*) file="$FIX/ruleset-${2##*/}.json" ;;
  "repos/octocat/hello/contents/"*"?ref=main")
    path="${2#repos/octocat/hello/contents/}"
    path="${path%\?ref=main}"
    if [[ -f "$FIX/contents/$path.502" ]]; then
      echo '{"message":"Server Error","status":"502"}'
      echo 'gh: Server Error (HTTP 502)' >&2
      exit 1
    fi
    if [[ -f "$FIX/contents/$path" ]]; then
      printf '{"content": "%s"}\n' "$(base64 <"$FIX/contents/$path" | fold -w 60)"
      exit 0
    fi
    file=/nonexistent
    ;;
  *) echo "unexpected: gh $*" >&2; exit 1 ;;
esac
if [[ -f "$file" ]]; then
  cat "$file"
else
  echo '{"message":"Not Found","status":"404"}'
  echo 'gh: Not Found (HTTP 404)' >&2
  exit 1
fi
GH
chmod +x "$dir/bin/gh"
export PATH="$dir/bin:$PATH" FIX="$dir/fix"

fail() { echo "  $name: $1" >&2; exit 1; }
run() { code=0; out="$("$script" octocat/hello 2>&1)" || code=$?; }

# A repository with every setting R10 requires.
protected() {
  rm -rf "$FIX"
  mkdir -p "$FIX/contents/.github"
  echo '{"login": "agent-bot"}' >"$FIX/user.json"
  echo '{"default_branch": "main", "allow_auto_merge": false}' >"$FIX/repo.json"
  cat >"$FIX/rules.json" <<'JSON'
[
  {"type": "deletion", "ruleset_id": 1, "parameters": null},
  {"type": "non_fast_forward", "ruleset_id": 1, "parameters": null},
  {"type": "pull_request", "ruleset_id": 1, "parameters": {"required_approving_review_count": 1, "require_code_owner_review": true}}
]
JSON
  echo '{"id": 1, "current_user_can_bypass": "never"}' >"$FIX/ruleset-1.json"
  printf '# Owners\n*.md @docs-team\n*       @octocat\n' >"$FIX/contents/.github/CODEOWNERS"
}
# expect_missing <words the output must contain>
expect_missing() {
  run
  [[ $code == 1 ]] || fail "should refuse, got $code: $out"
  [[ "$out" == *"$1"* ]] || fail "should name \"$1\": $out"
}

name="every setting in place"
protected
run
[[ $code == 0 ]] || fail "should pass, got $code: $out"

name="CODEOWNERS at the root"
protected
mv "$FIX/contents/.github/CODEOWNERS" "$FIX/contents/CODEOWNERS"
run
[[ $code == 0 ]] || fail "should pass, got $code: $out"

name="CODEOWNERS in docs"
protected
mkdir "$FIX/contents/docs"
mv "$FIX/contents/.github/CODEOWNERS" "$FIX/contents/docs/CODEOWNERS"
run
[[ $code == 0 ]] || fail "should pass, got $code: $out"

name="rules spread over two rulesets"
protected
cat >"$FIX/rules.json" <<'JSON'
[
  {"type": "deletion", "ruleset_id": 1, "parameters": null},
  {"type": "non_fast_forward", "ruleset_id": 1, "parameters": null},
  {"type": "pull_request", "ruleset_id": 1, "parameters": {"required_approving_review_count": 1, "require_code_owner_review": false}},
  {"type": "pull_request", "ruleset_id": 2, "parameters": {"required_approving_review_count": 0, "require_code_owner_review": true}}
]
JSON
echo '{"id": 2, "current_user_can_bypass": "never"}' >"$FIX/ruleset-2.json"
run
[[ $code == 0 ]] || fail "should pass, got $code: $out"

name="no rules on the default branch"
protected
echo '[]' >"$FIX/rules.json"
expect_missing "require a pull request"

name="no pull_request rule"
protected
jq '[.[] | select(.type != "pull_request")]' "$FIX/rules.json" >"$FIX/r" && mv "$FIX/r" "$FIX/rules.json"
expect_missing "require a pull request"

name="zero required approvals"
protected
jq 'map(if .type == "pull_request" then .parameters.required_approving_review_count = 0 else . end)' \
  "$FIX/rules.json" >"$FIX/r" && mv "$FIX/r" "$FIX/rules.json"
expect_missing "at least one approving review"

name="code-owner review off"
protected
jq 'map(if .type == "pull_request" then .parameters.require_code_owner_review = false else . end)' \
  "$FIX/rules.json" >"$FIX/r" && mv "$FIX/r" "$FIX/rules.json"
expect_missing "review from a code owner"

name="force-pushes allowed"
protected
jq '[.[] | select(.type != "non_fast_forward")]' "$FIX/rules.json" >"$FIX/r" && mv "$FIX/r" "$FIX/rules.json"
expect_missing "block force pushes"

name="deletion allowed"
protected
jq '[.[] | select(.type != "deletion")]' "$FIX/rules.json" >"$FIX/r" && mv "$FIX/r" "$FIX/rules.json"
expect_missing "restrict deletions"

for bypass in always pull_requests_only; do
  name="bypass $bypass"
  protected
  echo "{\"id\": 1, \"current_user_can_bypass\": \"$bypass\"}" >"$FIX/ruleset-1.json"
  expect_missing "@agent-bot can bypass"
done

name="no CODEOWNERS"
protected
rm "$FIX/contents/.github/CODEOWNERS"
expect_missing "CODEOWNERS"

name="CODEOWNERS names the gh account"
protected
printf '* @octocat @Agent-Bot\n' >"$FIX/contents/.github/CODEOWNERS"
expect_missing "names @agent-bot"

name="CODEOWNERS with no rule for *"
protected
printf 'docs/ @octocat\n' >"$FIX/contents/.github/CODEOWNERS"
expect_missing "owner for *"

name="CODEOWNERS whose last * rule names no one"
protected
printf '* @octocat\n*\n' >"$FIX/contents/.github/CODEOWNERS"
expect_missing "owner for *"

name="auto-merge on"
protected
echo '{"default_branch": "main", "allow_auto_merge": true}' >"$FIX/repo.json"
expect_missing "auto-merge"

name="auto-merge unreadable"
protected
echo '{"default_branch": "main", "allow_auto_merge": null}' >"$FIX/repo.json"
expect_missing "auto-merge"

name="every missing setting is named"
protected
echo '[]' >"$FIX/rules.json"
echo '{"default_branch": "main", "allow_auto_merge": true}' >"$FIX/repo.json"
rm "$FIX/contents/.github/CODEOWNERS"
run
[[ $code == 1 && "$out" == *"pull request"* && "$out" == *"CODEOWNERS"* && "$out" == *"auto-merge"* ]] ||
  fail "should name all three, got $code: $out"

name="a failed API call"
protected
rm "$FIX/rules.json"
run
[[ $code == 1 && "$out" == *"couldn't read"* ]] || fail "should refuse and say so, got $code: $out"

name="a response that isn't the expected JSON"
protected
echo 'not json' >"$FIX/rules.json"
run
[[ $code == 1 && "$out" == *"couldn't read"* ]] || fail "should refuse and say so, got $code: $out"

name="a ruleset that can't be read"
protected
rm "$FIX/ruleset-1.json"
run
[[ $code == 1 && "$out" == *"couldn't read"* ]] || fail "should refuse and say so, got $code: $out"

name="CODEOWNERS with CRLF endings that names the gh account"
protected
printf '* @octocat @agent-bot\r\n' >"$FIX/contents/.github/CODEOWNERS"
expect_missing "names @agent-bot"

name="a server error on .github/CODEOWNERS with a valid root file"
protected
mv "$FIX/contents/.github/CODEOWNERS" "$FIX/contents/CODEOWNERS"
touch "$FIX/contents/.github/CODEOWNERS.502"
run
[[ $code == 1 && "$out" == *"couldn't read"* ]] || fail "should refuse and say so, got $code: $out"

name="two CODEOWNERS files, .github/ wins"
protected
printf '* @agent-bot\n' >"$FIX/contents/CODEOWNERS"
run
[[ $code == 0 ]] || fail "should read only .github/CODEOWNERS, got $code: $out"
printf '* @agent-bot\n' >"$FIX/contents/.github/CODEOWNERS"
printf '* @octocat\n' >"$FIX/contents/CODEOWNERS"
expect_missing "names @agent-bot"

for fixture in user repo; do
  name="a failed call to the $fixture endpoint"
  protected
  rm "$FIX/$fixture.json"
  run
  [[ $code == 1 && "$out" == *"couldn't read"* ]] || fail "should refuse and say so, got $code: $out"
done

name="a ruleset response without current_user_can_bypass"
protected
echo '{"id": 1}' >"$FIX/ruleset-1.json"
run
[[ $code == 1 && "$out" == *"couldn't read"* ]] || fail "should refuse and say so, got $code: $out"

for fixture in user repo ruleset-1; do
  name="a $fixture response of the wrong JSON type"
  protected
  echo '[]' >"$FIX/$fixture.json"
  run
  [[ $code == 1 && "$out" == *"couldn't read"* ]] || fail "should refuse and say so, got $code: $out"
done

name="usage"
code=0
out="$("$script" 2>&1)" || code=$?
[[ $code == 2 ]] || fail "should exit 2 without a repository, got $code"
