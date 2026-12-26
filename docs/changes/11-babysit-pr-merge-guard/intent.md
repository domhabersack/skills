# Intent: Babysit a PR to merge, without passing the merge gate

Issue: #11 · Author: @domhabersack · Status: approved

## Problem

Once a pull request is open, nothing in the pipeline gets it from "open" to "ready for the owner". Unresolved review comments and failing checks wait for someone to notice them. Playbook Stage 5a, step 4 ("babysit the PR to merge") has no skill or agent behind it. Nothing in the repo sets `pr:needs-review` or `pr:changes-requested`, although `skills/adopt-ai-sdlc/scripts/labels.sh:22-23` creates both labels.

Some checks must pass before a merge but are too costly for GitHub Actions. This repo's model-graded evals would need a paid API key there, but run on the Claude subscription locally. `skills/adopt-ai-sdlc/SKILL.md:97` names a required `local-verification` status, but no script posts it, so branch protection can't require it.

Nothing technical stops an agent from merging or approving its own work today. The playbook principle is that "the agent may act up to the production gate and cannot pass it".

## Proposed outcome

- The owner runs `/babysit-pr` on a PR. Comments from people with write access get fixed and their threads resolved, and failing checks get fixed. The PR ends green and waits only on the owner's approval.
- Before calling the PR ready, `/babysit-pr` asks the owner whether to run the repo's `Before merging:` checks locally. A `local-verification` status on the head SHA records the result, so branch protection can require it.
- The agent doing this work can't merge, approve, push to the default branch, or force-push outside `agent/*`, even if it tries.
- The linked issue's `pr:*` label shows whether the PR waits on the owner or on the agent.

## Affected users and systems

- Repo owners who run `/babysit-pr` or `verify-local.sh` by hand, and later the work-issues loop (#14).
- New: `skills/babysit-pr/`, `agents/pr-babysitter.md`, and `check-protection.sh`, which checks the GitHub rulesets that hold the owner's gate. README tables, `.claude-plugin/plugin.json`, and evals.
- GitHub: PR threads, the commit status `local-verification`, and labels on the linked issue.

## Constraints

- `CLAUDE.md`: `evals/run.sh` runs only when a person decides, so local verification needs the owner's yes.
- `engineering-standards`: one concern per PR. The plugin-wide hard-rule hooks from #11 move to their own issue.
- The work never merges, approves, or pushes to the default branch. Branch protection remains the real gate.
- No model may run inside `verify-local.sh`, because its result has to be deterministic.

## Open questions

All settled during grilling; see spec.md Decisions.
