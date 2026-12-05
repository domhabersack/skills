#!/usr/bin/env bash
# Tests evals/run.sh against a fake claude that writes a passing result for
# each case, or a usage-limit or graded-timeout result for chosen cases. Checks
# that a usage limit stops the run and that the next run resumes.
set -euo pipefail

runner="$(cd "$(dirname "$0")/../.." && pwd)/evals/run.sh"
dir="$(mktemp -d)"
trap 'trash "$dir" 2>/dev/null || true' EXIT

mkdir "$dir/bin"
cat >"$dir/bin/claude" <<'CLAUDE'
#!/usr/bin/env bash
# Fake `claude plugin eval`: logs --case and writes its result to --json. A
# should-trigger case loads the skill, a near-miss doesn't, an output case
# passes. $LIMIT_AT hits the usage limit; $TIMEOUT_AT times out but is graded.
name="" json=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    --case) name="$2"; shift 2 ;;
    --json) json="$2"; shift 2 ;;
    *) shift ;;
  esac
done
echo "$name" >>"$CALLS"
grader=x
if [[ "$name" != */output/* ]]; then
  file="$(grep -rl --include=case.yaml "^name: $name\$" evals | head -1)"
  if grep -q should-trigger "$file"; then grader=loaded-before-first-change; else grader=not-loaded; fi
fi
error=null
graders="[{\"name\":\"$grader\",\"passed\":true}]"
if [[ "$name" == "${LIMIT_AT:-}" ]]; then
  error='"exit 1: You hit your 5-hour limit · resets 7:50am"'
  graders="[]"
elif [[ "$name" == "${TIMEOUT_AT:-}" ]]; then
  error='"timed out after 60s"'
fi
printf '{"cases":[{"name":"%s","graders":[{"name":"%s"}],"arms":{"with":[{"passed":true,"error":%s,"graders":%s}]}}]}\n' \
  "$name" "$grader" "$error" "$graders" >"$json"
CLAUDE
chmod +x "$dir/bin/claude"
export PATH="$dir/bin:$PATH" CALLS="$dir/calls" EVAL_ROUNDS_DIR="$dir/rounds"
export EVAL_CONCURRENCY=1

fail() { echo "  $1" >&2; exit 1; }
calls() { wc -l <"$CALLS" | tr -d ' '; }

total="$(grep -rl --include=case.yaml '^name: review-change/' "$(dirname "$runner")" | wc -l | tr -d ' ')"
first="$(grep -rh --include=case.yaml '^name: review-change/' "$(dirname "$runner")" | awk '{ print $2 }' | sort | sed -n 3p)"
timeout="$(grep -rl --include=case.yaml 'should-trigger' "$(dirname "$runner")/review-change" | head -1 | xargs awk '/^name:/ { print $2 }')"

# A usage limit on the third case stops the run before the other cases and
# before Opus, and fails it.
: >"$CALLS"
if out="$(LIMIT_AT="$first" TIMEOUT_AT="$timeout" "$runner" review-change 2>&1)"; then
  fail "a run stopped by the usage limit exited 0"
fi
[[ "$(calls)" == 3 ]] || fail "expected 3 calls before the limit stopped the run, got $(calls)"
grep -q "resets 7:50am" <<<"$out" || fail "the reset time isn't printed"
grep -q "== opus" <<<"$out" && fail "Opus ran after Sonnet hit the usage limit"
grep -q "not run yet" <<<"$out" || fail "the cases left aren't reported"

# The next run skips the two finished cases and runs the rest on both models.
# The graded timeout counts as loaded, so both models pass.
: >"$CALLS"
out="$(TIMEOUT_AT="$timeout" "$runner" review-change 2>&1)" ||
  fail "the resumed run failed: $out"
[[ "$(calls)" == $((total - 2 + total)) ]] ||
  fail "expected $((total - 2 + total)) calls on resume, got $(calls)"
grep -q "PASS sonnet review-change/plain: loaded before the first change in 8/8" <<<"$out" ||
  fail "the graded timeout didn't count as loaded: $out"

# With every case done, a run starts nothing and still prints the summary.
: >"$CALLS"
out="$("$runner" review-change 2>&1)" || fail "a run with every case done failed"
[[ "$(calls)" == 0 ]] || fail "a run with every case done made $(calls) calls"
grep -q "PASS opus review-change/plain" <<<"$out" || fail "no summary when every case is done"

# EVAL_FRESH=1 runs everything again.
: >"$CALLS"
EVAL_FRESH=1 EVAL_MODELS=sonnet "$runner" review-change >/dev/null 2>&1 || fail "the fresh run failed"
[[ "$(calls)" == "$total" ]] || fail "EVAL_FRESH=1 made $(calls) calls, expected $total"

# A name with no cases fails without running anything.
: >"$CALLS"
"$runner" no-such-skill >/dev/null 2>&1 && fail "an unknown name exited 0"
[[ "$(calls)" == 0 ]] || fail "an unknown name started runs"
exit 0
