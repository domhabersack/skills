#!/usr/bin/env bash
# Tests skills/babysit-pr/scripts/trusted-pr.sh against a fake gh that answers
# the PR view from $PRVIEW and the author's permission from $PERM.
set -euo pipefail

script="$(cd "$(dirname "$0")/../.." && pwd)/skills/babysit-pr/scripts/trusted-pr.sh"
dir="$(mktemp -d)"
trap 'rm -rf "$dir"' EXIT

mkdir "$dir/bin"
cat >"$dir/bin/gh" <<'GH'
#!/usr/bin/env bash
# Fake gh. An empty $PERM fails the permission lookup like GitHub's 404.
case "$1 $2" in
  "repo view") echo octocat/hello ;;
  "pr view") cat "$PRVIEW" ;;
  *)
    if [[ "$1" == api && "$2" == repos/octocat/hello/collaborators/teammate/permission ]]; then
      [[ -s "$PERM" ]] || { echo "gh: Not Found (HTTP 404)" >&2; exit 1; }
      cat "$PERM"
    else
      echo "unexpected: gh $*" >&2
      exit 1
    fi
    ;;
esac
GH
chmod +x "$dir/bin/gh"
export PATH="$dir/bin:$PATH" PRVIEW="$dir/prview" PERM="$dir/perm"

fail() { echo "  $name: $1" >&2; exit 1; }
run() { code=0; out="$("$script" "$@" 2>&1)" || code=$?; }
pr() { printf '{"isCrossRepository": %s, "author": {"login": "teammate"}}\n' "$1" >"$PRVIEW"; }

for permission in admin maintain write; do
  name="own repo, $permission author"
  pr false
  echo "$permission" >"$PERM"
  run 7
  [[ $code == 0 ]] || fail "should be trusted, got $code: $out"
done

name="fork"
pr true
echo admin >"$PERM"
run 7
[[ $code == 1 && "$out" == "refused: PR #7 comes from a fork"* ]] || fail "should refuse a fork, got $code: $out"

name="read author"
pr false
echo read >"$PERM"
run 7
[[ $code == 1 && "$out" == "refused: @teammate has no write access to octocat/hello"* ]] ||
  fail "should refuse a read author, got $code: $out"

name="unknown author"
: >"$PERM"
run 7
[[ $code == 1 && "$out" == refused:* ]] || fail "a failed lookup should refuse, got $code: $out"

name="usage"
run
[[ $code == 2 ]] || fail "no PR should be a usage error, got $code"
