#!/usr/bin/env bash
# Tests skills/babysit-pr/scripts/push-fix.sh against a throwaway origin, a
# fake gh whose PR head is that origin's branch, and a fake sleep.
set -euo pipefail

repo_root="$(cd "$(dirname "$0")/../.." && pwd)"
script="$repo_root/skills/babysit-pr/scripts/push-fix.sh"
dir="$(mktemp -d)"
trap 'rm -rf "$dir"' EXIT

mkdir "$dir/bin"
cat >"$dir/bin/gh" <<'GH'
#!/usr/bin/env bash
# Fake gh. `pr view` fills $PRVIEW with the head the origin's branch has now.
# `pr checks` prints $CHECKS/<n> on its nth call, and the last one from then
# on; an empty file is GitHub's "no checks reported".
case "$1 $2" in
  "repo view") if [[ "$*" == *defaultBranchRef* ]]; then echo main; else echo octocat/hello; fi ;;
  "pr view") jq --arg sha "$(git -C "$ORIGIN" rev-parse feature)" '.headRefOid = $sha' "$PRVIEW" ;;
  "pr checks")
    n=$(($(cat "$CHECKS/calls") + 1))
    echo "$n" >"$CHECKS/calls"
    while [[ ! -e "$CHECKS/$n" ]]; do n=$((n - 1)); done
    [[ -s "$CHECKS/$n" ]] || { echo "no checks reported on the 'feature' branch" >&2; exit 1; }
    cat "$CHECKS/$n"
    ;;
  "api repos/octocat/hello/collaborators/teammate/permission") cat "$PERM" ;;
  *) echo "unexpected: gh $*" >&2; exit 1 ;;
esac
GH
cat >"$dir/bin/sleep" <<'SLEEP'
#!/bin/sh
# Fake sleep. Waits on GitHub take no time, waits for a command take little,
# and the 60 minutes a command gets are over only when $EXPIRE is there.
case "$1" in
  1) exec /bin/sleep 0.02 ;;
  3600) [ -e "$EXPIRE" ] || exec /bin/sleep 60 ;;
esac
SLEEP
chmod +x "$dir/bin/gh" "$dir/bin/sleep"
export PATH="$dir/bin:$PATH" PRVIEW="$dir/prview" PERM="$dir/perm" RAN="$dir/ran" EXPIRE="$dir/expire"

fail() { echo "  $name: $1" >&2; exit 1; }
g() { git -c user.name=Test -c user.email=test@example.com -c commit.gpgsign=false -c core.hooksPath=/dev/null "$@"; }

# setup [line...]: an origin whose main has the lines as .claude/checks (no
# file without lines) and a feature branch one commit ahead, cloned into
# $work on that branch with a fix committed.
setup() {
  local root="$dir/cases/$name"
  export ORIGIN="$root/origin" CHECKS="$root/checks"
  work="$root/work"
  mkdir -p "$ORIGIN/.claude" "$CHECKS"
  git init -q -b main "$ORIGIN"
  echo start >"$ORIGIN/file"
  [[ $# == 0 ]] || printf '%s\n' "$@" >"$ORIGIN/.claude/checks"
  g -C "$ORIGIN" add -A
  g -C "$ORIGIN" commit -q -m "chore: start"
  g -C "$ORIGIN" switch -q -c feature
  g -C "$ORIGIN" commit -q --allow-empty -m "feat: change"
  g -C "$ORIGIN" switch -q main
  git clone -q -b feature "$ORIGIN" "$work"
  cd "$work"
  before="$(git rev-parse HEAD)"
  fix one
  echo '{"state": "OPEN", "headRefName": "feature", "baseRefName": "main", "isCrossRepository": false, "author": {"login": "teammate"}}' >"$PRVIEW"
  echo write >"$PERM"
  rm -f "$RAN"
  checks "$(check test pass)"
}

# fix <text>: commits a change in the clone.
fix() {
  echo "$1" >>file
  g commit -q -am "fix: $1"
}

# check <name> <bucket>: one check as gh prints it.
check() { printf '{"name": "%s", "workflow": "ci", "bucket": "%s", "link": "https://x/%s"}' "$1" "$2" "$1"; }

# checks <list>...: what each call of `gh pr checks` prints, from the first.
checks() {
  local n=0 list
  rm -f "$CHECKS"/*
  echo 0 >"$CHECKS/calls"
  for list in "$@"; do
    n=$((n + 1))
    if [[ -z "$list" ]]; then : >"$CHECKS/$n"; else echo "[$list]" >"$CHECKS/$n"; fi
  done
}

run() {
  code=0
  out="$("$script" "$@" 2>&1)" || code=$?
}
remote() { git -C "$ORIGIN" rev-parse feature; }
runs() { if [[ -e "$RAN" ]]; then grep -c . "$RAN"; else echo 0; fi; }

# refused <reason>: nothing ran, nothing was pushed, and the reason is given.
refused() {
  [[ $code == 1 && "$out" == *"$1"* ]] || fail "should refuse with '$1', got $code: $out"
  [[ "$(remote)" == "$before" ]] || fail "should push nothing"
  [[ "$(runs)" == 0 ]] || fail "should run nothing"
}

name="all pass"
setup '# tests' '' 'echo unit >>"$RAN"' 'echo lint >>"$RAN"'
run 7
[[ $code == 0 && "$out" == *green* ]] || fail "should be green, got $code: $out"
[[ "$(remote)" == "$(git rev-parse HEAD)" ]] || fail "should push HEAD"
[[ "$(cat "$RAN")" == $'unit\nlint' ]] || fail "should run both commands in order: $(cat "$RAN")"

name="a failing command"
setup 'echo unit >>"$RAN"; echo broken; exit 3' 'echo lint >>"$RAN"'
run 7
[[ $code == 1 && "$out" == *broken* && "$out" == *"exit 3"* ]] || fail "should show the failure, got $code: $out"
[[ "$(remote)" == "$before" && "$(cat "$RAN")" == unit ]] || fail "should push nothing and stop at the failure"

name="commands come from the base"
setup 'echo base >>"$RAN"; false'
echo true >.claude/checks
g add -A
g commit -q -m "chore: weaken the checks"
run 7
[[ $code == 1 && "$(cat "$RAN")" == base && "$(remote)" == "$before" ]] || fail "should run the base's commands, got $code: $out"

name="none"
setup none
run 7
[[ $code == 0 && "$(remote)" == "$(git rev-parse HEAD)" ]] || fail "should push without a command, got $code: $out"

name="no file"
setup
run 7
refused "can't find .claude/checks on main"

name="a symlink"
setup true
ln -sf ../file "$ORIGIN/.claude/checks"
g -C "$ORIGIN" commit -q -am "chore: link"
run 7
refused ".claude/checks on main is a symlink"

name="only comments"
setup '# nothing'
run 7
refused "nothing in .claude/checks on main"

name="none next to a command"
setup none 'echo x >>"$RAN"'
run 7
refused "none in .claude/checks on main must be its only line"

name="Windows line endings"
setup $'echo x >>"$RAN"\r'
run 7
refused "can't read .claude/checks on main"

name="a changed file"
setup 'echo x >>"$RAN"'
echo dirty >>file
run 7
refused "uncommitted changes"

name="a new file"
setup 'echo x >>"$RAN"'
echo new >new-file
run 7
refused "uncommitted changes"

name="a command that changes a tracked file"
setup 'echo formatted >>file'
run 7
[[ $code == 1 && "$out" == *"changed tracked files"* && "$(remote)" == "$before" ]] || fail "should push nothing, got $code: $out"

name="a remote head the clone lacks"
setup 'echo x >>"$RAN"'
g -C "$ORIGIN" switch -q feature
g -C "$ORIGIN" commit -q --allow-empty -m "feat: someone else's"
g -C "$ORIGIN" switch -q main
before="$(remote)"
run 7
refused "commits this clone's HEAD lacks"

for branch in main release; do
  name="a head branch that is $branch"
  setup 'echo x >>"$RAN"'
  jq --arg b "$branch" '.headRefName = $b | .baseRefName = $b' "$PRVIEW" >"$PRVIEW.new"
  mv "$PRVIEW.new" "$PRVIEW"
  run 7
  refused "never pushes to"
done

name="the default branch into another base"
setup 'echo x >>"$RAN"'
jq '.headRefName = "main" | .baseRefName = "release"' "$PRVIEW" >"$PRVIEW.new"
mv "$PRVIEW.new" "$PRVIEW"
run 7
refused "never pushes to"

name="a closed PR"
setup 'echo x >>"$RAN"'
jq '.state = "MERGED"' "$PRVIEW" >"$PRVIEW.new"
mv "$PRVIEW.new" "$PRVIEW"
run 7
refused "isn't open"

name="a fork"
setup 'echo x >>"$RAN"'
jq '.isCrossRepository = true' "$PRVIEW" >"$PRVIEW.new"
mv "$PRVIEW.new" "$PRVIEW"
run 7
refused "comes from a fork"

for bucket in fail cancel; do
  name="a check on GitHub ends as $bucket"
  setup true
  checks "$(check lint "$bucket"),$(check test pass)"
  run 7
  [[ $code == 1 && "$out" == *"ci/lint"*"https://x/lint"* && "$out" != *"ci/test"* ]] || fail "should name only the failing check, got $code: $out"
  [[ "$(remote)" == "$(git rev-parse HEAD)" ]] || fail "should have pushed"
done

name="a skipped check"
setup true
checks "$(check deploy skipping),$(check test pass)"
run 7
[[ $code == 0 ]] || fail "should be green, got $code: $out"

name="checks that appear late, one after another"
setup true
checks "" "" "$(check test pending)" "$(check test pass)" "$(check test pass),$(check e2e pending)" "$(check test pass),$(check e2e fail)"
run 7
[[ $code == 1 && "$out" == *"ci/e2e"* ]] || fail "should wait for the later check, got $code: $out"

name="a later check that appears after the first minute"
setup true
pending="$(check test pending)"
checks "$pending" "$pending" "$pending" "$pending" "$pending" "$pending" "$pending" "$(check test pass)" "$(check test pass),$(check e2e pending)" "$(check test pass),$(check e2e fail)"
run 7
[[ $code == 1 && "$out" == *"ci/e2e"* ]] || fail "should wait for the later check, got $code: $out"

# review-change and local-verification are this plugin's own reports. The act
# list carries the first, and the owner decides on the second.
name="the plugin's own statuses"
setup true
own='{"name": "review-change", "workflow": "", "bucket": "fail", "link": ""},{"name": "local-verification", "workflow": "", "bucket": "fail", "link": ""}'
checks "$own,$(check test pass)"
run 7
[[ $code == 0 && "$out" != *review-change* ]] || fail "should not count as checks, got $code: $out"

name="run from a subfolder"
setup 'pwd >>"$RAN"'
mkdir sub
cd sub
run 7
cd ..
[[ $code == 0 && "$(cat "$RAN")" == "$(pwd -P)" ]] || fail "should run the commands at the root, got $code: $(cat "$RAN")"

name="no checks on GitHub"
setup true
checks ""
run 7
[[ $code == 0 && "$out" == *"no checks"* ]] || fail "should be green and say so, got $code: $out"

name="a wait that runs out, then resumes"
setup 'echo unit >>"$RAN"'
checks "$(check test pending)"
run 7
[[ $code == 4 && "$out" == *"still running"* ]] || fail "should stop waiting, got $code: $out"
checks "$(check test pass)"
run 7
[[ $code == 0 && "$(runs)" == 1 ]] || fail "should resume without running the commands again, got $code after $(runs) runs: $out"

name="new commands on the base are run on a commit that passed"
setup 'echo unit >>"$RAN"'
run 7
echo 'echo stricter >>"$RAN"' >"$ORIGIN/.claude/checks"
g -C "$ORIGIN" commit -q -am "chore: stricter"
run 7
[[ $code == 0 && "$(cat "$RAN")" == $'unit\nstricter' ]] || fail "should run the new commands, got $code: $(cat "$RAN")"

# R5: the third commit a check fails on ends the attempts, for a check on
# GitHub and for a local one. The same commit run twice is one attempt.
for where in GitHub local; do
  name="three failing commits, $where"
  if [[ $where == GitHub ]]; then setup 'echo x >>"$RAN"'; else setup 'echo x >>"$RAN"; false'; fi
  checks "$(check lint fail)"
  run 7
  run 7
  [[ $code == 1 ]] || fail "one commit run twice should be one attempt, got $code: $out"
  fix two
  run 7
  [[ $code == 1 ]] || fail "the second attempt should not stop, got $code: $out"
  fix three
  run 7
  [[ $code == 3 && "$out" == *stop* ]] || fail "the third should stop, got $code: $out"
  fix four
  at="$(remote)" ran="$(runs)"
  run 7
  [[ $code == 3 && "$(remote)" == "$at" && "$(runs)" == "$ran" ]] || fail "should refuse a fourth, got $code: $out"
  run --start 7
  [[ $code == 0 && "$(runs)" == "$ran" && "$(remote)" == "$at" ]] || fail "--start should run and push nothing, got $code: $out"
  [[ "$out" == *'echo x >>"$RAN"'* ]] || fail "--start should print the commands: $out"
  run 7
  [[ $code == 1 ]] || fail "--start should reset the count, got $code: $out"
done

name="a check that passes in between"
setup true
checks "$(check lint fail)"
run 7
fix two
run 7
fix three
checks "$(check lint pass)"
run 7
[[ $code == 0 ]] || fail "should be green, got $code: $out"
fix four
checks "$(check lint fail)"
run 7
[[ $code == 1 ]] || fail "a pass should reset the check's count, got $code: $out"

name="--start without a file"
setup
run --start 7
refused "can't find .claude/checks on main"

name="a check that passes for one event and fails for the other"
setup true
checks '{"name": "test", "workflow": "ci", "event": "push", "bucket": "pass", "link": "https://x/1"},{"name": "test", "workflow": "ci", "event": "pull_request", "bucket": "fail", "link": "https://x/2"}'
run 7
fix two
run 7
fix three
run 7
[[ $code == 3 && "$out" == *stop* ]] || fail "the third failing commit should stop, got $code: $out"

name="a check named like a command that passes"
setup true
checks '{"name": "true", "workflow": "", "bucket": "fail", "link": "https://x/1"}'
run 7
fix two
run 7
fix three
run 7
[[ $code == 3 && "$out" == *stop* ]] || fail "the third failing commit should stop, got $code: $out"

name="a command with a backslash that passes in between"
setup 'tail -n 1 file | tr -d "\n" | grep -qv bad'
for text in "bad 1" "bad 2"; do
  fix "$text"
  run 7
  [[ $code == 1 ]] || fail "'$text' should fail, got $code: $out"
done
fix ok
run 7
[[ $code == 0 ]] || fail "should be green, got $code: $out"
fix "bad 3"
run 7
[[ $code == 1 ]] || fail "a pass should reset the command's count, got $code: $out"

name="check names the locale sorts as equal"
(
  export LC_ALL=en_US.UTF-8
  setup true
  checks "$(check 单元测试 fail),$(check 集成测试 fail),$(check 代码检查 fail)"
  run 7
  [[ $code == 1 ]] || fail "one failing commit should not stop, got $code: $out"
)

name="a pass of another name the locale sorts as equal"
(
  export LC_ALL=en_US.UTF-8
  setup true
  checks "$(check "test (🐧)" pass),$(check "test (🍎)" fail)"
  for text in two three; do
    run 7
    fix "$text"
  done
  run 7
  [[ $code == 3 ]] || fail "the third failing commit should stop, got $code: $out"
)

name="a command that leaves a file"
setup 'echo unit >>"$RAN"; echo report >coverage.txt'
checks "$(check test pending)"
run 7
[[ $code == 4 ]] || fail "should stop waiting, got $code: $out"
checks "$(check test pass)"
run 7
[[ $code == 0 && "$(runs)" == 1 ]] || fail "should resume, got $code after $(runs) runs: $out"
fix two
run 7
[[ $code == 0 && "$(remote)" == "$(git rev-parse HEAD)" ]] || fail "should push the next fix, got $code: $out"
fix three
echo new >new-file
run 7
[[ $code == 1 && "$out" == *"uncommitted changes"*new-file* && "$out" != *coverage.txt* ]] || fail "should still refuse another new file, got $code: $out"

name="a failing command that leaves a file"
setup 'echo report >report.txt; tail -n 1 file | grep -qv bad'
fix bad
run 7
[[ $code == 1 && "$out" == *"Nothing was pushed"* ]] || fail "should fail, got $code: $out"
fix good
run 7
[[ $code == 0 ]] || fail "should run on the next fix, got $code: $out"

name="a quick check reported before the rest"
setup true
checks "$(check dco pass)" "$(check dco pass)" "$(check dco pass),$(check test pending)" "$(check dco pass),$(check test fail)"
run 7
[[ $code == 1 && "$out" == *"ci/test"* ]] || fail "should wait for the checks reported later, got $code: $out"

# Bash counts SECONDS on from the value it is given.
name="a call whose time is up before the wait on GitHub"
setup none
code=0
out="$(SECONDS=500 "$script" 7 2>&1)" || code=$?
[[ $code == 4 && "$out" == *"Run this again"* && "$(cat "$CHECKS/calls")" == 0 ]] || fail "should not start the wait, got $code: $out"
[[ "$(remote)" == "$(git rev-parse HEAD)" ]] || fail "should have pushed"
run 7
[[ $code == 0 ]] || fail "should wait on the next run, got $code: $out"

name="a file left behind by another PR's run"
setup 'echo report >coverage.txt'
run 7
fix two
run 8
[[ $code == 0 ]] || fail "should run in the same clone, got $code: $out"

name="a placeholder"
setup 'echo x >>"$RAN"' 'evals/run.sh <skill or agent>...'
run --start 7
refused "placeholder in .claude/checks command: evals/run.sh <skill or agent>..."
run 7
refused "placeholder in .claude/checks command"

# gated <line>...: commands that wait for $GATE, so a test decides when they end
# (10 seconds at most).
gated() {
  export GATE="$dir/gate"
  rm -f "$GATE"
  setup 'echo unit >>"$RAN"; for i in $(seq 200); do [[ ! -e "$GATE" ]] || break; /bin/sleep 0.05; done' "$@"
}
# first_call: one whose 8 minutes are up while the commands still run.
first_call() {
  code=0
  out="$(SECONDS=500 "$script" 7 2>&1)" || code=$?
  [[ $code == 4 && "$out" == *"Run this again"* && "$(remote)" == "$before" ]] || fail "should say the commands still run, got $code: $out"
  until [[ -s "$RAN" ]]; do /bin/sleep 0.05; done
}

name="commands that outlast a call"
gated 'echo lint >>"$RAN"'
first_call
first_call
touch "$GATE"
run 7
[[ $code == 0 && "$(cat "$RAN")" == $'unit\nlint' && "$(remote)" == "$(git rev-parse HEAD)" ]] ||
  fail "should finish the same run, got $code after $(cat "$RAN"): $out"

name="a failure in a run that outlasts a call"
gated 'echo report >report.txt; echo broken; exit 3'
first_call
touch "$GATE"
run 7
[[ $code == 1 && "$out" == *broken*"exit 3"* && "$(runs)" == 1 ]] || fail "should report the failure, got $code after $(runs) runs: $out"
run 7
[[ $code == 1 && "$(runs)" == 2 ]] || fail "a new call should run the commands again, got $code after $(runs) runs: $out"

name="a killed call"
gated
"$script" 7 >"$dir/first" 2>&1 &
first=$!
until [[ -s "$RAN" ]]; do /bin/sleep 0.05; done
kill -9 "$first"
wait "$first" 2>/dev/null || true
touch "$GATE"
run 7
[[ $code == 0 && "$(runs)" == 1 ]] || fail "should finish the first call's run, got $code after $(runs) runs: $out"

name="two calls at once"
gated
"$script" 7 >"$dir/first" 2>&1 &
first=$!
until [[ -s "$RAN" ]]; do /bin/sleep 0.05; done
(/bin/sleep 1; touch "$GATE") &
run 7
[[ $code == 0 && "$(runs)" == 1 ]] || fail "should share one run, got $code after $(runs) runs: $out"
wait "$first" || fail "the first call should be green too: $(cat "$dir/first")"

# The command itself outlives its killed run, so the next call lets it end first.
name="a killed run"
gated 'echo lint >>"$RAN"'
echo 'echo report >coverage.txt; echo unit >>"$RAN"; for i in $(seq 200); do [[ ! -e "$GATE" ]] || break; /bin/sleep 0.05; done; echo end >>"$RAN"' >"$ORIGIN/.claude/checks"
g -C "$ORIGIN" commit -q -am "chore: leave a file"
first_call
kill -9 "$(cut -d' ' -f1 .git/babysit-pr-run/runner)"
(/bin/sleep 1; touch "$GATE") &
run 7
[[ $code == 0 && "$(cat "$RAN")" == $'unit\nend\nunit\nend' ]] || fail "should start over once the command ended, got $code after $(cat "$RAN"): $out"

name="a run for an older commit"
gated 'git rev-parse HEAD >>"$RAN"'
first_call
fix two
(/bin/sleep 1; touch "$GATE") &
run 7
[[ $code == 0 && "$(tail -n 1 "$RAN")" == "$(git rev-parse HEAD)" && "$(remote)" == "$(git rev-parse HEAD)" && "$(grep -c unit "$RAN")" == 2 ]] ||
  fail "should run the commands again on the new commit, got $code after $(cat "$RAN"): $out"

# The fake sleep returns at once for the 60 minutes when $EXPIRE is there.
name="a command that never ends"
gated 'echo lint >>"$RAN"'
touch "$EXPIRE"
run 7
rm -f "$EXPIRE"
[[ $code == 1 && "$out" == *"still going after 60 minutes"* && "$(runs)" -le 1 && "$(remote)" == "$before" ]] || fail "should end it and count a failure, got $code: $out"
grep -q "$(git rev-parse HEAD) echo unit" .git/babysit-pr/7/failed || fail "should count as a failure"

# A process ID from before a restart can belong to something else by now.
name="a run whose process ID was reused"
setup 'echo unit >>"$RAN"'
mkdir -p .git/babysit-pr-run
echo "$(git rev-parse HEAD) old" >.git/babysit-pr-run/version
echo "$$ Thu Jan  1 00:00:00 1970" >.git/babysit-pr-run/runner
run 7
[[ $code == 0 && "$(runs)" == 1 ]] || fail "should start its own run, got $code: $out"

# Both calls waited, and the other one reported the failure first.
name="a failure two calls waited for"
gated 'exit 3'
first_call
touch .git/babysit-pr-run/reported
(/bin/sleep 1; touch "$GATE") &
run 7
[[ $code == 1 && "$out" == *"exit 3"* && "$(runs)" == 1 ]] || fail "should report the run it waited for, got $code after $(runs) runs: $out"

name="usage"
setup true
for args in "" "x" "7 8" "--start"; do
  # shellcheck disable=SC2086
  run $args
  [[ $code == 2 && "$out" == *"Exit codes"* ]] || fail "'$args' should be a usage error, got $code: $out"
done
[[ -z "$(git for-each-ref refs/push-fix)" ]] || fail "should leave no refs behind"
