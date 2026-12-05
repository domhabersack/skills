#!/bin/bash
# Runs the eval suite against this plugin once per model and prints trigger
# rates per model.
# Usage: evals/run.sh [skill or agent...]   (none: run every case)
#
# EVAL_MODELS (default "sonnet opus") lists the models to run; each must pass.
# EVAL_RUNS (default 1) sets the runs per case for every model, and
# EVAL_CONCURRENCY (default 4) the cases at once. To confirm a close result,
# rerun with EVAL_RUNS=3.
#
# Runs resume. Each case's result is saved under evals/results/rounds/, in a
# round named after a hash of the plugin, the eval cases and EVAL_RUNS. Running
# again with nothing changed skips every case that finished and runs only the
# rest, such as the cases a usage limit stopped. Any change to a skill, agent
# or case starts a new round. EVAL_FRESH=1 starts a new round anyway, and keeps
# the old one next to it.
set -euo pipefail

cd "$(dirname "$0")/.."

read -r -a models <<<"${EVAL_MODELS:-sonnet opus}"
runs="${EVAL_RUNS:-1}"

# Every case is named <skill or agent>/<arm>/<name>, so the first part picks
# the cases for the names given.
cases=()
while IFS= read -r name; do
  if [[ $# -eq 0 || " $* " == *" ${name%%/*} "* ]]; then
    cases+=("$name")
  fi
done < <(find evals -name case.yaml -not -path 'evals/results/*' \
  -exec awk '/^name:/ { print $2; exit }' {} \; | sort)
if [[ ${#cases[@]} -eq 0 ]]; then
  echo "No eval cases for: $*. Check the names." >&2
  exit 1
fi

fingerprint="$(
  {
    echo "runs=$runs"
    find .claude-plugin skills agents evals -type f \
      -not -path 'evals/results/*' -not -name .DS_Store -print0 |
      sort -z | xargs -0 shasum
  } | shasum | cut -c1-12
)"
# EVAL_ROUNDS_DIR moves the rounds elsewhere, for the runner's own tests.
round="${EVAL_ROUNDS_DIR:-evals/results/rounds}/$fingerprint"
if [[ "${EVAL_FRESH:-}" == 1 && -d "$round" ]]; then
  mv "$round" "$round.$(date +%Y%m%dT%H%M%S)"
fi

# One `claude plugin eval` per case, so each result is saved as soon as the
# case finishes. Cases stage a fixture repo with their own scaffold script and
# need Bash, Edit and Write to make changes. --threshold 0 leaves pass or fail
# to the summary. Once a case reports the usage limit, the cases not started
# yet are skipped instead of each failing on it.
run_case() {
  local name="$1" dir="$round/$model/${1//\//__}"
  [[ -e "$round/$model/.limit" ]] && return 0
  mkdir -p "$dir"
  claude plugin eval . \
    --trust-plugin \
    --scaffold \
    --allow-tools Bash Edit Write \
    --ablation none \
    --model "$model" \
    --runs "$runs" \
    --case "$name" \
    --threshold 0 \
    --no-publish \
    --output-dir "$dir" \
    --report "$dir/report.html" \
    --json "$dir/result.json" </dev/null >"$dir/log.txt" 2>&1 || true
  local status
  status="$(node evals/scripts/case-status.mjs "$dir/result.json")"
  case "$status" in
    done) echo "  $name" ;;
    limit*)
      echo "${status#limit }" >"$round/$model/.limit"
      echo "  $name: stopped by the usage limit"
      ;;
    *) echo "  $name: failed to run, see $dir/log.txt" ;;
  esac
}
export -f run_case
export round runs

status=0
results=()
for model in "${models[@]}"; do
  export model
  mkdir -p "$round/$model"
  rm -f "$round/$model/.limit"
  todo=()
  for name in "${cases[@]}"; do
    dir="$round/$model/${name//\//__}"
    if [[ "$(node evals/scripts/case-status.mjs "$dir/result.json")" != done ]]; then
      todo+=("$name")
    fi
  done
  echo "== $model: ${#todo[@]} of ${#cases[@]} cases to run ($round)"
  if [[ ${#todo[@]} -gt 0 ]]; then
    printf '%s\n' "${todo[@]}" |
      xargs -P "${EVAL_CONCURRENCY:-4}" -I{} bash -c 'run_case "$1"' _ {}
  fi
  results+=("$model=$round/$model")
  if [[ -e "$round/$model/.limit" ]]; then
    echo "Usage limit: $(cat "$round/$model/.limit")"
    echo "Run the same command again after the reset to finish the cases left."
    status=1
    # The other models share the limit, so they would only fail too.
    break
  fi
done

if [[ ${#results[@]} -gt 0 ]]; then
  node evals/scripts/summary.mjs \
    --skills "$(IFS=,; echo "$*")" \
    --cases "$(IFS=,; echo "${cases[*]}")" \
    "${results[@]}" || status=1
fi
exit "$status"
