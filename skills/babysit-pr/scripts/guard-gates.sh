#!/usr/bin/env bash
# PreToolUse hook on Bash. Inside the pr-babysitter agent, blocks the commands
# that pass the owner's gate: merging, approving, pushing to the default
# branch, and force-pushing outside agent/*. Lets every other session and agent
# through untouched. It matches command text, so it guards against mistakes;
# branch protection is the real gate.
#
# Usage: guard-gates.sh < hook-input.json
# Exit codes: 0 allowed, 2 blocked (reason on stderr), 1 jq missing (shown,
# not blocking).
set -euo pipefail

if ! command -v jq >/dev/null; then
  echo "guard-gates: jq is missing, so the merge guard can't check this command" >&2
  exit 1
fi

input="$(cat)"
[[ "$(jq -r '.agent_type // ""' <<<"$input")" == skills:pr-babysitter ]] || exit 0
command="$(jq -r '.tool_input.command // ""' <<<"$input")"
cwd="$(jq -r '.cwd // ""' <<<"$input")"
[[ -n "$cwd" && -d "$cwd" ]] && cd "$cwd"

block() {
  echo "guard-gates: blocked $1. The pr-babysitter agent may not merge, approve, push to the default branch, or force-push outside agent/*. Leave the PR as it is, report it as ready, and ask the owner to merge or approve on GitHub." >&2
  exit 2
}

default_branch="$(git symbolic-ref --short refs/remotes/origin/HEAD 2>/dev/null || true)"
default_branch="${default_branch#origin/}"
default_branch="${default_branch:-main}"
current_branch="$(git rev-parse --abbrev-ref HEAD 2>/dev/null || true)"

check_gh() {
  local args=" $* "
  case "$1 ${2:-}" in
    "pr merge") block "gh pr merge" ;;
    "pr review")
      [[ "$args" == *" --approve "* || "$args" == *" -a "* ]] && block "an approving review"
      ;;
  esac
  if [[ "$1" == api ]]; then
    [[ "$args" =~ pulls/[0-9]+/merge ]] && block "a merge through the API"
    [[ "$args" =~ event=[\"\']?APPROVE ]] && block "an approving review through the API"
  fi
  return 0
}

check_push() {
  local force=0 arg remote="" refspecs=()
  for arg in "$@"; do
    case "$arg" in
      -f | --force | --force-with-lease* | --force-if-includes) force=1 ;;
      --mirror | --all) block "git push $arg, which includes the default branch" ;;
      -*) ;;
      *) if [[ -z "$remote" ]]; then remote="$arg"; else refspecs+=("$arg"); fi ;;
    esac
  done
  [[ ${#refspecs[@]} == 0 ]] && refspecs=("$current_branch")

  local refspec ref_force destination
  for refspec in "${refspecs[@]}"; do
    ref_force=$force
    if [[ "$refspec" == +* ]]; then
      ref_force=1
      refspec="${refspec#+}"
    fi
    destination="${refspec##*:}"
    [[ "$destination" == HEAD ]] && destination="$current_branch"
    destination="${destination#refs/heads/}"
    [[ "$destination" == "$default_branch" ]] && block "a push to the default branch ($default_branch)"
    [[ $ref_force == 1 && "$destination" != agent/* ]] && block "a force-push to $destination"
  done
  return 0
}

check_git() {
  # Skip global options such as -C <dir> and -c <key=value>.
  while [[ $# -gt 0 && "$1" == -* ]]; do
    case "$1" in -C | -c) shift 2 ;; *) shift ;; esac
  done
  [[ "${1:-}" == push ]] && { shift; check_push "$@"; }
  return 0
}

# Check every simple command in a compound one (&&, ||, ;, |, newlines).
while IFS= read -r segment; do
  read -ra words <<<"$segment" || true
  [[ ${#words[@]} -gt 0 ]] || continue
  case "${words[0]}" in
    gh) check_gh "${words[@]:1}" ;;
    git) check_git "${words[@]:1}" ;;
  esac
done < <(sed -E 's/(\&\&|\|\||;|\|)/\n/g' <<<"$command")
exit 0
