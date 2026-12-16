#!/usr/bin/env node
// Says whether a case's saved result can be kept, for evals/run.sh to resume.
// Usage: node evals/scripts/case-status.mjs <result.json>
//
// Prints one line:
//   done       every run counts (see runs.mjs), so the case needn't run again
//   limit ...  a run stopped on the usage limit; the rest of the line is its
//              error, which names the reset time
//   retry      no result, or a run that doesn't count for another reason

import { readFileSync } from "node:fs";
import { counts, failure, hitUsageLimit } from "./runs.mjs";

let result;
try {
  result = JSON.parse(readFileSync(process.argv[2], "utf8"));
} catch {
  console.log("retry");
  process.exit(0);
}

const runs = result.cases.flatMap((evalCase) => evalCase.arms.with);
const limited = runs.find(hitUsageLimit);
if (limited) console.log(`limit ${failure(limited)}`);
else if (runs.length > 0 && runs.every(counts)) console.log("done");
else console.log("retry");
