#!/usr/bin/env node
// Grades a trigger case's loaded-before-first-change grader again from the
// runs' saved traces, and writes the grades back into result.json.
// Usage: node evals/scripts/regrade.mjs <result.json>
//
// The eval reports "pattern not found in trace" for some long traces that the
// same pattern matches: the skill loaded first, and the run failed anyway. So
// the pattern from the case's case.yaml runs here over each run's
// trace-<n>.jsonl, saved next to result.json by evals/run.sh. Only the main
// session's events count, so a subagent loading a skill isn't a load. A run
// without a saved trace keeps the eval's grade. Each changed grader keeps the
// eval's verdict as evalPassed.

import { existsSync, readFileSync, writeFileSync } from "node:fs";
import { basename, dirname, join } from "node:path";

const grader = "loaded-before-first-change";
const resultPath = process.argv[2];
const result = JSON.parse(readFileSync(resultPath, "utf8"));
let changed = false;

for (const evalCase of result.cases ?? []) {
  if (evalCase.graders?.[0]?.name !== grader) continue;
  const pattern = patternOf(join(evalCase.dir, "case.yaml"));
  evalCase.arms.with.forEach((run, index) => {
    const trace = join(dirname(resultPath), `trace-${index + 1}.jsonl`);
    const graded = run.graders?.find((g) => g.name === grader);
    if (!graded || !existsSync(trace)) return;
    const passed = pattern.test(mainSession(readFileSync(trace, "utf8")));
    if (passed === graded.passed) return;
    graded.evalPassed ??= graded.passed;
    graded.passed = passed;
    graded.explanation = `${passed ? "matched" : "not found"} in ${basename(trace)} by regrade.mjs`;
    run.passed = run.graders.every((g) => g.passed);
    changed = true;
  });
}

if (changed) writeFileSync(resultPath, `${JSON.stringify(result, null, 2)}\n`);

// The generated case.yaml has the pattern on one line, single-quoted.
function patternOf(caseYaml) {
  const yaml = readFileSync(caseYaml, "utf8");
  const quoted = yaml.match(/^ {4}pattern: '(.*)'$/m);
  if (!quoted) throw new Error(`no pattern in ${caseYaml}`);
  const flags = yaml.match(/^ {4}flags: (\w+)$/m)?.[1] ?? "";
  return new RegExp(quoted[1].replaceAll("''", "'"), flags);
}

// The trace's lines from the main session, without its subagents' events.
function mainSession(trace) {
  return trace
    .split("\n")
    .filter((line) => {
      try {
        return JSON.parse(line).parent_tool_use_id == null;
      } catch {
        return false;
      }
    })
    .join("\n");
}
