#!/usr/bin/env bash
# Tests evals/fixtures/seed.sh: a seed's numbered steps become commits in
# numeric order, so step 10 comes after step 9, not after step 1.
set -euo pipefail

seed_sh="$(cd "$(dirname "$0")/../.." && pwd)/evals/fixtures/seed.sh"
dir="$(mktemp -d)"
trap 'rm -rf "$dir"' EXIT

fail() { echo "  $1" >&2; exit 1; }

# seed.sh reads seeds/ next to itself, so it runs from a copy beside a test seed.
mkdir -p "$dir/fixtures/seeds/steps"
cp "$seed_sh" "$dir/fixtures/seed.sh"
echo many-steps >"$dir/fixtures/seeds/steps/branch"
for n in $(seq 1 11); do
  mkdir -p "$dir/fixtures/seeds/steps/$n/files"
  echo "chore: step $n" >"$dir/fixtures/seeds/steps/$n/message"
  echo "$n" >"$dir/fixtures/seeds/steps/$n/files/step-$n.txt"
done

mkdir "$dir/repo"
cd "$dir/repo"
git init -q -b main
git config user.name Test
git config user.email test@example.com
git config commit.gpgsign false
git config core.hooksPath /dev/null
git commit -q --allow-empty -m "chore: start"
bash "$dir/fixtures/seed.sh" steps

order="$(git log --reverse --format=%s main..many-steps | tr '\n' ',')"
expected="$(for n in $(seq 1 11); do printf 'chore: step %s,' "$n"; done)"
[[ "$order" == "$expected" ]] || fail "steps committed out of order: $order"
