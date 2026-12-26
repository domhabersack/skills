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

# setup <base CLAUDE.md file> [head CLAUDE.md file]: makes an origin whose main
# has the base CLAUDE.md and whose refs/pull/7/head adds a commit (changing
# CLAUDE.md to the head file, if given), clones it into $dir/<case>/work, and
# writes a PR view for an own-repo PR by a write user with no statuses.
setup() {
  local root="$dir/$name"
  mkdir -p "$root"
  git init -q -b main "$root/origin"
  cp "$1" "$root/origin/CLAUDE.md"
  g -C "$root/origin" add CLAUDE.md
  g -C "$root/origin" commit -q -m "chore: start"
  g -C "$root/origin" switch -q -c feature
  echo change >"$root/origin/change.txt"
  [[ -n "${2:-}" ]] && cp "$2" "$root/origin/CLAUDE.md"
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

# run: runs the script on PR 7, keeping its output in $out and exit code in $code.
# base_sha: the commit main points to in the current case's origin, which a
# run takes with the head SHA, as --list prints them.
base_sha() { git -C "$dir/$name/origin" rev-parse refs/heads/main; }

run() {
  code=0
  out="$("$script" 7 "$sha" "$(base_sha)" 2>&1)" || code=$?
}

# claude <file> <command>...: writes a CLAUDE.md whose Before merging list has
# the commands, followed by a fenced block and another section to ignore.
claude() {
  local file="$1"
  shift
  {
    printf '# Repo\n\n## Verifying your work\n\nRun the tests.\n\nBefore merging:\n\n'
    for command in "$@"; do printf -- '- `%s` checks something, unlike `not-a-command`.\n' "$command"; done
    printf '\n  ```\n  # not a heading\n  - `not-a-command`\n  ```\n\n## Other\n\n- `touch "$MARK.other"`\n'
  } >"$file"
}

name="all pass"
claude "$dir/pass.md" 'echo one' 'echo two'
setup "$dir/pass.md"
run
[[ $code == 0 ]] || fail "should succeed: $out"
grep -q "^status $sha .*state=success.*context=local-verification" "$CALLS" || fail "should post success: $(cat "$CALLS")"
grep -q '^\$ echo one' "$COMMENT" && grep -q '^\$ echo two' "$COMMENT" || fail "the comment should list both commands: $(cat "$COMMENT")"
grep -q '<details>' "$COMMENT" || fail "the output should be collapsed"
[[ ! -e "$MARK.other" ]] || fail "commands outside the Before merging list should not run"
[[ "$(git worktree list | wc -l | tr -d ' ')" == 1 ]] || fail "the worktree should be removed: $(git worktree list)"

name="one fails"
claude "$dir/fails.md" 'echo one' 'exit 3' 'touch "$MARK"'
setup "$dir/fails.md"
run
[[ $code == 1 ]] || fail "should fail with exit 1, got $code: $out"
grep -q "^status $sha .*state=failure.*description=failed: exit 3" "$CALLS" || fail "should post failure naming the command: $(cat "$CALLS")"
grep -q 'exit 3' "$COMMENT" || fail "the comment should show the failing command"
[[ ! -e "$MARK" ]] || fail "commands after a failure should not run"

# No list the script can read fails, so a label it can't read can't pass as
# none; success without running anything takes an explicit "none".
name="no Before merging line"
printf '# Repo\n\n## Verifying your work\n\nRun the tests.\n' >"$dir/none.md"
setup "$dir/none.md"
run
[[ $code == 1 ]] || fail "should fail: $out"
grep -qF "state=failure -f context=local-verification -f description=can't find the Before merging list under ## Verifying your work; add one, or Before merging: none" "$CALLS" ||
  fail "should post the can't-find failure: $(cat "$CALLS")"

name="Before merging: none"
printf '# Repo\n\n## Verifying your work\n\nRun the tests.\n\nBefore merging: none\n' >"$dir/says-none.md"
setup "$dir/says-none.md"
run
[[ $code == 0 ]] || fail "should succeed: $out"
grep -q "^status $sha .*state=success.*description=no before-merge checks" "$CALLS" || fail "should post success: $(cat "$CALLS")"

name="no CLAUDE.md"
setup "$dir/says-none.md"
g -C "$dir/$name/origin" rm -q CLAUDE.md
g -C "$dir/$name/origin" commit -q -m "chore: drop CLAUDE.md"
run
[[ $code == 1 ]] || fail "should fail: $out"
grep -qF "description=can't find the Before merging list under ## Verifying your work; add one, or Before merging: none" "$CALLS" ||
  fail "should post the can't-find failure: $(cat "$CALLS")"

name="already success"
claude "$dir/mark.md" 'touch "$MARK"'
setup "$dir/mark.md"
echo '[{"context": "local-verification", "state": "success", "creator": {"login": "agent-bot"}}, {"context": "local-verification", "state": "failure", "creator": {"login": "agent-bot"}}]' >"$STATUSES"
run
[[ $code == 0 ]] || fail "should succeed: $out"
[[ "$out" == *"by @agent-bot"* ]] || fail "should name the account that posted it: $out"
[[ ! -s "$CALLS" ]] || fail "should post nothing: $(cat "$CALLS")"
[[ ! -e "$MARK" ]] || fail "should run nothing"

name="a success posted by another account"
setup "$dir/mark.md"
echo '[{"context": "local-verification", "state": "success", "creator": {"login": "someone-else"}}]' >"$STATUSES"
run
[[ $code == 0 && -e "$MARK" ]] || fail "should run the commands, not trust another account's status: $out"

name="another account's failure after this account's success"
setup "$dir/mark.md"
echo '[{"context": "local-verification", "state": "failure", "creator": {"login": "someone-else"}}, {"context": "local-verification", "state": "success", "creator": {"login": "agent-bot"}}]' >"$STATUSES"
run
[[ $code == 0 && -e "$MARK" ]] || fail "should run again when the latest status isn't this account's success: $out"

name="earlier failure"
setup "$dir/mark.md"
echo '[{"context": "local-verification", "state": "failure"}, {"context": "review-change", "state": "success"}]' >"$STATUSES"
run
[[ $code == 0 && -e "$MARK" ]] || fail "a failure on the SHA should not stop a new run: $out"

name="placeholder"
claude "$dir/placeholder.md" 'touch "$MARK"' 'evals/run.sh <skill or agent>...'
setup "$dir/placeholder.md"
run
[[ $code == 1 ]] || fail "should fail, got $code: $out"
grep -q "^status $sha .*state=failure.*description=placeholder in Before merging command: evals/run.sh <skill or agent>..." "$CALLS" ||
  fail "should post the placeholder failure: $(cat "$CALLS")"
[[ ! -e "$MARK" ]] || fail "should run nothing"

name="a #28 line in the section"
printf '# Repo\n\n## Verifying your work\n\n#28 replaces this list.\n\nBefore merging:\n\n- `touch "$MARK"`\n' >"$dir/issue-ref.md"
setup "$dir/issue-ref.md"
run
[[ $code == 0 && -e "$MARK" ]] || fail "a line starting with # but no space isn't a heading, so the command should run, got $code: $out"

name="this repository's CLAUDE.md"
setup "$repo_root/CLAUDE.md"
run
[[ $code == 1 ]] || fail "should fail on the placeholder, got $code: $out"
grep -q "^status $sha .*state=failure.*description=placeholder in Before merging command: evals/run.sh <skill or agent>\.\.\.$" "$CALLS" ||
  fail "should read its one command, with the indented fence under it skipped: $(cat "$CALLS")"

# refused <case> <description> <line>...: a CLAUDE.md with the lines under
# its Verifying your work heading posts failure with the description and runs
# nothing.
refused() {
  name="$1"
  local want="$2"
  shift 2
  printf '%s\n' '# Repo' '' '## Verifying your work' '' "$@" >"$dir/refused.md"
  setup "$dir/refused.md"
  run
  [[ $code == 1 ]] || fail "should fail, got $code: $out"
  grep -qF "state=failure -f context=local-verification -f description=$want" "$CALLS" ||
    fail "should post failure \"$want\": $(cat "$CALLS")"
  [[ ! -e "$MARK" ]] || fail "should run nothing"
}
cant_read="can't read Before merging command:"
cant_find="can't find the Before merging list under ## Verifying your work"

refused "a fence at column 0" "$cant_read \`\`\`\`" 'Before merging:' '' '- `touch "$MARK"`' '' '````' '```sh' '- `true`' '````'
refused "an item indented by one space" "$cant_read  - \`touch \"\$MARK\"\`" 'Before merging:' '' ' - `touch "$MARK"`'
refused "an item indented by two spaces" "$cant_read   - \`touch \"\$MARK\"\`" 'Before merging:' '' '  - `touch "$MARK"`'
refused "an empty marker" "$cant_read -" 'Before merging:' '' '-' '  `touch "$MARK"`'
refused "a star marker" "$cant_read * \`true\`" 'Before merging:' '' '- `touch "$MARK"`' '* `true`'
refused "a tab-indented line" "$cant_read \\011more" 'Before merging:' '' '- `touch "$MARK"`' $'\tmore'
refused "an item inside an HTML comment" "$cant_read <!--" 'Before merging:' '' '<!--' '- `touch "$MARK"`' '-->'
refused "a setext heading" "$cant_read Other" 'Before merging:' '' '- `touch "$MARK"`' '' 'Other' '-----' '' '- `true`'
refused "text after the list" "$cant_read Then ask." 'Before merging:' '' '- `touch "$MARK"`' 'Then ask.'
refused "a double-backtick code span" "$cant_read - \`\`touch \"\$MARK\"\`\`" 'Before merging:' '' '- ``touch "$MARK"``'
refused "a code span with a double backtick inside" "$cant_read - \`touch \"\$MARK\"\`\` x\`" 'Before merging:' '' '- `touch "$MARK"`` x`'
refused "a tilde fence" "$cant_read ~~~" 'Before merging:' '' '~~~' '# an example' '~~~' '' '- `touch "$MARK"`'
refused "two Before merging lines" "$cant_find" 'Before merging:' '' '- `touch "$MARK"`' '' 'Before merging:' '' '- `true`'
refused "a Before merging line outside the section" "$cant_find" 'Run the tests.' '' '## Other' '' 'Before merging:' '' '- `touch "$MARK"`'
refused "an indented Before merging line" "$cant_find" '  Before merging:' '' '- `touch "$MARK"`'

name="a closing-hashes heading"
printf '# Repo\n\n## Verifying your work ##\n\nBefore merging:\n\n- `touch "$MARK"`\n' >"$dir/closing.md"
setup "$dir/closing.md"
run
[[ $code == 1 && ! -e "$MARK" ]] || fail "should fail and run nothing, got $code: $out"
grep -qF "description=$cant_find" "$CALLS" || fail "should post \"$cant_find\": $(cat "$CALLS")"

name="two Verifying your work sections"
printf '# Repo\n\n## Verifying your work\n\nBefore merging:\n\n- `touch "$MARK"`\n\n## Verifying your work\n' >"$dir/twice.md"
setup "$dir/twice.md"
run
[[ $code == 1 && ! -e "$MARK" ]] || fail "should fail and run nothing, got $code: $out"
grep -qF "description=$cant_find" "$CALLS" || fail "should post \"$cant_find\": $(cat "$CALLS")"

name="a wrapped list item"
printf '# Repo\n\n## Verifying your work\n\nBefore merging:\n\n- Run the evals, with\n  `exit 3`\n- `touch "$MARK"`\n' >"$dir/wrapped.md"
setup "$dir/wrapped.md"
run
[[ $code == 1 ]] || fail "should fail, got $code: $out"
grep -q "^status $sha .*state=failure.*description=can't read Before merging command: - Run the evals, with" "$CALLS" ||
  fail "should post the unreadable item: $(cat "$CALLS")"
[[ ! -e "$MARK" ]] || fail "should run nothing"

name="fork"
setup "$dir/mark.md"
sed -i.bak 's/"isCrossRepository": false/"isCrossRepository": true/' "$PRVIEW"
run
[[ $code == 1 && "$out" == refused:* ]] || fail "should refuse a fork, got $code: $out"
[[ ! -s "$CALLS" && ! -e "$MARK" ]] || fail "should post and run nothing"

name="non-write author"
setup "$dir/mark.md"
echo read >"$PERM"
run
[[ $code == 1 && "$out" == refused:* ]] || fail "should refuse a read author, got $code: $out"
[[ ! -s "$CALLS" && ! -e "$MARK" ]] || fail "should post and run nothing"

name="head CLAUDE.md differs"
claude "$dir/head.md" 'touch "$MARK.head"'
setup "$dir/mark.md" "$dir/head.md"
run
[[ $code == 0 && -e "$MARK" ]] || fail "the base command should run: $out"
[[ ! -e "$MARK.head" ]] || fail "the head's command should not run"

name="runs at the head SHA"
claude "$dir/head-file.md" 'test -f change.txt'
setup "$dir/head-file.md"
run
[[ $code == 0 ]] || fail "commands should run in a checkout of the head: $out"

name="output trim"
claude "$dir/long.md" 'seq 1 80'
setup "$dir/long.md"
run
grep -qx '80' "$COMMENT" && grep -qx '31' "$COMMENT" || fail "the comment should keep the last 50 lines"
! grep -qx '30' "$COMMENT" || fail "the comment should drop lines before the last 50"

name="usage"
run_usage() { code=0; "$script" >/dev/null 2>&1 || code=$?; }
run_usage
[[ $code == 2 ]] || fail "no PR should be a usage error, got $code"

# A run takes the SHAs --list printed, so it never runs without them.
name="a run without the SHAs"
printf '# Repo\n\n## Verifying your work\n\nBefore merging:\n\n- `touch "$MARK"`\n' >"$dir/no-shas.md"
setup "$dir/no-shas.md"
code=0
out="$("$script" 7 2>&1)" || code=$?
[[ $code == 2 && ! -e "$MARK" ]] || fail "should be a usage error and run nothing, got $code: $out"
! grep -q '^status ' "$CALLS" || fail "should post no status: $(cat "$CALLS")"

# Only - items are read, and other markers fail the run instead of being
# skipped, so no list style turns into a success that ran nothing.
for marker in '*' '+' '1.'; do
  refused "list marker $marker" "$cant_read $marker \`touch \"\$MARK\"\`" 'Before merging:' '' "$marker \`touch \"\$MARK\"\`"
done

name="single-branch clone"
printf '# Repo\n\n## Verifying your work\n\nBefore merging:\n\n- `exit 3` fails on purpose.\n' >"$dir/single.md"
setup "$dir/single.md"
git clone -q --single-branch --branch feature "$dir/$name/origin" "$dir/$name/single"
cd "$dir/$name/single"
run
[[ $code == 1 ]] || fail "should read the base CLAUDE.md and fail, got $code: $out"
! grep -q "state=success" "$CALLS" || fail "should not post success without running the command: $(cat "$CALLS")"
[[ -z "$(git for-each-ref refs/verify-local)" ]] || fail "the fetched refs should be deleted: $(git for-each-ref refs/verify-local)"

name="redirections"
printf '# Repo\n\n## Verifying your work\n\nBefore merging:\n\n- `grep -c change < change.txt > /dev/null` counts.\n' >"$dir/redirect.md"
setup "$dir/redirect.md"
run
[[ $code == 0 ]] || fail "a command with < and > redirections is not a placeholder, got $code: $out"

name="moved while fetching"
claude "$dir/moved.md" 'touch "$MARK"'
setup "$dir/moved.md"
other="$(git -C "$dir/$name/origin" rev-parse main)"
sed -i.bak "s/$sha/$other/" "$PRVIEW"
run
[[ $code == 1 && "$out" == *"moved past"* ]] || fail "should stop when the PR head differs from the fetched ref, got $code: $out"
[[ ! -s "$CALLS" && ! -e "$MARK" ]] || fail "should post and run nothing"

# GitHub rejects comment bodies over 65536 characters, which would leave the
# status posted and no comment (R19). Long output lines from several commands
# must still fit.
name="long output lines"
wide='for i in $(seq 1 50); do printf "%02000d\n" 0; done'
claude "$dir/wide.md" "$wide" "$wide"
setup "$dir/wide.md"
run
[[ $code == 0 ]] || fail "should succeed: $out"
[[ -e "$COMMENT" ]] || fail "should post a comment: $out"
[[ "$(wc -c <"$COMMENT" | tr -d ' ')" -le 65536 ]] ||
  fail "the comment should fit GitHub's 65536-character limit, got $(wc -c <"$COMMENT" | tr -d ' ')"
grep -q '^\$ for i' "$COMMENT" || fail "the comment should still list the commands"

# A Before merging line whose list R14 can't find, or that carries its
# command, must fail instead of posting "no before-merge checks".
refused "a command on the Before merging line" "$cant_read Before merging: \`touch \"\$MARK\"\`" 'Before merging: `touch "$MARK"`'
refused "a Before merging line with no item" "$cant_find" 'Before merging:' ''
refused "a Before merging list under a subheading" "$cant_find" 'Before merging:' '' '### Evals' '' '- `touch "$MARK"`'

# With no Before merging: line, a label in another form still names a list,
# so it fails instead of posting "no before-merge checks".
refused "a bold Before merging label" "$cant_read **Before merging:**" '**Before merging:**' '' '- `touch "$MARK"`'
refused "a Before merging heading" "$cant_read ### Before merging" '### Before merging' '' '- `touch "$MARK"`'
refused "a Before merging label with a comma" "$cant_read Before merging, run:" 'Before merging, run:' '' '- `touch "$MARK"`'

# With no Before merging: line, a label in another form fails wherever it is:
# a # comment in a fence or a second section mustn't hide it.
refused "a bold label after a fenced shell comment" "$cant_read **Before merging:**" \
  '```sh' '# run the unit tests' 'npm test' '```' '' '**Before merging:**' '' '- `touch "$MARK"`'
refused "a bold label in a file with two Verifying your work sections" "$cant_read **Before merging:**" \
  'Run the tests.' '' '## Verifying your work' '' '**Before merging:**' '' '- `touch "$MARK"`'

# A line other than the plain label that says "before merging" names a list
# even when the plain one exists, and Markdown renders a doubled or
# non-breaking space like the real label, so none of them may read as no checks.
refused "a second list under a bold label" "$cant_read **Before merging:**" \
  'Before merging:' '' '- `true`' '' '## Releasing' '' '**Before merging:**' '' '- `touch "$MARK"`'
refused "a label with a doubled space" "$cant_read Before  merging:" 'Before  merging:' '' '- `touch "$MARK"`'
refused "a label with a non-breaking space" "$cant_read Before\\302\\240merging:" $'Before\xc2\xa0merging:' '' '- `touch "$MARK"`'

# Any other line that says "merging" fails: wrapping, entities, other spaces
# and markup all render like the label but keep the word whole.
refused "a label wrapped onto two lines" "$cant_read merging:" 'Run these checks before' 'merging:' '' '- `touch "$MARK"`'
refused "a second list under a label wrapped onto two lines" "$cant_read merging:" \
  'Before merging:' '' '- `true`' '' '## Releasing' '' 'Run these before' 'merging:' '' '- `touch "$MARK"`'
refused "a label with an &nbsp; entity" "$cant_read Before&nbsp;merging:" 'Before&nbsp;merging:' '' '- `touch "$MARK"`'
refused "a label with a narrow non-breaking space" "$cant_read Before\\342\\200\\257merging:" $'Before\xe2\x80\xafmerging:' '' '- `touch "$MARK"`'
refused "a label with only Before in bold" "$cant_read **Before** merging:" '**Before** merging:' '' '- `touch "$MARK"`'

# A byte the locale can't decode made awk exit early, and the empty list read
# as no checks.
name="a Latin-1 byte under a UTF-8 locale"
printf '# Repo\n\n## Verifying your work\n\nBefore merging:\n\n- `touch "$MARK"`\n\nCaf\351\n' >"$dir/latin1.md"
setup "$dir/latin1.md"
code=0
out="$(LC_ALL=en_US.UTF-8 "$script" 7 "$sha" "$(base_sha)" 2>&1)" || code=$?
[[ $code == 1 && ! -e "$MARK" ]] || fail "should fail and run nothing, got $code: $out"
grep -qF "state=failure -f context=local-verification -f description=can't read CLAUDE.md on main" "$CALLS" ||
  fail "should post the read failure: $(cat "$CALLS")"

# --list reads the list as a run would and says what it would do, but posts
# no status and runs nothing, so /babysit-pr can show the owner the same.
name="--list prints the commands"
printf '# Repo\n\n## Verifying your work\n\nBefore merging:\n\n- `touch "$MARK"`\n' >"$dir/list.md"
setup "$dir/list.md"
code=0
out="$("$script" --list 7 2>&1)" || code=$?
[[ $code == 0 && "$out" == *'touch "$MARK"'* ]] || fail "should print the command, got $code: $out"
[[ "$out" == *"to run: $script 7 $sha $(base_sha)" ]] || fail "should end with the run command: $out"
[[ ! -e "$MARK" ]] || fail "should run nothing"
! grep -q '^status ' "$CALLS" || fail "should post no status: $(cat "$CALLS")"

name="--list prints the failure it would post"
printf '# Repo\n\n## Verifying your work\n\n**Before merging:**\n\n- `touch "$MARK"`\n' >"$dir/list-refused.md"
setup "$dir/list-refused.md"
code=0
out="$("$script" --list 7 2>&1)" || code=$?
[[ $code == 0 && "$out" == *"would post failure: can't read Before merging command: **Before merging:**"* ]] ||
  fail "should print the failure, got $code: $out"
[[ "$out" == *"to run: $script 7 $sha $(base_sha)" ]] || fail "should end with the run command: $out"
[[ ! -e "$MARK" ]] || fail "should run nothing"
! grep -q '^status ' "$CALLS" || fail "should post no status: $(cat "$CALLS")"

# "none" means no checks, so anything listed under it fails. A label whose
# word is split by an entity, an invisible character or markup isn't read as
# one, so it fails as no list rather than as no checks.
refused "Before merging: none with an item" "$cant_read - \`touch \"\$MARK\"\`" 'Before merging: none' '' '- `touch "$MARK"`'
refused "a label with a letter as an entity" "$cant_find" 'Before merg&#105;ng:' '' '- `touch "$MARK"`'
refused "a label with a soft hyphen" "$cant_find" $'Before merg\xc2\xading:' '' '- `touch "$MARK"`'
refused "a label with markup inside the word" "$cant_find" 'Before merg*ing*:' '' '- `touch "$MARK"`'

# --list output is shown to the owner, and a carriage return could hide the
# start of a command behind its end in a terminal.
refused "a command with a carriage return" "$cant_read - \`touch \"\$MARK\"\\015npm test\`" 'Before merging:' '' $'- `touch "$MARK"\rnpm test`'
# A C1 control (U+009B is CSI as one character) or a bidi override can make a
# terminal show another command, so only printable ASCII is accepted, and a
# quoted line shows other bytes in octal.
refused "a command with a C1 control" "$cant_read - \`touch \"\$MARK\"\\302\\2332K\\302\\233Gnpm test\`" 'Before merging:' '' $'- `touch "$MARK"\xc2\x9b2K\xc2\x9bGnpm test`'
refused "a command with a bidi override" "$cant_read - \`touch \"\$MARK\" #\\342\\200\\256tset mpn\`" 'Before merging:' '' $'- `touch "$MARK" #\xe2\x80\xaetset mpn`'
refused "a command with a non-ASCII letter" "$cant_read - \`touch \"\$MARK\" caf\\303\\251\`" 'Before merging:' '' $'- `touch "$MARK" caf\xc3\xa9`'

# Shell strings can't hold a NUL byte, so these files are written with printf
# escapes. awk cuts a line at its first NUL, so a NUL-led line read as blank and
# the rest of it was never seen.
nul_case() {
  name="$1"
  printf "# Repo\n\n## Verifying your work\n\n$2" >"$dir/nul.md"
  setup "$dir/nul.md"
  run
  [[ $code == 1 ]] || fail "should fail, got $code: $out"
  grep -qF "state=failure -f context=local-verification -f description=can't read CLAUDE.md on main" "$CALLS" ||
    fail "should post the can't-read failure: $(cat "$CALLS")"
  [[ ! -e "$MARK" ]] || fail "should run nothing"
}
nul_case "a NUL before an item under none" 'Before merging: none\n\000- `touch "$MARK"`\n'
nul_case "a NUL after none" 'Before merging: none\000 npm test\n'
nul_case "a NUL before a second item" 'Before merging:\n\n- `true`\n\000- `touch "$MARK"`\n'
nul_case "a NUL after the label" 'Before merging:\000 text\n\n- `touch "$MARK"`\n'
nul_case "a NUL before a heading" 'Before merging:\n\n- `touch "$MARK"`\n\000## Other\n\n- `true`\n'

# Before the label, fences are read as CommonMark reads them, so a label inside
# one isn't the list, and a # comment inside one doesn't end the section.
refused "a fenced Before merging: none example" "$cant_find" 'A repository with no checks writes:' '' '```sh' 'Before merging: none' '' '# then nothing runs' '```' '' 'Run these before you merge:' '' '- `touch "$MARK"`'
refused "Before merging: none in an HTML comment" "$cant_find" '<!--' 'Before merging: none' '' '# -->' '' '- `touch "$MARK"`'
refused "a fenced example list before the real one" "$cant_find" '```' 'Before merging:' '' '- `echo example`' '# end' '```' '' 'Run these before you merge:' '' '- `touch "$MARK"`'
refused "a label inside a longer fence holding a shorter one" "$cant_find" '````' '```' 'Before merging:' '' '- `touch "$MARK"`'

# symlinked <case> <target> [subdirectory]: like setup, but the base branch's
# CLAUDE.md is a symlink to <target>, with an AGENTS.md (also in docs/) that
# lists touch "$MARK"; runs the script from the subdirectory, if given.
symlinked() {
  name="$1"
  printf '# Repo\n\n## Verifying your work\n\nBefore merging:\n\n- `touch "$MARK"`\n' >"$dir/agents.md"
  setup "$dir/agents.md"
  local origin="$dir/$name/origin"
  mkdir -p "$origin/docs"
  cp "$dir/agents.md" "$origin/AGENTS.md"
  cp "$dir/agents.md" "$origin/docs/AGENTS.md"
  ln -sfn "$2" "$origin/CLAUDE.md"
  g -C "$origin" add -A
  g -C "$origin" commit -q -m "chore: share the agent instructions"
  if [[ -n "${3:-}" ]]; then
    mkdir -p "$3"
    cd "$3"
  fi
  run
}

# A symlinked CLAUDE.md fails whatever it points to, so the file /babysit-pr
# shows the owner is the file the script reads (R14).
for link in AGENTS.md './AGENTS.md|src' docs/ ../x; do
  IFS='|' read -r target subdirectory <<<"$link"
  symlinked "a CLAUDE.md symlinked to $link" "$target" "$subdirectory"
  [[ $code == 1 && ! -e "$MARK" ]] || fail "should fail and run nothing, got $code: $out"
  grep -qF "description=CLAUDE.md on main is a symlink; replace it with the file it points to" "$CALLS" ||
    fail "should post the symlink failure: $(cat "$CALLS")"
done

# Two runs on the same PR shared refs/verify-local/<pr>*, and each deleted
# them on exit. A --list that finishes while a run is between its fetch and
# its read must not turn the run's read into "no CLAUDE.md".
name="a --list of the same PR finishing during a run"
printf '# Repo\n\n## Verifying your work\n\nBefore merging:\n\n- `touch "$MARK"`\n' >"$dir/race.md"
setup "$dir/race.md"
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
printf '# Repo\n\n## Verifying your work\n\nBefore merging:\n\n- `touch "$MARK"`\n' >"$dir/list-verified.md"
setup "$dir/list-verified.md"
echo '[{"context": "local-verification", "state": "success", "creator": {"login": "agent-bot"}}]' >"$STATUSES"
code=0
listed_out="$("$script" --list 7 2>&1)" || code=$?
[[ $code == 0 && "$listed_out" == "already verified"* ]] ||
  fail "--list should print already verified, got $code: $listed_out"
run
[[ "$out" == "already verified"* ]] || fail "the run itself should skip: $out"

# git show prints a tree's entry names, not a file, so a CLAUDE.md that is a
# directory is no CLAUDE.md, whatever its entries are called.
name="a CLAUDE.md directory"
printf '# Repo\n\n## Verifying your work\n\nBefore merging:\n\n- `touch "$MARK"`\n' >"$dir/dir.md"
setup "$dir/dir.md"
origin="$dir/$name/origin"
g -C "$origin" rm -q CLAUDE.md
mkdir "$origin/CLAUDE.md"
: >"$origin/CLAUDE.md/## Verifying your work"
: >"$origin/CLAUDE.md/Before merging: none"
g -C "$origin" add -A
g -C "$origin" commit -q -m "chore: move the instructions"
run
[[ $code == 1 ]] || fail "should fail, got $code: $out"
grep -qF "description=can't find the Before merging list under ## Verifying your work; add one, or Before merging: none" "$CALLS" ||
  fail "should post the can't-find failure: $(cat "$CALLS")"
[[ ! -e "$MARK" ]] || fail "should run nothing"

# The owner says yes to what --list printed, so a run after the base's list
# or the PR's head changed must not run what --list never showed.
name="the base list changes between --list and the run"
printf '# Repo\n\n## Verifying your work\n\nBefore merging:\n\n- `true`\n' >"$dir/before.md"
setup "$dir/before.md"
code=0
listed_out="$("$script" --list 7 2>&1)" || code=$?
[[ $code == 0 && "$listed_out" == *'  true'* && "$listed_out" != *MARK* ]] || fail "--list should show only true: $listed_out"
listed_base="$(base_sha)"
printf '# Repo\n\n## Verifying your work\n\nBefore merging:\n\n- `touch "$MARK"`\n' >"$dir/$name/origin/CLAUDE.md"
g -C "$dir/$name/origin" commit -q -am "chore: add a check"
code=0
out="$("$script" 7 "$sha" "$listed_base" 2>&1)" || code=$?
[[ $code == 1 && ! -e "$MARK" ]] || fail "ran a command --list didn't show ($listed_out), got $code: $out"
[[ "$out" == *"moved since --list; run --list again"* ]] || fail "should say what moved: $out"
! grep -q '^status ' "$CALLS" || fail "should post no status: $(cat "$CALLS")"

name="the PR head differs from the one --list showed"
printf '# Repo\n\n## Verifying your work\n\nBefore merging:\n\n- `touch "$MARK"`\n' >"$dir/moved-head.md"
setup "$dir/moved-head.md"
code=0
out="$("$script" 7 "$(base_sha)" "$(base_sha)" 2>&1)" || code=$?
[[ $code == 1 && ! -e "$MARK" ]] || fail "should refuse and run nothing, got $code: $out"
[[ "$out" == *"moved since --list; run --list again"* ]] || fail "should say what moved: $out"
! grep -q '^status ' "$CALLS" || fail "should post no status: $(cat "$CALLS")"
