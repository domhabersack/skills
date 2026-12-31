#!/usr/bin/env bash
# Tests skills/grill/scripts/spec-labels.sh against a fake gh that keeps the
# repository's labels and the issue's labels in files.
set -euo pipefail

script="$(cd "$(dirname "$0")/../.." && pwd)/skills/grill/scripts/spec-labels.sh"
dir="$(mktemp -d)"
trap 'rm -rf "$dir"' EXIT

mkdir "$dir/bin"
cat >"$dir/bin/gh" <<'GH'
#!/usr/bin/env bash
# Fake gh: `label list` prints the names in $LABELS, `issue view` prints the
# names in $ISSUE, `issue edit` logs the call.
case "$1 $2" in
  "label list") cat "$LABELS" ;;
  "issue view") cat "$ISSUE" ;;
  "issue edit") echo "$*" >>"$CALLS" ;;
  *) echo "unexpected: gh $*" >&2; exit 1 ;;
esac
GH
chmod +x "$dir/bin/gh"
export PATH="$dir/bin:$PATH" LABELS="$dir/labels" ISSUE="$dir/issue" CALLS="$dir/calls"

fail() { echo "  $1" >&2; exit 1; }

# run [args...]: runs the script, keeping its output in $out and exit code in $code.
run() {
  : >"$CALLS"
  code=0
  out="$("$script" "$@" 2>&1)" || code=$?
}

printf '%s\n' agent bug intent:needs-grilling spec:needs-review spec:approved \
  plan:needs-review risk:low risk:high >"$LABELS"

# Approving swaps the grilling label for spec:approved and adds the risk.
printf 'agent\nbug\nintent:needs-grilling\n' >"$ISSUE"
run octocat/hello 42 approved risk:low
[[ $code == 0 ]] || fail "approved should succeed: $out"
grep -qx 'issue edit 42 --repo octocat/hello --add-label spec:approved,risk:low --remove-label intent:needs-grilling' "$CALLS" ||
  fail "approved should add spec:approved and risk:low and remove intent:needs-grilling: $(cat "$CALLS")"

# Approving later, from spec:needs-review, replaces a risk proposed earlier.
printf 'agent\nspec:needs-review\nrisk:low\n' >"$ISSUE"
run octocat/hello 42 approved risk:high
grep -qx 'issue edit 42 --repo octocat/hello --add-label spec:approved,risk:high --remove-label spec:needs-review,risk:low' "$CALLS" ||
  fail "approved should leave exactly one risk label and one stage label: $(cat "$CALLS")"

# Ending without approval swaps the grilling label for spec:needs-review.
printf 'agent\nintent:needs-grilling\n' >"$ISSUE"
run octocat/hello 42 needs-review
[[ $code == 0 ]] || fail "needs-review should succeed: $out"
grep -qx 'issue edit 42 --repo octocat/hello --add-label spec:needs-review --remove-label intent:needs-grilling' "$CALLS" ||
  fail "needs-review should add spec:needs-review and remove intent:needs-grilling: $(cat "$CALLS")"

# Labels already in place need no edit.
printf 'agent\nspec:approved\nrisk:high\n' >"$ISSUE"
run octocat/hello 42 approved risk:high
[[ $code == 0 && ! -s "$CALLS" ]] || fail "nothing to change should make no edit: $(cat "$CALLS")"

# A repository without the pipeline labels is skipped, so grilling works standalone.
printf 'bug\n' >"$LABELS"
printf 'bug\n' >"$ISSUE"
run octocat/hello 42 approved risk:low
[[ $code == 0 ]] || fail "missing labels should not be an error: $out"
[[ ! -s "$CALLS" ]] || fail "missing labels should make no edit: $(cat "$CALLS")"
grep -q '^skipped' <<<"$out" || fail "missing labels should say they were skipped: $out"

# Bad arguments are usage errors.
run octocat/hello 42 approved
[[ $code == 2 ]] || fail "approved without a risk should exit 2, got $code: $out"
run octocat/hello 42 approved risk:medium
[[ $code == 2 ]] || fail "an unknown risk should exit 2, got $code: $out"
run octocat/hello 42 merged
[[ $code == 2 ]] || fail "an unknown stage should exit 2, got $code: $out"
[[ ! -s "$CALLS" ]] || fail "usage errors should make no edit"
