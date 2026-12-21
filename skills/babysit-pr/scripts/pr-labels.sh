#!/usr/bin/env bash
# Moves the pr:* label on a pull request's linked issue: `changes-requested`
# when the owner asked for changes, `needs-review` when the PR is ready for the
# owner, or adds `agent:blocked` when babysitting gave up. Touches no other
# label. Skips labeling, without an error, when the repository doesn't have the
# label (it hasn't adopted the pipeline), so babysitting works standalone.
#
# Usage: pr-labels.sh <owner/repo> <issue> changes-requested|needs-review|blocked
# Exit codes: 0 labeled or skipped, 2 usage error.
set -euo pipefail

usage() {
  sed -n '2,9s/^# \{0,1\}//p' "$0" >&2
  exit 2
}

[[ $# == 3 ]] || usage
repo="$1"
issue="$2"
case "$3" in
  changes-requested) add=pr:changes-requested remove=pr:needs-review ;;
  needs-review) add=pr:needs-review remove=pr:changes-requested ;;
  blocked) add=agent:blocked remove="" ;;
  *) usage ;;
esac

existing="$(gh label list --repo "$repo" --limit 1000 --json name --jq '.[].name')"
if ! grep -qxF -- "$add" <<<"$existing"; then
  echo "skipped: $repo has no $add label, so the issue keeps its labels"
  exit 0
fi

current="$(gh issue view "$issue" --repo "$repo" --json labels --jq '.labels[].name')"
has() { grep -qxF -- "$1" <<<"$current"; }

args=()
has "$add" || args+=(--add-label "$add")
[[ -n "$remove" ]] && has "$remove" && args+=(--remove-label "$remove")

if [[ ${#args[@]} == 0 ]]; then
  echo "unchanged: #$issue already has $add"
  exit 0
fi

gh issue edit "$issue" --repo "$repo" "${args[@]}" >/dev/null
echo "labeled #$issue: ${args[*]}"
