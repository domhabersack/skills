// Shared rules for reading `claude plugin eval --json` runs.
//
// A run with an `error` ended abnormally. Most such runs say nothing about the
// skill, such as one stopped by a usage limit. A run that hit its case's
// timeout_seconds is the exception when the eval still graded it: the trigger
// cases with a timeout use it to stop work that happens after the skill loads,
// so the trace up to the timeout is the result.

export function counts(run) {
  if (!run.error) return true;
  return /^timed out\b/.test(run.error) && graded(run);
}

function graded(run) {
  return (
    Array.isArray(run.graders) &&
    run.graders.length > 0 &&
    run.graders.every((grader) => typeof grader.passed === "boolean")
  );
}

export function hitUsageLimit(run) {
  return /hit your .*limit/i.test(run.error ?? "");
}
