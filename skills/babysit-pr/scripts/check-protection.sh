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

login="$(api "the signed-in account" user | jq -r '.login | if type == "string" then . else "" end')"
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
    and ((.type | IN("pull_request", "non_fast_forward", "deletion") | not) or (.ruleset_id | type == "number"))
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
    if [[ -z "$owner_list" ]]; then
      if [[ -n "$is_catch_all" ]]; then
        missing+=("an owner for * in CODEOWNERS: the rule for $pattern names no one, so no file needs a code owner's review")
      else
        missing+=("an owner for $pattern in CODEOWNERS: the rule names no one, so its files need no code owner's review")
      fi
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
# account the rules were read for. Git has more ways to pick credentials than a
# check can follow, so this accepts the one setup it knows to be the agent's
# (gh auth setup-git, or the agent's SSH key) and refuses anything else.
push="git push from this clone going out as @$login"
push_urls=()
while IFS= read -r url; do
  push_urls+=("$url")
done < <(git remote get-url --push --all origin 2>/dev/null || true)

for var in GIT_SSH GIT_SSH_COMMAND GIT_ASKPASS SSH_ASKPASS; do
  [[ -z "${!var+set}" ]] || missing+=("$push: $var is set, so git can use other credentials; unset it")
done
for netrc in .netrc _netrc; do
  [[ ! -e "$HOME/$netrc" ]] || missing+=("$push: ~/$netrc exists, and git can send its credentials instead of gh's; remove it")
done

# Entries come in the order git reads them, every scope and the environment
# included: "key\nvalue\0", with the key lowercased except for a URL in it.
# The credential entries must be helpers, then the github.com reset that
# clears them, then only gh's helper (and gist.github.com's, which github.com
# never uses). gh's helper is exactly what gh auth setup-git writes: the
# path of the gh that ran it (single-quoted when, and only when, it has a
# space, $ or \), or a bare gh.
gh_path="$(command -v gh)"
gh_written="$gh_path"
[[ "$gh_path" != *[' $\\']* ]] || gh_written="'$gh_path'"
reset=no
gh_helper=no
while IFS= read -r -d '' entry; do
  key="${entry%%$'\n'*}"
  value=""
  [[ "$entry" != *$'\n'* ]] || value="${entry#*$'\n'}"
  case "$key" in
    *.extraheader) missing+=("$push: $key sends its own credentials (an http.extraHeader); remove it") ;;
    core.sshcommand) missing+=("$push: $key picks its own SSH command and key; remove it") ;;
    core.askpass) missing+=("$push: $key can supply other credentials; remove it") ;;
    # An include can apply settings only on the branch the agent pushes from,
    # which this check, run before that branch is checked out, never sees.
    include.* | includeif.*) missing+=("$push: $key can change git settings on another branch; remove it") ;;
    credential.https://gist.github.com.helper) ;;
    credential.https://github.com.helper)
      if [[ -z "$value" ]]; then
        reset=yes
        gh_helper=no
      elif [[ "$reset" == yes ]]; then
        if [[ "$value" == '!gh auth git-credential' || "$value" == "!$gh_written auth git-credential" ]]; then
          gh_helper=yes
        else
          missing+=("$push: $key is set to another helper after gh's reset; remove it")
        fi
      fi
      ;;
    credential.*.helper | credential.helper)
      [[ "$reset" == no ]] ||
        missing+=("$push: $key comes after gh's reset for github.com, so git asks it too; remove it")
      ;;
    credential.*) missing+=("$push: $key isn't part of what \`gh auth setup-git\` writes; remove it") ;;
  esac
done < <(git config --null --list 2>/dev/null || true)

if [[ ${#push_urls[@]} -gt 1 ]]; then
  missing+=("$push: origin has ${#push_urls[@]} push URLs, and git pushes to each; keep one")
fi
case "${push_urls[0]:-}" in
  "git@github.com:$repo" | "git@github.com:$repo.git" | "ssh://git@github.com/$repo" | "ssh://git@github.com/$repo.git")
    greeting="$(ssh -T -o BatchMode=yes -o ConnectTimeout=10 git@github.com 2>&1 || true)"
    pusher="$(sed -n 's/^Hi \([^!]*\)!.*/\1/p' <<<"$greeting" | head -n 1)"
    if [[ -z "$pusher" ]]; then
      missing+=("$push: GitHub didn't greet the SSH key for origin with an account")
    elif [[ "$(tr '[:upper:]' '[:lower:]' <<<"$pusher")" != "$login_lower" ]]; then
      missing+=("$push: origin uses SSH, and the loaded key pushes as @$pusher")
    fi
    ;;
  "https://github.com/$repo" | "https://github.com/$repo.git")
    [[ "$gh_helper" == yes ]] ||
      missing+=("$push: origin uses HTTPS, so gh's must be the only credential helper for github.com (\`gh auth setup-git\`, and remove the others)")
    ;;
  "") missing+=("$push: the clone has no origin remote") ;;
  *) missing+=("$push: origin ($(sed -E 's#://[^/@]*@#://#' <<<"${push_urls[0]}")) isn't $repo on github.com") ;;
esac

[[ "$auto_merge" == false ]] ||
  missing+=("auto-merge turned off in the repository settings, so an approval doesn't merge for the agent")

if [[ ${#missing[@]} -gt 0 ]]; then
  echo "refused: $repo doesn't make the owner's approval a requirement for @$login, so /babysit-pr won't start. Missing:"
  printf -- '- %s\n' "${missing[@]}"
  echo "The README's \"Merge gate and local verification\" section lists the settings."
  exit 1
fi
echo "protected: merging into $repo's $branch needs a code owner's approval, and @$login, which git pushes as here, can't bypass it."
