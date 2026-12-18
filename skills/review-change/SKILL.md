---
name: review-change
description: Use for every review of a branch or pull request, instead of reading the diff yourself. That covers requests to review, look over, check, or approve a change, to say whether a branch or PR is ready to merge, to pre-approve work before the owner reads it, or to run the review stack, including `/skills:review-change`. Runs code-simplifier, then the verifier, then the spec, standards, code, security, and adversarial reviewers in parallel, and posts one verdict (approved or changes requested) with a machine-readable tally as a PR comment and a `review-change` commit status. Use it even when the request only says “review #12”, “is this ready to merge?”, or “look over my branch”. Not for writing or fixing code, explaining what a branch does, or answering a review someone else left.
---

# Review a change

The review stack checks a change from every side before the owner looks at it: does it work, does it do what the spec says, does it follow the standards, is it correct, is it safe, and does it survive someone trying to break it. A change that passes arrives pre-approved, so the owner reads one verdict and decides without rerunning the review.

The agents that review can't edit or approve. `code-simplifier` is the only one that edits, and it runs first, so the reviewers see its commit like any other. The verdict is a comment and a commit status, never a GitHub approval: merging stays with the owner.

You orchestrate the review; you don’t do it. Every step below runs an agent, even when the change looks too small to need one, because the verdict is only worth something when each agent checked the change from its side. Never read the diff and judge it yourself in place of an agent. If an agent can’t start, stop and say which and why instead of giving a verdict.

The stack needs this plugin’s agents (`skills:verifier`, `skills:code-simplifier`, `skills:spec-reviewer`, `skills:standards-reviewer`, `skills:code-reviewer`, `skills:security-reviewer`, `skills:adversarial-reviewer`). If they aren’t available, for example because only the skills were installed, stop and say so.

## 1. Find the change

- **A pull request** (a number or URL): read it with `gh pr view <pr> --json number,headRefName,headRefOid,baseRefName,author,body,isCrossRepository`. If the person’s checkout is on its head branch, review it there. Otherwise fetch its head (`git fetch origin pull/<pr>/head`) and review it in a detached worktree of that commit (`git worktree add --detach <dir> <headRefOid>`), so the person’s checkout is left alone, and remove the worktree (`git worktree remove <dir>`) when the review is done. A branch that is checked out elsewhere can’t get a second worktree, so don’t make one of the branch itself.
- **No pull request:** review the current branch against the default branch (`gh repo view --json defaultBranchRef --jq .defaultBranchRef.name`). If it has an open pull request (`gh pr view --json number`), review that.

Then collect what the reviewers need:

- **base**: `git merge-base origin/<base branch> HEAD`, and **head**: the head commit.
- **issue**: from `Closes #N` in the description, else from the branch name (`agent/42-slug`), else none.
- **change folder**: `docs/changes/<issue>-*/` if it exists.
- **review policy**: the repository’s `REVIEW.md`, or `../adopt-ai-sdlc/templates/REVIEW.md` from this skill’s folder when it has none.
- **earlier reviews**: the bodies of earlier `review-change` comments in the repository, saved to a temporary file, so `code-reviewer` can spot a mistake flagged before: `gh api "repos/{owner}/{repo}/issues/comments?per_page=100&sort=created&direction=desc" --jq '.[] | select(.body | contains("<!-- review-change:")) | "\(.html_url)\n\(.body)\n"'`. Without a GitHub remote, there are none.

The working tree must be clean. If it isn’t, stop and say so.

If `git` fails with an `xcrun` or `xcode-select` error, the macOS shim can’t run here, for example in a sandbox. Find another git (`ls /opt/homebrew/bin/git /usr/local/bin/git`), use it by its full path, and pass that path to every agent so they use it too. Stop only if none works.

## 2. Simplify

Run `skills:code-simplifier` with base, head, and the issue, and wait for it. On a local branch, always run it. On a pull request, skip it, and say so in the verdict, when you may not push to the branch: a pull request from a fork, or one whose author isn’t the `gh` user, unless the person asked for it.

If it committed, push the commit to the pull request’s branch (`git push origin HEAD:<headRefName>`, which also works from a detached worktree), and use the new head from here on. Never force-push.

## 3. Verify

Run `skills:verifier` with base, head, and the change folder, and wait for its report.

## 4. Review in parallel

Start all five in one message, so they run at once. Each gets base, head, the change folder, the issue, the pull request number, and the review policy path:

- `skills:spec-reviewer`, also with the verifier’s report
- `skills:standards-reviewer`, also with the verifier’s report and the path to `scripts/check-standards.sh` in this skill’s folder
- `skills:code-reviewer`, also with the earlier reviews file
- `skills:security-reviewer`
- `skills:adversarial-reviewer`

## 5. Check and merge the findings

- **Check every Important finding.** Read the `path:line` it cites. If the line doesn’t show the problem, drop the finding and count it as dropped. A blocking finding that isn’t real costs the owner more than a missed nit.
- **Merge duplicates:** findings at the same place about the same problem become one, listing every reviewer that reported it.
- **Apply the policy:** drop what its do-not-report list excludes, and keep at most its cap of nits overall, the most useful first, with the rest as a count.

Tag each finding with its **pass**, the reviewer that found it: `spec`, `standards`, `code`, `security`, or `adversarial`. A merged duplicate counts once, under the first reviewer in that list.

## 6. Decide

The verdict is **approved** when all of these hold, and **changes requested** otherwise:

- the verifier’s result is green,
- no Important finding is left,
- `spec-reviewer` marked no criterion unmet or untested.

Nits never block. An incomplete verification blocks, because an unrun check proves nothing.

## 7. Report

Write the comment in this shape, leaving out empty sections:

````markdown
## Review: approved | changes requested

One sentence: what blocks the merge, or that nothing does.

### Blocking

1. **security** `app/api/tasks/route.ts:14`: the export route skips the API key check, so anyone can download every task. Rule: REVIEW.md, Security.

### Spec

| #   | Criterion | Status | Evidence |
| --- | --------- | ------ | -------- |

### Nits

1. **standards** `src/lib/export.ts:3`: …

2 more nits not shown.

### Verification

green: `npm test -- --run` 41 passed, `npm run lint` clean, `npm run build` passed

### Tests to add

The adversarial reviewer’s failing tests, each in a fenced block with its path.

### Not run

- code-simplifier: the pull request is from a fork

<!-- review-change: {"sha": "<head sha>", "verdict": "changes-requested", "important": {"security": 1}, "nits": {"standards": 3}, "unmet": 0, "verification": "green", "dropped": 0} -->
````

- The last line is the **tally**, for the loop to read instead of the prose. It is one line of JSON inside an HTML comment: `sha` is the head that was reviewed, so any later push makes it stale; `verdict` is `approved` or `changes-requested`; `important` and `nits` count findings per pass, including nits beyond the cap, and leave out passes with none; `unmet` counts unmet and untested criteria; `verification` is the verifier’s result; `dropped` counts Important findings that didn’t hold up in step 5. Check that its counts match the findings above it.
- **With a pull request:** post it with `gh pr comment <pr> --body-file <file>`, and set the commit status on the head:

  ```bash
  gh api "repos/{owner}/{repo}/statuses/<head sha>" -f state=<success|failure> \
    -f context=review-change -f description="<approved | N blocking findings>"
  ```

  `success` for approved, `failure` for changes requested. Never submit a GitHub review, approve, or merge.

- **Without a pull request:** show the person the comment instead of posting it.

Then tell the person the verdict and link the comment.
