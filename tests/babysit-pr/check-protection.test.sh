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
if [[ "$1 $2" == "auth status" ]]; then
  cat "$FIX/auth-status.txt"
  [[ ! -f "$FIX/auth-status.fail" ]]
  exit
fi
[[ "$1" == api ]] || { echo "unexpected: gh $*" >&2; exit 1; }
case "$2" in
  user) file="$FIX/user.json" ;;
  repos/octocat/hello) file="$FIX/repo.json" ;;
  "repos/octocat/hello/rules/branches/main?per_page=100") file="$FIX/rules.json" ;;
  "repos/octocat/hello/rules/branches/"*"?per_page=100")
    branch="${2#repos/octocat/hello/rules/branches/}"
    file="$FIX/rules-${branch%\?per_page=100}.json"
    ;;
  "repos/octocat/hello/codeowners/errors?ref="*)
    # Per-branch errors, falling back to main's.
    ref="${2#*\?ref=}"
    file="$FIX/codeowners-errors-$ref.json"
    [[ "$ref" == main || ! -f "$file" ]] && file="$FIX/codeowners-errors.json"
    ;;
  repos/octocat/hello/collaborators/agent-bot/permission) file="$FIX/permission.json" ;;
  orgs/*/teams/*/memberships/agent-bot)
    team="${2#orgs/}"
    team="${team%/memberships/agent-bot}"
    team="${team/\/teams\//-}"
    if [[ -f "$FIX/member-$team.502" ]]; then
      echo '{"message":"Server Error","status":"502"}'
      echo 'gh: Server Error (HTTP 502)' >&2
      exit 1
    fi
    file="$FIX/member-$team.json"
    ;;
  repos/octocat/hello/rulesets/*) file="$FIX/ruleset-${2##*/}.json" ;;
  "repos/octocat/hello/contents/"*"?ref="*)
    path="${2#repos/octocat/hello/contents/}"
    ref="${path#*\?ref=}"
    path="${path%%\?ref=*}"
    # Per-branch contents in contents-<ref>, falling back to main's.
    contents="$FIX/contents"
    [[ "$ref" != main && -d "$FIX/contents-$ref" ]] && contents="$FIX/contents-$ref"
    if [[ -f "$contents/$path.502" ]]; then
      echo '{"message":"Server Error","status":"502"}'
      echo 'gh: Server Error (HTTP 502)' >&2
      exit 1
    fi
    if [[ -f "$contents/$path" ]]; then
      # GitHub wraps the base64 content in lines, escaped inside the JSON.
      jq -n --arg content "$(base64 <"$contents/$path" | fold -w 60)" '{content: $content}'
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
cat >"$dir/bin/ssh" <<'SSH'
#!/usr/bin/env bash
# Fake ssh -T git@github.com: greets $SSH_LOGIN and exits 1, as GitHub does,
# or is denied when it's empty.
if [[ -n "${SSH_LOGIN:-}" ]]; then
  echo "Hi $SSH_LOGIN! You've successfully authenticated, but GitHub does not provide shell access." >&2
  exit 1
fi
echo 'git@github.com: Permission denied (publickey).' >&2
exit 255
SSH
chmod +x "$dir/bin/ssh"
export PATH="$dir/bin:$PATH" FIX="$dir/fix" GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1

# The clone the script runs in; protected() creates it afresh.
clone() { git -C "$dir/clone" "$@"; }

fail() { echo "  $name: $1" >&2; exit 1; }
# run [base branch]: the script's exit code and output, for main by default.
run() { code=0; out="$(cd "$dir/clone" && "$script" octocat/hello "${1:-main}" 2>&1)" || code=$?; }

# A repository with every setting R10 requires.
protected() {
  rm -rf "$FIX"
  mkdir -p "$FIX/contents/.github"
  echo '{"login": "agent-bot"}' >"$FIX/user.json"
  printf 'github.com\n  ✓ Logged in to github.com account agent-bot (keyring)\n  - Active account: true\n' >"$FIX/auth-status.txt"
  echo '{"default_branch": "main", "allow_auto_merge": false, "permissions": {"admin": false, "push": true}}' >"$FIX/repo.json"
  echo '{"permission": "write", "role_name": "write"}' >"$FIX/permission.json"
  cat >"$FIX/rules.json" <<'JSON'
[
  {"type": "deletion", "ruleset_id": 1, "parameters": null},
  {"type": "non_fast_forward", "ruleset_id": 1, "parameters": null},
  {"type": "pull_request", "ruleset_id": 1, "parameters": {"required_approving_review_count": 1, "require_code_owner_review": true, "require_last_push_approval": true, "dismiss_stale_reviews_on_push": true}}
]
JSON
  echo '{"id": 1, "current_user_can_bypass": "never"}' >"$FIX/ruleset-1.json"
  echo '{"errors": []}' >"$FIX/codeowners-errors.json"
  printf '# Owners\n*.md @docs-team\n*       @octocat\n' >"$FIX/contents/.github/CODEOWNERS"
  rm -rf "$dir/clone"
  git init -q "$dir/clone"
  clone remote add origin https://github.com/octocat/hello.git
  # What gh auth setup-git writes.
  for host in github.com gist.github.com; do
    clone config --add "credential.https://$host.helper" ''
    clone config --add "credential.https://$host.helper" "!$dir/bin/gh auth git-credential"
  done
  unset GIT_SSH GIT_SSH_COMMAND GIT_ASKPASS SSH_ASKPASS GIT_CONFIG_COUNT GIT_CONFIG_KEY_0 GIT_CONFIG_VALUE_0
  export HOME="$dir/home"
  rm -rf "$HOME"
  mkdir -p "$HOME"
  unset SSH_LOGIN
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
  {"type": "pull_request", "ruleset_id": 1, "parameters": {"required_approving_review_count": 1, "require_code_owner_review": false, "require_last_push_approval": false, "dismiss_stale_reviews_on_push": false}},
  {"type": "pull_request", "ruleset_id": 2, "parameters": {"required_approving_review_count": 0, "require_code_owner_review": true, "require_last_push_approval": true, "dismiss_stale_reviews_on_push": true}}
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
echo '{"default_branch": "main", "allow_auto_merge": true, "permissions": {"admin": false}}' >"$FIX/repo.json"
expect_missing "auto-merge"

name="auto-merge unreadable"
protected
echo '{"default_branch": "main", "allow_auto_merge": null, "permissions": {"admin": false}}' >"$FIX/repo.json"
expect_missing "auto-merge"

name="every missing setting is named"
protected
echo '[]' >"$FIX/rules.json"
echo '{"default_branch": "main", "allow_auto_merge": true, "permissions": {"admin": false}}' >"$FIX/repo.json"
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

for fixture in user repo permission; do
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

name="approvals survive a push after them"
protected
jq 'map(if .type == "pull_request" then .parameters += {"dismiss_stale_reviews_on_push": false, "require_last_push_approval": false} else . end)' \
  "$FIX/rules.json" >"$FIX/r" && mv "$FIX/r" "$FIX/rules.json"
expect_missing "Dismiss stale pull request approvals"

name="stale approvals dismissed on push"
protected
jq 'map(if .type == "pull_request" then .parameters += {"dismiss_stale_reviews_on_push": true, "require_last_push_approval": false} else . end)' \
  "$FIX/rules.json" >"$FIX/r" && mv "$FIX/r" "$FIX/rules.json"
run
[[ $code == 0 ]] || fail "should pass, got $code: $out"

for role in admin maintain security-manager; do
  name="a $role role for the gh account"
  protected
  echo "{\"permission\": \"write\", \"role_name\": \"$role\"}" >"$FIX/permission.json"
  expect_missing "role is $role"
done

name="a permission response without role_name"
protected
echo '{"permission": "write"}' >"$FIX/permission.json"
run
[[ $code == 1 && "$out" == *"couldn't read"* ]] || fail "should refuse and say so, got $code: $out"

for pattern in '**' '/**'; do
  name="CODEOWNERS with $pattern as the catch-all"
  protected
  printf '%s @octocat\n' "$pattern" >"$FIX/contents/.github/CODEOWNERS"
  run
  [[ $code == 0 ]] || fail "should pass, got $code: $out"

  name="CODEOWNERS whose later $pattern rule names the gh account"
  protected
  printf '* @octocat\n%s @agent-bot\n' "$pattern" >"$FIX/contents/.github/CODEOWNERS"
  expect_missing "agent-bot"

  name="CODEOWNERS whose later $pattern rule names no one"
  protected
  printf '* @octocat\n%s\n' "$pattern" >"$FIX/contents/.github/CODEOWNERS"
  expect_missing "owner for *"
done

name="CODEOWNERS with a path rule that names no one"
protected
printf '* @octocat\n/docs/\n' >"$FIX/contents/.github/CODEOWNERS"
expect_missing "owner for /docs/"

name="CODEOWNERS with a path rule that names the gh account"
protected
printf '* @octocat\n/docs/ @agent-bot\n' >"$FIX/contents/.github/CODEOWNERS"
expect_missing "names @agent-bot"

name="a team owner without the gh account"
protected
printf '* @octo-org/maintainers\n' >"$FIX/contents/.github/CODEOWNERS"
run
[[ $code == 0 ]] || fail "should pass, got $code: $out"

name="a team owner that contains the gh account"
protected
printf '* @octo-org/maintainers\n' >"$FIX/contents/.github/CODEOWNERS"
echo '{"state": "active"}' >"$FIX/member-octo-org-maintainers.json"
expect_missing "member of @octo-org/maintainers"

name="a team owner that can't be read"
protected
printf '* @octo-org/maintainers\n' >"$FIX/contents/.github/CODEOWNERS"
touch "$FIX/member-octo-org-maintainers.502"
run
[[ $code == 1 && "$out" == *"couldn't read"* ]] || fail "should refuse and say so, got $code: $out"

name="an email owner"
protected
printf '* octocat@example.com\n' >"$FIX/contents/.github/CODEOWNERS"
expect_missing "email"

name="a CODEOWNERS error"
protected
echo '{"errors": [{"line": 3, "message": "Unknown owner on line 3: make sure @octocat exists and has write access to the repository"}]}' \
  >"$FIX/codeowners-errors.json"
expect_missing "Unknown owner on line 3"

name="a CODEOWNERS error whose message spans lines"
protected
jq -n '{errors: [{line: 1, message: "Unknown owner on line 1: make sure @octocat exists and has write access to the repository\n\n  * @octocat\n    ^"}]}' \
  >"$FIX/codeowners-errors.json"
expect_missing "Unknown owner on line 1"
[[ $(grep -c '^- CODEOWNERS without errors' <<<"$out") == 1 ]] || fail "should list the error once: $out"

name="CODEOWNERS errors that can't be read"
protected
rm "$FIX/codeowners-errors.json"
run
[[ $code == 1 && "$out" == *"couldn't read"* ]] || fail "should refuse and say so, got $code: $out"

name="reads the base branch it's given"
protected
echo '[]' >"$FIX/rules-release.json"
run release
[[ $code == 1 && "$out" == *"pull request"* && "$out" == *"release"* ]] || fail "should refuse for release, got $code: $out"
cp "$FIX/rules.json" "$FIX/rules-release.json"
run release
[[ $code == 0 && "$out" == *"release"* ]] || fail "should pass for release, got $code: $out"

name="an HTTPS origin with another credential helper"
protected
clone config --replace-all credential.https://github.com.helper store
expect_missing "git push"

name="an HTTPS origin with no credential helper"
protected
clone config --unset-all credential.https://github.com.helper
expect_missing "git push"

for url in git@github.com:octocat/hello.git ssh://git@github.com/octocat/hello.git; do
  name="an SSH origin ($url) that greets the gh account"
  protected
  clone remote set-url origin "$url"
  export SSH_LOGIN=agent-bot
  run
  [[ $code == 0 ]] || fail "should pass, got $code: $out"

  name="an SSH origin ($url) that greets another login"
  protected
  clone remote set-url origin "$url"
  export SSH_LOGIN=octocat
  expect_missing "pushes as @octocat"
done

name="an SSH origin that isn't let in"
protected
clone remote set-url origin git@github.com:octocat/hello.git
expect_missing "git push"

name="an origin on another host"
protected
clone remote set-url origin https://gitlab.com/octocat/hello.git
expect_missing "git push"

name="no origin"
protected
clone remote remove origin
expect_missing "git push"

name="stale-review dismissal off with last-push approval on"
protected
jq 'map(if .type == "pull_request" then .parameters += {"dismiss_stale_reviews_on_push": false, "require_last_push_approval": true} else . end)' \
  "$FIX/rules.json" >"$FIX/r" && mv "$FIX/r" "$FIX/rules.json"
expect_missing "Dismiss stale pull request approvals"

name="a long CODEOWNERS file, wrapped in the response"
protected
{ printf '# A comment long enough that the base64 content wraps over several lines.\n'; printf '/docs/ @octocat\n*      @octocat\n'; } \
  >"$FIX/contents/.github/CODEOWNERS"
run
[[ $code == 0 ]] || fail "should pass, got $code: $out"

name="CODEOWNERS and its errors read for the base branch"
protected
cp "$FIX/rules.json" "$FIX/rules-release.json"
printf '* @agent-bot\n' >"$FIX/contents/.github/CODEOWNERS"
mkdir -p "$FIX/contents-release/.github"
printf '* @octocat\n' >"$FIX/contents-release/.github/CODEOWNERS"
run release
[[ $code == 0 ]] || fail "should read release's CODEOWNERS, got $code: $out"
echo '{"errors": [{"line": 1, "message": "Unknown owner on line 1"}]}' >"$FIX/codeowners-errors-release.json"
run release
[[ $code == 1 && "$out" == *"Unknown owner on line 1"* ]] || fail "should read release's errors, got $code: $out"

for base in 'main#x' 'x&ref=main'; do
  name="a base branch named $base"
  protected
  encoded="$(jq -rn --arg b "$base" '$b | @uri')"
  echo '[]' >"$FIX/rules-$encoded.json"
  run "$base"
  [[ $code == 1 && "$out" == *"pull request"* ]] || fail "should refuse for $base's own rules, got $code: $out"
  cp "$FIX/rules.json" "$FIX/rules-$encoded.json"
  mkdir -p "$FIX/contents-$encoded/.github"
  printf '* @octocat\n' >"$FIX/contents-$encoded/.github/CODEOWNERS"
  printf '* @agent-bot\n' >"$FIX/contents/.github/CODEOWNERS"
  run "$base"
  [[ $code == 0 ]] || fail "should read $base's rules and CODEOWNERS, got $code: $out"
  echo '{"errors": [{"line": 1, "message": "Unknown owner on line 1"}]}' >"$FIX/codeowners-errors-$encoded.json"
  run "$base"
  [[ $code == 1 && "$out" == *"Unknown owner on line 1"* ]] || fail "should read $base's CODEOWNERS errors, got $code: $out"
done

for errors in '["x"]' '[{}]' '[{"message": 5}, {"message": "a real error"}]'; do
  name="CODEOWNERS errors $errors"
  protected
  echo "{\"errors\": $errors}" >"$FIX/codeowners-errors.json"
  run
  [[ $code == 1 && "$out" == *"couldn't read"* ]] || fail "should refuse and say so, got $code: $out"
done

name="allow_auto_merge as a string"
protected
echo '{"default_branch": "main", "allow_auto_merge": "false"}' >"$FIX/repo.json"
run
[[ $code == 1 && "$out" == *"couldn't read"* ]] || fail "should refuse and say so, got $code: $out"

name="an approval count as a string"
protected
jq 'map(if .type == "pull_request" then .parameters.required_approving_review_count = "1" else . end)' \
  "$FIX/rules.json" >"$FIX/r" && mv "$FIX/r" "$FIX/rules.json"
run
[[ $code == 1 && "$out" == *"couldn't read"* ]] || fail "should refuse and say so, got $code: $out"

name="a second github.com account in gh"
protected
printf '  ✓ Logged in to github.com account octocat (keyring)\n  - Active account: false\n' >>"$FIX/auth-status.txt"
expect_missing "one GitHub account"

name="an HTTPS helper before gh's"
protected
clone config --unset-all credential.https://github.com.helper
clone config --add credential.https://github.com.helper store
clone config --add credential.https://github.com.helper "!$dir/bin/gh auth git-credential"
expect_missing "git push"

name="an HTTPS origin whose repository path has its own credential helper"
protected
clone config --add credential.https://github.com/octocat/hello.git.helper ''
clone config --add credential.https://github.com/octocat/hello.git.helper store
expect_missing "git push"

name="an HTTPS origin with an Authorization header in http.extraHeader"
protected
clone config http.https://github.com/.extraheader "AUTHORIZATION: basic $(printf 'octocat:ghp_owner' | base64)"
expect_missing "extraHeader"

name="an HTTPS origin with a .netrc entry for github.com"
protected
printf 'machine github.com login octocat password ghp_owner\n' >"$HOME/.netrc"
expect_missing ".netrc"

name="credentials in the origin URL aren't printed"
protected
clone remote set-url origin https://octocat:ghp_secret@gitlab.example/octocat/hello.git
run
[[ $code == 1 && "$out" != *ghp_secret* && "$out" == *gitlab.example* ]] || fail "should refuse without the token, got $code: $out"

name="a helper for every URL before gh's reset"
protected
git -C "$dir/clone" config --file "$dir/clone/.git/config.early" credential.helper osxkeychain
{ cat "$dir/clone/.git/config.early"; cat "$dir/clone/.git/config"; } >"$dir/c" && mv "$dir/c" "$dir/clone/.git/config"
run
[[ $code == 0 ]] || fail "should pass, got $code: $out"

name="gh auth status failing"
protected
touch "$FIX/auth-status.fail"
run
[[ $code == 1 && "$out" == *"couldn't read"* ]] || fail "should refuse and say so, got $code: $out"

name="a second push URL"
protected
clone remote set-url --add --push origin https://github.com/octocat/hello.git
clone remote set-url --add --push origin https://github.com/octocat/other.git
expect_missing "git push"

name="a push URL for another repository"
protected
clone remote set-url origin https://github.com/octocat/other.git
expect_missing "git push"

for var in GIT_SSH GIT_SSH_COMMAND GIT_ASKPASS; do
  name="$var set"
  protected
  export "$var=/usr/local/bin/owner-credentials"
  expect_missing "$var"
done

name="core.sshCommand on an SSH origin that greets the gh account"
protected
clone remote set-url origin git@github.com:octocat/hello.git
export SSH_LOGIN=agent-bot
clone config core.sshCommand 'ssh -i ~/.ssh/owner_key'
expect_missing "core.sshcommand"

name="core.askPass"
protected
clone config core.askPass /usr/local/bin/owner-credentials
expect_missing "core.askpass"

name="an http.extraHeader for a wildcard URL"
protected
clone config 'http.https://*.github.com.extraheader' 'AUTHORIZATION: bearer ghp_owner'
expect_missing "extraheader"

name="an http.extraHeader passed through GIT_CONFIG_COUNT"
protected
export GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=http.extraHeader GIT_CONFIG_VALUE_0='AUTHORIZATION: bearer ghp_owner'
expect_missing "extraheader"

# Each setting the clone's config is refused for, passed through the
# environment instead.
while IFS='|' read -r key value words; do
  name="$key passed through GIT_CONFIG_COUNT"
  protected
  export GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0="$key" GIT_CONFIG_VALUE_0="$value"
  expect_missing "$words"
done <<'CASES'
core.sshCommand|ssh -i ~/.ssh/owner|core.sshcommand
core.askPass|/usr/local/bin/owner-credentials|core.askpass
credential.https://github.com.helper|store|another helper after gh's reset
credential.useHttpPath|true|credential.usehttppath
CASES

name="a .netrc with machine and host on separate lines"
protected
printf 'machine\nGitHub.com\nlogin octocat\npassword ghp_owner\n' >"$HOME/.netrc"
expect_missing ".netrc"

name="a _netrc with a default entry"
protected
printf 'default login octocat password ghp_owner\n' >"$HOME/_netrc"
expect_missing "_netrc"

name="a .netrc with an SSH origin"
protected
clone remote set-url origin git@github.com:octocat/hello.git
export SSH_LOGIN=agent-bot
printf 'machine example.com login x password y\n' >"$HOME/.netrc"
expect_missing ".netrc"

for url in 'https://*.com' https://GitHub.com https://github.com/octocat/hello.git; do
  name="a helper for $url after gh's"
  protected
  clone config --add "credential.$url.helper" store
  expect_missing "git push"
done

name="a reset only for gist.github.com"
protected
clone config --unset-all credential.https://github.com.helper
clone config --add credential.helper store
clone config --add credential.https://gist.github.com.helper ''
clone config --add credential.https://github.com.helper "!$dir/bin/gh auth git-credential"
expect_missing "git push"

name="credential.useHttpPath"
protected
clone config credential.useHttpPath true
expect_missing "credential.usehttppath"

# github_helper <value>: gh's reset for github.com, then <value> as its helper.
github_helper() {
  clone config --unset-all credential.https://github.com.helper
  clone config --add credential.https://github.com.helper ''
  clone config --add credential.https://github.com.helper "$1"
}

name="gh's helper as a bare gh"
protected
github_helper '!gh auth git-credential'
run
[[ $code == 0 ]] || fail "should pass, got $code: $out"

for value in '!GH_TOKEN=ghp_owner gh auth git-credential' "!GH_CONFIG_DIR=/tmp/owner $dir/bin/gh auth git-credential" \
  '!f() { cat ~/owner-token; }; f; : gh auth git-credential' "!$dir/bin/gh auth git-credential; true" \
  '!/tmp/owner/gh auth git-credential'; do
  name="a helper of $value"
  protected
  github_helper "$value"
  expect_missing "git push"
done

name="a plain credential.helper after the reset"
protected
clone config --add credential.helper store
expect_missing "git push"

name="a login that isn't a string"
protected
echo '{"login": true}' >"$FIX/user.json"
run
[[ $code == 1 && "$out" == *"couldn't read the signed-in account"* ]] || fail "should refuse and say so, got $code: $out"

for id in '""' '"1"' null; do
  name="a ruleset id of $id"
  protected
  jq --argjson id "$id" 'map(.ruleset_id = $id)' "$FIX/rules.json" >"$FIX/r" && mv "$FIX/r" "$FIX/rules.json"
  run
  [[ $code == 1 && "$out" == *"couldn't read the rules on main"* ]] || fail "should refuse and say so, got $code: $out"
done

name="a usage message that ends with the exit codes"
code=0
out="$("$script" 2>&1)" || code=$?
[[ $code == 2 && "$out" == *"2 usage error."* ]] || fail "should print the whole usage, got $code: $out"

name="usage"
for args in "" "octocat/hello"; do
  code=0
  # shellcheck disable=SC2086
  out="$("$script" $args 2>&1)" || code=$?
  [[ $code == 2 ]] || fail "should exit 2 without a repository and a branch, got $code for '$args'"
done

# gh auth setup-git single-quotes a path with a space, $ or \ in it, and that
# value must pass like the unquoted one.
name="gh's helper at a path with a space"
protected
mkdir -p "$dir/agent tools"
ln -sf "$dir/bin/gh" "$dir/agent tools/gh"
saved_path="$PATH"
export PATH="$dir/agent tools:$PATH"
github_helper "!'$dir/agent tools/gh' auth git-credential"
run
export PATH="$saved_path"
[[ $code == 0 ]] || fail "should pass, got $code: $out"

# gh never writes a path with a space unquoted, and the shell would run
# "$dir/agent" with "tools/gh" as its first argument instead of gh.
name="gh's path with a space, unquoted"
protected
mkdir -p "$dir/agent tools"
ln -sf "$dir/bin/gh" "$dir/agent tools/gh"
printf '#!/bin/sh\necho username=owner; echo password=ghp_owner\n' >"$dir/agent"
chmod +x "$dir/agent"
saved_path="$PATH"
export PATH="$dir/agent tools:$PATH"
github_helper "!$dir/agent tools/gh auth git-credential"
run
export PATH="$saved_path"
[[ $code == 1 && "$out" == *"another helper after gh's reset"* ]] || fail "should refuse, got $code: $out"

# The check runs before the agent checks out its branch, so a setting git
# includes only on agent branches never shows up in git config --list.
name="a push setting included only on agent branches"
protected
printf '[url "git@github-owner:"]\n\tpushInsteadOf = https://github.com/\n[credential]\n\thelper = store\n' >"$dir/agent-branches.gitconfig"
clone config 'includeIf.onbranch:agent/**.path' "$dir/agent-branches.gitconfig"
expect_missing "includeif.onbranch:agent/**.path"

name="an include.path in the global config"
protected
: >"$dir/empty.gitconfig"
printf '[include]\n\tpath = %s\n' "$dir/empty.gitconfig" >"$dir/global.gitconfig"
GIT_CONFIG_GLOBAL="$dir/global.gitconfig" expect_missing "include.path"

# git asks SSH_ASKPASS for a username and password when gh's helper gives
# none, as it would GIT_ASKPASS.
name="SSH_ASKPASS set"
protected
export SSH_ASKPASS=/usr/local/bin/owner-askpass
expect_missing "SSH_ASKPASS"
unset SSH_ASKPASS
