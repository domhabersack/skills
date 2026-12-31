# Plan: Require a local eval run before merging skill and agent changes

Issue: #28 · Author: @domhabersack · Status: draft

## Files that change

- `evals/changed.sh` (new)
- `evals/run-changed.sh` (new)
- `tests/evals/changed.test.sh` (new)
- `tests/evals/run-changed.test.sh` (new)
- `tests/babysit-pr/verify-local.test.sh`
- `.claude/before-merging`
- `CLAUDE.md`
- `README.md`

## Order of work

1. Print the skills and agents a diff affects (R1 to R3).
   - Test first: `tests/evals/changed.test.sh`, one case per rule in R1 to R3
   - Files: `evals/changed.sh`, `tests/evals/changed.test.sh`
   - Example to copy: `tests/evals/run.test.sh:1` (a throwaway folder and a `fail` helper)
   - Conventions: macOS bash 3.2, so an empty array needs care under `set -u`; Conventional Commits
   - Commit: `feat(evals): print the skills and agents a diff affects`
2. Run the evals of only those (R4 to R6).
   - Test first: `tests/evals/run-changed.test.sh`: names and exit code passed on, no names, a failing `changed.sh`, results from a linked worktree, and `EVAL_RESULTS_DIR` already set
   - Files: `evals/run-changed.sh`, `tests/evals/run-changed.test.sh`
   - Example to copy: `tests/evals/run.test.sh:14` (a fake command that logs its arguments)
   - Conventions: as in step 1
   - Commit: `feat(evals): run the evals of what a diff changes`
3. Use it as this repository's before-merge command (R7).
   - Test first: `tests/babysit-pr/verify-local.test.sh` "this repository's .claude/before-merging", which expected the placeholder to fail, now expects `--list` to show the new command
   - Files: `.claude/before-merging`, `CLAUDE.md` (the `Before merging:` item, and the two new tests in the sample output), `tests/babysit-pr/verify-local.test.sh`
   - Example to copy: none: one line
   - Conventions: `CLAUDE.md` says to keep the file and the item in step
   - Commit: `feat(evals): verify PRs with the evals they affect`
4. Describe it in the README (R8).
   - Test first: none: no behavior change
   - Files: `README.md`
   - Example to copy: `README.md:84` (how to run `verify-local.sh --list`)
   - Conventions: plain, specific sentences
   - Commit: `docs: say that a merge needs the evals to have run`
5. After the merge, the owner makes `local-verification` a required check (R10), and the first PR that changes one skill proves the last criterion in a comment on #28.
   - Test first: none: a repository setting
   - Files: none
   - Commit: none

`skills/` and `agents/` don't change, so this needs no eval run and no version bump.

## Risks

- `run.sh` might treat results from another folder as stale, so a run from a temporary worktree would never resume. Unlikely: its fingerprint uses relative paths. Checked before the PR, by running `run.sh` from a temporary worktree against saved results: it should have no case left to run.
- `changed.sh` could miss a path, so a change merges without its evals. The test has a case for each rule.

## Proof

- `changed.sh` names → `tests/evals/changed.test.sh`
- `run-changed.sh` → `tests/evals/run-changed.test.sh`
- No evals on this branch → `evals/run-changed.sh origin/main`, output in the PR
- Tests and lint → output in the PR
- First PR that changes one skill → a comment on #28, after the merge
