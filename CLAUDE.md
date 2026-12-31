# Repo conventions

This repo is both a skills.sh source and a Claude Code plugin marketplace (single plugin, `source: "./"`).

- Skills live in `skills/<name>/SKILL.md`. The directory name must equal the `name` frontmatter field. Names are kebab-case.
- Subagents live in `agents/<name>.md`. The filename must equal the `name` frontmatter field.
- `templates/` holds starting points only; never put real skills or agents there.
- Keep each skill's `description` specific about when to trigger; it decides whether the skill loads.
- Check every new or changed skill with `/skill-creator` (structure, description triggering, eval cases) and apply its fixes before opening the PR.
- Every new skill ships with trigger evals: write `evals/<skill>/queries.json` (prompts that should load it and near-misses that should not, against a fixture in `evals/fixtures/`), generate the cases with `node evals/scripts/trigger-cases.mjs <skill>`, and run `evals/run.sh <skill>` before opening the PR. Every new agent ships with eval cases under `evals/<agent>/`. Never edit generated `case.yaml` files by hand.
- Every agent sets `model` and `effort` to fit its job: cheap, high-volume lookups get `haiku`/`low`; judgment-heavy planning and review get `opus`/`high`. Avoid `inherit`. List the skills it needs under `skills`.
- Bump `version` in `.claude-plugin/plugin.json` when releasing changes.
- Before committing, run `claude plugin validate .` and `npx skills@1.12.2 add . --list`.
- Delete files with `trash`, not `rm`.

## Commands

- Build: none. Skills and agents ship as Markdown, with no build step.
- `tests/run.sh`: unit tests for the scripts that skills and agents run
- `claude plugin validate .`: lint the plugin and marketplace manifests and frontmatter
- `mise exec -- npx skills@1.12.2 add . --list`: check that skills.sh finds every skill

## Verifying your work

Run the tests and both lint commands before calling a change done, and show their output. They are also the lines of `.claude/checks`, which `skills/babysit-pr/scripts/push-fix.sh` runs before the agent pushes; keep the two in step. A healthy run ends like this:

```
$ tests/run.sh
PASS tests/adopt-ai-sdlc/labels.test.sh
PASS tests/babysit-pr/check-protection.test.sh
PASS tests/babysit-pr/pr-labels.test.sh
PASS tests/babysit-pr/push-fix.test.sh
PASS tests/babysit-pr/reply.test.sh
PASS tests/babysit-pr/trusted-pr.test.sh
PASS tests/babysit-pr/trusted-threads.test.sh
PASS tests/babysit-pr/verify-local.test.sh
PASS tests/evals/changed.test.sh
PASS tests/evals/run-changed.test.sh
PASS tests/evals/run.test.sh
PASS tests/evals/seed.test.sh
PASS tests/grill/spec-labels.test.sh
PASS tests/review-change/check-standards.test.sh

$ claude plugin validate .
✔ Validation passed with warnings

$ mise exec -- npx skills@1.12.2 add . --list
◇  Found 8 skills
```

The two validation warnings (CLAUDE.md at the plugin root, no icon) are expected.

Before merging:

- `evals/run-changed.sh origin/main`, which runs `evals/run.sh` for every skill or agent the change touches. It's the one command in `.claude/before-merging`, which `skills/babysit-pr/scripts/verify-local.sh` runs; keep the two in step. It runs the trigger evals on each model and can use up the plan’s usage for hours, so a person decides when to run it, locally rather than in CI. Don’t start it without being asked; see “What to expect” in the README. Run it with Node.js and git from outside your home directory (for example Homebrew’s) first on the `PATH`, not through `mise exec`: the eval sandbox can’t read your home directory. It runs on Sonnet and Opus, and both must pass. If a usage limit stops it, the same command resumes after the reset with the cases left. A healthy run ends like this:

  ```
  $ evals/run.sh adopt-ai-sdlc
  PASS sonnet adopt-ai-sdlc/plain: loaded before the first change in 8/8 (target 7), loaded in 0/8 near-misses (target 0)
  PASS opus adopt-ai-sdlc/plain: loaded before the first change in 8/8 (target 7), loaded in 0/8 near-misses (target 0)
  ```

## Things Claude gets wrong

- After the last commit, a simplifier's refactor included, update the PR description: put that SHA above the test and lint output, and check every Changes bullet against the diff.
- When a parser must refuse every spelling of a phrase, don't match the phrase's text: Markdown can split any word with an entity, inline markup or an invisible character. Refuse on a property no spelling avoids, or record the spellings it still misses as a risk the owner accepted.
- After each fix, revert it in a scratch copy and run the suite; if it stays green, its test doesn't prove the fix. Check again when a later fix changes what earlier tests observe.
- When what you build differs from a plan step (another test input, more tests changed, a step the plan doesn't list, a simplifier's refactor included), add an "As built" note to that step in the same commit.
- When a change alters what a ticked acceptance criterion describes, rerun its live check at the head, or say in the PR which part the earlier run still proves; never leave it ticked on a run made before the change.
- When a review reports one input a parser misreads, find the property that makes it misread and fix that, not only the reported example, and test a second input that shares the property.
