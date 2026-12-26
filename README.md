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
| `grill`                 | Interviewing the owner, one question at a time, to turn an issue or idea into an approved intent and spec    |
| `review-change`         | Reviewing a branch or PR with the review stack, and posting one verdict with a machine-readable tally        |
| `babysit-pr`            | Getting a PR green and waiting only on the owner, and posting `local-verification` from checks run locally   |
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
| `pr-babysitter`        | Sonnet, medium   | Fixes a PR's failing checks and threads from users with write access; never merges, approves, or pushes to the default branch        |

## Merge gate and local verification

`/babysit-pr` acts up to the owner's gate and never passes it, and GitHub enforces that gate. Before it hands a PR to the `pr-babysitter` agent, `skills/babysit-pr/scripts/check-protection.sh` checks that the settings on the PR's base branch make the owner's approval a requirement for the `gh` account in use, and that `git push` from the clone goes out as that account. `/babysit-pr` stops if they don't. A repository admin sets them up once:

1. Give the agent its own GitHub account with the Write role exactly: Admin, Maintain or a custom role can change rulesets or settings the check relies on. Rulesets can't tell an agent that uses the owner's token from the owner.
2. Add a ruleset (Settings → Rules → Rulesets) targeting the default branch and any other branch PRs go into, with enforcement Active and no bypass for the agent's account, its teams or its role. Turn on "Require a pull request before merging" with at least one required approval, "Require review from Code Owners" and "Dismiss stale pull request approvals when new commits are pushed", plus "Block force pushes" and "Restrict deletions". "Require approval of the most recent reviewable push" alone isn't enough: it keeps your approval of an earlier commit when someone else pushes after it.
3. Add a `CODEOWNERS` file in `.github/`, the root or `docs/`. It needs a rule for `*`, `**` or `/**`, and every rule must name at least one owner. No rule may name the agent's account, a team the agent is in, or an email address. GitHub must report no errors for the file: an owner without write access counts as an error.
4. Turn off "Allow auto-merge" (Settings → General), so your approval doesn't merge on the agent's behalf.
5. Make `git push` use the agent's account, in the one setup `check-protection.sh` accepts. `origin` has a single push URL for the repository on github.com. For SSH, the loaded key is the agent's. For HTTPS, run `gh auth setup-git`, and add no credential settings after the ones it writes. Leave out `~/.netrc` and `~/_netrc`, `core.sshCommand`, `core.askPass`, `http.extraHeader`, and the `GIT_SSH`, `GIT_SSH_COMMAND` and `GIT_ASKPASS` variables. The check refuses any of these, even when they would work, and names the setting to remove.
6. Run the agent as an operating-system user, in a container or on a machine that holds only the agent's credentials. If your own `gh` login, SSH key, token variable, `~/.netrc` entry or git setting is within reach, the agent can switch to it with one command. `check-protection.sh` refuses any setup but the one in step 5 and a single `gh` login, but it can't prove that nothing else is on the machine.

These settings don't cover everything. Once you approve a PR's current head, GitHub would accept a merge from the agent's account, and only the agent's instructions stop it. A workflow file the agent pushes on its branch runs with the repository's secrets. Two more rulesets are recommended, though the check doesn't look for them: one that blocks force pushes on every branch except `agent/**`, and one that keeps the agent from changing `.github/workflows/**`.

Run `skills/babysit-pr/scripts/check-protection.sh <owner/repo> <branch>` from a clone to see what's missing. Rulesets on private repositories need GitHub Pro, Team or Enterprise. `/babysit-pr` also refuses PRs from forks and from authors without write access before the agent checks out their code.

Some checks must pass before a merge but are too costly for CI, such as model-graded evals. List them under `Before merging:` in the `## Verifying your work` section of `CLAUDE.md`, in this layout:

````markdown
Before merging:

- `evals/run.sh babysit-pr` for every change to the skill. Lines indented
  by two spaces continue the item and aren't run:

  ```
  $ evals/run.sh babysit-pr
  PASS sonnet babysit-pr/plain: …
  ```
````

The `Before merging:` line stands alone on its line, once in the file, with at least one item under it. Each command is the code span that starts a `- ` item. Anything else up to the next heading, such as a `*` marker, a fence that isn't indented, an HTML comment or a line of text, fails the run without running anything, so a list the script misreads can't pass. A command must be plain printable ASCII. Before the label, a fence is read as Markdown reads it, so a label inside one doesn't count, and any HTML comment fails. So does any other line that says "merging", such as `**Before merging:**`, `### Before merging` or "Rebase before merging", and a `CLAUDE.md` that isn't valid UTF-8 or holds a NUL byte. A `CLAUDE.md` with no list the script can read fails too, so a label spelled in a way it doesn't recognize can't pass as no checks. If the repository has no such checks, write `Before merging: none` on its own line in place of the list. A `CLAUDE.md` that is a symlink, for example to `AGENTS.md`, fails too: replace the link with the file. `/babysit-pr` asks before running them, and shows what `verify-local.sh --list <pr>` prints: the commands a run would execute, or the status it would post and why. To run them yourself on a PR, for example one you opened, run this from a clone of the repository:

```sh
skills/babysit-pr/scripts/verify-local.sh --list 12
```

It ends with the command that runs exactly what it showed, such as `to run: skills/babysit-pr/scripts/verify-local.sh 12 <head sha> <base sha>`. Run that. If the PR's head or the base branch has moved since, it refuses without posting anything, and you run `--list` again.

It reads the commands from the base branch's `CLAUDE.md`, runs them in a temporary worktree at the PR's head commit, and posts the commit status `local-verification` (`success` or `failure`) with the output as a PR comment. Make that status a required check in the default branch's ruleset. It refuses PRs from forks and from authors without write access, since it runs their code on your machine. The status is the report of whoever posted it: any account with push access can post one, the agent's included. `verify-local.sh` and `/babysit-pr` only trust one posted by their own `gh` account. Your review of the diff is the gate, not the status. On an agent's PR, `verify-local.sh` runs code the agent wrote with the credentials of whoever runs it, so run it in the agent's environment, or yourself only after reading the diff.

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
- **Subagent:** copy `templates/agent-template.md` to `agents/<name>.md`, and set `model` and `effort` to fit its job as `CLAUDE.md` describes. Keep comments out of the frontmatter: an inline `# …` after a value can be read as part of it.

Names are kebab-case and must match the directory (skills) or filename (agents).

## Evals

Every skill has trigger evals: prompts that should load it before the first edit, commit, or pull request, and near-misses that should not load it at all. Each prompt runs against a small fixture repo in `evals/fixtures/`. `engineering-standards` runs twice, with and without the pointer in `CLAUDE.md`.

```sh
evals/run.sh                        # every skill
evals/run.sh engineering-standards  # one skill
```

The runner needs `claude` and Node.js on your `PATH`.

Skills here should work whichever model a session runs on, so every prompt runs once on Sonnet and Opus, and each model gets its own verdict. The run prints how often each skill loaded per model, and fails when a skill loads for fewer than 80% of its prompts or for any near-miss on either model. Haiku isn't tested: nobody is expected to run these skills from a Haiku session. One run per model can be unlucky: when a case fails, rerun just that case with `EVAL_RUNS=3`, such as `EVAL_RUNS=3 evals/run.sh engineering-standards/plain/add-rate-limit`, before changing the skill's description.

`EVAL_MODELS` (default `sonnet opus`) picks the models, and every model that runs must pass. With `EVAL_MODELS=opus`, only Opus runs. A full run is 240 sessions, 120 cases on each model, about the cost of 360 Sonnet sessions, since Opus costs twice as much per token as Sonnet. It uses whatever `claude` is logged in with, so on a Claude subscription it counts against the plan’s usage limits instead of costing API credits.

Runs resume. `evals/run.sh` runs each case as its own `claude plugin eval` and saves its result, report, log and each run's trace (`trace-1.jsonl`, ...) under `evals/results/cases/<model>/<case>/`, with a fingerprint: a hash of the plugin, the fixtures, the case's own folder and `EVAL_RUNS`. A case runs again only when it has no result for its current fingerprint. When a usage limit stops a run, it skips the cases not started yet and prints the reset time, and running the same command again after the reset runs only the cases left. A change to a skill or agent reruns every case, since skills compete for the same prompts; a change to one case reruns only that case. `EVAL_FRESH=1` runs everything again, or with a case name just that case, for example to get traces for a miss.

To add evals for a skill, write `evals/<skill>/queries.json` and generate its cases:

```sh
node evals/scripts/trigger-cases.mjs <skill>
```

Trigger cases stop after 8 turns: whether the skill loaded is settled within the first few, and later turns only cost usage. `queries.json` can set `extra_tools` for tools the skill needs beyond reading and editing, such as `Agent`, and `timeout_seconds` to stop each run that long after it starts. `review-change` sets 60 seconds, because once it loads it starts the review agents, whose turns don't count toward the limit. A query can set `"staged": true` to start with the fixture's `staged/` files staged on `main`. Every fixture directory under `branches/` becomes a branch off `main`. A fixture keeps its manifest as `package.fixture.json`, which becomes `package.json` in the sandbox, so GitHub doesn’t raise Dependabot alerts for a project that is never installed.

Every subagent has hand-written output cases in `evals/<agent>/output/`, which ask the main session to delegate a question and grade the report it passes back. The review agents run against `node-tasks`, a fixture with no dependencies whose tests run with `node --test`. Each case adds a seeded branch with `evals/fixtures/seed.sh <seed>`: every numbered directory under `evals/fixtures/seeds/<seed>/` becomes one commit, from `1` up, such as a change with a planted bug for a reviewer to find.

Evals run locally only. Run them for every skill a pull request adds or changes before opening it.

### What to expect

Running the evals is a person's decision, not the loop's. A run can use up the plan's usage for hours, and that is an accepted cost of checking a change.

The `review-change` runs of December 2026 found this:

- **Cost per case.** At API prices, a trigger case costs about $0.07 on Sonnet and $0.17 on Opus, and an agent's output case $0.20 to $0.40. A `review-change` trigger case costs $0.90 to $1.60: once the skill loads, the session goes on to run the whole review stack, with four Opus agents at high effort. Its 16 trigger cases cost $8 to $13 per model.
- **Usage windows.** One 5-hour window held about $15 of runs next to an interactive session. Several runs in a row used it up within minutes. After that, every case fails in seconds with "You've hit your 5-hour limit". The summary lists those as runs that failed to run, not as misses. Rerun after the reset time it prints.
- **The review agents can't be blocked in trigger cases.** The skill only loads when the Agent tool is offered, and the eval has no way to offer it but refuse its calls: it ignores settings and hooks in the fixture repo, mocks cover MCP tools only, and `--disallow-tools` removes the tool. A 60-second timeout cuts those runs short instead. The eval records a run stopped by the timeout or by `max_turns` with an error but still grades it, and the summary counts it. A loaded `review-change` trigger case now costs about $0.35 instead of $1.20.
- **The eval misses some loads in long traces.** In two `review-change` runs the skill loaded on the first call, and the eval still reported "pattern not found" on traces of 215 KB and 332 KB, though the same pattern matches them in Node. So `evals/run.sh` grades trigger cases again from the saved traces with `evals/scripts/regrade.mjs`, and keeps the eval's grade as `evalPassed` where the two differ. It counts only the main session's events, so a subagent loading a skill is neither a hit nor a false one. It regrades the saved results on every run, so a change to its rules needs no new runs.
- **The llm judge can be wrong.** The judge, Haiku by default, failed a verifier report that met every part of its criteria. Where a criterion is a fixed heading or phrase, a `regex` grader is cheaper and doesn't vary.
- **Errors that aren't the skill's.** A revoked login ("OAuth token revoked") fails every case in seconds, like a usage limit. Log in again with `claude auth login`, then rerun the same command.
- **Run counts.** `evals/run.sh` runs each case once. Before the changes above, trigger cases ran up to 15 turns, and about one run in ten reached that limit while doing the task after the answer was settled. Calling `claude plugin eval --case` directly runs each case three times, unless you pass `--runs 1`.

## Validate

```sh
claude plugin validate .
npx skills add . --list
tests/run.sh
```

## License

MIT
