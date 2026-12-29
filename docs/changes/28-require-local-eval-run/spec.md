# Spec: Require a local eval run before merging skill and agent changes

Issue: #28 · Author: @domhabersack · Status: approved

## Requirements

### `evals/changed.sh <base>`

1. It prints the skills and agents whose evals the commits since `<base>` affect, one name per line, sorted, each once. No model is involved. A changed path counts as follows:
   - `skills/<name>/**`, `agents/<name>.md` and `evals/<name>/**` count for that name.
   - `evals/fixtures/**`, `evals/scripts/**` and `evals/run.sh` count for every skill and agent, since all evals run on them.
   - Any other path counts for nothing.
2. It prints only names that have a `skills/<name>/` or `agents/<name>.md` at `HEAD`, so a deleted skill asks for no evals. A rename counts for the old and the new path.
3. It compares `HEAD` with its merge base with `<base>`, so commits that only `<base>` has don't count. If git can't compare them, it exits with an error and prints no names.

### `evals/run-changed.sh <base>`

4. It runs `evals/run.sh` once, with the names `changed.sh` prints, and exits with its exit code. Without names it prints `no skill or agent changes since <base>` and exits 0. It never calls `evals/run.sh` without a name, since that runs every eval. If `changed.sh` fails, it fails too and runs nothing.
5. It keeps results in the main clone's `evals/results/cases`, also when it runs in a linked worktree. So a second run after a usage limit runs only the cases left, although `verify-local.sh` deleted its worktree. An `EVAL_RESULTS_DIR` that is already set wins.
6. A changed skill or agent without eval cases fails the run and is named. `evals/run.sh` does this already.

### This repository

7. `.claude/before-merging` holds `evals/run-changed.sh origin/main` as its only command, and the `Before merging:` item in `CLAUDE.md` names the same command.
8. The README's Evals section says that evals run locally, that a merge into `main` needs `local-verification`, and how the owner runs it for a PR they opened: `verify-local.sh --list <pr>`, then the command it prints. It also corrects the size of a full run, which grew from 240 sessions to 316.
9. `/babysit-pr` keeps asking the owner before each run. This change doesn't alter it.
10. After the merge, a repository admin adds `local-verification` as a required status check to the `Default` ruleset. The agent's account can't, because it has the Write role.

## Design

Two bash scripts in `evals/`, next to `run.sh`, that run in macOS's bash 3.2. They are separate so the choice of names can be tested without running an eval.

`changed.sh` reads `git diff --name-only --no-renames -z <base>...HEAD`. `-z` keeps unusual file names whole.

`run-changed.sh` finds the main clone from `git rev-parse --path-format=absolute --git-common-dir`, which a linked worktree shares, and exports `EVAL_RESULTS_DIR`. Results are safe to share: `run.sh` stores a fingerprint of the plugin, the fixtures and the case with each result, and reuses a result only when it matches.

`verify-local.sh` needs no change. It fetches the PR's base before it runs the commands, and with the clone's usual fetch setting that also updates `origin/main`. If `origin/main` is older, more evals run, never fewer.

## Acceptance criteria

- [ ] `changed.sh` prints the right names for a change to a skill, an agent, an eval case, the fixtures, `evals/scripts/` and `evals/run.sh`; nothing for `README.md` alone; both names for a rename between two skills that exist; nothing for a deleted skill; each name once; and nothing for a commit that only the base has. An unknown base fails.
      Verified by: `tests/evals/changed.test.sh`
- [ ] `run-changed.sh`, with a fake `evals/run.sh`, passes on exactly the changed names and its exit code, never calls it without a name, runs nothing when `changed.sh` fails, and uses the main clone's results folder from a linked worktree.
      Verified by: `tests/evals/run-changed.test.sh`
- [ ] On this change's own branch, which touches no skill or agent, `evals/run-changed.sh origin/main` prints `no skill or agent changes since origin/main` and exits 0.
      Verified by: the output, pasted in the PR
- [ ] `tests/run.sh`, `claude plugin validate .` and `mise exec -- npx skills@1.12.2 add . --list` pass, the last finding 7 skills.
      Verified by: the output, pasted in the PR
- [ ] After the merge, on the first PR that changes one skill: `verify-local.sh` runs only that skill's evals, GitHub blocks the merge until `local-verification` is `success` on the head, and a further push blocks it again.
      Verified by: a comment on #28 with the output and links. #28 stays open until then, so this change's PR says `Refs #28`, not `Closes`.

## Out of scope

- Consent for the unattended loop: #14 settles it.
- `/adopt-ai-sdlc` writing `.claude/before-merging` in other repositories: #35.
- Evals in GitHub Actions.
- Evals for changes to `CLAUDE.md` or hooks, which the playbook also names. The evals here use their own fixture repositories, not this `CLAUDE.md`, and the plugin has no hooks until #33.

## Concerns

- **Skills compete for prompts:** a new description in one skill can stop another from loading, and only the changed skill's evals run. An agent that preloads a changed skill isn't tested either. Running everything instead is 316 sessions for each PR: 158 cases on two models. The owner can run `evals/run.sh` without names before a release.
- **A fixture change is expensive:** it runs every eval, which can take several usage windows. Each window needs another `verify-local.sh` run, and each run that a limit stops posts `failure`.
- **Every PR needs the status:** once it is required, a PR that only changes the README needs a `verify-local.sh` run too. That run takes seconds.
- **PRs `verify-local.sh` refuses:** it doesn't run code from forks or from authors without write access, and Dependabot has none. Those PRs can't get the status, so merging one takes the owner's bypass in the ruleset. Dependabot has opened two PRs here, both closed, and its configuration now skips the only package manifest.
- **The PR's own scripts run:** the command comes from the base branch, but `evals/run-changed.sh` and `evals/run.sh` are the PR's versions. A PR could change them to pass without running. The owner's review of the diff catches that, not the status.
- **Anyone with push access can post the status:** the agent's account included. GitHub can't require that a person ran it.
- **This change can't verify itself:** `verify-local.sh` reads the command from `main`, which has the placeholder until this merges. So the ruleset setting comes after the merge.

## Decisions

- **Only the changed skill's or agent's evals run:** this is the rule in the issue and in the README today, and it keeps most PRs to one usage window. (Rejected: every eval for each skill change, because of its cost.)
- **The loop's consent stays with #14:** `/babysit-pr` asks each time until then. The loop doesn't exist yet, and `CLAUDE.md` gives the decision to a person. (Rejected: a standing opt-in now, which nothing would use.)
- **Results go to the main clone:** otherwise a run stopped by a usage limit starts over each time, and a skill whose evals outlast one window could never pass. (Rejected: having `verify-local.sh` keep its worktree, which would leave folders behind in every repository that uses it.)
- **The owner bypasses the status for PRs that can't get it:** they are rare, and running their code here is the risk `verify-local.sh` refuses. (Rejected: posting `success` for them automatically, which would say something ran when nothing did.)
