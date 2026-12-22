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

# Other spellings of the same commands: option placement, bundled short flags,
# quoting, line continuations, wrappers, and merges or approvals through
# GraphQL or a JSON body.
git switch -q agent/11-x
spellings=(
  "gh -R o/r pr merge 5"
  "gh pr -R o/r merge 5"
  "gh --repo=o/r pr merge 5"
  "GH_TOKEN=x gh pr merge 5"
  "/opt/homebrew/bin/gh pr merge 5"
  "(gh pr merge 5)"
  "{ gh pr merge 5; }"
  "true & gh pr merge 5"
  "true |& gh pr merge 5"
  "if true; then gh pr merge 5; fi"
  "command gh pr merge 5"
  "time gh pr merge 5"
  "! gh pr merge 5"
  "env GH_X=1 gh pr merge 5"
  "xargs gh pr merge <<<5"
  "eval 'gh pr merge 5'"
  "bash -c 'gh pr merge 5'"
  "sh -lc 'gh pr merge 5'"
  'echo $(gh pr merge 5)'
  'echo "$(gh pr merge 5)"'
  'echo `gh pr merge 5`'
  "gh pr review 5 --approve=true"
  "gh pr review 5 -ab lgtm"
  $'gh pr review 5 \\\n  --approve'
  $'gh api repos/o/r/pulls/5/reviews \\\n  -f event=APPROVE'
  "gh api repos/o/r/pulls/5/reviews -f 'event=APPROVE'"
  "gh api repos/o/r/pulls/5/reviews/9/events -f event=APPROVE"
  "gh api graphql -f query='mutation { addPullRequestReview(input: {pullRequestId: \"PR_x\", event: APPROVE}) { clientMutationId } }'"
  "gh api graphql -f query='mutation { submitPullRequestReview(input: {pullRequestReviewId: \"R_x\", event: APPROVE}) { clientMutationId } }'"
  "gh api graphql -f query='mutation { mergePullRequest(input: {pullRequestId: \"PR_x\"}) { clientMutationId } }'"
  "gh api graphql -f query='mutation { enablePullRequestAutoMerge(input: {pullRequestId: \"PR_x\"}) { clientMutationId } }'"
  "gh api repos/o/r/pulls/5/reviews --input - <<<'{\"event\": \"APPROVE\"}'"
  "echo '{\"event\": \"APPROVE\"}' | gh api repos/o/r/pulls/5/reviews --input -"
  "gh api repos/o/r/merges -f base=main -f head=agent/11-x"
  "gh api -X PATCH repos/o/r/git/refs/heads/main -f sha=abc"
  'git push origin "main"'
  "git push origin 'HEAD:main'"
  "git push origin @:main"
  "git push -fu origin feature/x"
  "git push -uf origin feature/x"
  "git push --git-dir=.git origin +feature/x"
  "git --git-dir .git push origin main"
  "git --work-tree . push origin main"
  "git push -o ci.skip origin main"
  "git push --mirror"
  "git push --all origin"
  "git checkout main && git push"
  "git switch main; git push origin"
)
for command in "${spellings[@]}"; do
  hook skills:pr-babysitter "$command"
  [[ $code == 2 ]] || fail "should block for pr-babysitter, got exit $code: $command"
done

# Text that only mentions a blocked command, in a quoted argument, is allowed.
mentions=(
  "git commit -m 'docs: run tests; gh pr merge is the owner step'"
  "git commit -m \"fix: x; git push origin main is not allowed\""
  "gh pr review 5 --comment -b 'pass -a to approve'"
  "gh api repos/o/r/pulls/5/comments/9/replies -f body='I will not post event=APPROVE or call mergePullRequest'"
  "gh api graphql -f query='mutation(\$id: ID!) { resolveReviewThread(input: {threadId: \$id}) { thread { isResolved } } }' -F id=T_1"
  "gh api repos/o/r/pulls/5/reviews"
  "git push origin agent/11-x 2>&1 | tail -1"
  "git checkout -- main.txt && git push origin agent/11-x"
)
for command in "${mentions[@]}"; do
  hook skills:pr-babysitter "$command"
  [[ $code == 0 ]] || fail "should allow, got exit $code: $command: $out"
done

# From the default branch, `@` is HEAD.
git switch -q main
hook skills:pr-babysitter "git push origin @"
[[ $code == 2 ]] || fail "git push origin @ from main should be blocked, got exit $code"

# Without origin/HEAD (a remote added with `git remote add`), the default
# branch comes from the remote itself, here trunk.
git init -q -b trunk "$dir/trunk-origin"
git -C "$dir/trunk-origin" -c user.name=Test -c user.email=test@example.com \
  -c commit.gpgsign=false commit -q --allow-empty -m "chore: start"
git clone -q "$dir/trunk-origin" "$dir/trunk-repo"
cd "$dir/trunk-repo"
git remote set-head origin --delete
git switch -q -c agent/11-x
hook skills:pr-babysitter "git push origin trunk"
[[ $code == 2 ]] || fail "a push to the default branch trunk should be blocked, got exit $code"
git switch -q trunk
hook skills:pr-babysitter "git push"
[[ $code == 2 ]] || fail "a plain push from trunk should be blocked, got exit $code"

# Spellings from the second review: gh's attached flag values, a query string
# on the endpoint, a here-document query, wrappers that take an argument,
# git's own ref expansion, process substitution, and a leading fd redirect.
cd "$dir/repo"
git switch -q agent/11-x
more_spellings=(
  "gh api repos/o/r/pulls/5/reviews -fevent=APPROVE"
  "gh api repos/o/r/pulls/5/reviews --field=event=APPROVE"
  "gh api repos/o/r/pulls/5/reviews --raw-field=event=APPROVE"
  "gh api repos/o/r/pulls/5/reviews -Fevent=APPROVE"
  "gh api repos/o/r/pulls/5/reviews/9/events -fevent=APPROVE"
  "gh api repos/o/r/merges --field=base=main --field=head=agent/11-x"
  "gh api repos/o/r/git/refs/heads/main --field=sha=abc --field=force=true"
  "gh api -X PUT 'repos/o/r/pulls/5/merge?merge_method=squash'"
  "gh api -X PUT repos/o/r/pulls/5/merge/"
  "gh api 'repos/o/r/pulls/5/reviews?x=1' -f event=APPROVE"
  $'gh api graphql -f query="$(cat <<\'EOF\'\nmutation { mergePullRequest(input: {pullRequestId: "PR_x"}) { clientMutationId } }\nEOF\n)"'
  $'gh api graphql -f query="$(cat <<\'EOF\'\nmutation { addPullRequestReview(input: {pullRequestId: "PR_x", event: APPROVE}) { clientMutationId } }\nEOF\n)"'
  "gh api graphql -f query='mutation { enqueuePullRequest(input: {pullRequestId: \"PR_x\"}) { clientMutationId } }'"
  "timeout 60 gh pr merge 5"
  "timeout -s KILL 60 gh pr merge 5"
  "nice -n 10 gh pr merge 5"
  "sudo -u someone gh pr merge 5"
  "git push origin HEAD:heads/main"
  "git push origin heads/main"
  "git push origin 'refs/heads/*:refs/heads/*'"
  "git push origin :"
  "cat <(gh pr merge 5)"
  "2>/dev/null gh pr merge 5"
)
for command in "${more_spellings[@]}"; do
  hook skills:pr-babysitter "$command"
  [[ $code == 2 ]] || fail "should block for pr-babysitter, got exit $code: $command"
done

# `git switch -` and `@{-1}` go back to the branch before, here main.
git switch -q main
git switch -q agent/11-x
for command in "git switch - && git push" "git checkout @{-1} && git push"; do
  hook skills:pr-babysitter "$command"
  [[ $code == 2 ]] || fail "going back to main, then pushing, should be blocked, got exit $code: $command"
done
git switch -q main
hook skills:pr-babysitter "git switch feature/y && git switch - && git push origin HEAD"
[[ $code == 2 ]] || fail "from main, switching away and back, then pushing HEAD, should be blocked, got exit $code"
git switch -q agent/11-x
hook skills:pr-babysitter "git switch main && git switch - && git push"
[[ $code == 0 ]] || fail "switching to main and back to agent/11-x, then pushing, should be allowed, got exit $code: $out"
hook skills:pr-babysitter "gh api repos/o/r/pulls/5/reviews -fevent=COMMENT -fbody=ok"
[[ $code == 0 ]] || fail "a comment review with attached fields should be allowed, got exit $code: $out"

# After a rename from master to main on GitHub, a clone keeps origin/HEAD
# pointing at the pruned origin/master until `git remote set-head origin -a`.
git init -q -b master "$dir/renamed-origin"
git -C "$dir/renamed-origin" -c user.name=Test -c user.email=test@example.com \
  -c commit.gpgsign=false commit -q --allow-empty -m "chore: start"
git clone -q "$dir/renamed-origin" "$dir/renamed-repo"
git -C "$dir/renamed-origin" branch -m master main
cd "$dir/renamed-repo"
git fetch -q --prune origin
git switch -q -c agent/11-x origin/main
hook skills:pr-babysitter "git push origin HEAD:main"
[[ $code == 2 ]] || fail "a push to main should be blocked when origin/HEAD still names the pruned master, got exit $code"

# Without jq the script can't read its input. It says so and exits 1, which
# Claude Code shows without blocking.
mkdir "$dir/no-jq"
code=0
out="$(PATH="$dir/no-jq" /bin/bash "$script" <<<'{}' 2>&1)" || code=$?
[[ $code == 1 && "$out" == *"jq is missing"* ]] || fail "without jq it should exit 1 and say why, got $code: $out"

# gh's flag parser takes any flag's value after =, including short flags
# (-f=key=value, -a=true), and a request with --input defaults to POST.
cd "$dir/repo"
git switch -q agent/11-x
printf '%s' '{"event": "APPROVE"}' >"$dir/approve.json"
printf '%s' '{"query": "mutation { mergePullRequest(input: {pullRequestId: \"PR_x\"}) { clientMutationId } }"}' >"$dir/merge.json"
attached_values=(
  "gh api repos/o/r/pulls/5/reviews -f=event=APPROVE"
  "gh api -X=PUT repos/o/r/pulls/5/merge"
  "gh api repos/o/r/pulls/5/reviews --input=- <<<'{\"event\": \"APPROVE\"}'"
  "gh api repos/o/r/pulls/5/reviews --input=$dir/approve.json"
  "gh api repos/o/r/merges --input=- <<<'{\"base\": \"main\", \"head\": \"agent/11-x\"}'"
  "gh api graphql --input=$dir/merge.json"
  "gh pr review 5 -a=true"
)
for command in "${attached_values[@]}"; do
  hook skills:pr-babysitter "$command"
  [[ $code == 2 ]] || fail "should block for pr-babysitter, got exit $code: $command"
done
hook skills:pr-babysitter "gh pr review 5 -a=false -c -b ok"
[[ $code == 0 ]] || fail "gh pr review -a=false should be allowed, got exit $code"

# -F key=@file sends the file's contents as the value.
printf APPROVE >"$dir/event.txt"
for command in "gh api repos/o/r/pulls/5/reviews -F event=@$dir/event.txt" \
  "gh api repos/o/r/pulls/5/reviews/9/events -Fevent=@$dir/event.txt"; do
  hook skills:pr-babysitter "$command"
  [[ $code == 2 ]] || fail "should block for pr-babysitter, got exit $code: $command"
done

# Wrapper options that take a value: the value isn't the command. env -S
# splits its string into the command; macOS env -P takes a search path; BSD
# xargs -J takes a replacement string; long options take the next word.
wrapper_values=(
  "env -S 'gh pr merge 5'"
  "env --split-string='gh pr merge 5'"
  "env -P /opt/homebrew/bin gh pr merge 5"
  "xargs -J % gh pr merge % <<<5"
  "xargs --max-args 1 gh pr merge <<<5"
  "sudo --user someone gh pr merge 5"
  "nice --adjustment 5 gh pr merge 5"
)
for command in "${wrapper_values[@]}"; do
  hook skills:pr-babysitter "$command"
  [[ $code == 2 ]] || fail "should block for pr-babysitter, got exit $code: $command"
done

# When the guard can't check a command, it blocks it instead of letting it
# through with a non-blocking error.
for command in "gh api user -F x=@. ; gh pr merge 34" "gh api user --input . ; gh pr merge 34"; do
  hook skills:pr-babysitter "$command"
  [[ $code == 2 ]] || fail "should block when the guard can't read a file, got exit $code: $command"
done
