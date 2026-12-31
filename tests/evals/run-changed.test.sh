#!/usr/bin/env bash
# Tests evals/run-changed.sh with a fake changed.sh, which prints $NAMES or
# fails, and a fake run.sh, which logs its arguments and results folder.
set -euo pipefail

script="$(cd "$(dirname "$0")/../.." && pwd)/evals/run-changed.sh"
dir="$(cd "$(mktemp -d)" && pwd -P)"
trap 'rm -rf "$dir"' EXIT
export CALLS="$dir/calls" NAMES="" CHANGED_EXIT=0 RUN_EXIT=0
unset EVAL_RESULTS_DIR

fail() { echo "  $name: $1" >&2; exit 1; }
g() { git -c user.name=Test -c user.email=test@example.com -c commit.gpgsign=false -c core.hooksPath=/dev/null "$@"; }

git init -q -b main "$dir/repo"
mkdir "$dir/repo/evals"
cp "$script" "$dir/repo/evals/run-changed.sh"
cat >"$dir/repo/evals/changed.sh" <<'FAKE'
#!/usr/bin/env bash
echo "changed $*" >>"$CALLS"
[[ -z "$NAMES" ]] || printf '%s\n' $NAMES
exit "$CHANGED_EXIT"
FAKE
cat >"$dir/repo/evals/run.sh" <<'FAKE'
#!/usr/bin/env bash
echo "run $# $* in $EVAL_RESULTS_DIR" >>"$CALLS"
exit "$RUN_EXIT"
FAKE
chmod +x "$dir/repo/evals/"*.sh
g -C "$dir/repo" add -A
g -C "$dir/repo" commit -q -m "chore: start"
git -C "$dir/repo" worktree add -q --detach "$dir/tree"

# run [folder]: runs the script there, keeping its output and exit code.
run() {
  : >"$CALLS"
  code=0
  out="$(cd "${1:-$dir/repo}" && evals/run-changed.sh origin/main 2>&1)" || code=$?
}
results="$dir/repo/evals/results/cases"

name="changed names"
NAMES="alpha gamma"
run
[[ $code == 0 ]] || fail "should pass, got $code: $out"
[[ "$(cat "$CALLS")" == "changed origin/main
run 2 alpha gamma in $results" ]] || fail "should run both names once, got $(cat "$CALLS")"

name="failing evals"
RUN_EXIT=3
run
[[ $code == 3 ]] || fail "should pass on exit code 3, got $code"
RUN_EXIT=0

name="a linked worktree"
run "$dir/tree"
grep -qx "run 2 alpha gamma in $results" "$CALLS" ||
  fail "should keep results in the main clone, got $(cat "$CALLS")"

name="a results folder that is already set"
export EVAL_RESULTS_DIR="$dir/elsewhere"
run "$dir/tree"
grep -qx "run 2 alpha gamma in $dir/elsewhere" "$CALLS" || fail "should keep it, got $(cat "$CALLS")"
unset EVAL_RESULTS_DIR

name="no names"
NAMES=""
run
[[ $code == 0 && "$out" == "no skill or agent changes since origin/main" ]] ||
  fail "should pass and say so, got $code: $out"
! grep -q '^run' "$CALLS" || fail "should run no eval, got $(cat "$CALLS")"

name="changed.sh fails"
CHANGED_EXIT=1
for NAMES in "" alpha; do
  run
  [[ $code != 0 ]] || fail "should fail: $out"
  ! grep -q '^run' "$CALLS" || fail "should run no eval, got $(cat "$CALLS")"
done

name="usage"
code=0
out="$("$dir/repo/evals/run-changed.sh" 2>&1)" || code=$?
[[ $code == 2 && "$out" == *Usage* ]] || fail "should show the usage, got $code: $out"
