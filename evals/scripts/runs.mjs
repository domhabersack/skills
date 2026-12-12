// Shared rules for reading `claude plugin eval --json` runs.
//
// A run with an `error` ended abnormally. A run that reached its case's
// max_turns or timeout_seconds was stopped on purpose, since whether the skill
// loaded is settled early and the rest only costs usage, so its grades count
// when the eval graded it. Any other error, such as a usage limit or a revoked
// login, says nothing about the skill, even if part of the run was graded.

export function counts(run) {
  if (!run.error) return true;
  const stopped =
    /^timed out\b/.test(run.error) ||
    /Reached maximum number of turns/.test(run.error);
  return stopped && graded(run);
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
