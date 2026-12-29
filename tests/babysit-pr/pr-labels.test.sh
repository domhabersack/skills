#!/usr/bin/env bash
# Tests skills/babysit-pr/scripts/pr-labels.sh against a fake gh that keeps the
# repository's labels and the issue's labels in files.
set -euo pipefail

script="$(cd "$(dirname "$0")/../.." && pwd)/skills/babysit-pr/scripts/pr-labels.sh"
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

printf '%s\n' agent plan:approved build:in-progress pr:needs-review pr:changes-requested \
  agent:blocked risk:high >"$LABELS"

# A changes-requested review swaps pr:needs-review for pr:changes-requested.
printf 'agent\npr:needs-review\nrisk:high\n' >"$ISSUE"
run octocat/hello 42 changes-requested
[[ $code == 0 ]] || fail "changes-requested should succeed: $out"
grep -qx 'issue edit 42 --repo octocat/hello --add-label pr:changes-requested --remove-label pr:needs-review' "$CALLS" ||
  fail "changes-requested should swap the pr labels: $(cat "$CALLS")"

# A ready run swaps back.
printf 'agent\npr:changes-requested\n' >"$ISSUE"
run octocat/hello 42 needs-review
grep -qx 'issue edit 42 --repo octocat/hello --add-label pr:needs-review --remove-label pr:changes-requested' "$CALLS" ||
  fail "needs-review should swap the pr labels back: $(cat "$CALLS")"

# A ready run adds pr:needs-review even when no pr label was there, and leaves
# other stages' labels alone.
printf 'agent\nbuild:in-progress\nrisk:high\n' >"$ISSUE"
run octocat/hello 42 needs-review
grep -qx 'issue edit 42 --repo octocat/hello --add-label pr:needs-review' "$CALLS" ||
  fail "needs-review should add the label and remove nothing: $(cat "$CALLS")"

# Giving up adds agent:blocked and touches nothing else.
printf 'agent\npr:changes-requested\n' >"$ISSUE"
run octocat/hello 42 blocked
grep -qx 'issue edit 42 --repo octocat/hello --add-label agent:blocked' "$CALLS" ||
  fail "blocked should only add agent:blocked: $(cat "$CALLS")"

# Labels already in place need no edit.
printf 'agent\npr:needs-review\n' >"$ISSUE"
run octocat/hello 42 needs-review
[[ $code == 0 && ! -s "$CALLS" ]] || fail "nothing to change should make no edit: $(cat "$CALLS")"
[[ "$out" == unchanged:* ]] || fail "nothing to change should say unchanged: $out"

# A repository without the label is skipped without an error.
printf '%s\n' bug enhancement >"$LABELS"
printf 'bug\n' >"$ISSUE"
run octocat/hello 42 needs-review
[[ $code == 0 && ! -s "$CALLS" ]] || fail "a missing label should skip without an edit: $(cat "$CALLS")"
[[ "$out" == skipped:* ]] || fail "a missing label should say skipped: $out"

# Usage errors exit 2.
run octocat/hello 42 approved
[[ $code == 2 ]] || fail "an unknown move should be a usage error, got $code"
run octocat/hello 42
[[ $code == 2 ]] || fail "a missing move should be a usage error, got $code"
