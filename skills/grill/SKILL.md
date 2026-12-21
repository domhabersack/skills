---
name: grill
description: Use when the owner wants to work out what a change should do before anyone plans or builds it, through a live interview that turns a GitHub issue or a rough idea into an approved intent.md and spec.md. Asks one question at a time, each with a recommended answer and the reason for it, looks up in the code whatever the code can answer, and commits the files only after the owner approves. Use for `/grill #12`, `/grill owner/repo#12`, `/grill <idea>`, `/skills:grill`, “grill me on issue 31”, “interview me until the requirements are clear”, “let’s spec this out together, you ask and I decide”, or an issue labeled `intent:needs-grilling`. Not for writing or editing an intent or spec without an interview (sdlc-artifacts), writing a plan, building or reviewing code, or answering a question about the code.
---

# Grill

A grilling session turns an issue or an idea into an approved intent and spec. You ask, the owner decides. Every decision the spec needs comes from the owner. Every fact comes from the code. When the session ends, the spec says what the change must do and how to tell it is done, and someone who never saw the conversation can plan from it.

Load `sdlc-artifacts` before you write either file. It says where they live, their sections, and what makes an acceptance criterion measurable. Load `engineering-standards` before the commit.

## 1. Find the starting point

The argument is one of these:

- **`#12`**: an issue in the current repository.
- **`owner/repo#12`**: an issue in another repository. Work in a local clone of it. If you can't find one, ask where it is.
- **Free text**: an idea with no issue. Offer to open an issue for it. Without one, the session skips labels, the folder is `docs/changes/<slug>/`, and the branch is `agent/<slug>`.

For an issue, read it with its comments: `gh issue view <n> --repo <owner/repo> --json number,title,body,author,labels,comments`. Then check for an earlier session: a branch `agent/<n>-*` on the remote or locally, or a folder `docs/changes/<n>-*/`. If one has an intent or spec, continue from those files instead of starting over. Their Decisions section is the log so far, and the open questions are what's left.

## 2. Survey before you ask

Before the first question, run the `skills:code-searcher` agent in survey mode on the area the issue touches: “survey <area>: what exists, who uses it, which tests cover it, which conventions apply”. Also read the repository’s `CLAUDE.md`, its `REVIEW.md`, and the descriptions of the skills installed in the session. They are policy, and the spec must not break them without saying so.

If the agent isn’t available, for example because only the skills were installed, search the code yourself with the same questions.

## 3. Interview

Walk the decision tree depth first. Start with the problem and the outcome (the intent). Then go through the behavior, edge cases, data, interfaces, and how to tell it is done (the spec). Settle each question and the questions it opens before you move to the next branch.

For every question:

1. **Check whether the code can answer it.** If it can, ask `skills:code-searcher` (one narrow question) or look it up, and tell the owner what you found in one line with its `path:line`. Never ask the owner what the code can answer: where something is, how it works today, which convention files follow, whether a test exists. The owner’s attention is the scarce part of the session, and the code is a better source for facts than anyone’s memory of it.
2. **Ask one question at a time.** Never ask a batch: each answer changes which questions come next, and a batch gets quick answers to the ones that matter most.
3. **Recommend an answer, and give the reason**, based on the survey, the code, and the policies. When the choices fit two to four distinct options, use AskUserQuestion with the recommended option first, its label ending in “(Recommended)”. Otherwise ask in plain text and put the recommendation first.
4. **Record the decision**: what was chosen and why, plus the rejected option when it was close.
5. **Flag policy conflicts right away.** If an answer would break a `CLAUDE.md` rule, a `REVIEW.md` rule, or an installed skill (such as `ui-microcopy` for a user-facing string), say which rule it breaks and ask whether to change the answer or carry the conflict forward. A conflict the owner keeps goes under Concerns, with what resolving it needs. Never resolve one silently.

Keep the questions to what the spec needs. Leave out implementation details that the plan will settle, such as file order and test names, unless the owner cares about them.

Stop when no branch is open: every requirement is stated, every acceptance criterion can be checked, and every open question is either decided or carried forward as a concern. Then summarize the decisions in a short list.

## 4. Write the intent and spec

Create a worktree for the branch, from the default branch, so the owner’s checkout is left alone:

```bash
git fetch origin
git worktree add ../<repo>-<n>-<slug> -b agent/<n>-<slug> origin/<default branch>
```

Without an issue, leave out `<n>-` in the paths and the branch name. If the branch already exists from an earlier session, add a worktree of that branch instead. Write `docs/changes/<n>-<slug>/intent.md` and `spec.md` there, following `sdlc-artifacts`, with Status `draft`. Every decision goes under Decisions, and every acceptance criterion gets a `Verified by:` line.

## 5. Propose a risk level

Propose `risk:low` or `risk:high`, with the reason:

- **`risk:low`**: the change stays in one area and a few files, existing tests cover the code it touches, and the Concerns name nothing about security, data loss, migrations, or a public interface.
- **`risk:high`**: anything else, or when you can’t tell. A high-risk pull request stays a draft for the owner’s full review.

Base it on the survey: how many files and callers the change touches, and which tests cover them. Record it under Decisions, for example “Risk: low, because the change stays in `src/lib/dates.ts` and its four callers, which `dates.test.ts` covers”.

## 6. Approve

Show the owner the spec, or its path in the worktree, and ask them to approve it and the risk level together. Nothing is committed until they say so.

- **Approved:** set Status to `approved` in both files, with the risk the owner confirmed under Decisions. Commit both files as one commit, `docs: add intent and spec` with a `Refs: #<n>` footer (none without an issue), and push the branch with `git push -u origin agent/<n>-<slug>`. Then run `scripts/spec-labels.sh <owner/repo> <n> approved <risk:low|risk:high>` from this skill’s folder.
- **Changes wanted:** make them, and ask again. Approval covers the text the owner read, not later edits.
- **Not now:** the owner wants to review later, or ends the session without approving. Run `scripts/spec-labels.sh <owner/repo> <n> needs-review`. Ask whether to commit and push the drafts as they are (Status `draft`, same commit message) so they can review them on GitHub. If they decline, leave the files uncommitted in the worktree and tell them its path. A later `/grill #<n>` picks up from there, and approving then moves the issue on to `spec:approved`.

Without an issue, skip the script. It only changes labels that exist, so it does nothing in a repository that hasn’t adopted the pipeline. Report what it printed. Never push to the default branch, and never open a pull request: the plan stage does that.

Finish with the branch, the folder, the labels the issue now has, and the risk level.
