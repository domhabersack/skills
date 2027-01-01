#!/usr/bin/env bash
# Tests evals/run.sh against a fake claude that writes a passing result for
# each case, or a chosen error for chosen cases. Checks that a usage limit
# stops the run, that the next run resumes, which errored runs count, and that
# a case runs again when its fingerprint changes.
set -euo pipefail

runner="$(cd "$(dirname "$0")/../.." && pwd)/evals/run.sh"
evals="$(dirname "$runner")"
dir="$(mktemp -d)"
# The fake eval's scratch folders are read-only, like the real eval's.
trap 'chmod -R u+rwx "$dir" 2>/dev/null; rm -rf "$dir"' EXIT

mkdir "$dir/bin"
cat >"$dir/bin/claude" <<'CLAUDE'
#!/usr/bin/env bash
# Fake `claude plugin eval`: logs --case and writes its result to --json. A
# should-trigger case loads the skill, a near-miss doesn't, an output case
# passes. $LIMIT_AT hits the usage limit and $AUTH_AT a revoked login, both
# ungraded. $TIMEOUT_AT times out and $TURNS_AT reaches max_turns, both graded.
# $MISGRADED_AT loads the skill but is graded as not loaded, like the eval on
# some long traces; $SUBAGENT_AT has only a subagent load the skill, which the
# eval grades as a load, in a should-trigger case and a near-miss alike. $JUDGE_LIMIT_AT runs, but its llm judge hits the usage limit.
name="" json=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    --case) name="$2"; shift 2 ;;
    --json) json="$2"; shift 2 ;;
    *) shift ;;
  esac
done
echo "$name" >>"$CALLS"
file="$(grep -rl --include=case.yaml "^name: $name\$" evals | head -1)"
grader=x
if [[ "$name" != */output/* ]]; then
  if grep -q should-trigger "$file"; then grader=loaded-before-first-change; else grader=not-loaded; fi
fi
error=null passed=true parent=null
case "$name" in
  "${MISGRADED_AT:-}") passed=false ;;
  "${SUBAGENT_AT:-}")
    parent='"toolu_1"'
    if [[ "$grader" == not-loaded ]]; then passed=false; fi
    ;;
esac
graders="[{\"name\":\"$grader\",\"passed\":$passed}]"
case "$name" in
  "${LIMIT_AT:-}") error='"exit 1: You hit your 5-hour limit · resets 7:50am"'; graders="[]" ;;
  "${AUTH_AT:-}") error='"exit 1: Failed to authenticate: OAuth token revoked."'; graders="[]" ;;
  "${TIMEOUT_AT:-}") error='"timed out after 60s"' ;;
  "${TURNS_AT:-}") error='"exit 1: Reached maximum number of turns (8)"' ;;
  "${JUDGE_LIMIT_AT:-}")
    passed=false
    graders="[{\"name\":\"$grader\",\"passed\":true},{\"name\":\"judged\",\"passed\":false,\"explanation\":\"grader threw: judge call failed: You've hit your 5-hour limit · resets 9am\"}]"
    ;;
esac
scratch="$(mktemp -d "$SCRATCH/e-XXXXXX")"
mkdir "$scratch/out"
echo "{\"type\":\"system\",\"case\":\"$name\"}" >"$scratch/out/trace.jsonl"
if [[ "$grader" == loaded-before-first-change || "$name" == "${SUBAGENT_AT:-}" ]]; then
  printf '{"type":"assistant","parent_tool_use_id":%s,"message":{"content":[{"type":"tool_use","name":"Skill","input":{"skill":"skills:%s"}}]}}\n' \
    "$parent" "${name%%/*}" >>"$scratch/out/trace.jsonl"
fi
printf '{"cases":[{"name":"%s","dir":"%s","graders":[{"name":"%s"}],"arms":{"with":[{"passed":%s,"error":%s,"graders":%s,"tracePath":"%s"}]}}]}\n' \
  "$name" "$(dirname "$file")" "$grader" "$passed" "$error" "$graders" "$scratch/out/trace.jsonl" >"$json"
# Like the real eval, leave the scratch folder read-only with a sealed folder.
mkdir -p "$scratch/sealed/home"
touch "$scratch/sealed/home/file"
chmod 000 "$scratch/sealed"
chmod 500 "$scratch"
CLAUDE
chmod +x "$dir/bin/claude"
mkdir "$dir/scratch"
export PATH="$dir/bin:$PATH" CALLS="$dir/calls" EVAL_RESULTS_DIR="$dir/results" SCRATCH="$dir/scratch"
export EVAL_CONCURRENCY=1

fail() { echo "  $1" >&2; exit 1; }
calls() { wc -l <"$CALLS" | tr -d ' '; }

names="$(grep -rh --include=case.yaml '^name: review-change/' "$evals" | awk '{ print $2 }' | sort)"
total="$(wc -l <<<"$names" | tr -d ' ')"
third="$(sed -n 3p <<<"$names")"
triggers="$(grep -rl --include=case.yaml should-trigger "$evals/review-change" | xargs awk '/^name:/ { print $2 }' | sort)"
timeout="$(sed -n 1p <<<"$triggers")"
turns="$(sed -n 2p <<<"$triggers")"
auth="$(sed -n 3p <<<"$triggers")"

# A usage limit on the third case stops the run before the other cases and
# before Opus, and fails it.
: >"$CALLS"
if out="$(LIMIT_AT="$third" "$runner" review-change 2>&1)"; then
  fail "a run stopped by the usage limit exited 0"
fi
[[ "$(calls)" == 3 ]] || fail "expected 3 calls before the limit stopped the run, got $(calls)"
grep -q "resets 7:50am" <<<"$out" || fail "the reset time isn't printed"
grep -q "== opus" <<<"$out" && fail "Opus ran after Sonnet hit the usage limit"
grep -q "not run yet" <<<"$out" || fail "the cases left aren't reported"

# The next run skips the two finished cases and runs the rest on both models.
# The graded timeout and turn limit count as loaded; the revoked login doesn't
# count, so the run fails and names it.
: >"$CALLS"
if out="$(TIMEOUT_AT="$timeout" TURNS_AT="$turns" AUTH_AT="$auth" "$runner" review-change 2>&1)"; then
  fail "a run with a revoked login exited 0"
fi
[[ "$(calls)" == $((total - 2 + total)) ]] ||
  fail "expected $((total - 2 + total)) calls on resume, got $(calls)"
grep -q "$auth: 1 run(s) failed to run: exit 1: Failed to authenticate" <<<"$out" ||
  fail "the revoked login isn't reported: $out"
grep -q "loaded before the first change in 7/7" <<<"$out" ||
  fail "the graded timeout and turn limit didn't count as loaded: $out"

# After logging in again, only the case that failed runs, on both models.
: >"$CALLS"
out="$("$runner" review-change 2>&1)" || fail "the run after logging in failed: $out"
[[ "$(calls)" == 2 ]] || fail "expected 2 calls after logging in, got $(calls)"
grep -q "PASS opus review-change/plain: loaded before the first change in 8/8" <<<"$out" ||
  fail "no passing summary after logging in: $out"

# Each run's trace is kept next to its result, and its scratch folder is gone.
grep -q "\"case\":\"$third\"" "$dir/results/sonnet/${third//\//__}/trace-1.jsonl" ||
  fail "the trace wasn't kept"
[[ -z "$(ls "$dir/scratch")" ]] || fail "scratch folders were left behind: $(ls "$dir/scratch")"
grep -q "Permission denied" <<<"$out" && fail "removing a scratch folder printed errors: $out"

# A run graded as not loaded passes when its trace shows the load, and one
# graded as loaded fails when only a subagent loaded the skill.
misgraded="$(sed -n 4p <<<"$triggers")"
subagent="$(sed -n 5p <<<"$triggers")"
: >"$CALLS"
out="$(EVAL_FRESH=1 EVAL_MODELS=sonnet MISGRADED_AT="$misgraded" SUBAGENT_AT="$subagent" \
  "$runner" "$misgraded" "$subagent" 2>&1)" && fail "a skill loaded only by a subagent passed: $out"
grep -q "missed: .*${subagent#*/plain/} (0/1)" <<<"$out" ||
  fail "a skill loaded only by a subagent counted as loaded: $out"
grep -q "missed: .*${misgraded#*/plain/}" <<<"$out" &&
  fail "a load the trace shows wasn't counted: $out"
grep -q '"evalPassed": false' "$dir/results/sonnet/${misgraded//\//__}/result.json" ||
  fail "the eval's grade wasn't kept as evalPassed"

# A near-miss where only a subagent loaded the skill isn't a false load either.
nearmiss="$(grep -rl --include=case.yaml near-miss "$evals/review-change" | head -1 | xargs awk '/^name:/ { print $2 }')"
: >"$CALLS"
out="$(EVAL_FRESH=1 EVAL_MODELS=sonnet SUBAGENT_AT="$nearmiss" "$runner" "$nearmiss" 2>&1)" ||
  fail "a near-miss loaded only by a subagent failed: $out"
grep -q "loaded in 0/1 near-misses" <<<"$out" ||
  fail "a near-miss loaded only by a subagent counted as loaded: $out"

# Saved results are graded again on each run, without running their cases.
saved="$dir/results/sonnet/${misgraded//\//__}/result.json"
node -e 'const fs = require("fs"), r = JSON.parse(fs.readFileSync(process.argv[1], "utf8"));
  const g = r.cases[0].arms.with[0].graders[0]; g.passed = false; delete g.evalPassed;
  r.cases[0].arms.with[0].passed = false; fs.writeFileSync(process.argv[1], JSON.stringify(r));' "$saved"
: >"$CALLS"
out="$(EVAL_MODELS=sonnet "$runner" "$misgraded" 2>&1)" || fail "a saved result wasn't graded again: $out"
[[ "$(calls)" == 0 ]] || fail "a saved result ran again instead of being graded again"
grep -q '"evalPassed": false' "$saved" || fail "the saved result's grade wasn't kept as evalPassed"

# A saved result whose case this checkout doesn't have, such as one from
# another branch or of a deleted case, is left alone.
gone="$dir/results/sonnet/other-skill__plain__gone"
cp -R "$dir/results/sonnet/${third//\//__}" "$gone"
node -e 'const fs = require("fs"), r = JSON.parse(fs.readFileSync(process.argv[1], "utf8"));
  r.cases[0].dir = "evals/other-skill/cases/plain/gone"; fs.writeFileSync(process.argv[1], JSON.stringify(r));' "$gone/result.json"
before="$(cat "$gone/result.json")"
: >"$CALLS"
out="$(EVAL_MODELS=sonnet "$runner" "$third" 2>&1)" || fail "a saved result without its case stopped the run: $out"
[[ "$(cat "$gone/result.json")" == "$before" ]] || fail "a saved result without its case changed"

# A case whose fingerprint changed runs again; the others don't.
echo stale >"$dir/results/sonnet/${third//\//__}/fingerprint"
: >"$CALLS"
EVAL_MODELS=sonnet "$runner" review-change >/dev/null 2>&1 || fail "the run after a change failed"
[[ "$(cat "$CALLS")" == "$third" ]] || fail "a changed case should run alone, ran: $(tr '\n' ' ' <"$CALLS")"

# A case name runs just that case, from saved results when it's done.
: >"$CALLS"
out="$(EVAL_MODELS=sonnet "$runner" "$third" 2>&1)" || fail "a run of one case failed: $out"
[[ "$(calls)" == 0 ]] || fail "a done case ran again when named"
grep -q "== sonnet: 0 of 1 cases to run" <<<"$out" || fail "a case name didn't pick one case: $out"

# EVAL_FRESH=1 runs everything again.
: >"$CALLS"
EVAL_FRESH=1 EVAL_MODELS=sonnet "$runner" review-change >/dev/null 2>&1 || fail "the fresh run failed"
[[ "$(calls)" == "$total" ]] || fail "EVAL_FRESH=1 made $(calls) calls, expected $total"

# A judge that hits the usage limit stops the run like any other limit, and
# its case runs again next time.
output="$(grep -rh --include=case.yaml '^name: review-change/output/' "$evals" | awk '{ print $2 }' | sort | head -1)"
: >"$CALLS"
out="$(EVAL_MODELS=sonnet JUDGE_LIMIT_AT="$output" EVAL_FRESH=1 "$runner" "$output" 2>&1)" &&
  fail "a run whose judge hit the usage limit exited 0"
grep -q "$output: 1 run(s) failed to run: grader threw: judge call failed" <<<"$out" ||
  fail "a run whose judge hit the usage limit was graded: $out"
: >"$CALLS"
EVAL_MODELS=sonnet "$runner" "$output" >/dev/null 2>&1 || fail "the run after the judge's limit failed"
[[ "$(calls)" == 1 ]] || fail "the case whose judge hit the limit didn't run again"

# A name with no cases fails without running anything.
: >"$CALLS"
"$runner" no-such-skill >/dev/null 2>&1 && fail "an unknown name exited 0"
[[ "$(calls)" == 0 ]] || fail "an unknown name started runs"
exit 0
