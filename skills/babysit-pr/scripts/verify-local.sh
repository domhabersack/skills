#!/usr/bin/env bash
# Runs a pull request's before-merge checks on this machine and records the
# result as the commit status `local-verification` on its head SHA, so branch
# protection can require it. The commands are the lines of the base branch's
# .claude/before-merging, never the PR's own.
# Refuses PRs from forks and from authors without write access, since it runs
# their code here. No model runs in it.
#
# Usage: verify-local.sh --list <pr>   (from inside a clone of the repository)
#        verify-local.sh <pr> <head sha> <base sha>
# --list prints what a run would do and posts and runs nothing. It ends with
# the run command, which runs only if neither SHA has moved since.
# Exit codes: 0 verified, already verified or listed, 1 failed or refused,
# 2 usage error.
set -euo pipefail

usage() {
  sed -n '2,14s/^# \{0,1\}//p' "$0" >&2
  exit 2
}

list=no
if [[ "${1:-}" == --list ]]; then
  list=yes
  shift
  [[ $# == 1 ]] || usage
else
  [[ $# == 3 ]] || usage
  want_head="$2"
  want_base="$3"
fi
pr="$1"
[[ "$pr" =~ ^[0-9]+$ ]] || usage
repo="$(gh repo view --json nameWithOwner --jq .nameWithOwner)"
"$(dirname "$0")/trusted-pr.sh" "$pr" || exit 1
view="$(gh pr view "$pr" --json headRefOid,baseRefName)"
sha="$(jq -r .headRefOid <<<"$view")"
base="$(jq -r .baseRefName <<<"$view")"

# Anyone with push access can post this status, so only this account's counts.
login="$(gh api user | jq -r .login)"
latest="$(gh api "repos/$repo/commits/$sha/statuses" |
  jq -r '[.[] | select(.context == "local-verification")][0] | "\(.state) \(.creator.login)"')"
if [[ "$latest" == "success $login" ]]; then
  echo "already verified: $sha has local-verification success by @$login"
  exit 0
fi

# post_status <state> <description>: GitHub cuts descriptions at 140 characters.
post_status() {
  if [[ $list == yes ]]; then
    echo "would post $1: $2"
    return
  fi
  gh api "repos/$repo/statuses/$sha" -f state="$1" -f context=local-verification \
    -f description="${2:0:140}" >/dev/null
  echo "local-verification $1: $2"
}

# In --list, every outcome ends with the command that runs exactly it.
# The script path is quoted, so the line runs as printed from any path.
run_line() { [[ $list == no ]] || printf 'to run: %q %s %s %s\n' "$0" "$pr" "$sha" "$(git rev-parse "$base_ref")"; }

# octal <text>: shows each byte outside printable ASCII in octal, so a quoted
# line or branch name can't rewrite the message in a terminal.
octal() {
  printf '%s' "$1" | LC_ALL=C awk '
    BEGIN { for (i = 1; i < 256; i++) ord[sprintf("%c", i)] = i }
    { out = ""
      for (i = 1; i <= length($0); i++) {
        ch = substr($0, i, 1)
        out = out (ch ~ /[ -~]/ ? ch : sprintf("\\%03o", ord[ch]))
      }
      printf "%s%s", (NR > 1 ? "\\012" : ""), out }'
}

# refuse <description>: posts failure for a list it won't run. With --list
# that is the answer, not an error.
refuse() {
  post_status failure "$(octal "$1")"
  [[ $list == no ]] || { run_line; exit 0; }
  exit 1
}

# Fetch the base and the PR head into refs of this run's own, so the base's
# .claude/before-merging is read fresh whatever the clone's fetch refspec covers, and
# another run of the same PR can't delete them.
base_ref="refs/verify-local/$pr-$$-base"
head_ref="refs/verify-local/$pr-$$"
delete_refs() { git update-ref -d "$base_ref" 2>/dev/null || true; git update-ref -d "$head_ref" 2>/dev/null || true; }
trap delete_refs EXIT
git fetch -q origin "+refs/heads/$base:$base_ref" "+refs/pull/$pr/head:$head_ref"
if [[ "$(git rev-parse "$head_ref")" != "$sha" ]]; then
  echo "PR #$pr moved past $sha while fetching. Run this again."
  exit 1
fi
# The owner said yes to what --list showed, so run nothing else.
if [[ $list == no && ( "$want_head" != "$sha" || "$want_base" != "$(git rev-parse "$base_ref")" ) ]]; then
  echo "PR #$pr or $(octal "$base") moved since --list; run --list again"
  exit 1
fi

file=.claude/before-merging
# A symlink fails: git show prints the link's text, and the file /babysit-pr
# shows the owner must be the file read here. A directory is no file.
mode="$(git ls-tree --full-tree "$base_ref" -- "$file" | cut -c1-6)"
if [[ "$mode" == 120000 ]]; then
  refuse "$file on $base is a symlink; replace it with the file it points to"
elif [[ "$mode" != 100644 && "$mode" != 100755 ]]; then
  refuse "can't find $file on $base; add one, or write none in it"
fi

# Only printable ASCII and line feeds, so a terminal can't show the owner a
# command other than the one that runs. od reads the bytes, since awk and
# bash both cut a line at a NUL; the first other line comes out in octal.
# awk reads to the end, since stopping early would give od SIGPIPE.
bad="$(git show "$base_ref:$file" | od -An -v -tu1 | awk '
  done { next }
  { for (i = 1; i <= NF; i++) {
      if ($i == 10) { if (bad) { done = 1; print out; next } out = ""; continue }
      if ($i < 32 || $i > 126) { bad = 1; out = out sprintf("\\%03o", $i) }
      else out = out sprintf("%c", $i)
    } }
  END { if (bad && !done) print out }')"
if [[ -n "$bad" ]]; then
  refuse "can't read $file on $base: $bad"
fi

commands=()
# Blank lines and comments, whose first character other than a space is #,
# are skipped, so a file of only comments has no command.
while IFS= read -r command || [[ -n "$command" ]]; do
  trimmed="${command#"${command%%[! ]*}"}"
  [[ -z "$trimmed" || "$trimmed" == "#"* ]] || commands+=("$command")
done < <(git show "$base_ref:$file")

# Success without running anything takes an explicit none, so an empty file
# fails rather than pass as no checks.
if [[ ${#commands[@]} == 0 ]]; then
  refuse "nothing in $file on $base; write none if there are no checks"
fi
for command in "${commands[@]}"; do
  if [[ "$command" == none && ${#commands[@]} != 1 ]]; then
    refuse "none in $file on $base must be its only line"
  # A placeholder ends on a character that isn't a space; a < and a later >
  # with a space before it are redirections.
  elif [[ "$command" =~ \<[A-Za-z]([^\<\>]*[^\<\>[:space:]])?\> ]]; then
    refuse "placeholder in before-merge command: $command"
  fi
done
# Each command's own lines in the comment take its length plus at most 120
# characters, so past 60000 the comment can't fit GitHub's limit (R19).
budget=60000
for command in "${commands[@]}"; do budget=$((budget - ${#command} - 120)); done
((budget >= 0)) || refuse "too many before-merge commands to report in one comment; shorten $file"
if [[ "${commands[0]}" == none ]]; then
  post_status success "no before-merge checks"
  run_line
  exit 0
fi
if [[ $list == yes ]]; then
  echo "would run, in order, at $sha:"
  printf '  %s\n' "${commands[@]}"
  run_line
  exit 0
fi

work="$(mktemp -d)"
cleanup() {
  git worktree remove --force "$work/tree" 2>/dev/null || true
  rm -rf "$work"
  delete_refs
}
trap cleanup EXIT
# A sparse clone would pass its patterns on, so the commands get the whole tree.
git -c core.sparseCheckout=false worktree add -q --detach "$work/tree" "$sha"

comment="$work/comment.md"
# GitHub rejects comments over 65536 characters, so the outputs share the
# budget left after each command's own lines, each cut back to whole UTF-8
# characters.
share=$((budget / ${#commands[@]}))
printf '## Local verification of %s\n\n' "$sha" >"$comment"
result=success
description="passed: ${#commands[@]} before-merge commands"
for command in "${commands[@]}"; do
  if [[ $result == failure ]]; then
    printf '$ %s\nnot run\n\n' "$command" >>"$comment"
    continue
  fi
  code=0
  (cd "$work/tree" && bash -c "$command") >"$work/output" 2>&1 || code=$?
  # A fence closes on a run of backticks at least as long as itself, so it is
  # one longer than any run in the output, and at least four. Both fences come
  # out of the command's share too: if they don't fit beside the output, a
  # third of the share does, since no run in it can be longer than that.
  for cut in "$share" "$((share / 3))"; do
    # awk stops reading a line at a NUL, so NULs become "?" before anything is
    # measured: the fence is sized on exactly the text that is posted.
    tail -n 50 "$work/output" | tail -c "$cut" | LC_ALL=C tr '\000' '?' | { iconv -c -f UTF-8 -t UTF-8 || true; } >"$work/shown"
    longest="$(awk '{ while (match($0, /`+/)) { if (RLENGTH > m) m = RLENGTH; $0 = substr($0, RSTART + RLENGTH) } } END { print m + 0 }' "$work/shown")"
    fence_length=$((longest >= 4 ? longest + 1 : 4))
    (($(wc -c <"$work/shown") + 2 * fence_length <= share + 8)) && break
  done
  fence="$(printf '%*s' "$fence_length" '' | tr ' ' '`')"
  {
    printf '$ %s\nexit %s\n\n<details><summary>Last 50 lines of output</summary>\n\n%stext\n' "$command" "$code" "$fence"
    cat "$work/shown"
    # The closing fence needs a line of its own.
    if [[ -s "$work/shown" && "$(tail -c 1 "$work/shown" | od -An -tu1 | tr -d ' ')" != 10 ]]; then echo; fi
    printf '%s\n\n</details>\n\n' "$fence"
  } >>"$comment"
  if [[ $code != 0 ]]; then
    result=failure
    description="failed: $command (exit $code)"
  fi
done

# The comment goes first: if it fails, no status is posted, so the next run
# runs again and posts both.
gh pr comment "$pr" --body-file "$comment" >/dev/null
post_status "$result" "$description"
[[ $result == success ]]
