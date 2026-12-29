#!/usr/bin/env bash
# Pushes the fix committed at HEAD to a pull request's branch, once it passed
# the commands in .claude/checks on the PR's base branch, then waits for the
# checks on GitHub. It counts the commits each check failed on until that
# check passes, and stops at 3. A commit that passed the commands doesn't run
# them again. One call at a time works in a clone.
#
# Usage: push-fix.sh <pr>           (from the clone, with nothing uncommitted)
#        push-fix.sh --start <pr>   prints the commands and resets the counts,
#                                   and runs and pushes nothing
# Exit codes: 0 green, 1 refused or a check failed, 2 usage error, 3 stop: a
#             check failed on 3 commits, 4 checks still running, run it again.
set -euo pipefail

usage() {
  sed -n '2,12s/^# \{0,1\}//p' "$0" >&2
  exit 2
}
refuse() {
  echo "refused: $1"
  exit 1
}

start=no
if [[ "${1:-}" == --start ]]; then
  start=yes
  shift
fi
[[ $# == 1 && "$1" =~ ^[0-9]+$ ]] || usage
pr="$1"

"$(dirname "$0")/trusted-pr.sh" "$pr" || exit 1
view="$(gh pr view "$pr" --json state,headRefName,baseRefName,headRefOid)"
head="$(jq -r .headRefName <<<"$view")"
base="$(jq -r .baseRefName <<<"$view")"
still_open() { [[ "$(jq -r .state <<<"$1")" == OPEN ]] || refuse "PR #$pr isn't open."; }
still_open "$view"
default="$(gh repo view --json defaultBranchRef --jq .defaultBranchRef.name)"
[[ "$head" != "$default" && "$head" != "$base" ]] ||
  refuse "PR #$pr's head is $head, and this script never pushes to a default or base branch."

# Fetched into refs of this run's own, whatever the clone's refspec covers.
base_ref="refs/push-fix/$pr-$$-base"
head_ref="refs/push-fix/$pr-$$-head"
output="$(mktemp)"
cleanup() {
  git update-ref -d "$base_ref" 2>/dev/null || true
  git update-ref -d "$head_ref" 2>/dev/null || true
  rm -f "$output"
}
trap cleanup EXIT
git fetch -q origin "+refs/heads/$base:$base_ref" "+refs/heads/$head:$head_ref"

file=.claude/checks
if ! list="$("$(dirname "$0")/read-commands.sh" "$base_ref" "$base" "$file" "$file")"; then
  refuse "$list"
fi
commands=()
while IFS= read -r command; do commands+=("$command"); done <<<"$list"

# failed holds a "<commit> <check>" line per failure, and passed the commit
# that passed the commands with the version of the file they came from. Names
# compare as bytes, since a UTF-8 locale can sort different ones as equal.
state="$(cd "$(git rev-parse --git-common-dir)" && pwd)/babysit-pr/$pr"
mkdir -p "$state"

# The system drops the lock when the call ends, however it ends, so a killed one
# leaves none behind. Whatever can outlive the call gets no copy of it (9>&-).
lock="$(dirname "$state")/lock"
exec 9>>"$lock"
code=0
if command -v flock >/dev/null; then
  flock -n 9 || code=$?
else
  perl -MFcntl=:flock -e 'open(my $lock, ">&=", 9) or exit 2; flock($lock, LOCK_EX | LOCK_NB) or exit 1' || code=$?
fi
case $code in
  0) ;;
  1) refuse "another push-fix.sh is running in this clone. Wait for it to end. If none is, delete $lock." ;;
  *) refuse "can't lock $lock, which needs flock or perl." ;;
esac

if [[ $start == yes ]]; then
  : >"$state/failed"
  echo "push-fix.sh runs these commands from $file on $base before each push:"
  printf '  %s\n' "${commands[@]}"
  exit 0
fi
touch "$state/failed"

# The untracked files the commands left behind, such as a coverage report. The
# next run doesn't take them for a file the fix forgot. They stay in this
# working tree whichever PR it works on, so the list does too.
root="$(git rev-parse --show-toplevel)"
untracked() { git -C "$root" ls-files --others --exclude-standard | LC_ALL=C sort; }
left="$(git rev-parse --absolute-git-dir)/babysit-pr-left"
running="$left-running"
note_left() {
  untracked >"$left"
  rm -f "$running"
}
touch "$left"
# A killed call couldn't write the list.
[[ ! -e "$running" ]] || note_left

stop_after_three() {
  local stuck
  stuck="$(cut -d' ' -f2- "$state/failed" | LC_ALL=C sort | LC_ALL=C uniq -c | LC_ALL=C awk '$1 >= 3 { sub(/^ *[0-9]+ /, ""); print "  " $0 }')"
  [[ -n "$stuck" ]] || return 0
  echo "stop: failed on 3 commits, so report it as blocked and push nothing more:"
  echo "$stuck"
  exit 3
}
record_failure() { LC_ALL=C grep -qxF -- "$sha $1" "$state/failed" || echo "$sha $1" >>"$state/failed"; }
record_pass() {
  # Through the environment, since awk reads backslash escapes in a -v value.
  name="$1" LC_ALL=C awk '{ line = $0; sub(/^[^ ]* /, ""); if ($0 != ENVIRON["name"]) print line }' "$state/failed" >"$state/failed.new"
  mv "$state/failed.new" "$state/failed"
}
stop_after_three

sha="$(git rev-parse HEAD)"
uncommitted="$(git status --porcelain --untracked-files=no; untracked | LC_ALL=C comm -23 - "$left")"
[[ -z "$uncommitted" ]] ||
  refuse "the clone has uncommitted changes, so the commands would test something other than the commit. Commit them, or move them out:
$uncommitted"
git merge-base --is-ancestor "$head_ref" HEAD ||
  refuse "$head on GitHub has commits this clone's HEAD lacks. Bring them in first."

version="$sha $(git rev-parse "$base_ref:$file")"
if [[ "${commands[0]}" != none && "$(cat "$state/passed" 2>/dev/null || true)" != "$version" ]]; then
  touch "$running"
  for command in "${commands[@]}"; do
    echo "\$ $command"
    code=0
    (cd "$root" && bash -c "$command") >"$output" 2>&1 </dev/null 9>&- || code=$?
    if [[ $code != 0 ]]; then
      note_left
      tail -n 50 "$output"
      echo "failed: $command (exit $code). Nothing was pushed."
      record_failure "$command"
      stop_after_three
      exit 1
    fi
    record_pass "$command"
  done
  note_left
  [[ "$(git rev-parse HEAD)" == "$sha" && -z "$(git status --porcelain --untracked-files=no)" ]] ||
    refuse "the commands changed tracked files or HEAD, so what passed isn't the commit. Commit or undo it."
  echo "$version" >"$state/passed"
fi

# Assigned first, so a failing gh stops the script with its own error.
view="$(gh pr view "$pr" --json state)"
still_open "$view"
[[ "$(git rev-parse "$head_ref")" == "$sha" ]] || git push -q origin "$sha:refs/heads/$head" 9>&-
echo "pushed: $head is at $sha"

# GitHub takes a moment to move the PR to the new commit and to report its
# checks, and a job can appear only once the one it needs is done. So the
# checks are finished when two reads in a row say so, a minute in at the
# earliest.
SECONDS=0
finished=0
done=no
for ((poll = 1; poll <= 48 && SECONDS < 480; poll++)); do
  if [[ "$(gh pr view "$pr" --json headRefOid | jq -r .headRefOid)" == "$sha" ]]; then
    if ! checks="$(gh pr checks "$pr" --json name,workflow,bucket,link 2>"$output")"; then
      if [[ -z "$checks" ]]; then
        if ! grep -q 'no checks reported' "$output"; then
          cat "$output"
          sleep 10 9>&-
          continue
        fi
        checks='[]'
      fi
    fi
    # This plugin's own reports aren't checks to fix or wait for.
    checks="$(jq -c '[.[] | select(.name != "review-change" and .name != "local-verification")]' <<<"$checks")"
    if [[ "$checks" == '[]' ]]; then
      if ((poll > 6)); then
        echo "green: every command passed, and GitHub reports no checks on this commit."
        exit 0
      fi
    elif jq -e 'any(.[]; .bucket == "pending")' >/dev/null <<<"$checks"; then
      finished=0
    else
      finished=$((finished + 1))
      if ((finished >= 2 && poll > 6)); then
        done=yes
        break
      fi
    fi
  fi
  sleep 10 9>&-
done
if [[ $done == no ]]; then
  echo "still running: 8 minutes are up, and GitHub's checks on $sha aren't done. Run this again to keep waiting."
  exit 4
fi

name='(if (.workflow // "") == "" then "" else .workflow + "/" end) + .name'
not_passed='.[] | select(.bucket == "fail" or .bucket == "cancel")'
# GitHub can list a name twice, for two events, so it passed only if neither
# failed. "on GitHub" tells a check from a command with the same text.
passed="[$not_passed | $name] as \$failed | .[] | select(.bucket == \"pass\") | $name | select(IN(\$failed[]) | not)"
while IFS= read -r check; do record_pass "$check on GitHub"; done < <(jq -r "$passed" <<<"$checks")
while IFS= read -r check; do record_failure "$check on GitHub"; done < <(jq -r "$not_passed | $name" <<<"$checks")
failing="$(jq -r "$not_passed | \"  \" + $name + \": \" + .link" <<<"$checks")"
if [[ -z "$failing" ]]; then
  echo "green: every command and every check on GitHub passed."
  exit 0
fi
echo "failing on GitHub:"
echo "$failing"
stop_after_three
exit 1
