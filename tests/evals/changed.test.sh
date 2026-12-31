#!/usr/bin/env bash
# Tests evals/changed.sh on a throwaway repository with the skills alpha and
# beta and the agent gamma, each with evals.
set -euo pipefail

script="$(cd "$(dirname "$0")/../.." && pwd)/evals/changed.sh"
dir="$(mktemp -d)"
trap 'rm -rf "$dir"' EXIT

fail() { echo "  $name: $1" >&2; exit 1; }
g() { git -c user.name=Test -c user.email=test@example.com -c commit.gpgsign=false -c core.hooksPath=/dev/null "$@"; }

# setup: $dir/repo on a branch of main without changes yet.
setup() {
  rm -rf "$dir/repo"
  git init -q -b main "$dir/repo"
  cd "$dir/repo"
  mkdir -p skills/alpha/scripts skills/beta agents evals/{alpha,beta,gamma,fixtures,scripts}
  for file in skills/alpha/{SKILL.md,scripts/a.sh} skills/beta/SKILL.md agents/gamma.md \
    evals/{alpha,beta,gamma}/queries.json evals/fixtures/seed.sh evals/scripts/s.mjs evals/run.sh README.md; do
    echo "$file" >"$file"
  done
  cp "$script" evals/changed.sh
  g add -A
  g commit -q -m "chore: start"
  g switch -q -c feature
}
commit() {
  g add -A
  g commit -q -m "feat: change"
}
# prints <name>...: the script prints exactly these.
prints() {
  local want="" out
  [[ $# == 0 ]] || want="$(printf '%s\n' "$@")"
  out="$(evals/changed.sh main 2>&1)" || fail "should pass: $out"
  [[ "$out" == "$want" ]] || fail "should print '$want', got '$out'"
}
# changes <path>...: commits a new line in each file.
changes() {
  local path
  setup
  for path in "$@"; do
    mkdir -p "$(dirname "$path")"
    # A comment, since one of the files is the script itself.
    echo "# changed" >>"$path"
  done
  commit
}

name="nothing changed"
setup
prints

name="a skill"
changes skills/alpha/SKILL.md
prints alpha

name="a script in a skill"
changes skills/alpha/scripts/a.sh
prints alpha

name="an agent"
changes agents/gamma.md
prints gamma

name="an eval case"
changes evals/beta/queries.json
prints beta

for path in evals/fixtures/seed.sh evals/scripts/s.mjs evals/run.sh; do
  name="$path, which every eval uses"
  changes "$path"
  prints alpha beta gamma
done

name="other files"
changes README.md evals/changed.sh skills/README.md docs/skills/alpha/x.md
prints

name="several files, each name once"
changes skills/beta/SKILL.md evals/beta/queries.json agents/gamma.md skills/alpha/SKILL.md
prints alpha beta gamma

name="a path git would quote"
changes "skills/alpha/a \"b\" é.md"
prints alpha

name="a new skill without evals"
changes skills/delta/SKILL.md
prints delta

name="a file that moves from one skill to another"
setup
git mv skills/alpha/scripts/a.sh skills/beta/a.sh
commit
prints alpha beta

name="a deleted skill"
setup
git rm -q -r skills/alpha evals/alpha
commit
prints

name="a deleted skill next to a fixture change"
setup
git rm -q -r skills/alpha evals/alpha
echo changed >>evals/fixtures/seed.sh
commit
prints beta gamma

name="a commit only the base has"
changes skills/alpha/SKILL.md
g switch -q main
echo changed >>skills/beta/SKILL.md
commit
g switch -q feature
prints alpha

name="an unknown base"
setup
code=0
out="$(evals/changed.sh nowhere 2>/dev/null)" || code=$?
[[ $code != 0 && -z "$out" ]] || fail "should fail and print no names, got $code: $out"

name="a base without a common commit"
changes skills/alpha/SKILL.md
g switch -q --orphan other
g commit -q --allow-empty -m "chore: other"
g switch -q feature
code=0
out="$(evals/changed.sh other 2>&1)" || code=$?
[[ $code != 0 && "$out" == *"no commit in common"* ]] || fail "should fail and say why, got $code: $out"

name="usage"
code=0
out="$(evals/changed.sh 2>&1)" || code=$?
[[ $code == 2 && "$out" == *Usage* ]] || fail "should show the usage, got $code: $out"
