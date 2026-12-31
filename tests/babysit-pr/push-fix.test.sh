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
printf '#!/bin/sh\n' >"$dir/bin/sleep"
chmod +x "$dir/bin/gh" "$dir/bin/sleep"
export PATH="$dir/bin:$PATH" PRVIEW="$dir/prview" PERM="$dir/perm" RAN="$dir/ran"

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
echo new >new-file
run 7
[[ $code == 1 && "$out" == *"uncommitted changes"*new-file* && "$out" != *report.txt* ]] || fail "should refuse only the new file, got $code: $out"
rm new-file
run 7
[[ $code == 0 ]] || fail "should run on the next fix, got $code: $out"

name="a quick check reported before the rest"
setup true
checks "$(check dco pass)" "$(check dco pass)" "$(check dco pass),$(check test pending)" "$(check dco pass),$(check test fail)"
run 7
[[ $code == 1 && "$out" == *"ci/test"* ]] || fail "should wait for the checks reported later, got $code: $out"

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

# gated <line>...: a first command that waits for $GATE, so a test decides when
# it ends (10 seconds at most).
gated() {
  export GATE="$dir/gate"
  rm -f "$GATE"
  setup 'echo unit >>"$RAN"; echo report >"report-$$"; for i in $(seq 200); do [[ ! -e "$GATE" ]] || break; /bin/sleep 0.05; done' "$@"
}
# first_call: one left going, with its command running.
first_call() {
  "$script" 7 >"$dir/first" 2>&1 &
  first=$!
  until [[ -s "$RAN" ]]; do /bin/sleep 0.05; done
}

name="a failing command that changes a tracked file"
setup 'echo formatted >>file; echo broken; exit 3'
run 7
[[ $code == 1 && "$out" == *broken*"exit 3"* && "$(remote)" == "$before" ]] || fail "should report the failure, got $code: $out"
grep -q "^$(git rev-parse HEAD) " .git/babysit-pr/7/failed || fail "should count the failure"

name="a call while another one runs"
gated
first_call
run 7
[[ $code == 1 && "$out" == *"another push-fix.sh"*"babysit-pr/lock"* && "$(runs)" == 1 ]] || fail "should refuse, got $code after $(runs) runs: $out"
touch "$GATE"
wait "$first" || fail "the first call should be green: $(cat "$dir/first")"
fix two
run 7
[[ $code == 0 ]] || fail "should run once the first one ended, got $code: $out"

for i in 1 2 3; do
  name="two calls started at once, try $i"
  gated
  "$script" 7 >"$dir/first" 2>&1 &
  first=$!
  (/bin/sleep 1; touch "$GATE") &
  run 7
  other=0
  wait "$first" || other=$?
  [[ "$code $other" == "0 1" || "$code $other" == "1 0" ]] || fail "one should be green and one refuse, got $code and $other: $out / $(cat "$dir/first")"
  [[ "$out$(cat "$dir/first")" == *"another push-fix.sh"* && "$(runs)" == 1 ]] || fail "should run the commands once, got $(runs): $out / $(cat "$dir/first")"
done

# Its command goes on, and must not keep the lock.
name="a killed call"
gated
first_call
kill -9 "$first"
wait "$first" 2>/dev/null || true
(/bin/sleep 1; touch "$GATE") &
run 7
[[ $code == 0 && "$(runs)" == 2 && "$(remote)" == "$(git rev-parse HEAD)" ]] || fail "should start over, got $code after $(runs) runs: $out"

# Slim images can lack ps, and a macOS sandbox refuses to run it.
name="a machine without ps"
setup 'echo unit >>"$RAN"'
for tool in ps pgrep; do
  printf '#!/bin/sh\nexit 126\n' >"$dir/bin/$tool"
  chmod +x "$dir/bin/$tool"
done
run 7
rm "$dir/bin/ps" "$dir/bin/pgrep"
[[ $code == 0 && "$(runs)" == 1 ]] || fail "should not need it, got $code after $(runs) runs: $out"

name="a machine that can't lock"
setup 'echo unit >>"$RAN"'
for tool in flock perl; do
  printf '#!/bin/sh\nexit 127\n' >"$dir/bin/$tool"
  chmod +x "$dir/bin/$tool"
done
run 7
rm "$dir/bin/flock" "$dir/bin/perl"
refused "needs flock or perl"

name="a PR merged while the commands run"
setup 'jq ".state = \"MERGED\"" "$PRVIEW" >"$PRVIEW.new" && mv "$PRVIEW.new" "$PRVIEW"'
run 7
[[ $code == 1 && "$out" == *"isn't open"* && "$(remote)" == "$before" ]] || fail "should not push, got $code: $out"

# A killed call can leave its wait for GitHub behind for a few seconds.
name="a call killed while it waits on GitHub"
setup true
checks "$(check test pending)"
printf '#!/bin/sh\necho $$ >"%s"\nexec /bin/sleep 20\n' "$dir/sleep-pid" >"$dir/bin/sleep"
"$script" 7 >"$dir/first" 2>&1 &
first=$!
until [[ -s "$dir/sleep-pid" ]]; do /bin/sleep 0.05; done
kill -9 "$first"
wait "$first" 2>/dev/null || true
printf '#!/bin/sh\n' >"$dir/bin/sleep"
checks "$(check test pass)"
run 7
kill "$(cat "$dir/sleep-pid")"
[[ $code == 0 ]] || fail "should not block the next one, got $code: $out"

# Bash counts SECONDS on from the value it is given.
name="commands that took longer than the wait on GitHub"
setup none
code=0
out="$(SECONDS=500 "$script" 7 2>&1)" || code=$?
[[ $code == 0 && "$out" == *green* ]] || fail "should count the 8 minutes from the push, got $code: $out"

name="a pre-push hook that leaves a process running"
setup true
printf '#!/bin/sh\n/bin/sleep 60 >/dev/null 2>&1 &\necho $! >"%s"\n' "$dir/hook-pid" >.git/hooks/pre-push
chmod +x .git/hooks/pre-push
run 7
[[ $code == 0 && -s "$dir/hook-pid" ]] || fail "the first call should push through the hook, got $code: $out"
run 7
kill "$(cat "$dir/hook-pid")"
[[ $code == 0 ]] || fail "should run once the first call ended, got $code: $out"

name="a call killed while its pre-push hook runs"
setup true
printf '#!/bin/sh\necho $$ >"%s"\nexec /bin/sleep 20 >/dev/null 2>&1\n' "$dir/killed-hook-pid" >.git/hooks/pre-push
chmod +x .git/hooks/pre-push
"$script" 7 >"$dir/first" 2>&1 &
first=$!
until [[ -s "$dir/killed-hook-pid" ]]; do /bin/sleep 0.05; done
kill -9 "$first"
wait "$first" 2>/dev/null || true
hook="$(cat "$dir/killed-hook-pid")"
printf '#!/bin/sh\n' >.git/hooks/pre-push
run 7
kill "$hook"
[[ $code == 0 ]] || fail "a killed call should not block the next one, got $code: $out"

name="GitHub out of reach once the commands passed"
setup 'touch "$PRVIEW.down"'
cp "$dir/bin/gh" "$dir/bin/gh.up"
printf '#!/usr/bin/env bash\nif [[ -e "$PRVIEW.down" ]]; then rm "$PRVIEW.down"; echo "error connecting to api.github.com" >&2; exit 1; fi\nexec bash "%s" "$@"\n' "$dir/bin/gh.up" >"$dir/bin/gh"
run 7
mv "$dir/bin/gh.up" "$dir/bin/gh"
[[ $code != 0 && "$out" == *"error connecting"* && "$(remote)" == "$before" ]] || fail "should push nothing and show the error, got $code: $out"
[[ "$out" != *"isn't open"* ]] || fail "should not call an open PR closed: $out"

name="one read of the checks that fails"
setup true
cp "$dir/bin/gh" "$dir/bin/gh.up"
printf '#!/usr/bin/env bash\nif [[ "$1 $2" == "pr checks" && ! -e "$PRVIEW.once" ]]; then touch "$PRVIEW.once"; echo "HTTP 502" >&2; exit 1; fi\nexec bash "%s" "$@"\n' "$dir/bin/gh.up" >"$dir/bin/gh"
run 7
mv "$dir/bin/gh.up" "$dir/bin/gh"
[[ $code == 0 ]] || fail "should read again, got $code: $out"

name="--start while a call runs"
gated
first_call
mkdir -p .git/babysit-pr/7
echo "$before lint on GitHub" >.git/babysit-pr/7/failed
run --start 7
[[ $code == 1 && "$out" == *"another push-fix.sh"* && -s .git/babysit-pr/7/failed ]] || fail "should refuse and keep the counts, got $code: $out"
touch "$GATE"
wait "$first" || fail "the first call should be green: $(cat "$dir/first")"

name="usage"
setup true
for args in "" "x" "7 8" "--start"; do
  # shellcheck disable=SC2086
  run $args
  [[ $code == 2 && "$out" == *"Exit codes"* ]] || fail "'$args' should be a usage error, got $code: $out"
done
[[ -z "$(git for-each-ref refs/push-fix)" ]] || fail "should leave no refs behind"
