#!/usr/bin/env bash
# Moves an issue to the spec stage the grilling session ended in: `approved`
# (with exactly one risk label) or `needs-review`. Removes every other stage
# label on the issue, so it keeps at most one. Skips labeling, without an
# error, when the repository doesn't have the labels (it hasn't adopted the
# pipeline), so grilling works standalone.
#
# Usage: spec-labels.sh <owner/repo> <issue> approved <risk:low|risk:high>
#        spec-labels.sh <owner/repo> <issue> needs-review
# Exit codes: 0 labeled or skipped, 2 usage error.
set -euo pipefail

usage() {
  sed -n '2,10s/^# \{0,1\}//p' "$0" >&2
  exit 2
}

[[ $# -ge 3 ]] || usage
repo="$1"
issue="$2"
case "$3" in
  approved)
    [[ "${4:-}" == risk:low || "${4:-}" == risk:high ]] || usage
    add=(spec:approved "$4")
    ;;
  needs-review)
    [[ $# == 3 ]] || usage
    add=(spec:needs-review)
    ;;
  *) usage ;;
esac

# Every stage label from adopt-ai-sdlc, and both risk labels.
stages=(intent:needs-grilling spec:needs-review spec:approved plan:needs-review
  plan:changes-requested plan:approved build:in-progress pr:needs-review
  pr:changes-requested agent:blocked)
risks=(risk:low risk:high)

existing="$(gh label list --repo "$repo" --limit 1000 --json name --jq '.[].name')"
for label in "${add[@]}"; do
  if ! grep -qxF -- "$label" <<<"$existing"; then
    echo "skipped: $repo has no $label label, so the issue keeps its labels"
    exit 0
  fi
done

current="$(gh issue view "$issue" --repo "$repo" --json labels --jq '.labels[].name')"
has() { grep -qxF -- "$1" <<<"$current"; }
wanted() {
  local label
  for label in "${add[@]}"; do [[ "$label" == "$1" ]] && return 0; done
  return 1
}

to_add=()
for label in "${add[@]}"; do
  has "$label" || to_add+=("$label")
done
to_remove=()
# A needs-review session leaves the risk alone: it is only confirmed on approval.
remove_from=("${stages[@]}")
[[ "$3" == approved ]] && remove_from+=("${risks[@]}")
for label in "${remove_from[@]}"; do
  if has "$label" && ! wanted "$label"; then
    to_remove+=("$label")
  fi
done

if [[ ${#to_add[@]} == 0 && ${#to_remove[@]} == 0 ]]; then
  echo "unchanged: #$issue already has $(IFS=,; echo "${add[*]}")"
  exit 0
fi

args=()
[[ ${#to_add[@]} -gt 0 ]] && args+=(--add-label "$(IFS=,; echo "${to_add[*]}")")
[[ ${#to_remove[@]} -gt 0 ]] && args+=(--remove-label "$(IFS=,; echo "${to_remove[*]}")")
gh issue edit "$issue" --repo "$repo" "${args[@]}" >/dev/null
echo "labeled #$issue: added ${to_add[*]:-nothing}; removed ${to_remove[*]:-nothing}"
