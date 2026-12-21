#!/bin/bash
# Runs the eval suite against this plugin once per model and prints trigger
# rates per model.
# Usage: evals/run.sh [name...]   (none: run every case)
#
# A name is a skill or agent, which picks all of its cases, or a case name
# such as engineering-standards/plain/add-rate-limit, which picks just that one.
#
# EVAL_MODELS (default "sonnet opus") lists the models to run; each must pass.
# EVAL_RUNS (default 1) sets the runs per case for every model, and
# EVAL_CONCURRENCY (default 4) the cases at once. To confirm a close result,
# rerun just that case with EVAL_RUNS=3.
#
# Runs resume. Each case's result is saved under evals/results/cases/ with a
# fingerprint: a hash of the plugin (skills, agents, manifest), the fixtures,
# the case's own folder and EVAL_RUNS. A case runs again only when it has no
# result for that fingerprint yet, such as after a usage limit stopped the run
# or a change to what it tests. EVAL_FRESH=1 runs every case again.
set -euo pipefail

cd "$(dirname "$0")/.."

read -r -a models <<<"${EVAL_MODELS:-sonnet opus}"
runs="${EVAL_RUNS:-1}"
# EVAL_RESULTS_DIR moves the results elsewhere, for the runner's own tests.
results_dir="${EVAL_RESULTS_DIR:-evals/results/cases}"

picked() {
  local name="$1" arg
  [[ ${#names[@]} -eq 0 ]] && return 0
  for arg in "${names[@]}"; do
    [[ "$name" == "$arg" || "$name" == "$arg"/* ]] && return 0
  done
  return 1
}
names=("$@")

hashes() {
  find "$@" -type f -not -name .DS_Store -print0 | sort -z | xargs -0 shasum
}
base="$({ echo "runs=$runs"; hashes .claude-plugin skills agents evals/fixtures; } | shasum)"

# Every case is named <skill or agent>/<arm>/<name>.
cases=()
fingerprints=()
while IFS=$'\t' read -r name dir; do
  if picked "$name"; then
    cases+=("$name")
    fingerprints+=("$({ echo "$base"; hashes "$dir"; } | shasum | cut -c1-12)")
  fi
done < <(find evals -name case.yaml -not -path 'evals/results/*' \
  -exec awk '/^name:/ { dir = FILENAME; sub("/case.yaml$", "", dir); print $2 "\t" dir; exit }' {} \; |
  sort)
if [[ ${#cases[@]} -eq 0 ]]; then
  echo "No eval cases for: $*. Check the names." >&2
  exit 1
fi

# --keep-temp leaves each run's scratch folder behind, since its trace is the
# only record of what the model did. Copy the traces next to the result as
# trace-1.jsonl, trace-2.jsonl, ... and remove the scratch folders. The eval
# leaves parts of them read-only, so they are made writable first.
keep_traces() {
  local dir="$1" i=0 trace
  rm -f "$dir"/trace-*.jsonl
  [[ -s "$dir/result.json" ]] || return 0
  while IFS= read -r trace; do
    i=$((i + 1))
    [[ -f "$trace" ]] && cp "$trace" "$dir/trace-$i.jsonl"
    case "$trace" in
      */e-*/out/trace.jsonl)
        chmod -R u+rwx "${trace%/out/trace.jsonl}"
        rm -rf "${trace%/out/trace.jsonl}"
        ;;
    esac
  done < <(node -e 'const r = JSON.parse(require("fs").readFileSync(process.argv[1], "utf8"));
    for (const c of r.cases ?? []) for (const x of c.arms?.with ?? []) console.log(x.tracePath ?? "")' "$dir/result.json")
}

# regrade.mjs then grades trigger cases again from those traces, since the
# eval misses some loads in long traces. It also runs over the saved results at
# the start of each model's run, so a change to its rules needs no new runs.
#
# One `claude plugin eval` per case, so each result is saved as soon as the
# case finishes. Cases stage a fixture repo with their own scaffold script and
# need Bash, Edit and Write to make changes. --threshold 0 leaves pass or fail
# to the summary. Once a case reports the usage limit, the cases not started
# yet are skipped instead of each failing on it.
run_case() {
  local name="${1%% *}" fingerprint="${1##* }"
  local dir="$results_dir/$model/${name//\//__}"
  [[ -e "$results_dir/$model/.limit" ]] && return 0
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
    --keep-temp \
    --no-publish \
    --output-dir "$dir" \
    --report "$dir/report.html" \
    --json "$dir/result.json" </dev/null >"$dir/log.txt" 2>&1 || true
  echo "$fingerprint" >"$dir/fingerprint"
  keep_traces "$dir"
  [[ -s "$dir/result.json" ]] && node evals/scripts/regrade.mjs "$dir/result.json"
  local status
  status="$(node evals/scripts/case-status.mjs "$dir/result.json")"
  case "$status" in
    done) echo "  $name" ;;
    limit*)
      echo "${status#limit }" >"$results_dir/$model/.limit"
      echo "  $name: stopped by the usage limit"
      ;;
    *) echo "  $name: failed to run, see $dir/log.txt" ;;
  esac
}
export -f run_case keep_traces
export results_dir runs

status=0
results=()
for model in "${models[@]}"; do
  export model
  mkdir -p "$results_dir/$model"
  rm -f "$results_dir/$model/.limit"
  find "$results_dir/$model" -name result.json -size +0 -exec node evals/scripts/regrade.mjs {} +
  todo=()
  for i in "${!cases[@]}"; do
    dir="$results_dir/$model/${cases[$i]//\//__}"
    if [[ "${EVAL_FRESH:-}" == 1 ||
      "$(cat "$dir/fingerprint" 2>/dev/null)" != "${fingerprints[$i]}" ||
      "$(node evals/scripts/case-status.mjs "$dir/result.json")" != done ]]; then
      todo+=("${cases[$i]} ${fingerprints[$i]}")
      # A result that no longer counts mustn't reach the summary if this run
      # stops before the case runs again.
      rm -f "$dir/result.json" "$dir/fingerprint"
    fi
  done
  echo "== $model: ${#todo[@]} of ${#cases[@]} cases to run"
  if [[ ${#todo[@]} -gt 0 ]]; then
    printf '%s\n' "${todo[@]}" |
      xargs -P "${EVAL_CONCURRENCY:-4}" -I{} bash -c 'run_case "$1"' _ {}
  fi
  results+=("$model=$results_dir/$model")
  if [[ -e "$results_dir/$model/.limit" ]]; then
    echo "Usage limit: $(cat "$results_dir/$model/.limit")"
    echo "Run the same command again after the reset to finish the cases left."
    status=1
    # The other models share the limit, so they would only fail too.
    break
  fi
done

# The summary checks that each skill or agent named has results, so it gets
# their names, not the case names.
skills=()
for arg in "$@"; do skills+=("${arg%%/*}"); done
node evals/scripts/summary.mjs \
  --skills "$(IFS=,; echo "${skills[*]-}")" \
  --cases "$(IFS=,; echo "${cases[*]}")" \
  "${results[@]}" || status=1
exit "$status"
