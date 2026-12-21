#!/usr/bin/env bash
# Tests skills/babysit-pr/scripts/guard-gates.sh by piping PreToolUse hook JSON
# into it, from inside a throwaway repository whose default branch is main.
set -euo pipefail

script="$(cd "$(dirname "$0")/../.." && pwd)/skills/babysit-pr/scripts/guard-gates.sh"
dir="$(mktemp -d)"
trap 'rm -rf "$dir"' EXIT

fail() { echo "  $1" >&2; exit 1; }

# A repository with origin/HEAD pointing at main, on branch agent/11-x.
git init -q -b main "$dir/origin"
git -C "$dir/origin" -c user.name=Test -c user.email=test@example.com \
  -c commit.gpgsign=false commit -q --allow-empty -m "chore: start"
git clone -q "$dir/origin" "$dir/repo"
cd "$dir/repo"
git switch -q -c agent/11-x

# hook <agent_type or ""> <command>: runs the script, keeping stderr in $out and
# the exit code in $code.
hook() {
  local input
  if [[ -n "$1" ]]; then
    input="$(jq -n --arg a "$1" --arg c "$2" --arg d "$PWD" \
      '{tool_name: "Bash", tool_input: {command: $c}, cwd: $d, agent_type: $a, agent_id: "a1"}')"
  else
    input="$(jq -n --arg c "$2" --arg d "$PWD" '{tool_name: "Bash", tool_input: {command: $c}, cwd: $d}')"
  fi
  code=0
  out="$("$script" <<<"$input" 2>&1 >/dev/null)" || code=$?
}

blocked=(
  "gh pr merge 5"
  "gh pr merge 5 --auto --squash"
  "gh pr review 5 --approve"
  "gh pr review 5 -a"
  "gh api -X PUT repos/o/r/pulls/5/merge"
  "gh api repos/o/r/pulls/5/reviews -f event=APPROVE"
  "git push origin main"
  "git push origin HEAD:main"
  "git push origin +main"
  "git push -f origin feature/x"
  "git push --force-with-lease origin fix"
  "git push origin +feature/x"
  "git status && gh pr merge 5"
  "git -C . push origin main"
)
allowed=(
  "gh pr view 5"
  "gh pr checks 5"
  "git push origin agent/11-x"
  "git push --force-with-lease origin agent/11-x"
  "git push -f"
  "gh api repos/o/r/pulls/5/reviews -f event=COMMENT"
  "echo 'gh pr merge is not allowed here' | wc -l"
)

for command in "${blocked[@]}"; do
  hook skills:pr-babysitter "$command"
  [[ $code == 2 ]] || fail "should block for pr-babysitter, got exit $code: $command"
  [[ "$out" == *"ask the owner to merge or approve on GitHub"* ]] ||
    fail "should give the route to approval: $command: $out"

  hook "" "$command"
  [[ $code == 0 ]] || fail "should allow outside any agent, got exit $code: $command"
  hook skills:verifier "$command"
  [[ $code == 0 ]] || fail "should allow for another agent, got exit $code: $command"
done

for command in "${allowed[@]}"; do
  hook skills:pr-babysitter "$command"
  [[ $code == 0 ]] || fail "should allow, got exit $code: $command: $out"
done

# A plain push from the default branch pushes the default branch.
git switch -q main
hook skills:pr-babysitter "git push"
[[ $code == 2 ]] || fail "a plain push from main should be blocked, got exit $code"
hook skills:pr-babysitter "git push -f"
[[ $code == 2 ]] || fail "a plain force-push from main should be blocked, got exit $code"
