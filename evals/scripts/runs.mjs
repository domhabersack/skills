// Shared rules for reading `claude plugin eval --json` runs.
//
// A run with an `error` ended abnormally. A run that reached its case's
// max_turns or timeout_seconds was stopped on purpose, since whether the skill
// loaded is settled early and the rest only costs usage, so its grades count
// when the eval graded it. Any other error, such as a usage limit or a revoked
// login, says nothing about the skill, even if part of the run was graded.
//
// A grader can fail on its own error too, such as an llm judge that hit the
// usage limit. The eval records it as a failed grade with an explanation that
// starts "grader threw", and leaves the run's error empty. Such a run doesn't
// count either, since that grade says nothing about the output.

export function counts(run) {
  if (threw(run)) return false;
  if (!run.error) return true;
  const stopped =
    /^timed out\b/.test(run.error) ||
    /Reached maximum number of turns/.test(run.error);
  return stopped && graded(run);
}

// Why a run doesn't count: its error, or the error a grader threw.
export function failure(run) {
  return run.error ?? threw(run)?.explanation;
}

export function hitUsageLimit(run) {
  return /hit your .*limit/i.test(failure(run) ?? "");
}

function threw(run) {
  return (run.graders ?? []).find((grader) =>
    /^grader threw\b/.test(grader.explanation ?? ""),
  );
}

function graded(run) {
  return (
    Array.isArray(run.graders) &&
    run.graders.length > 0 &&
    run.graders.every((grader) => typeof grader.passed === "boolean")
  );
}
