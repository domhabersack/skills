#!/usr/bin/env bash
# Reads a file of commands, .claude/before-merging or .claude/checks, from a
# pull request's base branch, so a PR can't weaken its own checks. One command
# per line; blank lines and # comments are skipped; none alone means none.
#
# Usage: read-commands.sh <ref> <branch name> <file> <kind>
#        (the name and kind are for messages; run it from the clone)
# Prints: the commands, one per line, or why the file can't be used.
# Exit codes: 0 read, 1 the file can't be used, 2 usage error.
set -euo pipefail

if [[ $# != 4 ]]; then
  sed -n '2,9s/^# \{0,1\}//p' "$0" >&2
  exit 2
fi
ref="$1"
base="$2"
file="$3"
kind="$4"
refuse() {
  echo "$1"
  exit 1
}

# A symlink fails: git show prints the link's text, and the file the owner is
# shown must be the file read here. A directory is no file.
mode="$(git ls-tree --full-tree "$ref" -- "$file" | cut -c1-6)"
if [[ "$mode" == 120000 ]]; then
  refuse "$file on $base is a symlink; replace it with the file it points to"
elif [[ "$mode" != 100644 && "$mode" != 100755 ]]; then
  refuse "can't find $file on $base; add one, or write none in it"
fi

# Only printable ASCII and line feeds, so a terminal can't show the owner a
# command other than the one that runs. od reads the bytes, since awk and
# bash both cut a line at a NUL; the first other line comes out in octal.
# awk reads to the end, since stopping early would give od SIGPIPE.
bad="$(git show "$ref:$file" | od -An -v -tu1 | awk '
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
done < <(git show "$ref:$file")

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
    refuse "placeholder in $kind command: $command"
  fi
done
printf '%s\n' "${commands[@]}"
