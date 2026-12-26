#!/usr/bin/env bash
# Runs a pull request's before-merge checks on this machine and records the
# result as the commit status `local-verification` on its head SHA, so branch
# protection can require it. The commands are the `Before merging:` list under
# `## Verifying your work` in the base branch's CLAUDE.md, never the PR's own.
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
run_line() { [[ $list == no ]] || echo "to run: $0 $pr $sha $(git rev-parse "$base_ref")"; }

# refuse <description>: posts failure for a list it won't run. With --list
# that is the answer, not an error.
# A quoted line shows each byte outside printable ASCII in octal, so it can't
# rewrite the message in a terminal.
refuse() {
  post_status failure "$(printf '%s' "$1" | LC_ALL=C awk '
    BEGIN { for (i = 1; i < 256; i++) ord[sprintf("%c", i)] = i }
    { out = ""
      for (i = 1; i <= length($0); i++) {
        ch = substr($0, i, 1)
        out = out (ch ~ /[ -~]/ ? ch : sprintf("\\%03o", ord[ch]))
      }
      printf "%s%s", (NR > 1 ? "\\012" : ""), out }')"
  [[ $list == no ]] || { run_line; exit 0; }
  exit 1
}

# Fetch the base and the PR head into refs of this run's own, so the base's
# CLAUDE.md is read fresh whatever the clone's fetch refspec covers, and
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
  echo "PR #$pr or $base moved since --list; run --list again"
  exit 1
fi

# A symlinked CLAUDE.md fails: git show prints the link's text, and the
# file /babysit-pr shows the owner must be the file read here.
mode="$(git ls-tree --full-tree "$base_ref" -- CLAUDE.md | cut -c1-6)"
if [[ "$mode" == 120000 ]]; then
  refuse "CLAUDE.md on $base is a symlink; replace it with the file it points to"
fi
# A directory, or anything else that isn't a file, is no CLAUDE.md.
is_file=false
if [[ "$mode" == 100644 || "$mode" == 100755 ]]; then is_file=true; fi

# The commands of the one layout R14 accepts: the file's only
# `## Verifying your work` heading, its only line reading exactly
# `Before merging:` at column 0 inside that section, with at least one
# item, then up to the next heading only blank lines, `- ` items that
# start with a single-backtick code span (the command), and lines indented
# by two or more spaces (skipped). `Before merging: none` comes out as \003.
# Anything else comes out as one line marked \001 (a line it can't read) or
# \002 (no such list), so the run fails instead of misreading the file. A file that isn't valid UTF-8
# fails, and awk reads bytes in the C locale, so the result doesn't depend on
# the locale; a reader that fails fails the run, since no output reads as none.
listed=""
# awk cuts a line at its first NUL, which would hide the rest of it.
if $is_file &&
  [[ "$(git cat-file -s "$base_ref:CLAUDE.md")" != "$(git show "$base_ref:CLAUDE.md" | LC_ALL=C tr -d '\000' | wc -c | tr -d ' ')" ]]; then
  refuse "can't read CLAUDE.md on $base"
fi
if $is_file &&
  ! listed="$(git show "$base_ref:CLAUDE.md" | iconv -f UTF-8 -t UTF-8 2>/dev/null | LC_ALL=C awk '
  { line[NR] = $0 }
  /^## Verifying your work[[:space:]]*$/ { sections++; start = NR }
  /^[[:space:]]*Before merging:/ { lists++; at = NR }
  END {
    # Any other line that says "merging" may name a list: a wrapped label,
    # an entity, another space or markup between the words all keep the word
    # whole. It fails rather than read as no checks or hide behind the list.
    for (i = 1; i <= NR; i++)
      if (line[i] !~ /^[[:space:]]*Before merging:/ && tolower(line[i]) ~ /merging/) { print "\001" line[i]; exit }
    if (sections != 1 || lists != 1 || at < start || line[at] !~ /^Before merging:/) { print "\002"; exit }
    # Fences are read as CommonMark reads them, so a label inside one is not
    # the list and a heading inside one does not end the section. A comment
    # could hide the label in the rendered file, so any comment fails.
    fence = ""
    for (i = start + 1; i < at; i++) {
      l = line[i]
      if (index(l, "<!--")) { print "\002"; exit }
      if (match(l, /^ ? ? ?(````*|~~~~*)/)) {
        run = substr(l, RSTART, RLENGTH)
        sub(/^ */, "", run)
        rest = substr(l, RSTART + RLENGTH)
        if (fence == "") {
          if (substr(run, 1, 1) == "`" && index(rest, "`")) { print "\002"; exit }
          fence = run
          continue
        }
        if (substr(run, 1, 1) == substr(fence, 1, 1) && length(run) >= length(fence) && rest ~ /^[ \t]*$/) { fence = ""; continue }
      }
      if (fence == "" && l ~ /^##?#?#?#?#?( |$)/) { print "\002"; exit }
    }
    if (fence != "") { print "\002"; exit }
    # "none" says there are no checks, so nothing may be listed under it.
    if (line[at] ~ /^Before merging: none[[:space:]]*$/) {
      for (i = at + 1; i <= NR && line[i] !~ /^##?#?#?#?#?( |$)/; i++)
        if (line[i] !~ /^[ \t]*$/) { print "\001" line[i]; exit }
      print "\003"
      exit
    }
    if (line[at] !~ /^Before merging:[[:space:]]*$/) { print "\001" line[at]; exit }
    items = 0
    for (i = at + 1; i <= NR; i++) {
      l = line[i]
      if (l ~ /^##?#?#?#?#?( |$)/) break
      if (l ~ /^[ \t]*$/) continue
      if (l ~ /^- `[^`]+`([^`]|$)/) {
        match(l, /`[^`]+`/)
        c = substr(l, RSTART + 1, RLENGTH - 2)
        # A control character, C1 control or bidi override could make a
        # terminal show the owner another command, so only printable ASCII.
        if (c ~ /^[ -~]+$/) { command[++items] = c; continue }
      }
      if (items && l ~ /^  /) continue
      print "\001" l
      exit
    }
    if (!items) { print "\002"; exit }
    for (i = 1; i <= items; i++) print command[i]
  }
')"; then
  refuse "can't read CLAUDE.md on $base"
fi
commands=()
if [[ -n "$listed" ]]; then
  while IFS= read -r command; do
    commands+=("$command")
  done <<<"$listed"
fi

# No output means no CLAUDE.md. Like a label it can't read, that fails:
# success without running anything takes an explicit "Before merging: none".
if [[ ${#commands[@]} == 0 || "${commands[0]}" == $'\002' ]]; then
  refuse "can't find the Before merging list under ## Verifying your work; add one, or Before merging: none"
elif [[ "${commands[0]}" == $'\003' ]]; then
  post_status success "no before-merge checks"
  run_line
  exit 0
fi
for command in "${commands[@]}"; do
  if [[ "$command" == $'\001'* ]]; then
    refuse "can't read Before merging command: ${command#$'\001'}"
  elif [[ "$command" =~ \<[A-Za-z][^\<\>]*\> ]]; then
    refuse "placeholder in Before merging command: $command"
  fi
done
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
git worktree add -q --detach "$work/tree" "$sha"

comment="$work/comment.md"
# GitHub rejects comments over 65536 characters, so each command's output gets
# an equal share of 60000 bytes, cut back to whole UTF-8 characters.
share=$((60000 / ${#commands[@]}))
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
  {
    printf '$ %s\nexit %s\n\n<details><summary>Last 50 lines of output</summary>\n\n````text\n' "$command" "$code"
    tail -n 50 "$work/output" | tail -c "$share" | { iconv -c -f UTF-8 -t UTF-8 || true; }
    printf '````\n\n</details>\n\n'
  } >>"$comment"
  if [[ $code != 0 ]]; then
    result=failure
    description="failed: $command (exit $code)"
  fi
done

post_status "$result" "$description"
gh pr comment "$pr" --body-file "$comment" >/dev/null
[[ $result == success ]]
