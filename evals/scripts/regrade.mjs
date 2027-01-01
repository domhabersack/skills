#!/usr/bin/env node
// Grades trigger cases again from the runs' saved traces, and writes the
// grades back into each result.json.
// Usage: node evals/scripts/regrade.mjs <result.json>...
//
// The eval reports "pattern not found in trace" for some long traces that the
// same pattern matches: the skill loaded first, and the run failed anyway. So
// the grader from the case's case.yaml runs here over each run's
// trace-<n>.jsonl, saved next to result.json by evals/run.sh. Only the main
// session's events count, in should-trigger and near-miss cases alike, so a
// subagent loading a skill is neither a hit nor a false one. A run without a
// saved trace keeps the eval's grade. Each changed grader keeps the eval's
// verdict as evalPassed.
//
// evals/run.sh runs this over every saved result on each run, so a change to
// these rules applies to old results without running their cases again.

import { existsSync, readFileSync, writeFileSync } from "node:fs";
import { basename, dirname, join } from "node:path";

for (const resultPath of process.argv.slice(2)) regrade(resultPath);

function regrade(resultPath) {
  const result = JSON.parse(readFileSync(resultPath, "utf8"));
  let changed = false;
  for (const evalCase of result.cases ?? []) {
    const name = evalCase.graders?.[0]?.name;
    if (name !== "loaded-before-first-change" && name !== "not-loaded") continue;
    // Branches share the saved results, so this one may not have the case.
    const caseYaml = join(evalCase.dir, "case.yaml");
    if (!existsSync(caseYaml)) continue;
    const grade = graderOf(caseYaml, name);
    evalCase.arms.with.forEach((run, index) => {
      const trace = join(dirname(resultPath), `trace-${index + 1}.jsonl`);
      const graded = run.graders?.find((g) => g.name === name);
      if (!graded || !existsSync(trace)) return;
      const passed = grade(mainSession(readFileSync(trace, "utf8")));
      if (passed === graded.passed) return;
      graded.evalPassed ??= graded.passed;
      graded.passed = passed;
      graded.explanation = `${passed ? "passed" : "failed"} on ${basename(trace)} by regrade.mjs`;
      run.passed = run.graders.every((g) => g.passed);
      changed = true;
    });
  }
  if (changed) writeFileSync(resultPath, `${JSON.stringify(result, null, 2)}\n`);
}

// The generated case.yaml has each value on one line, single-quoted. A
// should-trigger case's regex must match the trace; a near-miss passes when
// no Skill call's input matches its input_match.
function graderOf(caseYaml, name) {
  const yaml = readFileSync(caseYaml, "utf8");
  const quoted = (key) => {
    const value = yaml.match(new RegExp(`^ {4}${key}: '(.*)'$`, "m"));
    if (!value) throw new Error(`no ${key} in ${caseYaml}`);
    return value[1].replaceAll("''", "'");
  };
  const flags = yaml.match(/^ {4}flags: (\w+)$/m)?.[1] ?? "";
  if (name === "loaded-before-first-change") {
    const pattern = new RegExp(quoted("pattern"), flags);
    return (trace) => pattern.test(trace);
  }
  const input = new RegExp(quoted("input_match"));
  return (trace) =>
    !trace
      .split("\n")
      .filter(Boolean)
      .flatMap((line) => JSON.parse(line).message?.content ?? [])
      .some((block) => block?.type === "tool_use" && block.name === "Skill" && input.test(JSON.stringify(block.input)));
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
