#!/usr/bin/env bash
# Checks the parts of engineering-standards that need no judgment: commit
# messages, the PR description's structure, and exact version pins in changed
# package.json files. Prints one line per violation and exits 1 if there is any.
#
# Usage: check-standards.sh [--body <file>] <base> [<head>]
#   base, head  the commits to compare (head defaults to HEAD)
#   --body      the PR description; without it, the description and the Refs
#               footer aren't checked
#   GIT         the git binary to use (default: git)
# Exit codes: 0 no violations, 1 violations, 2 usage error or unknown commit.
set -euo pipefail

# GIT names another git binary, for machines where the default one can't run.
git() { command "${GIT:-git}" "$@"; }

body=""
if [[ "${1:-}" == "--body" ]]; then
  body="${2:?--body needs a file}"
  shift 2
fi
if [[ $# -lt 1 ]]; then
  sed -n '2,10s/^# \{0,1\}//p' "$0" >&2
  exit 2
fi
base="$1"
head="${2:-HEAD}"
# The checks below read git through process substitutions, whose failures
# don't stop the script, so an unknown ref would pass with nothing checked.
for ref in "$base" "$head"; do
  if ! git rev-parse -q --verify "$ref^{commit}" >/dev/null; then
    echo "check-standards: unknown commit: $ref" >&2
    exit 2
  fi
done

# GitHub returns descriptions written in its web editor with CRLF line endings.
description=""
if [[ -n "$body" ]]; then
  description="$(tr -d '\r' <"$body")"
fi

violations=0
violation() {
  echo "$1"
  violations=$((violations + 1))
}

# Issues the description closes or refers to, which every commit must name in
# a Refs footer.
issues=()
if [[ -n "$body" ]]; then
  while IFS= read -r issue; do
    issues+=("$issue")
  done < <(grep -oiE '\b(closes|fixes|resolves|refs):? #[0-9]+' <<<"$description" | grep -oE '[0-9]+$' | sort -u)
fi

# Commits
types='feat|fix|refactor|test|docs|style|perf|build|ci|chore'
while IFS= read -r sha; do
  short="${sha:0:7}"
  subject="$(git log -1 --format=%s "$sha")"
  message="$(git log -1 --format=%B "$sha")"
  if [[ "$subject" =~ ^[a-z]+\(#?[0-9]+\)!?: ]]; then
    violation "commit $short: uses an issue number as the scope: $subject"
  elif ! [[ "$subject" =~ ^($types)(\([a-z][a-z0-9-]*\))?!?:\ [^\ ] ]]; then
    violation "commit $short: not a Conventional Commit (type(scope): subject, types $types): $subject"
  fi
  if [[ ${#subject} -gt 72 ]]; then
    violation "commit $short: subject is ${#subject} characters, more than 72"
  fi
  if [[ "$subject" == *. ]]; then
    violation "commit $short: subject ends with a period"
  fi
  if [[ ${#issues[@]} -gt 0 ]]; then
    found=false
    for issue in "${issues[@]}"; do
      if grep -qE "^Refs:.*#$issue\b" <<<"$message"; then
        found=true
      fi
    done
    if [[ "$found" == false ]]; then
      violation "commit $short: no Refs: #${issues[0]} footer for the issue the PR names"
    fi
  fi
done < <(git rev-list --no-merges --reverse "$base..$head")

# PR description
if [[ -n "$body" ]]; then
  summary="$(awk '/^## /{exit} {print}' <<<"$description" |
    grep -viE '^\s*$|^(closes|fixes|resolves|refs):? #[0-9]+|^intent, spec, and plan:' || true)"
  if [[ -z "$summary" ]]; then
    violation "description: no summary of why the change exists before the first section"
  fi
  for section in Changes Verification; do
    if ! grep -qx "## $section" <<<"$description"; then
      violation "description: missing the ## $section section"
    fi
  done
  while IFS= read -r section; do
    violation "description: the ## $section section is empty; leave it out instead"
  done < <(awk '
    function check() {
      if (name != "" && (content == "" || tolower(content) ~ /^(none|n\/a|-|nothing)\.?$/)) print name
    }
    /^## / { check(); name = substr($0, 4); content = ""; next }
    name != "" && $0 !~ /^[[:space:]]*$/ { gsub(/^[-*][[:space:]]*|[[:space:]]+$/, ""); content = content ? content " " $0 : $0 }
    END { check() }
  ' <<<"$description")
fi

# Exact version pins in changed package.json files. Peer dependencies are left
# alone, since they are ranges by design.
exact='^[0-9]+\.[0-9]+\.[0-9]+(-[0-9A-Za-z.-]+)?(\+[0-9A-Za-z.-]+)?$'
# A moved manifest is compared with its old path, and a deleted one is skipped.
while IFS=$'\t' read -r status old manifest; do
  [[ "$status" == R* ]] || manifest="$old"
  if ! command -v jq >/dev/null; then
    echo "check-standards: jq not found, so $manifest isn't checked for exact pins" >&2
    continue
  fi
  before="$(git show "$base:$old" 2>/dev/null || echo '{}')"
  after="$(git show "$head:$manifest")"
  while IFS=$'\t' read -r name version; do
    pinned="$version"
    case "$version" in
      workspace:* | file:* | link:* | git:* | git+* | github:* | http:* | https:*) continue ;;
      npm:*@*) pinned="${version##*@}" ;;
    esac
    if ! [[ "$pinned" =~ $exact ]]; then
      violation "$manifest: $name $version is not an exact version; pin it, as in \"$name\": \"1.2.3\""
    fi
  done < <(jq -rn --argjson before "$before" --argjson after "$after" '
    ["dependencies", "devDependencies", "optionalDependencies"][] as $section
    | ($after[$section] // {}) | to_entries[]
    | select(.value != ($before[$section] // {})[.key])
    | "\(.key)\t\(.value)"')
done < <(git diff --name-status -M --diff-filter=d "$base" "$head" -- package.json '**/package.json')

[[ "$violations" -eq 0 ]] || exit 1
