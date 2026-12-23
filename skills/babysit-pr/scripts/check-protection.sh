#!/usr/bin/env bash
# Decides whether the pr-babysitter agent may work on a PR: only when GitHub's
# rulesets on the PR's base branch hold the owner's gate for the gh account in
# use, which git push from this clone must authenticate as too. /babysit-pr
# runs it from the clone before it hands a PR to the agent. It only reads and
# changes nothing.
#
# Usage: check-protection.sh <owner/repo> <base branch>
# Exit codes: 0 protected, 1 refused (each missing setting on stdout),
# 2 usage error.
set -euo pipefail

usage() {
  sed -n '2,10s/^# \{0,1\}//p' "$0" >&2
  exit 2
}

[[ $# == 2 ]] || usage
repo="$1"
branch="$2"
# The branch as it goes into a URL path or query: git allows # and & in names.
branch_url="$(jq -rn --arg b "$branch" '$b | @uri')"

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

auto_merge="$(api "the repository settings" "repos/$repo" |
  jq -r '.allow_auto_merge | if type == "boolean" then . else "" end')"
[[ -n "$auto_merge" ]] || refuse_unread "the repository's auto-merge setting"

role="$(api "@$login's role on the repository" "repos/$repo/collaborators/$login/permission" |
  jq -r '.role_name | if type == "string" then . else "" end')"
[[ -n "$role" ]] || refuse_unread "@$login's role on the repository"

rules="$(api "the rules on $branch" "repos/$repo/rules/branches/$branch_url?per_page=100" array)"
# Every value the checks below read must have the type GitHub documents.
jq -e 'all(.[];
    (.type | type == "string")
    and (.type != "pull_request" or (.parameters | type == "object"
      and (.required_approving_review_count | type == "number")
      and (.require_code_owner_review | type == "boolean")
      and (.dismiss_stale_reviews_on_push | type == "boolean"))))' \
  >/dev/null <<<"$rules" || refuse_unread "the rules on $branch"

missing=()

if ! jq -e 'any(.[]; .type == "pull_request")' >/dev/null <<<"$rules"; then
  missing+=("a ruleset on $branch to require a pull request before merging")
else
  jq -e '[.[] | select(.type == "pull_request") | .parameters.required_approving_review_count] | max >= 1' \
    >/dev/null <<<"$rules" ||
    missing+=("at least one approving review required before merging into $branch")
  jq -e 'any(.[]; .type == "pull_request" and .parameters.require_code_owner_review == true)' \
    >/dev/null <<<"$rules" ||
    missing+=("a required review from a code owner before merging into $branch")
  jq -e 'any(.[]; .type == "pull_request" and .parameters.dismiss_stale_reviews_on_push == true)' \
    >/dev/null <<<"$rules" ||
    missing+=("stale approvals dismissed on $branch (\"Dismiss stale pull request approvals when new commits are pushed\"), so an approval doesn't carry over to commits pushed after it, whoever pushes them")
fi
jq -e 'any(.[]; .type == "non_fast_forward")' >/dev/null <<<"$rules" ||
  missing+=("a rule on $branch to block force pushes")
jq -e 'any(.[]; .type == "deletion")' >/dev/null <<<"$rules" ||
  missing+=("a rule on $branch to restrict deletions")

# Every ruleset that supplies one of those rules must bind the account.
for id in $(jq -r '[.[] | select(.type == "pull_request" or .type == "non_fast_forward" or .type == "deletion") | .ruleset_id] | unique | .[]' <<<"$rules"); do
  [[ "$id" =~ ^[0-9]+$ ]] || refuse_unread "the rules on $branch"
  bypass="$(api "ruleset $id" "repos/$repo/rulesets/$id" | jq -r '.current_user_can_bypass // empty')"
  case "$bypass" in
    never) ;;
    "") refuse_unread "whether @$login can bypass ruleset $id" ;;
    *) missing+=("@$login can bypass ruleset $id ($bypass); remove the account, its team or its role from the ruleset's bypass list") ;;
  esac
done

[[ "$role" == write ]] ||
  missing+=("@$login with the write role on the repository: its role is $role, which can change rulesets or the settings this check relies on")

# GitHub reads the first CODEOWNERS it finds, in this order; within it, the
# last matching rule wins. Only a 404 means a location has no file: after any
# other failure, the file GitHub uses is unknown.
found=""
codeowners=""
for path in .github/CODEOWNERS CODEOWNERS docs/CODEOWNERS; do
  if response="$(gh api "repos/$repo/contents/$path?ref=$branch_url" 2>"$err")"; then
    codeowners="$(jq -r '.content | gsub("\n"; "") | @base64d' <<<"$response")" || refuse_unread "$path"
    codeowners="${codeowners//$'\r'/}"
    found="$path"
    break
  fi
  grep -q 'HTTP 404' "$err" || refuse_unread "$path"
done

# The check doesn't work out which rule wins for each file. It refuses any
# rule whose owners could let the agent's approval count as a code owner's, or
# that leaves files without one.
if [[ -z "$found" ]]; then
  missing+=("a CODEOWNERS file on $branch, in .github/, the root or docs/, naming the owner for *")
else
  catch_all=""
  while read -r pattern owner_list; do
    is_catch_all=""
    case "$pattern" in '*' | '**' | '/**') catch_all=1 is_catch_all=1 ;; esac
    if [[ -z "$owner_list" && -n "$is_catch_all" ]]; then
      missing+=("an owner for * in CODEOWNERS: the rule for $pattern names no one, so no file needs a code owner's review")
      continue
    elif [[ -z "$owner_list" ]]; then
      missing+=("an owner for $pattern in CODEOWNERS: the rule names no one, so its files need no code owner's review")
      continue
    fi
    read -ra owners <<<"$owner_list"
    for owner in "${owners[@]}"; do
      owner_lower="$(tr '[:upper:]' '[:lower:]' <<<"$owner")"
      if [[ "$owner_lower" == "@$login_lower" ]]; then
        missing+=("a CODEOWNERS rule for $pattern without the agent: it names @$login, whose own approval mustn't count")
      elif [[ "$owner" == @*/* ]]; then
        org="${owner#@}"
        if gh api "orgs/${org%%/*}/teams/${org#*/}/memberships/$login" >/dev/null 2>"$err"; then
          missing+=("a CODEOWNERS rule for $pattern without $owner: @$login is a member of $owner, so its approval would count as a code owner's")
        elif ! grep -q 'HTTP 404' "$err"; then
          refuse_unread "whether @$login is a member of $owner"
        fi
      elif [[ "$owner" != @* ]]; then
        missing+=("a CODEOWNERS rule for $pattern without the email address $owner: the check can't tell whose account it is")
      fi
    done
  done < <(awk '{ sub(/#.*/, "") } NF { print }' <<<"$codeowners")
  [[ -n "$catch_all" ]] ||
    missing+=("an owner for * in CODEOWNERS (a rule for *, ** or /**), so every file has a code owner")
  errors="$(api "the CODEOWNERS errors on $branch" "repos/$repo/codeowners/errors?ref=$branch_url")"
  jq -e '.errors | type == "array" and all(.[]; type == "object" and (.message | type == "string"))' \
    >/dev/null <<<"$errors" || refuse_unread "the CODEOWNERS errors on $branch"
  while IFS= read -r message; do
    missing+=("CODEOWNERS without errors: GitHub reports \"$message\"")
  done < <(jq -r '.errors[] | .message | split("\n")[0]' <<<"$errors")
fi

# Best-effort: the agent must run where only its own credentials exist (README).
# These catch the common ways another account stays within reach.
accounts="$(gh auth status --hostname github.com 2>&1)" || refuse_unread "gh's logins"
count="$(grep -c 'Logged in to github.com' <<<"$accounts" || true)"
[[ "$count" == 1 ]] ||
  missing+=("one GitHub account in gh: gh is logged in to github.com $count times, and the agent could switch to another (\`gh auth logout --user <login>\`)")

# git push uses git's own credentials, not gh's, so it must go out as the
# account the rules were read for.
push_url="$(git remote get-url --push origin 2>/dev/null || true)"
# config_for <section> <key>: values of every <section>.*<key> entry that is
# unscoped or scoped to a github.com URL, in config order. It counts more URLs
# than git matches, which only makes the check stricter.
config_for() {
  git config --null --get-regexp "^$1\\..*$2\$" 2>/dev/null |
    while IFS= read -r -d '' entry; do
      key="${entry%%$'\n'*}"
      [[ "$key" == "$1.$2" || "$key" == *github.com* ]] && printf '%s\n' "${entry#*$'\n'}"
    done
}
case "$push_url" in
  git@github.com:* | ssh://git@github.com/*)
    greeting="$(ssh -T -o BatchMode=yes -o ConnectTimeout=10 git@github.com 2>&1 || true)"
    pusher="$(sed -n 's/^Hi \([^!]*\)!.*/\1/p' <<<"$greeting" | head -n 1)"
    if [[ -z "$pusher" ]]; then
      missing+=("git push from this clone going out as @$login: GitHub didn't greet the SSH key for origin with an account")
    elif [[ "$(tr '[:upper:]' '[:lower:]' <<<"$pusher")" != "$login_lower" ]]; then
      missing+=("git push from this clone going out as @$login: origin uses SSH, and the loaded key pushes as @$pusher")
    fi
    ;;
  https://github.com/*)
    # Git asks every helper in order; an empty value clears the ones before it.
    helpers=()
    while IFS= read -r helper; do
      if [[ -z "$helper" ]]; then helpers=(); else helpers+=("$helper"); fi
    done < <(config_for credential helper)
    gh_only=${#helpers[@]}
    for helper in ${helpers[@]+"${helpers[@]}"}; do
      [[ "$helper" == *'gh auth git-credential' ]] || gh_only=0
    done
    [[ "$gh_only" != 0 ]] ||
      missing+=("git push from this clone going out as @$login: origin uses HTTPS, so gh's must be the only credential helper for github.com (\`gh auth setup-git\`, and remove the others)")
    [[ -z "$(config_for http extraheader)" ]] ||
      missing+=("git push from this clone going out as @$login: an http.extraHeader for github.com sends its own credentials, so remove it")
    if grep -Eqs '(^|[[:space:]])(machine[[:space:]]+github\.com|default)([[:space:]]|$)' "$HOME/.netrc" "$HOME/_netrc"; then
      missing+=("git push from this clone going out as @$login: ~/.netrc has credentials for github.com, which git uses before gh's, so remove them")
    fi
    ;;
  "") missing+=("git push from this clone going out as @$login: the clone has no origin remote") ;;
  *) missing+=("git push from this clone going out as @$login: origin ($(sed -E 's#://[^/@]*@#://#' <<<"$push_url")) isn't a github.com remote the check can confirm") ;;
esac

case "$auto_merge" in
  false) ;;
  true) missing+=("auto-merge turned off in the repository settings, so an approval doesn't merge for the agent") ;;
esac

if [[ ${#missing[@]} -gt 0 ]]; then
  echo "refused: $repo doesn't make the owner's approval a requirement for @$login, so /babysit-pr won't start. Missing:"
  printf -- '- %s\n' "${missing[@]}"
  echo "The README's \"Merge gate and local verification\" section lists the settings."
  exit 1
fi
echo "protected: merging into $repo's $branch needs a code owner's approval, and @$login, which git pushes as here, can't bypass it."
