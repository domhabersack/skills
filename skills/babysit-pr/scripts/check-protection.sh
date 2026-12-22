#!/usr/bin/env bash
# Decides whether the pr-babysitter agent may work on a repository: only when
# GitHub's rulesets hold the owner's gate for the gh account in use, which is
# the account the agent pushes and comments as. /babysit-pr runs it before it
# hands a PR to the agent. It only reads the API and changes nothing.
#
# Usage: check-protection.sh <owner/repo>
# Exit codes: 0 protected, 1 refused (each missing setting on stdout),
# 2 usage error.
set -euo pipefail

usage() {
  sed -n '2,9s/^# \{0,1\}//p' "$0" >&2
  exit 2
}

[[ $# == 1 ]] || usage
repo="$1"

# fd 3 is the script's stdout, so a refusal from inside $(...) still reaches it.
exec 3>&1
refuse_unread() {
  echo >&3 "refused: couldn't read $1 for $repo from GitHub, so /babysit-pr can't tell whether the owner's approval is required."
  exit 1
}

err="$(mktemp)"
trap 'rm -f "$err"' EXIT

# api <what> <endpoint> [object|array]: the response, or a refusal when the
# call fails or the response isn't JSON of that type (object by default). gh
# prints the error body on stdout even when it fails, so the exit code decides.
api() {
  local response
  response="$(gh api "$2" 2>/dev/null)" || refuse_unread "$1"
  jq -e --arg type "${3:-object}" 'type == $type' >/dev/null 2>&1 <<<"$response" || refuse_unread "$1"
  printf '%s\n' "$response"
}

login="$(api "the signed-in account" user | jq -r '.login // empty')"
[[ -n "$login" ]] || refuse_unread "the signed-in account"
login_lower="$(tr '[:upper:]' '[:lower:]' <<<"$login")"

repository="$(api "the repository settings" "repos/$repo")"
branch="$(jq -r '.default_branch // empty' <<<"$repository")"
[[ -n "$branch" ]] || refuse_unread "the default branch"
auto_merge="$(jq -r '.allow_auto_merge' <<<"$repository")"

rules="$(api "the default branch's rules" "repos/$repo/rules/branches/$branch?per_page=100" array)"

missing=()

if ! jq -e 'any(.[]; .type == "pull_request")' >/dev/null <<<"$rules"; then
  missing+=("a ruleset on $branch to require a pull request before merging")
else
  jq -e '[.[] | select(.type == "pull_request") | .parameters.required_approving_review_count // 0] | max >= 1' \
    >/dev/null <<<"$rules" ||
    missing+=("at least one approving review required before merging into $branch")
  jq -e 'any(.[]; .type == "pull_request" and .parameters.require_code_owner_review == true)' \
    >/dev/null <<<"$rules" ||
    missing+=("a required review from a code owner before merging into $branch")
fi
jq -e 'any(.[]; .type == "non_fast_forward")' >/dev/null <<<"$rules" ||
  missing+=("a rule on $branch to block force pushes")
jq -e 'any(.[]; .type == "deletion")' >/dev/null <<<"$rules" ||
  missing+=("a rule on $branch to restrict deletions")

# Every ruleset that supplies one of those rules must bind the account.
for id in $(jq -r '[.[] | select(.type == "pull_request" or .type == "non_fast_forward" or .type == "deletion") | .ruleset_id] | unique | .[]' <<<"$rules"); do
  [[ "$id" =~ ^[0-9]+$ ]] || refuse_unread "the default branch's rules"
  bypass="$(api "ruleset $id" "repos/$repo/rulesets/$id" | jq -r '.current_user_can_bypass // empty')"
  case "$bypass" in
    never) ;;
    "") refuse_unread "whether @$login can bypass ruleset $id" ;;
    *) missing+=("@$login can bypass ruleset $id ($bypass); remove the account, its team or its role from the ruleset's bypass list") ;;
  esac
done

# GitHub reads the first CODEOWNERS it finds, in this order; within it, the
# last matching rule wins. Only a 404 means a location has no file: after any
# other failure, the file GitHub uses is unknown.
codeowners=""
for path in .github/CODEOWNERS CODEOWNERS docs/CODEOWNERS; do
  if response="$(gh api "repos/$repo/contents/$path?ref=$branch" 2>"$err")"; then
    codeowners="$(jq -r '.content | gsub("\n"; "") | @base64d' <<<"$response")" || refuse_unread "$path"
    codeowners="${codeowners//$'\r'/}"
    break
  fi
  grep -q 'HTTP 404' "$err" || refuse_unread "$path"
done
if [[ -z "$codeowners" ]]; then
  missing+=("a CODEOWNERS file on $branch, in .github/, the root or docs/, naming the owner for *")
else
  star="$(awk '{ sub(/#.*/, "") } $1 == "*" { line = $0; found = 1 } END { if (found) print line }' <<<"$codeowners")"
  owners="$(awk '{ for (i = 2; i <= NF; i++) print $i }' <<<"$star")"
  if [[ -z "$owners" ]]; then
    missing+=("an owner for * in CODEOWNERS, whose approval the ruleset can require")
  elif tr '[:upper:]' '[:lower:]' <<<"$owners" | grep -qx "@$login_lower"; then
    missing+=("a CODEOWNERS rule for * without the agent: it names @$login, whose own approval mustn't count")
  fi
fi

case "$auto_merge" in
  false) ;;
  true) missing+=("auto-merge turned off in the repository settings, so an approval doesn't merge for the agent") ;;
  *) missing+=("auto-merge turned off; GitHub didn't say whether it is, which happens without write access") ;;
esac

if [[ ${#missing[@]} -gt 0 ]]; then
  echo "refused: $repo doesn't make the owner's approval a requirement for @$login, so /babysit-pr won't start. Missing:"
  printf -- '- %s\n' "${missing[@]}"
  echo "The README's \"Merge gate and local verification\" section lists the settings."
  exit 1
fi
echo "protected: merging into $repo's $branch needs a code owner's approval, and @$login can't bypass it."
