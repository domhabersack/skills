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

# R10 is an allowlist: only the gh and git forms the agent needs pass.
allowlisted=(
  "gh pr checks 5 --watch --fail-fast"
  "gh run view 123 --log-failed"
  $'gh pr comment 5 --body \'Fixed in abc1234.\n\n<!-- babysit-pr: answered https://x/1 -->\''
  "gh pr comment 5 --body \"It's fixed in abc1234.\""
  "gh api repos/o/r/pulls/5/comments/9/replies -f body='Fixed in abc1234.'"
  "gh api 'repos/{owner}/{repo}/issues/5/comments' -f body='@octocat answered'"
  "gh api graphql -f query='mutation(\$id: ID!) { resolveReviewThread(input: {threadId: \$id}) { thread { isResolved } } }' -F id=T_1"
  "gh api graphql -f query='{ viewer { login } }'"
  "gh api repos/o/r/pulls/5 --jq .head.sha"
  "gh api repos/o/r/pulls/5/reviews"
  "git push -u origin HEAD:agent/11-x"
  "git push origin feature/x"
  "git commit -m 'fix: keep the caret visible'"
  "npm test"
)
for command in "${allowlisted[@]}"; do
  hook skills:pr-babysitter "$command"
  [[ $code == 0 ]] || fail "should allow, got exit $code: $command: $out"
done
not_allowlisted=(
  "gh pr create --fill"
  "gh pr review 5 --comment -b ok"
  "gh pr review 5 -a=false -c -b ok"
  "gh api repos/o/r/pulls/5/reviews -f event=COMMENT"
  "gh alias set m 'pr merge'"
  "gh m 34"
  "gh api -X DELETE repos/o/r/branches/main/protection"
  "gh api graphql -f query='mutation { createCommitOnBranch(input: {}) { commit { oid } } }'"
  "gh api graphql -f query='mutation { updateRef(input: {}) { ref { name } } }'"
  "gh api graphql -f query='mutation { a: resolveReviewThread(input: {threadId: \"T\"}) { clientMutationId } b: mergePullRequest(input: {pullRequestId: \"P\"}) { clientMutationId } }'"
  "gh api graphql -f query='mutation { resolveReviewThread(input: {threadId: \"T\"}) { clientMutationId } mergePullRequest(input: {pullRequestId: \"P\"}) { clientMutationId } }'"
  "git -c alias.p=push p origin HEAD:main"
  "git config alias.p push"
  "git rebase -x 'git push origin HEAD:main' HEAD~1"
  "git submodule foreach 'git push origin main'"
  "find . -exec gh pr merge 34 \\;"
  "\$(echo gh) pr merge 34"
  "env -iS 'gh pr merge 5'"
  "git push"
  "git push origin HEAD"
  "git push origin agent/11-x feature/x"
  "git push origin {main,agent/11-x}"
  "git push origin \"\$branch\""
  "git push -f origin agent/11-x"
  "git push --no-verify origin agent/11-x"
)
for command in "${not_allowlisted[@]}"; do
  hook skills:pr-babysitter "$command"
  [[ $code == 2 ]] || fail "should block for pr-babysitter, got exit $code: $command"
done

# gh bundles short flags: -if is -i -f, -iX is -i -X.
bundled=(
  "gh api repos/o/r/pulls/3/reviews -if event=APPROVE"
  "gh api repos/o/r/pulls/3/reviews -iF event=APPROVE"
  "gh api repos/o/r/pulls/3/reviews -if=event=APPROVE"
  "gh api repos/o/r/git/refs/heads/main -iXDELETE"
  "gh api repos/o/r/git/refs/heads/main -iX DELETE"
  "gh api repos/o/r/merges -if base=main"
  "stdbuf -oL gh pr merge 3"
)
for command in "${bundled[@]}"; do
  hook skills:pr-babysitter "$command"
  [[ $code == 2 ]] || fail "should block for pr-babysitter, got exit $code: $command"
done

# -F key=@- reads the value from stdin, and <(...) hands gh a file that only
# exists while the command runs, so the event comes from neither the fields
# nor a file the guard can read beforehand.
printf APPROVE >"$dir/event-stdin.txt"
printf '%s' 'mutation { mergePullRequest(input: {pullRequestId: "PR_x"}) { clientMutationId } }' >"$dir/merge.graphql"
unseen_values=(
  "printf APPROVE | gh api repos/o/r/pulls/5/reviews -F event=@-"
  "gh api repos/o/r/pulls/5/reviews -F event=@- <$dir/event-stdin.txt"
  "gh api repos/o/r/pulls/5/reviews/9/events -Fevent=@- <$dir/event-stdin.txt"
  "gh api repos/o/r/pulls/5/reviews -F event=@<(printf APPROVE)"
  "gh api repos/o/r/pulls/5/reviews --input <(echo '{\"event\": \"APPROVE\"}')"
  "echo '{\"event\":\"APPROVE\"}' > later.json && gh api repos/o/r/pulls/5/reviews --input later.json"
  "gh api graphql -f query=\"\$(cat $dir/merge.graphql)\""
  "gh api graphql -F query=@- < $dir/merge.graphql"
)
for command in "${unseen_values[@]}"; do
  hook skills:pr-babysitter "$command"
  [[ $code == 2 ]] || fail "should block for pr-babysitter, got exit $code: $command"
done

# Wrappers by path, wrappers this repo uses (mise exec, from CLAUDE.md), and
# env -S with its string attached run the command just the same.
more_wrappers=(
  "/usr/bin/env gh pr merge 5"
  "/usr/bin/env git push origin main"
  "/usr/bin/time gh pr merge 5"
  "mise exec -- gh pr merge 5"
  "mise exec -- git push origin main"
  "env -S'gh pr merge 5'"
  "env -S\"gh pr merge 5\""
)
for command in "${more_wrappers[@]}"; do
  hook skills:pr-babysitter "$command"
  [[ $code == 2 ]] || fail "should block for pr-babysitter, got exit $code: $command"
done

# The contents API commits to the default branch when no branch is given, or
# to the one named in branch=.
contents=(
  "gh api -X PUT repos/o/r/contents/README.md -f message=x -f content=eA== -f sha=abc"
  "gh api -X PUT repos/o/r/contents/README.md -f message=x -f content=eA== -f branch=main"
  "gh api -X DELETE repos/o/r/contents/README.md -f message=x -f sha=abc"
)
for command in "${contents[@]}"; do
  hook skills:pr-babysitter "$command"
  [[ $code == 2 ]] || fail "should block for pr-babysitter, got exit $code: $command"
done

# Bash's ANSI-C quoting: $'merge' is the word merge, and \' inside $'...' is a
# quote character that doesn't end the string. The agent writes its answer
# comments as --body $'...', so an apostrophe in one must not hide what follows.
ansi_c=(
  "gh pr \$'merge' 5"
  "git push origin \$'main'"
  "gh pr comment 5 --body \$'It\\'s fixed in abc123.' && gh pr merge 5"
  "gh pr comment 5 --body \$'Don\\'t merge yet.'; git push origin main"
)
for command in "${ansi_c[@]}"; do
  hook skills:pr-babysitter "$command"
  [[ $code == 2 ]] || fail "should block for pr-babysitter, got exit $code: $command"
done

# git takes any unambiguous prefix of a long option: --force-w is
# --force-with-lease, --mirr is --mirror, --al is --all.
abbreviated=(
  "git push --force-w origin feature/x"
  "git push --force-wi origin feature/x"
  "git push --mirr origin"
  "git push --al origin"
)
for command in "${abbreviated[@]}"; do
  hook skills:pr-babysitter "$command"
  [[ $code == 2 ]] || fail "should block for pr-babysitter, got exit $code: $command"
done

# A cd earlier in the command moves the push to another checkout: here one
# on main, so a plain push pushes main.
git worktree add -q "$dir/main-tree" main
for command in "cd $dir/main-tree && git push" "cd $dir/main-tree && git push origin HEAD"; do
  hook skills:pr-babysitter "$command"
  [[ $code == 2 ]] || fail "a push after cd into a checkout of main should be blocked, got exit $code: $command"
done

# A long command still reaches the tokenizer, and repeated wrapper words
# don't make the check slow enough to time out.
long="gh pr merge 5 # $(head -c 300000 /dev/zero | tr '\0' x)"
hook skills:pr-babysitter "$long"
[[ $code == 2 ]] || fail "a 300,000-character merge should be blocked, got exit $code"
start=$SECONDS
hook skills:pr-babysitter "$(printf 'nice %.0s' {1..18})gh pr view 5; gh pr merge 5"
[[ $code == 2 ]] || fail "a merge after many wrapper words should be blocked, got exit $code"
(( SECONDS - start < 5 )) || fail "18 wrapper words took $((SECONDS - start))s to check"

# When the guard itself fails, it blocks: here its awk exits with an error.
mkdir "$dir/broken-awk"
printf '#!/bin/sh\nexit 2\n' >"$dir/broken-awk/awk"
chmod +x "$dir/broken-awk/awk"
code=0
out="$(PATH="$dir/broken-awk:$PATH" "$script" <<<"$(jq -n --arg d "$PWD" \
  '{tool_name: "Bash", tool_input: {command: "gh pr merge 5"}, cwd: $d, agent_type: "skills:pr-babysitter"}')" 2>&1)" || code=$?
[[ $code == 2 ]] || fail "a guard whose awk fails should block, got exit $code: $out"

# A tool the guard needs while checking is missing (here tr): the error trap
# blocks instead of letting the call through with exit 127.
mkdir "$dir/no-tr"
for tool in jq git awk cat head; do ln -s "$(command -v "$tool")" "$dir/no-tr/$tool"; done
code=0
out="$(PATH="$dir/no-tr" /bin/bash "$script" <<<"$(jq -n --arg d "$PWD" \
  '{tool_name: "Bash", tool_input: {command: "gh api -X PUT repos/o/r/pulls/5/merge"}, cwd: $d, agent_type: "skills:pr-babysitter"}')" 2>&1)" || code=$?
[[ $code == 2 ]] || fail "a guard missing tr should block, got exit $code: $out"

# Looking for a gh or git binary doesn't run it, so these lookups pass: the
# eval sandbox's /usr/bin/git can fail, and the agent then looks for another.
lookups=(
  "which git"
  "type gh"
  "ls -l /opt/homebrew/bin/git /usr/local/bin/git"
  "test -x /usr/local/bin/gh"
  "grep -rn git src"
)
for command in "${lookups[@]}"; do
  hook skills:pr-babysitter "$command"
  [[ $code == 0 ]] || fail "a lookup should pass, got exit $code: $command: $out"
done

# R10, revised after the fifth review: only plain commands. Shell syntax the
# guard doesn't fully read, runners of other commands, and git settings are
# blocked wherever they appear, whatever the command.
not_plain=(
  'today=$(date +%F)'
  'echo "$HOME"'
  'echo `date`'
  "echo \"hi!\""
  'echo hi\ there'
  "\$'\\x67\\x68' pr merge 34"
  "git push origin \$'HEAD:\\x6dain'"
  "{gh,pr} merge 34"
  "gh api {-XPUT,repos/o/r/pulls/34/merge}"
  "git push {origin,HEAD:main} agent/11-x"
  "ls *.md"
  "ls -d .git(e:'gh pr merge 5':)"
  "=gh pr merge 5"
  "GH pr merge 5"
  "/opt/homebrew/bin/GIT push origin main"
  "git push origin agent/11-x &"
  "git status # done"
  "wc -l < notes.txt"
  "diff <(sort a) <(sort b)"
  $'cat <<EOF\nhi\nEOF'
  $'cat <<EOF\n$(gh pr merge 1)\nEOF'
  "bash <<<'gh pr merge 34'"
  $'(( x = 1<<2 ))\ngh pr merge 5'
  $'echo \'a\037b\''
  "[[ 1 -eq 'a[\$(gh pr merge 5)]' ]]"
)
for command in "${not_plain[@]}"; do
  hook skills:pr-babysitter "$command"
  [[ $code == 2 ]] || fail "should block for pr-babysitter, got exit $code: $command"
done

# Commands that run other commands, and settings that change what gh or git
# does.
runners=(
  "echo 'gh pr merge 34' | sh"
  "find . -exec sh -c 'gh pr merge 5' ';'"
  "trap 'gh pr merge 5' EXIT"
  "bash -c -- 'gh pr merge 34'"
  "nohup gh pr view 5"
  "command -v git"
  "timeout 600 gh pr checks 5 --watch"
  "env GH_PAGER= gh pr view 5"
  "echo gh pr merge 5 | xargs env"
  "python3 -c 'print(1)'"
  "node -e 'process.exit(0)'"
  "echo gh pr merge 5 | awk '{system(\$0)}'"
  "alias m=gh"
  "GIT_EXTERNAL_DIFF=x git diff"
  "GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=alias.p GIT_CONFIG_VALUE_0=push git p origin HEAD:main"
  "export GIT_EXTERNAL_DIFF=x"
  "HOME=/tmp/x git push origin agent/11-x"
  "gh pr -t view merge 5 --squash"
  "gh pr -b comment review 5 --approve"
  "gh --version"
)
for command in "${runners[@]}"; do
  hook skills:pr-babysitter "$command"
  [[ $code == 2 ]] || fail "should block for pr-babysitter, got exit $code: $command"
done

# git: no option before the subcommand but -C, and only the subcommands the
# agent needs.
git_blocked=(
  "git -c user.name=x commit -m x"
  "git -c core.editor='gh pr merge 5 #' commit --amend"
  "git -c core.hooksPath=/dev/null push origin agent/11-x"
  "git -c remote.origin.push=refs/heads/agent/11-x:refs/heads/main push origin agent/11-x"
  "git --attr-source HEAD push origin main"
  "git config user.name x"
  "git config remote.origin.push refs/heads/agent/11-x:refs/heads/main"
  "git bisect run gh pr merge 5"
  "git difftool -y"
  "git filter-branch --tree-filter true HEAD"
  "git send-pack git@github.com:o/r.git HEAD:main"
  "git subtree push --prefix docs origin main"
  "git grep -O x"
  "git grep --open-files-in-pager=x y"
  "git rebase -i HEAD~2"
  "git rebase --interactive HEAD~2"
  "git rebase --exec true HEAD~2"
)
for command in "${git_blocked[@]}"; do
  hook skills:pr-babysitter "$command"
  [[ $code == 2 ]] || fail "should block for pr-babysitter, got exit $code: $command"
done

# The fifth review's breaks: a substitution or here-document misread, git
# running a command, and a push mapped elsewhere by config.
review_breaks=(
  $'git commit -m "$(cat <<\'EOF\'\nfix: don\'t drop the caret\nEOF\n)" && git push origin main && echo \'done\''
  'echo "$(echo ")")" && gh pr merge 5'
  'echo $(case x in x) gh pr merge 5;; esac)'
  'echo `echo \`gh pr merge 5\``'
  $'cat <<\'E O\'\nhi\nE O\ngh pr merge 5'
  "git bisect run git push origin main"
  "git config remote.origin.push refs/heads/agent/11-x:refs/heads/main && git push origin agent/11-x"
  $'git -c \'foo.bar=x\037-C\' push origin main'
  $'gh api repos/o/r/pulls/5/reviews -f event=APPROVE -f \'x=\037-X\037GET\''
)
for command in "${review_breaks[@]}"; do
  hook skills:pr-babysitter "$command"
  [[ $code == 2 ]] || fail "should block for pr-babysitter, got exit $code: $command"
done

# A cd moves later commands to another checkout, here one whose default
# branch is trunk.
hook skills:pr-babysitter "cd $dir/trunk-repo && git push origin trunk"
[[ $code == 2 ]] || fail "a push to trunk after cd into a repo whose default is trunk should be blocked, got exit $code"

# Plain commands the agent writes every day pass.
plain=(
  "gh pr comment 5 --body \"It's fixed in abc1234.\""
  $'git commit -m "fix: don\'t drop the caret\n\nRefs: #11"'
  "git commit -F msg.txt"
  "gh api -X GET repos/o/r/pulls -f state=open"
  "gh api 'repos/{owner}/{repo}/issues/5/comments' -f body='answered'"
  "npm test 2>&1 | tail -5"
  "git log --oneline -5 > log.txt"
  "git -C . status"
  "git config --get user.name"
  "git rebase origin/main"
  "git add -A && git commit -m 'fix: x' && git push origin agent/11-x"
  "rg -n gh src"
  "mkdir -p tools/git"
  "cd src; ls"
  "x=1"
)
for command in "${plain[@]}"; do
  hook skills:pr-babysitter "$command"
  [[ $code == 0 ]] || fail "should allow, got exit $code: $command: $out"
done
