#!/usr/bin/env bash
# Tests skills/review-change/scripts/check-standards.sh against throwaway git
# repositories, one rule at a time, each passing and failing.
set -euo pipefail

script="$(cd "$(dirname "$0")/../.." && pwd)/skills/review-change/scripts/check-standards.sh"
dir="$(mktemp -d)"
trap 'rm -rf "$dir"' EXIT

fail() { echo "  $1" >&2; exit 1; }

# A fresh repository with one commit on main and a branch `change` checked out.
repo() {
  local repo="$dir/$1"
  mkdir "$repo"
  cd "$repo"
  git init -q -b main
  git config user.name Test
  git config user.email test@example.com
  git config commit.gpgsign false
  git config core.hooksPath /dev/null
  printf '{\n  "name": "app",\n  "dependencies": {\n    "next": "15.0.3"\n  }\n}\n' >package.json
  git add package.json
  git commit -q -m "chore: start"
  git switch -q -c change
}

# commit <message> [file]: commits a change to file (default notes.txt).
commit() {
  local file="${2:-notes.txt}"
  echo "$RANDOM" >>"$file"
  git add "$file"
  git commit -q -m "$1"
}

# check [args...]: runs the script, keeping its output in $out and exit code in $code.
check() {
  code=0
  out="$("$script" "$@" 2>&1)" || code=$?
}

expect_pass() {
  check "$@"
  [[ "$code" == 0 ]] || fail "$name: expected a pass, got exit $code: $out"
  [[ -z "$out" ]] || fail "$name: expected no output: $out"
}

# expect_violation <pattern> [args...]: fails unless the script exits 1 with a line matching pattern.
expect_violation() {
  local pattern="$1"
  shift
  check "$@"
  [[ "$code" == 1 ]] || fail "$name: expected exit 1, got $code: $out"
  grep -qE "$pattern" <<<"$out" || fail "$name: expected /$pattern/ in: $out"
}

body() {
  cat >"$dir/body.md"
  echo "$dir/body.md"
}

good_body="$(body <<'EOF'
Lets people export their tasks as CSV.

Closes #42

## Changes

- Adds an export button

## Verification

$ npm test -- --run
Tests  3 passed (3)
EOF
)"
cp "$good_body" "$dir/good.md"

# Conventional Commits
name=conventional-pass
repo $name
commit "feat(export): add csv export

Refs: #42"
commit "test: cover empty exports

Refs: #42"
expect_pass main
expect_pass --body "$dir/good.md" main

name=not-conventional
repo $name
commit "Added CSV export"
expect_violation '^commit [0-9a-f]{7}: .*Conventional Commit' main

name=unknown-type
repo $name
commit "feature: add csv export"
expect_violation '^commit [0-9a-f]{7}: .*Conventional Commit' main

name=issue-scope
repo $name
commit "fix(#42): keep the header visible"
expect_violation '^commit [0-9a-f]{7}: .*issue number' main

name=long-subject
repo $name
commit "feat: add an export of every task in the list as a csv file with all of the columns"
expect_violation '^commit [0-9a-f]{7}: .*72' main

name=trailing-period
repo $name
commit "feat: add csv export."
expect_violation '^commit [0-9a-f]{7}: .*period' main

name=merge-commits-skipped
repo $name
commit "feat: add csv export"
git switch -q main
commit "chore: bump" other.txt
git switch -q change
git merge -q --no-edit main
expect_pass main

# Refs footer, required when the description names an issue
name=missing-refs
repo $name
commit "feat: add csv export

Refs: #42"
commit "fix: escape commas"
expect_violation '^commit [0-9a-f]{7}: .*Refs: #42' --body "$dir/good.md" main
grep -c '^commit' <<<"$out" | grep -qx 1 || fail "$name: only the second commit lacks the footer: $out"

name=wrong-refs
repo $name
commit "feat: add csv export

Refs: #7"
expect_violation 'Refs: #42' --body "$dir/good.md" main

# PR description
name=missing-sections
repo $name
commit "feat: add csv export"
expect_violation '^description: .*## Verification' --body "$(body <<'EOF'
Lets people export their tasks.

## Changes

- Adds an export button
EOF
)" main

name=missing-summary
repo $name
commit "feat: add csv export"
expect_violation '^description: .*summary' --body "$(body <<'EOF'
## Changes

- Adds an export button

## Verification

$ npm test
EOF
)" main

name=crlf-body
repo $name
commit "feat: add csv export"
printf 'Lets people export their tasks.\r\n\r\n## Changes\r\n\r\n- Adds an export button\r\n\r\n## Verification\r\n\r\n$ npm test\r\n' >"$dir/crlf.md"
expect_pass --body "$dir/crlf.md" main

name=empty-section
repo $name
commit "feat: add csv export"
expect_violation '^description: .*## Risks.*empty' --body "$(body <<'EOF'
Lets people export their tasks.

## Changes

- Adds an export button

## Verification

$ npm test

## Risks

None
EOF
)" main

# Exact version pins
name=pins-pass
repo $name
printf '{\n  "name": "app",\n  "dependencies": {\n    "next": "15.0.4",\n    "zod": "3.25.76",\n    "lib": "workspace:*"\n  },\n  "peerDependencies": {\n    "react": "^19.0.0"\n  }\n}\n' >package.json
git add package.json
git commit -q -m "build: add zod"
expect_pass main

name=caret-range
repo $name
printf '{\n  "name": "app",\n  "dependencies": {\n    "next": "15.0.3"\n  },\n  "devDependencies": {\n    "zod": "^3.25.76"\n  }\n}\n' >package.json
git add package.json
git commit -q -m "build: add zod"
expect_violation '^package.json: zod .*\^3.25.76' main

name=tilde-in-subdir
repo $name
mkdir -p packages/web
printf '{\n  "dependencies": {\n    "react": "~19.0.0"\n  }\n}\n' >packages/web/package.json
git add packages/web/package.json
git commit -q -m "build: add the web package"
expect_violation '^packages/web/package.json: react ' main

name=unchanged-range-ignored
repo $name
git switch -q main
printf '{\n  "name": "app",\n  "dependencies": {\n    "next": "^15.0.3"\n  }\n}\n' >package.json
git add package.json
git commit -q -m "chore: old range"
git switch -q -C change
commit "feat: add csv export"
expect_pass main

name=moved-range-ignored
repo $name
git switch -q main
printf '{\n  "name": "app",\n  "dependencies": {\n    "next": "^15.0.3"\n  }\n}\n' >package.json
git add package.json
git commit -q -m "chore: old range"
git switch -q -C change
mkdir -p apps/web
git mv package.json apps/web/package.json
git commit -q -m "refactor: move the app into apps/web"
expect_pass main

name=deleted-manifest
repo $name
git rm -q package.json
git commit -q -m "build: drop the manifest"
expect_pass main

# Usage
name=usage
check
[[ "$code" == 2 ]] || fail "$name: no base should exit 2, got $code: $out"

name=unknown-ref
repo $name
commit "Added CSV export"
check mian
[[ "$code" == 2 ]] || fail "$name: an unknown base should exit 2, got $code: $out"
grep -q mian <<<"$out" || fail "$name: the unknown ref isn't named: $out"
check main nope
[[ "$code" == 2 ]] || fail "$name: an unknown head should exit 2, got $code: $out"
