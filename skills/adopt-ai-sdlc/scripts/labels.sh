#!/usr/bin/env bash
# Creates the agent pipeline's labels in a GitHub repository. Labels that
# already exist are left alone, including their colors and descriptions, so
# running it again changes nothing.
# Usage: labels.sh [owner/repo]   (default: the repository in the current directory)
set -euo pipefail

repo="${1:-$(gh repo view --json nameWithOwner --jq .nameWithOwner)}"

# name|color|description
# Colors say whose turn it is: yellow for the owner, blue for the loop, red when
# the pipeline is stuck. Classifications get their own colors.
labels=(
  "agent|5319e7|The pipeline may work on this issue"
  "intent:needs-grilling|fbca04|Owner: run a grilling session to write the intent and spec"
  "spec:needs-review|fbca04|Owner: the spec is written and waiting for approval"
  "spec:approved|1d76db|Loop: intent and spec approved; the plan comes next"
  "plan:needs-review|fbca04|Owner: the plan is in a draft PR waiting for review"
  "plan:changes-requested|1d76db|Loop: revise the plan from the PR comments"
  "plan:approved|1d76db|Loop: plan approved; the build comes next"
  "build:in-progress|1d76db|Loop: building the plan"
  "pr:needs-review|fbca04|Owner: the PR passed review and verification and waits for a merge"
  "pr:changes-requested|1d76db|Loop: address the owner's review on the PR"
  "agent:blocked|b60205|Owner: the pipeline can't go on; the latest comment says why"
  "risk:low|c5def5|Routine change: the build marks the PR ready for review"
  "risk:high|d93f0b|Needs the owner's full review; the build leaves the PR as a draft"
)

existing="$(gh label list --repo "$repo" --limit 1000 --json name --jq '.[].name')"

for label in "${labels[@]}"; do
  IFS="|" read -r name color description <<<"$label"
  if grep -qxF -- "$name" <<<"$existing"; then
    echo "exists   $name"
  else
    gh label create "$name" --repo "$repo" --color "$color" --description "$description" >/dev/null
    echo "created  $name"
  fi
done
