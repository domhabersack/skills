#!/usr/bin/env bash
# Pushes the fix committed at HEAD to a pull request's branch, once it passed
# the commands in .claude/checks on the PR's base branch, then waits for the
# checks on GitHub. It counts the commits each check failed on until that
# check passes, and stops at 3. The commands run in the background, and a call
# returns within 8 minutes. The next call waits for the same run, and a commit
# that passed the commands doesn't run them again.
#
# Usage: push-fix.sh <pr>           (from the clone, with nothing uncommitted)
#        push-fix.sh --start <pr>   prints the commands and resets the counts,
#                                   and runs and pushes nothing
# Exit codes: 0 green, 1 refused or a check failed, 2 usage error, 3 stop: a
#             check failed on 3 commits, 4 still running, run it again.
set -euo pipefail

usage() {
  sed -n '2,14s/^# \{0,1\}//p' "$0" >&2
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
[[ "$(jq -r .state <<<"$view")" == OPEN ]] || refuse "PR #$pr isn't open."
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
note_left() { untracked >"$left"; }
touch "$left"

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
  name="$1" LC_ALL=C awk '{ line = $0; sub(/^[^ ]* /, ""); if ($0 != ENVIRON["name"]) print line }' "$state/failed" >"$state/failed.$$"
  mv "$state/failed.$$" "$state/failed"
}
stop_after_three

sha="$(git rev-parse HEAD)"

# The run of the commands in this working tree. runner and command name its
# processes, ok and bad the commands that passed and failed, and result is
# passed, failed or changed once it ended.
run="$(git rev-parse --absolute-git-dir)/babysit-pr-run"

# A process is the one written down only if it started at the same time, since
# its ID can belong to another one later.
started() { LC_ALL=C ps -o lstart= -p "$1" 2>/dev/null | sed 's/ *$//'; }
write_down() { echo "$2 $(started "$2")" >"$run/$1"; }
alive() {
  local pid start
  [[ -s "$run/$1" ]] && read -r pid start <"$run/$1" && [[ -n "$start" && "$(started "$pid")" == "$start" ]]
}
going() { [[ -e "$run/version" && ! -e "$run/result" ]] && { alive runner || alive command; }; }

run_commands() {
  local command pid timer code why result=passed
  # Bash 3.2 has no BASHPID, so a child tells this process its ID.
  write_down runner "$(exec sh -c 'echo $PPID')"
  for command in "${commands[@]}"; do
    echo "\$ $command"
    # Each in a process group of its own, so that ending it ends its children.
    set -m
    (cd "$root" && exec bash -c "$command") >"$run/output" 2>&1 </dev/null &
    pid=$!
    write_down command "$pid"
    (
      sleep 3600
      [[ "$(cut -d' ' -f1 "$run/command")" == "$pid" ]] || exit 0
      touch "$run/expired"
      kill -KILL -- "-$pid"
    ) >/dev/null 2>&1 &
    timer=$!
    disown "$timer"
    set +m
    code=0
    wait "$pid" 2>/dev/null || code=$?
    : >"$run/command"
    kill -KILL -- "-$timer" 2>/dev/null || true
    if [[ $code != 0 ]]; then
      tail -n 50 "$run/output"
      why="exit $code"
      [[ ! -e "$run/expired" ]] || why="still going after 60 minutes"
      echo "failed: $command ($why). Nothing was pushed."
      echo "$command" >"$run/bad"
      result=failed
      break
    fi
    echo "$command" >>"$run/ok"
  done
  note_left
  if [[ $result == passed ]] &&
    [[ "$(git rev-parse HEAD)" != "$sha" || -n "$(git status --porcelain --untracked-files=no)" ]]; then
    result=changed
  fi
  echo "$result" >"$run/result.new"
  mv "$run/result.new" "$run/result"
}

# Nothing of the call stays open in the run, so the call can end or be killed.
start_run() {
  rm -rf "$run"
  mkdir "$run"
  : >"$run/ok"
  echo "$version" >"$run/version"
  set -m
  (run_commands) >"$run/log" 2>&1 </dev/null &
  disown
  set +m
  until [[ -s "$run/runner" ]]; do sleep 1; done
}

wait_for_run() {
  while going; do
    if ((SECONDS >= 480)); then
      echo "still running: 8 minutes are up, and the commands on $(cut -d' ' -f1 "$run/version") aren't done. Run this again to keep waiting."
      exit 4
    fi
    sleep 1
  done
  # A killed run wrote no result and no list of the files it left.
  if [[ -e "$run/version" && ! -e "$run/result" ]]; then
    note_left
    rm -rf "$run"
  fi
}

waited=no
! going || waited=yes
wait_for_run
uncommitted="$(git status --porcelain --untracked-files=no; untracked | LC_ALL=C comm -23 - "$left")"
[[ -z "$uncommitted" ]] ||
  refuse "the clone has uncommitted changes, so the commands would test something other than the commit. Commit them, or move them out:
$uncommitted"
git merge-base --is-ancestor "$head_ref" HEAD ||
  refuse "$head on GitHub has commits this clone's HEAD lacks. Bring them in first."

version="$sha $(git rev-parse "$base_ref:$file")"
if [[ "${commands[0]}" != none && "$(cat "$state/passed" 2>/dev/null || true)" != "$version" ]]; then
  # A result an earlier call reported is old news, unless this call waited for
  # it too.
  if [[ "$(cat "$run/version" 2>/dev/null || true)" != "$version" || (-e "$run/reported" && $waited == no) ]]; then
    start_run
    wait_for_run
  fi
  [[ -e "$run/result" ]] || refuse "the commands were killed before they finished. Run this again."
  touch "$run/reported"
  cat "$run/log"
  while IFS= read -r command; do record_pass "$command"; done <"$run/ok"
  case "$(cat "$run/result")" in
    failed)
      record_failure "$(cat "$run/bad")"
      stop_after_three
      exit 1
      ;;
    changed) refuse "the commands changed tracked files or HEAD, so what passed isn't the commit. Commit or undo it." ;;
  esac
  echo "$version" >"$state/passed"
fi

# Two calls can push the same commit at once, and GitHub turns one away. By the
# second try it's there, so only a real refusal is left to show.
push() { git push -q origin "$sha:refs/heads/$head"; }
[[ "$(git rev-parse "$head_ref")" == "$sha" ]] || push 2>/dev/null || { sleep 1; push; }
echo "pushed: $head is at $sha"

# GitHub takes a moment to move the PR to the new commit and to report its
# checks, and a job can appear only once the one it needs is done. So the
# checks are finished when two reads in a row say so, a minute in at the
# earliest.
finished=0
done=no
for ((poll = 1; poll <= 48 && SECONDS < 480; poll++)); do
  if [[ "$(gh pr view "$pr" --json headRefOid | jq -r .headRefOid)" == "$sha" ]]; then
    if ! checks="$(gh pr checks "$pr" --json name,workflow,bucket,link 2>"$output")"; then
      if [[ -z "$checks" ]]; then
        grep -q 'no checks reported' "$output" || { cat "$output"; exit 1; }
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
  sleep 10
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
