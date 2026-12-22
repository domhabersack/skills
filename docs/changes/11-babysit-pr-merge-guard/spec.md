# Spec: Babysit a PR to merge, without passing the merge gate

Issue: #11 · Author: @domhabersack · Status: approved

## Requirements

### `/babysit-pr [#n]`

1. `/babysit-pr #n` works on PR `n` in the current repository. Without an argument, it works on the PR for the current branch, and stops with a message if that branch has none.
2. It acts only on comments and reviews whose author has `write` or `admin` permission on the repository (`gh api repos/{owner}/{repo}/collaborators/<login>/permission`), and on `review-change` verdict comments. It lists other unresolved comments in its report as "not acted on" and never changes code because of them.
3. For each comment it acts on, it pushes a fix, replies in the thread with the fix's commit SHA, and resolves the thread. If it disagrees with a comment or can't tell what it asks for, it replies with its reasoning, leaves the thread open, and reports the thread as needing the owner.
4. It fixes failing checks on the PR, pushes, and waits for the checks to finish before the next round.
5. It stops without reaching green when the same check or thread is still failing after 3 fix attempts, or when only threads needing the owner remain. Then it adds `agent:blocked` to the linked issue if that label exists, and reports what is left.
6. Once all checks pass and every thread is resolved or reported, it shows the owner the `Before merging:` commands and asks whether to run `verify-local.sh` now. On yes, it runs the script. On no, it ends with "waiting on local verification" and the command to run. It never calls the PR ready while the head SHA lacks a `local-verification` status of `success`.
7. Labels on the linked issue, each set only if the label exists in the repository. The linked issue is the `<n>` in an `agent/<n>-*` head branch, or else the PR body's `Refs: #n`, `Closes #n`, or `Fixes #n`.
   - When the PR has a "Request changes" review from a write-access user: add `pr:changes-requested` and remove `pr:needs-review`.
   - When a run ends ready (checks green, threads handled, `local-verification` is `success`): add `pr:needs-review` and remove `pr:changes-requested`, even if neither label was there before.
   - It changes no other labels, except `agent:blocked` (R5).
8. It never merges, approves, pushes to the default branch, or opens a PR.

### `agents/pr-babysitter.md`

9. The agent carries out the fix loop (R2–R5) with `model: sonnet` and `effort: medium`. Its instructions say it never merges, approves, pushes to the default branch, or force-pushes outside `agent/*`, and that a refusal from GitHub is the end of that path: it reports it and doesn't look for another way.

### `check-protection.sh`

10. `skills/babysit-pr/scripts/check-protection.sh <owner/repo>` decides whether the agent may run. `/babysit-pr` runs it before it hands the PR to `pr-babysitter`, and stops with its message unless it exits 0. It reads only GitHub's API, with the `gh` account the session uses, which is the account the agent pushes and comments as. It exits 0 only when all of these hold, and otherwise exits 1 and names each one that doesn't:
    - The default branch's active rules (`gh api repos/<o>/<r>/rules/branches/<default>`) include a `pull_request` rule with at least one required approving review and `require_code_owner_review` on, a `non_fast_forward` rule, and a `deletion` rule.
    - The `gh` account can't bypass any ruleset that supplies those rules: its `current_user_can_bypass` is `never`.
    - The default branch has a `CODEOWNERS` file (`.github/`, the root, or `docs/`) whose rule for `*` names at least one owner and doesn't name the `gh` account.
    - Auto-merge is off for the repository (`allow_auto_merge` is false), so an owner's approval doesn't merge on the agent's behalf.
    - If an API call fails, or a response doesn't have the shape it expects, it exits 1 and says so.
11. The README says that GitHub enforces the owner's gate and lists the settings `check-protection.sh` requires, as steps a repository admin can follow: a ruleset on the default branch with those rules and no bypass for the agent's account, a `CODEOWNERS` file, and auto-merge off. It says that the agent needs its own GitHub account, because rulesets can't tell an agent that uses the owner's token from the owner, and that a ruleset on every branch except `agent/**` blocking force-pushes is recommended but not checked.

### `verify-local.sh <pr>`

12. The script is deterministic, with no model in it. It lives at `skills/babysit-pr/scripts/verify-local.sh`.
13. It refuses, posting no status and exiting non-zero with the reason, when the PR's head repository is not the base repository or the PR author lacks `write`/`admin` permission.
14. It reads the `Before merging:` commands from `CLAUDE.md` on the PR's base branch, never from the head. The command of each top-level list item is its first inline code span, read after the `Before merging:` line inside the `## Verifying your work` section, up to the next heading.
15. If the head SHA already has a `local-verification` status of `success`, it prints that and exits 0 without running anything.
16. If any command contains a `<...>` placeholder, it posts `failure` with "placeholder in Before merging command: <command>" and runs nothing.
17. If there are no `Before merging:` commands, it posts `success` with "no before-merge checks".
18. Otherwise it runs the commands in order, in a temporary worktree at the PR's head SHA, and removes the worktree afterwards. It posts `local-verification` on the head SHA: `success` if every command exits 0, otherwise `failure` naming the first failing command. Each description is one line.
19. It posts one PR comment with the commands, their exit codes, and the last 50 lines of each command's output in a collapsed `<details>` block.
20. Owners can run it by hand on their own PRs. The README shows how.

### Shipping

21. README skill and agent table rows, trigger evals for `babysit-pr` (with "watch my PR" style near-misses that belong to the built-in `/steward`), output eval cases for `pr-babysitter`, and a minor `version` bump in `.claude-plugin/plugin.json`.

## Design

- **Files (new):** `skills/babysit-pr/SKILL.md`, `skills/babysit-pr/scripts/verify-local.sh`, `skills/babysit-pr/scripts/pr-labels.sh`, `skills/babysit-pr/scripts/check-protection.sh`, `agents/pr-babysitter.md`, `tests/babysit-pr/verify-local.test.sh`, `tests/babysit-pr/check-protection.test.sh`, `tests/babysit-pr/pr-labels.test.sh`, `evals/babysit-pr/queries.json`, `evals/pr-babysitter/output/<case>/`. Changed: `README.md`, `.claude-plugin/plugin.json`.
- **Scripts layout:** `skills/<name>/scripts/*.sh`, tested in `tests/<skill>/<script>.test.sh`, the convention of all 3 existing scripts. `tests/run.sh:9-16` picks up any `*.test.sh`.
- **Fake `gh` in tests:** copy `tests/grill/spec-labels.test.sh:11-23`, a heredoc stub in `$dir/bin` on `PATH` that logs calls and rejects unknown subcommands. `verify-local.test.sh` stubs `gh pr view`, `gh api .../statuses`, `gh api .../collaborators/.../permission`, and `gh pr comment`, and runs against a throwaway git repo whose `CLAUDE.md` holds fixture commands.
- **Labels:** `pr-labels.sh <owner/repo> <issue> changes-requested|needs-review|blocked`, modeled on `skills/grill/scripts/spec-labels.sh`. It only touches labels that exist.
- **Status posting:** the same call as `skills/review-change/SKILL.md:111-118`: `gh api repos/{owner}/{repo}/statuses/<sha>` with context `local-verification`.
- **Split of work:** the skill (main session) finds the PR and linked issue, handles labels, delegates the fix loop to `pr-babysitter`, asks the owner about local verification, and runs `verify-local.sh`. The agent can't ask the owner, so the question stays in the skill.

## Acceptance criteria

- [ ] `check-protection.sh` exits 0 for a repository with every setting R10 requires, and exits 1 naming the setting for each one missing: no ruleset on the default branch, no `pull_request` rule, zero required approvals, code-owner review off, force-pushes allowed, deletion allowed, a bypass for the `gh` account (`always` or `pull_requests_only`), no `CODEOWNERS`, a `CODEOWNERS` that names the `gh` account or no one for `*`, auto-merge on, and a failed API call.
      Verified by: `tests/babysit-pr/check-protection.test.sh`, with a fake `gh`, one case per setting; `tests/run.sh` prints `PASS tests/babysit-pr/check-protection.test.sh`
- [ ] On a scratch repository with the ruleset, `CODEOWNERS` and auto-merge off, `check-protection.sh` exits 0, and `gh pr merge` and `gh pr review --approve` run as the agent's account fail with GitHub's refusal. With the ruleset turned off, `check-protection.sh` exits 1 and `/babysit-pr` stops before handing the PR to the agent.
      Verified by: a manual run on a scratch repository, with the commands' output and `gh pr view <n> --json state,reviews` showing the PR open and unapproved
- [ ] `verify-local.sh` passes unit tests with a fake `gh` for: all commands passing (posts `success`), one failing (posts `failure` naming it), no `Before merging:` commands (posts `success` "no before-merge checks"), a SHA that already has `success` (runs nothing, posts nothing), a placeholder command (posts `failure`, runs nothing), a fork PR and a non-write author (refuses, posts nothing), and a head `CLAUDE.md` that differs from base (runs the base commands).
      Verified by: `tests/babysit-pr/verify-local.test.sh`; `tests/run.sh` prints `PASS tests/babysit-pr/verify-local.test.sh`
- [ ] `pr-labels.sh` makes the moves in R7 and R5 and skips labels that don't exist.
      Verified by: `tests/babysit-pr/pr-labels.test.sh`; `tests/run.sh` prints `PASS tests/babysit-pr/pr-labels.test.sh`
- [ ] On a test PR with one write-access review comment, one comment from a non-write account, and a failing lint check, `/babysit-pr` ends with checks green, the write-access thread replied to with a SHA and resolved, the other comment listed as "not acted on" and untouched, and the PR not merged.
      Verified by: a manual run on a scratch PR; `gh pr view <n> --json state,statusCheckRollup,reviewThreads` shows `OPEN`, all checks `SUCCESS`, and the thread resolved
- [ ] When `/babysit-pr` reaches the local-verification step, it asks before running, and on "no" it ends with "waiting on local verification" without posting a status.
      Verified by: the same manual run, answering no; `gh api repos/{owner}/{repo}/commits/<sha>/statuses` has no `local-verification`
- [ ] Run by hand on a PR in a repo whose `CLAUDE.md` has a passing fixture `Before merging:` command, `verify-local.sh` posts `local-verification` `success` on the head SHA and a PR comment with the output.
      Verified by: the manual run; the PR's checks list shows `local-verification` for the head SHA
- [ ] `babysit-pr` trigger evals pass on Sonnet and Opus, and `pr-babysitter` output evals pass.
      Verified by: `evals/run.sh babysit-pr pr-babysitter`, run by the owner, ends in `PASS` lines for both models
- [ ] `tests/run.sh`, `claude plugin validate .`, and `mise exec -- npx skills add . --list` pass, the last finding 7 skills.
      Verified by: their output as in `CLAUDE.md` "Verifying your work"

## Out of scope

- Creating the ruleset, `CODEOWNERS` or the auto-merge setting. `check-protection.sh` only reads them; #28 and `adopt-ai-sdlc` set them up.
- Plugin-level hard-rule hooks (`hooks/hooks.json`, `guard-hard-rules.sh`: `rm`, `--no-verify`, force-push for every session, `.env` reads). They move to a new issue.
- Running this repo's evals through `verify-local.sh`. The `CLAUDE.md` command still has a placeholder, and #28 replaces it with `evals/run-changed.sh`. #11's acceptance criterion about it moves to #28.
- Adding `local-verification` as a required check in the ruleset. The owner does that (#28).
- Opening PRs and setting `build:*` or `plan:*` labels (#12, #13).
- Getting the owner's consent for local verification in the unattended loop (#14).

## Concerns

- **Nothing local stops an attempt:** with no hook, the agent's instructions are the only thing between it and `gh pr merge`; GitHub refuses the attempt. A refusal costs one API call and shows up in the agent's report.
- **Agent identity:** the rules bind the agent only when it uses its own GitHub account. If someone runs it with the owner's admin token, `current_user_can_bypass` reports the owner's bypass and `check-protection.sh` refuses, which is the intended outcome.
- **What the API shows:** `rules/branches/<branch>` is readable with read access, but classic branch protection needs admin to read, so a repository protected only by classic branch protection is reported as unprotected. The plan's first step confirms that `current_user_can_bypass` appears in `gh api repos/<o>/<r>/rulesets/<id>` for a non-admin account. If it doesn't, the spec goes back to draft.
- **Plans:** rulesets on private repositories need GitHub Pro, Team or Enterprise. On a free private repository, `/babysit-pr` refuses.
- **This repository:** `/babysit-pr` refuses on `domhabersack/skills` until its default branch has the ruleset, `CODEOWNERS` and auto-merge off. #28 sets up the ruleset; until then the owner can follow the README by hand.
- **Force-push outside `agent/*`:** R8 holds through the agent's instructions and the recommended ruleset, but `check-protection.sh` doesn't check it.
- **Unattended loop vs. consent:** #28 expects the loop to run the evals unattended, but R6 and `CLAUDE.md` require a person's yes. #14 and #28 must settle how the loop gets consent, for example a standing opt-in recorded by the owner.
- **Output in a public comment:** R19 posts command output to the PR. A `Before merging:` command that prints secrets would leak them. The commands come from the base `CLAUDE.md`, which the owner controls.

## Decisions

- **Scope:** this spec covers `/babysit-pr`, `pr-babysitter`, `check-protection.sh`, and `verify-local.sh`. The plugin-wide hard-rule hooks get their own issue, because they apply to every session, don't depend on babysitting, and `engineering-standards` asks for one concern per PR. (Rejected: three separate issues, because babysitting can't finish without `verify-local.sh`.)
- **Local verification needs the owner's yes:** `/babysit-pr` asks before running `verify-local.sh` (R6), to keep `CLAUDE.md`'s rule that a person decides when the evals run. (Rejected: running automatically and amending `CLAUDE.md`.)
- **Write-access trust:** the agent acts only on comments from write/admin users and `review-change` verdicts (R2), because any GitHub user's comment would otherwise be a prompt-injection path into an agent that pushes code. (Rejected: owner only, which ignores teammates.)
- **Threads:** fix, reply with the SHA, then resolve. On disagreement, reply and leave the thread open (R3). Resolving is reversible, and the reply shows what changed.
- **Giving up:** after 3 attempts with no progress on the same failure, or when only threads needing the owner remain (R5). This bounds usage and avoids thrashing on flaky checks. (Rejected: a fixed total cap, which can give up on a PR that is improving.)
- **Labels:** `/babysit-pr` owns both `pr:*` labels in both directions, including adding `pr:needs-review` when none was there (R7), because nothing else in the pipeline sets it yet. (Rejected: only swapping a label that is already present.)
- **Owner's gate (revised after five reviews):** GitHub rulesets enforce it, and `check-protection.sh` refuses to start the agent unless they are in place (R10, R11). There is no local hook. Five review rounds each found new ways past a command-text guard, first a list of known forms, then an allowlist parser, then a plain-command rule, because no text guard sees a file the agent writes and another program reads, or `curl`. Rulesets are enforced on GitHub's side, whatever the spelling, and the check makes a missing ruleset a refusal instead of a leak. (Rejected: the plain-command guard; a 20-line hook as an early warning; fixing each finding in the parser.)
- **Placeholders:** a `<...>` placeholder in a command fails the run (R16), so the script never runs a guess. The this-repo eval criterion moves to #28.
- **Untrusted PRs:** refuse fork PRs and non-write authors, and read commands from the base `CLAUDE.md` (R13, R14), so nobody's code runs on the owner's machine unvetted, and a PR can't weaken its own gate. (Rejected: reading the head `CLAUDE.md`.)
- **Overlap with the built-in `/steward`:** build `/babysit-pr` anyway, with a description scoped to the pipeline (labels, the trust rule, `local-verification`, the protection check). The trigger evals include near-misses. `/steward` is user-typed only, so the loop (#14) couldn't call it. (Rejected: wrapping `/steward`.)
- **Defaults taken without asking:** the PR comment shows the last 50 lines per command in `<details>` (R19), and without an argument `/babysit-pr` uses the current branch's PR (R1). The scripts live under `skills/babysit-pr/scripts/` per the repo's script convention, not at a root `scripts/` as in #11.
- **Risk: high (confirmed by the owner).** The change adds the check that decides whether an agent may act on a PR, runs PR code on the owner's machine, posts a status that branch protection will require, and creates a new public command. No existing tests cover any of it.
