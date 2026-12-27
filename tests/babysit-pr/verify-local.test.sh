#!/usr/bin/env bash
# Tests skills/babysit-pr/scripts/verify-local.sh against a throwaway origin
# with a pull request ref, and a fake gh that answers from files and logs the
# statuses and comments it is asked to post.
set -euo pipefail

repo_root="$(cd "$(dirname "$0")/../.." && pwd)"
script="$repo_root/skills/babysit-pr/scripts/verify-local.sh"
dir="$(mktemp -d)"
trap 'rm -rf "$dir"' EXIT

mkdir "$dir/bin"
cat >"$dir/bin/gh" <<'GH'
#!/usr/bin/env bash
# Fake gh. `pr view` prints $PRVIEW, permission lookups print $PERM, the
# statuses list prints $STATUSES. Posting a status logs it to $CALLS, and
# `pr comment` copies its --body-file to $COMMENT.
case "$1 $2" in
  "repo view") echo octocat/hello ;;
  "api user") echo '{"login": "agent-bot"}' ;;
  "pr view") cat "$PRVIEW" ;;
  "pr comment")
    while [[ $# -gt 0 ]]; do [[ "$1" == --body-file ]] && cp "$2" "$COMMENT"; shift; done
    echo "comment" >>"$CALLS"
    ;;
  *)
    if [[ "$1" == api && "$2" == repos/octocat/hello/collaborators/*/permission ]]; then
      cat "$PERM"
    elif [[ "$1" == api && "$2" == repos/octocat/hello/commits/*/statuses ]]; then
      cat "$STATUSES"
    elif [[ "$1" == api && "$2" == repos/octocat/hello/statuses/* ]]; then
      echo "status ${2##*/} ${*:3}" >>"$CALLS"
    else
      echo "unexpected: gh $*" >&2
      exit 1
    fi
    ;;
esac
GH
chmod +x "$dir/bin/gh"
export PATH="$dir/bin:$PATH" PRVIEW="$dir/prview" PERM="$dir/perm" STATUSES="$dir/statuses" \
  CALLS="$dir/calls" COMMENT="$dir/comment" MARK="$dir/mark"

fail() { echo "  $name: $1" >&2; exit 1; }
g() { git -c user.name=Test -c user.email=test@example.com -c commit.gpgsign=false -c core.hooksPath=/dev/null "$@"; }

list_file=.claude/before-merging

# setup <base file> [head file]: makes an origin whose main has the base file
# as .claude/before-merging and whose refs/pull/7/head adds a commit (changing
# the file to the head file, if given), clones it into $dir/<case>/work, and
# writes a PR view for an own-repo PR by a write user with no statuses.
setup() {
  local root="$dir/cases/$name"
  mkdir -p "$root/origin/.claude"
  git init -q -b main "$root/origin"
  cp "$1" "$root/origin/$list_file"
  g -C "$root/origin" add -A
  g -C "$root/origin" commit -q -m "chore: start"
  g -C "$root/origin" switch -q -c feature
  echo change >"$root/origin/change.txt"
  [[ -n "${2:-}" ]] && cp "$2" "$root/origin/$list_file"
  g -C "$root/origin" add -A
  g -C "$root/origin" commit -q -m "feat: change"
  sha="$(git -C "$root/origin" rev-parse HEAD)"
  git -C "$root/origin" update-ref refs/pull/7/head "$sha"
  g -C "$root/origin" switch -q main
  git clone -q "$root/origin" "$root/work"
  cd "$root/work"
  printf '{"headRefOid": "%s", "baseRefName": "main", "isCrossRepository": false, "author": {"login": "teammate"}}\n' "$sha" >"$PRVIEW"
  echo write >"$PERM"
  echo '[]' >"$STATUSES"
  : >"$CALLS"
  rm -f "$COMMENT" "$MARK"
}

# base_sha: the commit main points to in the current case's origin, which a
# run takes with the head SHA, as --list prints them.
base_sha() { git -C "$dir/cases/$name/origin" rev-parse refs/heads/main; }

# run: runs the script on PR 7, keeping its output in $out and exit code in $code.
run() {
  code=0
  out="$("$script" 7 "$sha" "$(base_sha)" 2>&1)" || code=$?
}

# commands <file> <line>...: writes a .claude/before-merging with the lines.
commands() {
  local file="$1"
  shift
  printf '%s\n' "$@" >"$file"
}

cant_find="can't find .claude/before-merging on main; add one, or write none in it"
cant_read="can't read .claude/before-merging on main:"

# refused <case> <description> <printf format>: a file written with the
# format posts failure with the description and runs nothing.
refused() {
  name="$1"
  local want="$2"
  printf "$3" >"$dir/refused"
  setup "$dir/refused"
  run
  [[ $code == 1 ]] || fail "should fail, got $code: $out"
  grep -qF "state=failure -f context=local-verification -f description=$want" "$CALLS" ||
    fail "should post failure \"$want\": $(cat "$CALLS")"
  [[ ! -e "$MARK" ]] || fail "should run nothing"
}

name="all pass"
commands "$dir/pass" 'echo one' '' '   ' 'echo two'
setup "$dir/pass"
run
[[ $code == 0 ]] || fail "should succeed: $out"
grep -q "^status $sha .*state=success.*context=local-verification.*description=passed: 2 before-merge commands" "$CALLS" ||
  fail "should post success for the two commands, skipping blank lines: $(cat "$CALLS")"
grep -q '^\$ echo one' "$COMMENT" && grep -q '^\$ echo two' "$COMMENT" || fail "the comment should list both commands: $(cat "$COMMENT")"
grep -q '<details>' "$COMMENT" || fail "the output should be collapsed"
[[ "$(git worktree list | wc -l | tr -d ' ')" == 1 ]] || fail "the worktree should be removed: $(git worktree list)"

name="no final line feed"
printf 'touch "$MARK"' >"$dir/no-newline"
setup "$dir/no-newline"
run
[[ $code == 0 && -e "$MARK" ]] || fail "the last line should run without a line feed, got $code: $out"

name="one fails"
commands "$dir/fails" 'echo one' 'exit 3' 'touch "$MARK"'
setup "$dir/fails"
run
[[ $code == 1 ]] || fail "should fail with exit 1, got $code: $out"
grep -q "^status $sha .*state=failure.*description=failed: exit 3" "$CALLS" || fail "should post failure naming the command: $(cat "$CALLS")"
grep -q 'exit 3' "$COMMENT" || fail "the comment should show the failing command"
[[ ! -e "$MARK" ]] || fail "commands after a failure should not run"

name="none"
commands "$dir/none" '' 'none' ''
setup "$dir/none"
run
[[ $code == 0 ]] || fail "should succeed: $out"
grep -q "^status $sha .*state=success.*description=no before-merge checks" "$CALLS" || fail "should post success: $(cat "$CALLS")"

# Success without running anything takes an explicit none, so a missing,
# empty or unreadable file fails.
name="no file"
setup "$dir/none"
g -C "$dir/cases/$name/origin" rm -q "$list_file"
g -C "$dir/cases/$name/origin" commit -q -m "chore: drop the list"
run
[[ $code == 1 ]] || fail "should fail: $out"
grep -qF "description=$cant_find" "$CALLS" || fail "should post the can't-find failure: $(cat "$CALLS")"

name="a directory"
setup "$dir/none"
origin="$dir/cases/$name/origin"
g -C "$origin" rm -q "$list_file"
mkdir -p "$origin/$list_file"
: >"$origin/$list_file/none"
g -C "$origin" add -A
g -C "$origin" commit -q -m "chore: move the list"
run
[[ $code == 1 ]] || fail "should fail: $out"
grep -qF "description=$cant_find" "$CALLS" || fail "a directory is no file: $(cat "$CALLS")"

# A symlink fails whatever it points to, so the file /babysit-pr shows the
# owner is the file the script reads.
name="a symlink"
commands "$dir/touch-mark" 'touch "$MARK"'
setup "$dir/touch-mark"
origin="$dir/cases/$name/origin"
cp "$dir/touch-mark" "$origin/.claude/real"
ln -sfn real "$origin/$list_file"
g -C "$origin" add -A
g -C "$origin" commit -q -m "chore: link the list"
run
[[ $code == 1 && ! -e "$MARK" ]] || fail "should fail and run nothing, got $code: $out"
grep -qF "description=.claude/before-merging on main is a symlink; replace it with the file it points to" "$CALLS" ||
  fail "should post the symlink failure: $(cat "$CALLS")"

refused "an empty file" "nothing in .claude/before-merging on main; write none if there are no checks" '\n  \n'
refused "none next to a command" "none in .claude/before-merging on main must be its only line" 'none\ntouch "$MARK"\n'

# Only printable ASCII and line feeds, so a terminal can't show the owner a
# command other than the one that runs; the line is quoted in octal.
refused "a NUL" "$cant_read \\000touch \"\$MARK\"" 'true\n\000touch "$MARK"\n'
refused "a tab" "$cant_read touch \"\$MARK\"\\011x" 'touch "$MARK"\tx\n'
refused "a carriage return" "$cant_read touch \"\$MARK\"\\015npm test" 'touch "$MARK"\rnpm test\n'
refused "a CRLF file" "$cant_read touch \"\$MARK\"\\015" 'touch "$MARK"\r\n'
refused "a C1 control" "$cant_read touch \"\$MARK\"\\302\\2332K" 'touch "$MARK"\302\2332K\n'
refused "a bidi override" "$cant_read touch \"\$MARK\" #\\342\\200\\256x" 'touch "$MARK" #\342\200\256x\n'
refused "a non-ASCII letter" "$cant_read touch \"\$MARK\" caf\\303\\251" 'touch "$MARK" caf\303\251\n'

name="already success"
setup "$dir/touch-mark"
echo '[{"context": "local-verification", "state": "success", "creator": {"login": "agent-bot"}}, {"context": "local-verification", "state": "failure", "creator": {"login": "agent-bot"}}]' >"$STATUSES"
run
[[ $code == 0 ]] || fail "should succeed: $out"
[[ "$out" == *"by @agent-bot"* ]] || fail "should name the account that posted it: $out"
[[ ! -s "$CALLS" ]] || fail "should post nothing: $(cat "$CALLS")"
[[ ! -e "$MARK" ]] || fail "should run nothing"

name="a success posted by another account"
setup "$dir/touch-mark"
echo '[{"context": "local-verification", "state": "success", "creator": {"login": "someone-else"}}]' >"$STATUSES"
run
[[ $code == 0 && -e "$MARK" ]] || fail "should run the commands, not trust another account's status: $out"

name="another account's failure after this account's success"
setup "$dir/touch-mark"
echo '[{"context": "local-verification", "state": "failure", "creator": {"login": "someone-else"}}, {"context": "local-verification", "state": "success", "creator": {"login": "agent-bot"}}]' >"$STATUSES"
run
[[ $code == 0 && -e "$MARK" ]] || fail "should run again when the latest status isn't this account's success: $out"

name="earlier failure"
setup "$dir/touch-mark"
echo '[{"context": "local-verification", "state": "failure"}, {"context": "review-change", "state": "success"}]' >"$STATUSES"
run
[[ $code == 0 && -e "$MARK" ]] || fail "a failure on the SHA should not stop a new run: $out"

name="placeholder"
commands "$dir/placeholder" 'touch "$MARK"' 'evals/run.sh <skill or agent>...'
setup "$dir/placeholder"
run
[[ $code == 1 ]] || fail "should fail, got $code: $out"
grep -q "^status $sha .*state=failure.*description=placeholder in before-merge command: evals/run.sh <skill or agent>..." "$CALLS" ||
  fail "should post the placeholder failure: $(cat "$CALLS")"
[[ ! -e "$MARK" ]] || fail "should run nothing"

name="this repository's .claude/before-merging"
setup "$repo_root/$list_file"
run
[[ $code == 1 ]] || fail "should fail on the placeholder, got $code: $out"
grep -q "^status $sha .*state=failure.*description=placeholder in before-merge command: evals/run.sh <skill or agent>\.\.\.$" "$CALLS" ||
  fail "should read its one command: $(cat "$CALLS")"

name="fork"
setup "$dir/touch-mark"
sed -i.bak 's/"isCrossRepository": false/"isCrossRepository": true/' "$PRVIEW"
run
[[ $code == 1 && "$out" == refused:* ]] || fail "should refuse a fork, got $code: $out"
[[ ! -s "$CALLS" && ! -e "$MARK" ]] || fail "should post and run nothing"

name="non-write author"
setup "$dir/touch-mark"
echo read >"$PERM"
run
[[ $code == 1 && "$out" == refused:* ]] || fail "should refuse a read author, got $code: $out"
[[ ! -s "$CALLS" && ! -e "$MARK" ]] || fail "should post and run nothing"

name="head file differs"
commands "$dir/head" 'touch "$MARK.head"'
setup "$dir/touch-mark" "$dir/head"
run
[[ $code == 0 && -e "$MARK" ]] || fail "the base command should run: $out"
[[ ! -e "$MARK.head" ]] || fail "the head's command should not run"

name="runs at the head SHA"
commands "$dir/head-file" 'test -f change.txt'
setup "$dir/head-file"
run
[[ $code == 0 ]] || fail "commands should run in a checkout of the head: $out"

name="output trim"
commands "$dir/long" 'seq 1 80'
setup "$dir/long"
run
grep -qx '80' "$COMMENT" && grep -qx '31' "$COMMENT" || fail "the comment should keep the last 50 lines"
! grep -qx '30' "$COMMENT" || fail "the comment should drop lines before the last 50"

name="usage"
run_usage() { code=0; "$script" >/dev/null 2>&1 || code=$?; }
run_usage
[[ $code == 2 ]] || fail "no PR should be a usage error, got $code"

# A run takes the SHAs --list printed, so it never runs without them.
name="a run without the SHAs"
setup "$dir/touch-mark"
code=0
out="$("$script" 7 2>&1)" || code=$?
[[ $code == 2 && ! -e "$MARK" ]] || fail "should be a usage error and run nothing, got $code: $out"
! grep -q '^status ' "$CALLS" || fail "should post no status: $(cat "$CALLS")"

name="single-branch clone"
commands "$dir/single" 'exit 3'
setup "$dir/single"
git clone -q --single-branch --branch feature "$dir/cases/$name/origin" "$dir/cases/$name/single"
cd "$dir/cases/$name/single"
run
[[ $code == 1 ]] || fail "should read the base file and fail, got $code: $out"
! grep -q "state=success" "$CALLS" || fail "should not post success without running the command: $(cat "$CALLS")"
[[ -z "$(git for-each-ref refs/verify-local)" ]] || fail "the fetched refs should be deleted: $(git for-each-ref refs/verify-local)"

name="redirections"
commands "$dir/redirect" 'grep -c change < change.txt > /dev/null'
setup "$dir/redirect"
run
[[ $code == 0 ]] || fail "a command with < and > redirections is not a placeholder, got $code: $out"

# A redirection in from one file and out to another, with no space after the
# <, is a command too, not a <...> placeholder (R16).
for command in 'wc -l <change.txt >"$MARK"' 'sort <change.txt >"$MARK"'; do
  name="redirections without spaces: $command"
  commands "$dir/redirect-tight" "$command"
  setup "$dir/redirect-tight"
  run
  [[ $code == 0 ]] || fail "should run the command, got $code: $out"
  [[ -e "$MARK" ]] || fail "should have run the command: $(cat "$CALLS")"
done

name="moved while fetching"
setup "$dir/touch-mark"
other="$(git -C "$dir/cases/$name/origin" rev-parse main)"
sed -i.bak "s/$sha/$other/" "$PRVIEW"
run
[[ $code == 1 && "$out" == *"moved past"* ]] || fail "should stop when the PR head differs from the fetched ref, got $code: $out"
[[ ! -s "$CALLS" && ! -e "$MARK" ]] || fail "should post and run nothing"

# GitHub rejects comment bodies over 65536 characters, which would leave the
# status posted and no comment (R19). Long output lines from several commands
# must still fit.
name="long output lines"
wide='for i in $(seq 1 50); do printf "%02000d\n" 0; done'
commands "$dir/wide" "$wide" "$wide"
setup "$dir/wide"
run
[[ $code == 0 ]] || fail "should succeed: $out"
[[ -e "$COMMENT" ]] || fail "should post a comment: $out"
[[ "$(wc -c <"$COMMENT" | tr -d ' ')" -le 65536 ]] ||
  fail "the comment should fit GitHub's 65536-character limit, got $(wc -c <"$COMMENT" | tr -d ' ')"
grep -q '^\$ for i' "$COMMENT" || fail "the comment should still list the commands"

# --list reads the file as a run would and says what it would do, but posts
# no status and runs nothing, so /babysit-pr can show the owner the same.
name="--list prints the commands"
setup "$dir/touch-mark"
code=0
out="$("$script" --list 7 2>&1)" || code=$?
[[ $code == 0 && "$out" == *'touch "$MARK"'* ]] || fail "should print the command, got $code: $out"
[[ "$out" == *"to run: $script 7 $sha $(base_sha)" ]] || fail "should end with the run command: $out"
[[ ! -e "$MARK" ]] || fail "should run nothing"
! grep -q '^status ' "$CALLS" || fail "should post no status: $(cat "$CALLS")"

name="--list prints the failure it would post"
printf 'touch "$MARK"\t\n' >"$dir/list-refused"
setup "$dir/list-refused"
code=0
out="$("$script" --list 7 2>&1)" || code=$?
[[ $code == 0 && "$out" == *"would post failure: $cant_read touch \"\$MARK\"\\011"* ]] ||
  fail "should print the failure, got $code: $out"
[[ "$out" == *"to run: $script 7 $sha $(base_sha)" ]] || fail "should end with the run command: $out"
[[ ! -e "$MARK" ]] || fail "should run nothing"
! grep -q '^status ' "$CALLS" || fail "should post no status: $(cat "$CALLS")"

name="--list prints the success it would post for none"
setup "$dir/none"
code=0
out="$("$script" --list 7 2>&1)" || code=$?
[[ $code == 0 && "$out" == *"would post success: no before-merge checks"* ]] || fail "should print the success, got $code: $out"
[[ "$out" == *"to run: $script 7 $sha $(base_sha)" ]] || fail "should end with the run command: $out"
! grep -q '^status ' "$CALLS" || fail "should post no status: $(cat "$CALLS")"

# Two runs on the same PR shared refs/verify-local/<pr>*, and each deleted
# them on exit. A --list that finishes while a run is between its fetch and
# its read must not turn the run's read into "no file".
name="a --list of the same PR finishing during a run"
setup "$dir/touch-mark"
real_git="$(command -v git)"
mkdir -p "$dir/race-bin"
cat >"$dir/race-bin/git" <<GIT
#!/usr/bin/env bash
# Lets a whole --list of PR 7 run just before the first ls-tree of the run.
if [[ "\$1" == ls-tree && -z "\${IN_LIST:-}" ]]; then
  IN_LIST=1 "$script" --list 7 >/dev/null 2>&1 || true
fi
exec "$real_git" "\$@"
GIT
chmod +x "$dir/race-bin/git"
code=0
out="$(PATH="$dir/race-bin:$PATH" "$script" 7 "$sha" "$(base_sha)" 2>&1)" || code=$?
[[ $code == 0 && -e "$MARK" ]] && grep -q "^status $sha .*state=success" "$CALLS" ||
  fail "the run should pass with its command run, got $code: $out / $(cat "$CALLS")"

# --list says what a run would do, and a run on a SHA this account already
# verified runs nothing, so --list shouldn't offer to run the commands.
name="--list on a SHA this account already verified"
setup "$dir/touch-mark"
echo '[{"context": "local-verification", "state": "success", "creator": {"login": "agent-bot"}}]' >"$STATUSES"
code=0
listed_out="$("$script" --list 7 2>&1)" || code=$?
[[ $code == 0 && "$listed_out" == "already verified"* ]] ||
  fail "--list should print already verified, got $code: $listed_out"
run
[[ "$out" == "already verified"* ]] || fail "the run itself should skip: $out"

# The owner says yes to what --list printed, so a run after the base's file
# or the PR's head changed must not run what --list never showed.
name="the base list changes between --list and the run"
commands "$dir/before" 'true'
setup "$dir/before"
code=0
listed_out="$("$script" --list 7 2>&1)" || code=$?
[[ $code == 0 && "$listed_out" == *'  true'* && "$listed_out" != *MARK* ]] || fail "--list should show only true: $listed_out"
listed_base="$(base_sha)"
cp "$dir/touch-mark" "$dir/cases/$name/origin/$list_file"
g -C "$dir/cases/$name/origin" commit -q -am "chore: add a check"
code=0
out="$("$script" 7 "$sha" "$listed_base" 2>&1)" || code=$?
[[ $code == 1 && ! -e "$MARK" ]] || fail "ran a command --list didn't show ($listed_out), got $code: $out"
[[ "$out" == *"moved since --list; run --list again"* ]] || fail "should say what moved: $out"
! grep -q '^status ' "$CALLS" || fail "should post no status: $(cat "$CALLS")"

name="the PR head differs from the one --list showed"
setup "$dir/touch-mark"
code=0
out="$("$script" 7 "$(base_sha)" "$(base_sha)" 2>&1)" || code=$?
[[ $code == 1 && ! -e "$MARK" ]] || fail "should refuse and run nothing, got $code: $out"
[[ "$out" == *"moved since --list; run --list again"* ]] || fail "should say what moved: $out"
! grep -q '^status ' "$CALLS" || fail "should post no status: $(cat "$CALLS")"

# The owner runs the printed command as it is, so it must run from a script
# path with a space.
name="the run command from a path with a space"
setup "$dir/touch-mark"
mkdir -p "$dir/my scripts"
cp "$repo_root/skills/babysit-pr/scripts/"*.sh "$dir/my scripts/"
code=0
listed_out="$("$dir/my scripts/verify-local.sh" --list 7 2>&1)" || code=$?
run_command="$(sed -n 's/^to run: //p' <<<"$listed_out")"
[[ $code == 0 && -n "$run_command" ]] || fail "--list should print the run command, got $code: $listed_out"
code=0
out="$(bash -c "$run_command" 2>&1)" || code=$?
[[ $code == 0 && -e "$MARK" ]] || fail "the printed command should run, got $code: $run_command / $out"

name="a PR that is not a number"
setup "$dir/touch-mark"
for args in "x $sha $(base_sha)" "--list x" "7x $sha $(base_sha)"; do
  code=0
  # shellcheck disable=SC2086
  out="$("$script" $args 2>&1)" || code=$?
  [[ $code == 2 && ! -e "$MARK" ]] || fail "$args should be a usage error and run nothing, got $code: $out"
done
! grep -q '^status ' "$CALLS" || fail "should post no status: $(cat "$CALLS")"

# The base name is the PR author's to choose, so a message quoting it shows
# its bytes outside printable ASCII in octal, as a quoted line does.
name="a base name with a non-ASCII byte"
setup "$dir/touch-mark"
git -C "$dir/cases/$name/origin" branch $'caf\xc3\xa9' main
sed -i.bak $'s/"baseRefName": "main"/"baseRefName": "caf\xc3\xa9"/' "$PRVIEW"
code=0
out="$("$script" 7 "$sha" "$sha" 2>&1)" || code=$?
[[ $code == 1 && "$out" == *'or caf\303\251 moved since --list'* ]] || fail "should quote the base in octal, got $code: $out"

# awk stopped at the first bad line, so od and git show got SIGPIPE on a
# longer file, and pipefail ended the script with 141 before it posted anything.
name="a long file with a bad first line"
{ for i in $(seq 1 500); do printf 'touch "$MARK" %s\r\n' "$i"; done; } >"$dir/long-crlf"
setup "$dir/long-crlf"
run
[[ $code == 1 ]] || fail "should fail with exit 1, got $code: $out"
grep -qF "description=$cant_read touch \"\$MARK\" 1\\015" "$CALLS" || fail "should post the can't-read failure: $(cat "$CALLS")"
code=0
out="$("$script" --list 7 2>&1)" || code=$?
[[ $code == 0 && "$out" == *"would post failure: $cant_read"* ]] || fail "--list should print the failure, got $code: $out"

# bash runs a # line as a no-op, so a file of only comments posted success
# with nothing checked. Comment lines are skipped like blank lines.
name="comment lines are skipped"
commands "$dir/commented" '# the evals' '  # indented' 'touch "$MARK"'
setup "$dir/commented"
code=0
listed_out="$("$script" --list 7 2>&1)" || code=$?
[[ $code == 0 && "$listed_out" != *'#'* ]] || fail "--list should not show comments, got $code: $listed_out"
run
[[ $code == 0 && -e "$MARK" ]] || fail "should run the command after the comments, got $code: $out"
grep -q "description=passed: 1 before-merge commands" "$CALLS" || fail "should count one command: $(cat "$CALLS")"

refused "a file of only comments" "nothing in .claude/before-merging on main; write none if there are no checks" '# no checks yet\n\n  # touch "$MARK"\n'

# A sparse clone's worktrees inherit its sparse-checkout patterns, so the
# commands would run on part of the PR's tree and could pass without the rest.
name="a sparse clone"
commands "$dir/sparse" 'find tests -name "*.test.sh" | while read -r t; do bash "$t" || exit 1; done'
setup "$dir/sparse"
origin="$dir/cases/$name/origin"
g -C "$origin" switch -q feature
mkdir -p "$origin/tests/a" "$origin/tests/b"
echo 'exit 0' >"$origin/tests/a/ok.test.sh"
echo 'exit 1' >"$origin/tests/b/broken.test.sh"
g -C "$origin" add -A
g -C "$origin" commit -q -m "test: add a broken test"
sha="$(git -C "$origin" rev-parse HEAD)"
git -C "$origin" update-ref refs/pull/7/head "$sha"
g -C "$origin" switch -q main
sed -i.bak "s/\"headRefOid\": \"[0-9a-f]*\"/\"headRefOid\": \"$sha\"/" "$PRVIEW"
git sparse-checkout set .claude tests/a
run
[[ $code == 1 ]] || fail "should run the whole PR tree and fail on tests/b, got $code: $out"
! grep -q "state=success" "$CALLS" || fail "should not post success: $(cat "$CALLS")"

# A closing fence must be on its own line, or the rest of the comment renders
# as one code block.
name="output without a final line feed"
commands "$dir/no-lf" 'printf abc' 'echo two'
setup "$dir/no-lf"
run
[[ "$(grep -c '^````$' "$COMMENT")" == 2 ]] || fail "each output block should close its fence: $(cat "$COMMENT")"

# Each command's header and fences take bytes outside the 60000 shared by
# the outputs, so enough commands pushed the comment past 65536.
name="many commands with long output"
lines=()
for i in $(seq 1 60); do lines+=("for i in \$(seq 1 50); do printf '%0100d\n' $i; done"); done
commands "$dir/many" "${lines[@]}"
setup "$dir/many"
run
[[ $code == 0 && -e "$COMMENT" ]] || fail "should succeed and comment: $out"
[[ "$(wc -c <"$COMMENT" | tr -d ' ')" -le 65536 ]] ||
  fail "the comment should fit GitHub's 65536-character limit, got $(wc -c <"$COMMENT" | tr -d ' ')"

# Output is shown in a fenced block, so a line of four backticks in it closed
# the block early: the rest rendered as Markdown, mentions included, outside
# the collapsed block (R19).
name="output with a fence of its own"
commands "$dir/fenced" "printf '%s\n' '\`\`\`\`' 'cc @octocat </details>'" 'echo two'
setup "$dir/fenced"
run
[[ $code == 0 && -e "$COMMENT" ]] || fail "should succeed and comment: $out"
# in_code <line>: whether CommonMark reads the line inside a fenced code block.
in_code() {
  awk -v want="$1" '
    !open && match($0, /^`{3,}/) { open = RLENGTH; next }
    open && match($0, /^`+ *$/) && RLENGTH >= open { open = 0; next }
    $0 == want { print (open ? "yes" : "no"); exit }' "$COMMENT"
}
[[ "$(in_code 'cc @octocat </details>')" == yes ]] ||
  fail "the command's output should stay inside its code block: $(cat "$COMMENT")"

# A fence one longer than the output's longest run of backticks adds twice
# that run to the comment, so output that is one long run must still fit.
name="output that is one long run of backticks"
commands "$dir/backticks" "printf '%40000s\\n' '' | tr ' ' '\`'; echo 'cc @octocat after'"
setup "$dir/backticks"
run
[[ $code == 0 && -e "$COMMENT" ]] || fail "should succeed and comment: $out"
[[ "$(wc -c <"$COMMENT" | tr -d ' ')" -le 65536 ]] ||
  fail "the comment should fit GitHub's 65536-character limit, got $(wc -c <"$COMMENT" | tr -d ' ')"
[[ "$(in_code 'cc @octocat after')" == yes ]] || fail "the line after the backticks should stay inside its code block"

# awk ends a line at a NUL byte, so a run of backticks after one went
# uncounted. CommonMark replaces a NUL with U+FFFD and ends a line at a
# carriage return, so the run after "x NUL CR" is a line of its own that
# closed the four-backtick fence early.
name="output with backticks after a NUL"
commands "$dir/nul" "printf 'x\\000\\r\`\`\`\`\\ncc @octocat </details>\\n'" 'echo two'
setup "$dir/nul"
run
[[ $code == 0 && -e "$COMMENT" ]] || fail "should succeed and comment: $out"
# The comment's lines as CommonMark reads them.
LC_ALL=C tr '\r\000' '\n?' <"$COMMENT" >"$dir/rendered"
rendered_in_code() {
  awk -v want="$1" '
    !open && match($0, /^`{3,}/) { open = RLENGTH; next }
    open && match($0, /^`+ *$/) && RLENGTH >= open { open = 0; next }
    $0 == want { print (open ? "yes" : "no"); exit }' "$dir/rendered"
}
[[ "$(rendered_in_code 'cc @octocat </details>')" == yes ]] ||
  fail "the output after a NUL should stay inside its code block: $(od -c "$COMMENT" | head -20)"

# The same property with a run longer than four on the NUL's own line: the
# fence must still be one longer than that run.
name="a long run of backticks after a NUL"
commands "$dir/nul7" "printf 'x\\000\`\`\`\`\`\`\`\\n'"
setup "$dir/nul7"
run
[[ $code == 0 && -e "$COMMENT" ]] || fail "should succeed and comment: $out"
grep -q '^````````text$' "$COMMENT" || fail "should open an eight-backtick fence: $(od -c "$COMMENT" | head -20)"

# Each command's own lines are always written, so once they fill the budget
# the comment would pass GitHub's limit however little output it shows (R19).
too_many="too many before-merge commands to report in one comment; shorten .claude/before-merging"
too_many_case() {
  setup "$dir/too-many"
  run
  [[ $code == 1 ]] || fail "should fail, got $code: $out"
  grep -qF "state=failure -f context=local-verification -f description=$too_many" "$CALLS" ||
    fail "should post the too-many failure: $(cat "$CALLS")"
  [[ ! -e "$MARK" ]] || fail "should run nothing"
  [[ ! -e "$COMMENT" ]] || fail "should post no comment, got $(wc -c <"$COMMENT" | tr -d ' ') characters"
  : >"$CALLS"
  code=0
  out="$("$script" --list 7 2>&1)" || code=$?
  [[ $code == 0 && "$out" == *"would post failure: $too_many"* ]] || fail "--list should print the failure, got $code: $out"
}

name="690 commands"
lines=()
for i in $(seq 1 690); do lines+=(true); done
commands "$dir/too-many" "${lines[@]}" 'touch "$MARK"'
too_many_case

name="one very long command"
commands "$dir/too-many" "true #$(printf '%060000d' 0)" 'touch "$MARK"'
too_many_case

# The status went up before the comment. If the comment failed, a retry saw
# this account's success and stopped, so the comment was never posted (R19).
name="the comment fails, then a retry"
setup "$dir/touch-mark"
mv "$dir/bin/gh" "$dir/bin/gh.real"
cat >"$dir/bin/gh" <<GH
#!/usr/bin/env bash
# Fails the first pr comment, as a dropped connection would; posted statuses
# show up in the statuses list, as on GitHub.
if [[ "\$1 \$2" == "pr comment" && ! -e "$dir/comment-failed" ]]; then
  touch "$dir/comment-failed"; echo "HTTP 502" >&2; exit 1
fi
"$dir/bin/gh.real" "\$@" || exit
if [[ "\$1" == api && "\$2" == repos/octocat/hello/statuses/* && "\$*" == *state=success* ]]; then
  echo '[{"context": "local-verification", "state": "success", "creator": {"login": "agent-bot"}}]' >"$STATUSES"
fi
GH
chmod +x "$dir/bin/gh"
run
first_calls="$(cat "$CALLS")"
run
mv "$dir/bin/gh.real" "$dir/bin/gh"
[[ "$first_calls" != *"status "* ]] || fail "a run whose comment failed should post no status: $first_calls"
[[ -e "$COMMENT" ]] || fail "a retry should post the comment the first run couldn't, got $code: $out"
grep -q "^status $sha .*state=success" "$CALLS" || fail "the retry should post success: $(cat "$CALLS")"

# The byte check reads to the end of the file, but quotes only the first bad
# line, not every later one.
refused "two bad lines far apart" "$cant_read touch \"\$MARK\"\\011one" 'touch "$MARK"\tone\necho a long line between the two bad ones\necho\ttwo\n'
! grep -q 'two' "$CALLS" || fail "should quote only the first bad line: $(cat "$CALLS")"
