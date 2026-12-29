# Intent: Require a local eval run before merging skill and agent changes

Issue: #28 · Author: @domhabersack · Status: approved

## Problem

A change to a skill or agent can merge without its evals having run. `CLAUDE.md` asks for them, but nothing records whether they ran, and nothing blocks the merge if they didn't.

#11 added the pieces for this, and they don't work in this repository yet. `.claude/before-merging` holds `evals/run.sh <skill or agent>...`. `verify-local.sh` refuses a command with a placeholder, so every run here posts a failed `local-verification`, and `/babysit-pr` can never call a PR ready.

## Proposed outcome

- On a PR that changes a skill or agent, local verification runs that skill's or agent's evals and no others. On any other PR it passes in seconds without a model run.
- A run stopped by a usage limit carries on where it stopped when it is run again.
- GitHub blocks a merge into `main` until `local-verification` succeeded on the PR's latest commit.
- A person still decides when evals run.

## Affected users and systems

- The owner, who starts the runs, and `/babysit-pr`, which asks for them.
- `evals/`, `.claude/before-merging`, `CLAUDE.md` and the README's Evals section.
- The `Default` ruleset on `main`, which only a repository admin can change.

## Constraints

- The evals run on this machine, on the Claude subscription, not in GitHub Actions with a paid API key.
- Which evals run is decided by a script, not a model.
- `CLAUDE.md`: a person decides when evals run.
- `verify-local.sh` runs commands in a temporary worktree and deletes it afterwards.

## Open questions

1. How does the unattended loop (#14) get the owner's consent to run evals?
2. Does a change to one skill need other skills' evals too, since skills compete for the same prompts?
3. How do PRs merge that `verify-local.sh` refuses to run, such as Dependabot's?
