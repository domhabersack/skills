# skills

My agent skills and Claude Code subagents.

## Install

**Skills, for any agent** via [skills.sh](https://www.skills.sh):

```sh
npx skills add domhabersack/skills
```

**Skills and subagents, in Claude Code** via the plugin marketplace:

```
/plugin marketplace add domhabersack/skills
/plugin install skills@domhabersack
```

skills.sh only installs skills. Subagents in `agents/` are Claude Code-specific and come with the plugin.

## Skills

| Skill                   | What it covers                                                                                               |
| ----------------------- | ------------------------------------------------------------------------------------------------------------ |
| `adopt-ai-sdlc`         | Opting a repo into the agent pipeline: labels, build, test, and lint commands in CLAUDE.md, and a REVIEW.md  |
| `review-change`         | Reviewing a branch or PR with the review stack, and posting one verdict with a machine-readable tally        |
| `engineering-standards` | Small changes, test-first, conventional commits, PR descriptions, dependencies, and hard rules               |
| `sdlc-artifacts`        | Intent, spec, and plan files for a change: where they live, their sections, status, and keeping them in sync |
| `ui-microcopy`          | Casing, typography, and wording of buttons, labels, headings, and other UI strings                           |

## Subagents

| Subagent               | Model and effort | What it does                                                                                                                         |
| ---------------------- | ---------------- | ------------------------------------------------------------------------------------------------------------------------------------ |
| `code-searcher`        | Haiku, low       | Read-only lookups: where something is defined and used, and which conventions comparable files follow, as a short `path:line` report |
| `verifier`             | Sonnet, medium   | Runs build, test, and lint, exercises the changed behavior and its neighbors, and reports green, red, or incomplete                  |
| `code-simplifier`      | Sonnet, medium   | Strips needless complexity from the lines a branch adds, as one `refactor:` commit that leaves tests and behavior alone              |
| `spec-reviewer`        | Opus, medium     | Marks every requirement and acceptance criterion in `spec.md` as met, unmet, or untested, with evidence                              |
| `standards-reviewer`   | Sonnet, medium   | Checks a change against `engineering-standards`: commits, PR description, pins, drive-bys, and test-first bug fixes                  |
| `code-reviewer`        | Opus, high       | Reviews in the passes of `REVIEW.md`, flags divergence from the plan, and proposes `CLAUDE.md` lines for repeated mistakes           |
| `security-reviewer`    | Opus, high       | Finds secrets, injection, broken auth, unsafe deserialization, vulnerable dependencies, and leaks, each with its exploit             |
| `adversarial-reviewer` | Opus, high       | Tries to break a change with boundary, malformed, concurrent, and failing-dependency inputs, with a failing test for each break      |

## Layout

```
.claude-plugin/
  marketplace.json   Claude Code marketplace manifest
  plugin.json        plugin manifest (version lives here)
skills/<name>/SKILL.md   one directory per skill
agents/<name>.md         one file per subagent
templates/               copy-paste starting points (not published)
evals/                   eval cases, fixtures, and the runner
tests/                   unit tests for the scripts that skills and agents run
```

## Adding things

- **Skill:** copy `templates/skill-template.md` to `skills/<name>/SKILL.md`. Put supporting files next to it.
- **Subagent:** copy `templates/agent-template.md` to `agents/<name>.md`.

Names are kebab-case and must match the directory (skills) or filename (agents).

## Evals

Every skill has trigger evals: prompts that should load it before the first edit, commit, or pull request, and near-misses that should not load it at all. Each prompt runs against a small fixture repo in `evals/fixtures/`. `engineering-standards` runs twice, with and without the pointer in `CLAUDE.md`.

```sh
evals/run.sh                        # every skill
evals/run.sh engineering-standards  # one skill
```

The runner needs `claude` and Node.js on your `PATH`.

Skills here should work whichever model a session runs on, so every prompt runs once on Sonnet and Opus, and each model gets its own verdict. The run prints how often each skill loaded per model, and fails when a skill loads for fewer than 80% of its prompts or for any near-miss on either model. Haiku isn't tested: nobody is expected to run these skills from a Haiku session. One run per model can be unlucky: when a case fails on one model only, rerun that skill with `EVAL_RUNS=3` before changing its description.

`EVAL_MODELS` (default `sonnet opus`) picks the models, and every model that runs must pass. With `EVAL_MODELS=opus`, only Opus runs. `EVAL_MAX_COST_USD` (default 15) stops each model's eval once its runs have cost that much at API prices, about what one 5-hour usage window holds. Checking one skill stays well below it; for a run of every case, run skills separately or raise it. A full run is 240 sessions, 120 cases on each model, about the cost of 360 Sonnet sessions, since Opus costs twice as much per token as Sonnet. It uses whatever `claude` is logged in with, so on a Claude subscription it counts against the plan’s usage limits instead of costing API credits. The full reports are in `evals/results/`.

To add evals for a skill, write `evals/<skill>/queries.json` and generate its cases:

```sh
node evals/scripts/trigger-cases.mjs <skill>
```

A query can set `"staged": true` to start with the fixture's `staged/` files staged on `main`. Every fixture directory under `branches/` becomes a branch off `main`. A fixture keeps its manifest as `package.fixture.json`, which becomes `package.json` in the sandbox, so GitHub doesn’t raise Dependabot alerts for a project that is never installed.

Every subagent has hand-written output cases in `evals/<agent>/output/`, which ask the main session to delegate a question and grade the report it passes back. The review agents run against `node-tasks`, a fixture with no dependencies whose tests run with `node --test`. Each case adds a seeded branch with `evals/fixtures/seed.sh <seed>`: every numbered directory under `evals/fixtures/seeds/<seed>/` becomes one commit, such as a change with a planted bug for a reviewer to find.

Evals run locally only. Run them for every skill a pull request adds or changes before opening it.

## Validate

```sh
claude plugin validate .
npx skills add . --list
tests/run.sh
```

## License

MIT
