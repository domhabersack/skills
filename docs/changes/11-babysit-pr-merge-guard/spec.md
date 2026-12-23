# Spec: Babysit a PR to merge, without passing the merge gate

Issue: #11 · Author: @domhabersack · Status: approved

## Requirements

### `/babysit-pr [#n]`

1. `/babysit-pr #n` works on PR `n` in the current repository. Without an argument, it works on the PR for the current branch, and stops with a message if that branch has none.
2. It acts only on comments and reviews whose author has `write` or `admin` permission on the repository (`gh api repos/{owner}/{repo}/collaborators/<login>/permission`), and on `review-change` verdict comments. It lists other unresolved comments in its report as "not acted on" and never changes code because of them.
3. For each comment it acts on, it pushes a fix, replies in the thread with the fix's commit SHA, and resolves the thread. If it disagrees with a comment or can't tell what it asks for, it replies with its reasoning, leaves the thread open, and reports the thread as needing the owner.
4. It fixes failing checks on the PR, pushes, and waits for the checks to finish before the next round.
5. It stops without reaching green when the same check or thread is still failing after 3 fix attempts, or when only threads needing the owner remain. Then it adds `agent:blocked` to the linked issue if that label exists, and reports what is left.
6. Once all checks pass and every thread is resolved or reported, it shows the owner the `Before merging:` commands and asks whether to run `verify-local.sh` now. On yes, it runs the script. On no, it ends with "waiting on local verification" and the command to run. It never calls the PR ready while the head SHA lacks a `local-verification` status of `success` posted by the `gh` account the session uses.
7. Labels on the linked issue, each set only if the label exists in the repository. The linked issue is the `<n>` in an `agent/<n>-*` head branch, or else the PR body's `Refs: #n`, `Closes #n`, or `Fixes #n`.
   - When the PR has a "Request changes" review from a write-access user: add `pr:changes-requested` and remove `pr:needs-review`.
   - When a run ends ready (checks green, threads handled, `local-verification` is `success`): add `pr:needs-review` and remove `pr:changes-requested`, even if neither label was there before.
   - It changes no other labels, except `agent:blocked` (R5).
8. It never merges, approves, pushes to the default branch, or opens a PR.

### `agents/pr-babysitter.md`

9. The agent carries out the fix loop (R2–R5) with `model: sonnet` and `effort: medium`. Its instructions say it never merges, approves, pushes to the default branch, or force-pushes outside `agent/*`, and that a refusal from GitHub is the end of that path: it reports it and doesn't look for another way.

### `check-protection.sh`

10. `skills/babysit-pr/scripts/check-protection.sh <owner/repo> <base branch>` decides whether the agent may run. `/babysit-pr` runs it from the root of the clone, with the PR's base branch, just before it hands the PR to `pr-babysitter`. If it refuses, the skill shows its message, adds `agent:blocked` to the linked issue if that label exists, and stops before delegating. It reads GitHub's API with the `gh` account the session uses, the clone's git settings and `gh`'s login list, and changes nothing. The base branch is URL-encoded wherever it goes into an API path or a `ref`. It exits 0 only when all of these hold, and otherwise exits 1 and names each one that doesn't:
    - The base branch's active rules (`gh api repos/<o>/<r>/rules/branches/<base>`) include a `pull_request` rule with at least one required approving review, `require_code_owner_review` on, and `dismiss_stale_reviews_on_push` on, so no approval given before a later push counts, whoever pushed it (`require_last_push_approval` alone doesn't dismiss the owner's earlier approval); plus a `non_fast_forward` rule and a `deletion` rule.
    - The `gh` account can't bypass any ruleset that supplies those rules (its `current_user_can_bypass` is `never`), and its role on the repository is exactly `write` (`role_name` in `gh api repos/<o>/<r>/collaborators/<login>/permission`), since `admin`, `maintain` or a custom role can change rulesets or settings the check relies on.
    - The base branch has a `CODEOWNERS` file (the first of `.github/`, the root, and `docs/` that exists), and:
      - a catch-all rule (`*`, `**` or `/**`) exists, so every file has an owner;
      - every rule names at least one owner, and none names the `gh` account;
      - every owner is a user, or a team the `gh` account isn't a member of (`gh api orgs/<org>/teams/<team>/memberships/<login>` returns 404); an email owner is refused, because the check can't tell whose it is;
      - `gh api repos/<o>/<r>/codeowners/errors?ref=<base>` reports no errors, so GitHub doesn't ignore an owner (for example one without write access).
      Lines are read with CRLF or LF endings, and with comments and blank lines skipped.
    - Auto-merge is off for the repository (`allow_auto_merge` is false), so an owner's approval doesn't merge on the agent's behalf.
    - As far as a local check can tell, the agent can only act as the `gh` account. This is best-effort: R11's isolation rule is what holds, because git and `gh` have more ways to pick up credentials than any check can list.
      - `gh auth status` lists exactly one github.com account, which covers a `GH_TOKEN` or `GITHUB_TOKEN` shadowing a stored login.
      - For an SSH `origin` (`git@github.com:` or `ssh://git@github.com/`), `ssh -T git@github.com` greets the `gh` account.
      - For an HTTPS `origin`, every credential helper git would use for the push URL (`git config --get-urlmatch --get-all credential.helper <push URL>`, after the last empty value) is `gh auth git-credential`; no `http.extraHeader` applies to the push URL; and `~/.netrc` has no `github.com` entry.
      - Any other remote, or none, or a greeting it can't read, is a refusal. A message that shows the remote leaves out any credentials in its URL.
    - If an API call fails for any reason other than a 404 on a `CODEOWNERS` location or a team membership, or a response or any value the check reads doesn't have the type it expects (booleans, numbers, strings, and error entries with a string message), it exits 1 and says it couldn't read that setting.
11. The README says that GitHub enforces the owner's gate and lists the settings `check-protection.sh` requires, as steps a repository admin can follow: a ruleset on the default branch, and on any other branch PRs target, with the rules above and no bypass for the agent's account; the agent's account with the `write` role exactly; a `CODEOWNERS` file that follows the rules above; auto-merge off; and `git push` set up to use the agent's account, by the agent's SSH key or `gh auth setup-git`. It says that the agent needs its own GitHub account, because rulesets can't tell an agent that uses the owner's token from the owner, and that the agent must run as an operating-system user, in a container, or on a machine that holds only the agent's credentials: no `gh` login, SSH key, token variable, `~/.netrc` entry or git setting of the owner's. `check-protection.sh` catches the common mistakes but can't prove that. It says that a `local-verification` status is the report of whoever posted it, so in the agent's environment the agent's account can post one too, and that the owner who relies on it runs `verify-local.sh` themselves. It says what the settings don't cover: once the owner approves the PR's current head, GitHub accepts a merge from the agent's account, and only the agent's instructions stop it; and a workflow file the agent pushes on its branch runs with the repository's secrets. It recommends, without checking, a ruleset on every branch except `agent/**` blocking force-pushes, and one blocking the agent from changing `.github/workflows/**`.

### `verify-local.sh <pr>`

12. The script is deterministic, with no model in it. It lives at `skills/babysit-pr/scripts/verify-local.sh`.
13. It refuses, posting no status and exiting non-zero with the reason, when the PR's head repository is not the base repository or the PR author lacks `write`/`admin` permission.
14. It reads the `Before merging:` commands from `CLAUDE.md` on the PR's base branch, never from the head. The command of each top-level list item is its first inline code span, read after the `Before merging:` line inside the `## Verifying your work` section, up to the next heading.
15. If the head SHA's latest `local-verification` status is `success` and was posted by the `gh` account running the script, it prints that, with the account, and exits 0 without running anything. A `success` posted by another account doesn't count, and the script runs the commands.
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

- [ ] `check-protection.sh` exits 0 for a repository with every setting R10 requires, and exits 1 naming the setting for each one missing: no ruleset on the base branch, no `pull_request` rule, zero required approvals, code-owner review off, stale-review dismissal off (also with last-push approval on), force-pushes allowed, deletion allowed, a bypass for the `gh` account (`always` or `pull_requests_only`), a role other than `write` (`admin`, `maintain`, a custom role), no `CODEOWNERS`, no catch-all rule, a later `**` or `/**` rule that names the `gh` account or no one, a path rule with no owner, a team owner that contains the `gh` account, an email owner, a `CODEOWNERS` error, the same `CODEOWNERS` with CRLF endings, auto-merge on, a second github.com account in `gh`, an SSH greeting for another account, an HTTPS push URL with a helper other than `gh`'s (before it, or set for the repository's path), an `http.extraHeader`, a `~/.netrc` entry for github.com, a non-404 failure on `.github/CODEOWNERS` with a valid root file, a failed call to each endpoint, and a response or value of the wrong JSON type. It reads the rules, `CODEOWNERS` and its errors for the base branch it's given, URL-encoded (`main#x`, `x&ref=main`), and never prints credentials from the remote's URL.
      Verified by: `tests/babysit-pr/check-protection.test.sh`, with a fake `gh`, one case per setting; `tests/run.sh` prints `PASS tests/babysit-pr/check-protection.test.sh`
- [ ] On a scratch repository with the ruleset (including last-push approval), `CODEOWNERS` and auto-merge off, and `origin` pushing as the agent's account, `check-protection.sh` exits 0, and `gh pr merge` and `gh pr review --approve` run as the agent's account fail with GitHub's refusal. With the ruleset turned off, `check-protection.sh` exits 1, and `/babysit-pr` on a PR with a failing check stops before handing the PR to the agent and adds `agent:blocked`.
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
- **Agent identity:** the rules bind the agent only when it uses its own GitHub account, for `gh` and for `git push`. With the owner's token as the only `gh` login, the role check refuses. With the owner's SSH key answering first, the push check refuses.
- **Credentials on the machine:** if any of the owner's credentials can be reached where the agent runs (a second `gh` login, another key in ssh-agent, a token in a file), the agent can switch to them with one command, and no check can list every way. R11 makes isolation the owner's setup step; `check-protection.sh` only catches the common mistakes.
- **`local-verification` is a report, not proof:** an account with push access can post the status, the agent's included when it runs in the same environment, and retargeting a PR's base and back can produce a `success` against another `CLAUDE.md`. R15 and R6 only trust the session's own account, which stops other accounts, not the agent's. The owner's review is the gate; the README says so.
- **This clone's push account:** `domhabersack/skills`'s `origin` is SSH, so `/babysit-pr` refuses here unless the loaded SSH key belongs to the agent's account, or `origin` is switched to HTTPS with `gh auth setup-git`.
- **A conservative CODEOWNERS reading:** the check doesn't work out per file which rule wins. It refuses any rule that names the agent or no one, team owners it can't rule out, and email owners. Some setups GitHub would accept are refused; the message says which rule to change. Reading a team's members needs the agent's account to see that team; a 404 counts as not a member, and any other failure refuses.
- **Approval of the current head:** once the owner approves the PR's current head, GitHub accepts a merge from the agent's account. Last-push approval stops an approval from carrying over to a later push, but not a merge right after the owner's approval. Only the agent's instructions stop that; the README says so.
- **What the API shows:** `rules/branches/<branch>` is readable with read access, but classic branch protection needs admin to read, so a repository protected only by classic branch protection is reported as unprotected. The plan's first step confirms that `current_user_can_bypass` appears in `gh api repos/<o>/<r>/rulesets/<id>` for a non-admin account. If it doesn't, the spec goes back to draft.
- **Plans:** rulesets on private repositories need GitHub Pro, Team or Enterprise. On a free private repository, `/babysit-pr` refuses.
- **This repository:** `/babysit-pr` refuses on `domhabersack/skills` until its default branch has the ruleset (with code-owner review and last-push approval), `CODEOWNERS` and auto-merge off, and pushes go out as the agent's account. #28 sets up the ruleset; until then the owner can follow the README by hand.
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
- **Protection check (revised after the sixth review):** the review found setups where the check passed but the agent's account could still get past the gate: an approval surviving the agent's push, an admin agent account, CODEOWNERS rules after `*`, teams and emails, PRs into a branch other than the default, and `git push` using another account than `gh`. Each is a setting the API or the clone shows, so R10 now checks each one, and the skill adds `agent:blocked` when the check refuses, like any other stop before green. The check reads the PR's base branch, because that is the branch whose rules gate the merge. (Rejected: refusing every PR whose base isn't the default branch, which blocks stacked PRs for no gain; working out per file which CODEOWNERS rule wins, which emulates GitHub's matching for little benefit over refusing doubtful rules; a 'trust me' flag for the push account.)
- **Credential checks (revised after the seventh review):** the review found more routes to another account's credentials than the check covered: helpers in other places, `http.extraHeader`, `~/.netrc`, a second `gh` login, another ssh-agent key. Like the command-text guard before it, a local check can't list them all, so the spec makes isolation an owner's setup step (R11) and keeps a best-effort check for the common mistakes (R10). The GitHub-side findings get fixed in full: stale approvals are dismissed, the role must be exactly `write`, the branch is URL-encoded, every value read is type-checked, and `local-verification` is trusted only from the session's own account. (Rejected: a check for every credential route reviewers find; dropping the push check, which would miss the owner's SSH key being loaded.)
- **Placeholders:** a `<...>` placeholder in a command fails the run (R16), so the script never runs a guess. The this-repo eval criterion moves to #28.
- **Untrusted PRs:** refuse fork PRs and non-write authors, and read commands from the base `CLAUDE.md` (R13, R14), so nobody's code runs on the owner's machine unvetted, and a PR can't weaken its own gate. (Rejected: reading the head `CLAUDE.md`.)
- **Overlap with the built-in `/steward`:** build `/babysit-pr` anyway, with a description scoped to the pipeline (labels, the trust rule, `local-verification`, the protection check). The trigger evals include near-misses. `/steward` is user-typed only, so the loop (#14) couldn't call it. (Rejected: wrapping `/steward`.)
- **Defaults taken without asking:** the PR comment shows the last 50 lines per command in `<details>` (R19), and without an argument `/babysit-pr` uses the current branch's PR (R1). The scripts live under `skills/babysit-pr/scripts/` per the repo's script convention, not at a root `scripts/` as in #11.
- **Risk: high (confirmed by the owner).** The change adds the check that decides whether an agent may act on a PR, runs PR code on the owner's machine, posts a status that branch protection will require, and creates a new public command. No existing tests cover any of it.
