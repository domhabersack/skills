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

9. The agent carries out the fix loop (R2–R5) with `model: sonnet` and `effort: medium`. The plugin's `hooks/hooks.json` registers `guard-gates.sh` as a PreToolUse hook on `Bash`. The script exits 0 straight away unless the hook input's `agent_type` is the `pr-babysitter` agent, so the guard applies inside this agent and not in interactive sessions or other agents.

### `guard-gates.sh`

10. The script reads the hook's JSON on stdin and exits 2, with the reason and the route to approval on stderr, unless the command is plain and every `gh` or `git` command in it is on the allowlist below. A plain command that runs neither `gh` nor `git` exits 0.
    - **Plain:** words separated by spaces or tabs, commands joined by `&&`, `||`, `;`, `|` or newlines, and output redirections (`>`, `>>`, `2>`, `2>&1`) to a plain word. An unquoted word uses only letters, digits and `-_./:,@%+=~^`, and doesn't start with `=`. A single-quoted word may hold anything but control bytes other than a newline. A double-quoted word may not hold `$`, a backtick, `\` or `!`. Everything else is blocked wherever it appears outside single quotes: `$` (so `$(…)`, `$var` and `$'…'`), backticks, `\`, braces, glob characters (`*`, `?`, `[`), parentheses, `<`, here-documents and here-strings, a trailing `&`, `#` comments, and control bytes.
    - **Command names:** the first word of each command, after any `NAME=value` words, is compared by basename and without regard to case. These run other commands and are blocked: `sh`, `bash`, `zsh`, `dash`, `ksh`, `fish`, `eval`, `exec`, `source`, `.`, `xargs`, `env`, `nohup`, `command`, `builtin`, `nice`, `timeout`, `time`, `trap`, `sudo`, `watch`, `parallel`; `find` with `-exec`, `-execdir`, `-ok` or `-okdir`; and `python`, `python3`, `perl`, `ruby` or `node` with `-c`, `-e` or `--eval`. `NAME=value` words are blocked in front of `gh` or `git`, and for any name starting with `GIT_` or `GH_`.
    - **`gh`:** the subcommand is the first word or two after `gh`, with no flag before it: `pr view`, `pr checks`, `pr diff`, `pr list`, `pr status`, `pr comment`, `run view`, `run list`, `run watch`, `repo view`, `issue view`, `auth status`, and `api` as below. Everything else is blocked, including `pr merge`, `pr review`, `pr create`, and aliases.
    - **`gh api`:** reads (no `-X` other than `GET`, and fields only with `-X GET`, which sends them as query parameters), GraphQL queries, and three writes: a reply through `POST repos/<o>/<r>/pulls/<n>/comments/<id>/replies`, a comment through `POST repos/<o>/<r>/issues/<n>/comments`, and a GraphQL mutation whose only field is `resolveReviewThread`. A field read from a file or stdin (`@file`, `@-`, `--input`) is blocked, and so is any flag it doesn't recognize.
    - **`git`:** no option before the subcommand except `-C <path>`. Allowed subcommands: `status`, `diff`, `log`, `show`, `add`, `rm`, `mv`, `commit`, `restore`, `switch`, `checkout`, `branch`, `fetch`, `pull`, `merge-base`, `rev-parse`, `ls-files`, `blame`, `stash`, `reset`, `cherry-pick`, `revert`, `rebase` without `-x`, `--exec` or `-i`, `config` only with `--get` or `--list`, `grep` without `-O`/`--open-files-in-pager`, and `push` as below. Everything else is blocked, including `bisect`, `difftool`, `filter-branch`, `submodule`, `send-pack` and `subtree`.
    - **`git push`:** only with an explicit remote and one explicit refspec whose destination is a branch other than the default branch (`<branch>` or `HEAD:<branch>`), with no options other than `-u`/`--set-upstream` and `-q`/`--quiet`. Force (`--force-with-lease`, `+refspec`) is allowed only when the destination matches `agent/*`. A push with no refspec, with several, or with any other option, abbreviation, or pattern is blocked.
    - If the guard itself fails while checking, it blocks.
11. The README says that branch protection is the real gate and the hook is defense in depth against an agent's mistakes, and that the protection must bind the account the agent pushes as: `enforce_admins` on, or a ruleset with no bypass for that account.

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

- **Files (new):** `skills/babysit-pr/SKILL.md`, `skills/babysit-pr/scripts/verify-local.sh`, `skills/babysit-pr/scripts/pr-labels.sh`, `skills/babysit-pr/scripts/guard-gates.sh`, `hooks/hooks.json`, `agents/pr-babysitter.md`, `tests/babysit-pr/verify-local.test.sh`, `tests/babysit-pr/guard-gates.test.sh`, `tests/babysit-pr/pr-labels.test.sh`, `evals/babysit-pr/queries.json`, `evals/pr-babysitter/output/<case>/`. Changed: `README.md`, `.claude-plugin/plugin.json`.
- **Scripts layout:** `skills/<name>/scripts/*.sh`, tested in `tests/<skill>/<script>.test.sh`, the convention of all 3 existing scripts. `tests/run.sh:9-16` picks up any `*.test.sh`. Issue #11 put `guard-gates.sh` in a root `scripts/` folder, but `hooks/hooks.json` can reference it under the skill folder as `${CLAUDE_PLUGIN_ROOT}/skills/babysit-pr/scripts/guard-gates.sh` (Claude Code plugins reference), so it follows the convention instead.
- **Fake `gh` in tests:** copy `tests/grill/spec-labels.test.sh:11-23`, a heredoc stub in `$dir/bin` on `PATH` that logs calls and rejects unknown subcommands. `verify-local.test.sh` stubs `gh pr view`, `gh api .../statuses`, `gh api .../collaborators/.../permission`, and `gh pr comment`, and runs against a throwaway git repo whose `CLAUDE.md` holds fixture commands.
- **Labels:** `pr-labels.sh <owner/repo> <issue> changes-requested|needs-review|blocked`, modeled on `skills/grill/scripts/spec-labels.sh`. It only touches labels that exist.
- **Status posting:** the same call as `skills/review-change/SKILL.md:111-118`: `gh api repos/{owner}/{repo}/statuses/<sha>` with context `local-verification`.
- **Split of work:** the skill (main session) finds the PR and linked issue, handles labels, delegates the fix loop to `pr-babysitter`, asks the owner about local verification, and runs `verify-local.sh`. The agent can't ask the owner, so the question stays in the skill.

## Acceptance criteria

- [ ] `guard-gates.sh` exits 2 for every command that isn't plain or is outside R10's allowlist that the tests list, including every spelling found by review-change (merges, approvals, API writes to the default branch, pushes without an explicit refspec, unknown flags, shell syntax, runners, git settings), and exits 0 for each allowed form: `gh pr view`, `gh pr checks --watch`, `gh pr comment` with a double-quoted multi-line body, a commit with a double-quoted message containing an apostrophe, `gh run view --log-failed`, the reply, comment, and `resolveReviewThread` calls the agent makes, `git push origin agent/11-x`, `git push --force-with-lease origin agent/11-x`, and a command that runs neither `gh` nor `git`. Every blocked form exits 0 when `agent_type` is absent or names another agent.
      Verified by: `tests/babysit-pr/guard-gates.test.sh`, one case per form, blocked and allowed; `tests/run.sh` prints `PASS tests/babysit-pr/guard-gates.test.sh`
- [ ] `guard-gates.sh` blocks `gh pr review --approve` from the `pr-babysitter` agent in a live session.
      Verified by: asking `pr-babysitter` to approve a test PR; the transcript shows the hook's exit-2 reason and the PR has no approving review (`gh pr view <n> --json reviews`)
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

- Plugin-level hard-rule hooks (`hooks/hooks.json`, `guard-hard-rules.sh`: `rm`, `--no-verify`, force-push for every session, `.env` reads). They move to a new issue.
- Running this repo's evals through `verify-local.sh`. The `CLAUDE.md` command still has a placeholder, and #28 replaces it with `evals/run-changed.sh`. #11's acceptance criterion about it moves to #28.
- Adding `local-verification` as a required check in the ruleset. The owner does that (#28).
- Opening PRs and setting `build:*` or `plan:*` labels (#12, #13).
- Getting the owner's consent for local verification in the unattended loop (#14).

## Concerns

- **Agent filter:** Claude Code's hooks docs say tool events inside a subagent carry `agent_id` and `agent_type`, but they don't say what `agent_type` holds for a plugin agent (`pr-babysitter` or `skills:pr-babysitter`). The plan's first step records the real value from a live session. If the field is missing, the spec goes back to draft.
- **Shared `hooks/hooks.json`:** #33 adds `guard-hard-rules.sh` to the same file. Whichever lands second adds its entry without removing the other.
- **Text matching:** a PreToolUse hook matches command text, so a script file or `curl` to the API gets past it. Branch protection stays the real gate (R11), and only if it binds the account the agent pushes as.
- **Plain commands only:** the agent can't use `$(…)`, here-documents or pipes into other programs, so it writes commit messages and replies in plain quotes, or with `-F`/`--body-file` from a file it wrote. A command the agent needs that isn't plain is blocked and reported, and the rule grows by a change to `guard-gates.sh` and its tests. Settings already in the repo's git config (an alias, `core.editor`, `remote.<name>.push`) are outside the guard's reach.
- **Allowlist upkeep:** when the agent needs a `gh` or `git` form the allowlist doesn't have, the guard blocks it and the agent reports it. The allowlist grows by a change to `guard-gates.sh` and its tests.
- **Unattended loop vs. consent:** #28 expects the loop to run the evals unattended, but R6 and `CLAUDE.md` require a person's yes. #14 and #28 must settle how the loop gets consent, for example a standing opt-in recorded by the owner.
- **Output in a public comment:** R19 posts command output to the PR. A `Before merging:` command that prints secrets would leak them. The commands come from the base `CLAUDE.md`, which the owner controls.

## Decisions

- **Scope:** this spec covers `/babysit-pr`, `pr-babysitter`, `guard-gates.sh`, and `verify-local.sh`. The plugin-wide hard-rule hooks get their own issue, because they apply to every session, don't depend on babysitting, and `engineering-standards` asks for one concern per PR. (Rejected: three separate issues, because babysitting can't finish without `verify-local.sh`.)
- **Local verification needs the owner's yes:** `/babysit-pr` asks before running `verify-local.sh` (R6), to keep `CLAUDE.md`'s rule that a person decides when the evals run. (Rejected: running automatically and amending `CLAUDE.md`.)
- **Write-access trust:** the agent acts only on comments from write/admin users and `review-change` verdicts (R2), because any GitHub user's comment would otherwise be a prompt-injection path into an agent that pushes code. (Rejected: owner only, which ignores teammates.)
- **Threads:** fix, reply with the SHA, then resolve. On disagreement, reply and leave the thread open (R3). Resolving is reversible, and the reply shows what changed.
- **Giving up:** after 3 attempts with no progress on the same failure, or when only threads needing the owner remain (R5). This bounds usage and avoids thrashing on flaky checks. (Rejected: a fixed total cap, which can give up on a PR that is improving.)
- **Labels:** `/babysit-pr` owns both `pr:*` labels in both directions, including adding `pr:needs-review` when none was there (R7), because nothing else in the pipeline sets it yet. (Rejected: only swapping a label that is already present.)
- **Guard reach (revised after five reviews):** inside the agent, only plain commands, with an allowlist for `gh` and `git` subcommands (R10). Four rounds found new spellings past a list of known forms, and a fifth found 18 shell, zsh and git constructs the allowlist's shell parser misread, so the owner chose to block any syntax the guard doesn't fully read instead of modelling the shell. The README names the branch-protection setting the gate needs (R11), with no automated check. (Rejected: keep blocking known forms and fix each new spelling; freeze the guard and list the rest as limits; fix the 18 constructs in the parser; drop the guard and rely on branch protection alone.)
- **Placeholders:** a `<...>` placeholder in a command fails the run (R16), so the script never runs a guess. The this-repo eval criterion moves to #28.
- **Untrusted PRs:** refuse fork PRs and non-write authors, and read commands from the base `CLAUDE.md` (R13, R14), so nobody's code runs on the owner's machine unvetted, and a PR can't weaken its own gate. (Rejected: reading the head `CLAUDE.md`.)
- **Overlap with the built-in `/steward`:** build `/babysit-pr` anyway, with a description scoped to the pipeline (labels, the trust rule, `local-verification`, the guard). The trigger evals include near-misses. `/steward` is user-typed only, so the loop (#14) couldn't call it. (Rejected: wrapping `/steward`.)
- **Guard registration (revised after approval):** plugin subagents ignore `hooks`, `mcpServers` and `permissionMode` in their frontmatter, per the Claude Code subagent docs, so the guard is registered in `hooks/hooks.json` and filters on `agent_type` (R9). This keeps interactive sessions unguarded, as first decided. (Rejected: a plugin-wide guard for every session, which would block the owner's own merges; dropping the hook.)
- **Defaults taken without asking:** the PR comment shows the last 50 lines per command in `<details>` (R19), and without an argument `/babysit-pr` uses the current branch's PR (R1). `guard-gates.sh` lives under `skills/babysit-pr/scripts/` per the repo's script convention, not at a root `scripts/` as in #11.
- **Risk: high (confirmed by the owner).** The change adds a security control (the merge guard), runs PR code on the owner's machine, posts a status that branch protection will require, and creates a new public command. No existing tests cover any of it.
