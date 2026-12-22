#!/usr/bin/env bash
# PreToolUse hook on Bash. Inside the pr-babysitter agent, blocks the commands
# that pass the owner's gate: merging, approving, pushing to the default
# branch, and force-pushing outside agent/*. Lets every other session and agent
# through untouched. It matches command text, so it guards against mistakes;
# branch protection is the real gate.
#
# Usage: guard-gates.sh < hook-input.json
# Exit codes: 0 allowed, 2 blocked (reason on stderr), also when it can't
# check the command; 1 jq missing (shown, not blocking).
set -euo pipefail

if ! command -v jq >/dev/null; then
  echo "guard-gates: jq is missing, so the merge guard can't check this command" >&2
  exit 1
fi

input="$(cat)"
[[ "$(jq -r '.agent_type // ""' <<<"$input")" == skills:pr-babysitter ]] || exit 0
command="$(jq -r '.tool_input.command // ""' <<<"$input")"
cwd="$(jq -r '.cwd // ""' <<<"$input")"
[[ -d "$cwd" ]] && cd "$cwd"
# From here on, a command the guard can't check is blocked, not let through.
trap 'echo "guard-gates: blocked a command the merge guard could not check." >&2; exit 2' ERR

block() {
  echo "guard-gates: blocked $1. The pr-babysitter agent may not merge, approve, push to the default branch, or force-push outside agent/*. Leave the PR as it is, report it as ready, and ask the owner to merge or approve on GitHub." >&2
  exit 2
}

# The default branch: origin/HEAD, else what the remote says, else main.
default_branch() {
  local branch=""
  # A rename on GitHub leaves origin/HEAD pointing at a pruned branch.
  git rev-parse -q --verify refs/remotes/origin/HEAD >/dev/null &&
    branch="$(git symbolic-ref --short refs/remotes/origin/HEAD 2>/dev/null || true)"
  branch="${branch#origin/}"
  [[ -n "$branch" ]] ||
    branch="$(GIT_TERMINAL_PROMPT=0 git ls-remote --symref origin HEAD 2>/dev/null |
      awk '$1 == "ref:" { sub("^refs/heads/", "", $2); print $2; exit }' || true)"
  echo "${branch:-main}"
}

# The branch a push without a refspec pushes: the one an earlier
# `git checkout`/`git switch` in the same command moved to, else HEAD.
switched_branch=""
previous_branch=""
git_options=()
current_branch() {
  if [[ -n "$switched_branch" ]]; then
    echo "$switched_branch"
  else
    git ${git_options[@]+"${git_options[@]}"} rev-parse --abbrev-ref HEAD 2>/dev/null || true
  fi
}

# Splits a shell command into simple commands, one per line, with words
# separated by \037 and quotes removed. Splits on ; & | ( ) and newlines
# outside quotes, joins backslash-continued lines, drops redirection targets
# and here-document bodies, and adds the commands inside $(...) and `...`.
tokenize() {
  awk '
    function flush_word() {
      if (in_word) {
        if (drop_next) drop_next = 0
        else { segment = segment (count ? "\037" : "") word; count++ }
      }
      word = ""; in_word = 0
    }
    function flush_segment() {
      flush_word()
      if (count) print segment
      segment = ""; count = 0
    }
    function closing(s, i,    depth, c) {
      depth = 1
      for (; i <= length(s); i++) {
        c = substr(s, i, 1)
        if (c == "\047") { i += index(substr(s, i + 1), "\047"); continue }
        if (c == "(") depth++
        if (c == ")" && --depth == 0) return i
      }
      return length(s) + 1
    }
    # $(...), <(...), >(...) or `...` starting at i: queues its contents and
    # returns the index after it.
    function substitution(s, i,    j) {
      if (substr(s, i, 1) == "`") {
        j = index(substr(s, i + 1), "`"); if (!j) j = length(s) - i + 1
        pending[++pending_count] = substr(s, i + 1, j - 1)
        return i + j + 1
      }
      j = closing(s, i + 2)
      pending[++pending_count] = substr(s, i + 2, j - i - 2)
      return j + 1
    }
    function tokenize(s,    n, i, c, d, quote, heredoc, line) {
      n = length(s); i = 1; quote = ""; heredoc = ""
      while (i <= n) {
        c = substr(s, i, 1); d = substr(s, i + 1, 1)
        if (quote == "\047") {
          if (c == "\047") quote = ""; else word = word (c == "\n" ? " " : c)
          i++; continue
        }
        if (quote == "\"") {
          if (c == "\"") { quote = ""; i++; continue }
          if (c == "\\" && d == "\n") { i += 2; continue }
          if (c == "\\" && index("\"\\$`", d)) { word = word d; i += 2; continue }
          if ((c == "$" && d == "(") || c == "`") { i = substitution(s, i); continue }
          word = word (c == "\n" ? " " : c); i++; continue
        }
        if (c == "\\") {
          if (d != "\n") { word = word d; in_word = 1 }
          i += 2; continue
        }
        if (c == "\047" || c == "\"") { quote = c; in_word = 1; i++; continue }
        if (c == " " || c == "\t") { flush_word(); i++; continue }
        if (c == "#" && !in_word) { while (i <= n && substr(s, i, 1) != "\n") i++; continue }
        if ((c == "$" && d == "(") || c == "`") { flush_word(); i = substitution(s, i); continue }
        if (c == "\n") {
          flush_segment(); i++
          if (heredoc != "") {
            while (i <= n) {
              line = substr(s, i); sub(/\n.*/, "", line)
              i += length(line) + 1
              sub(/^\t+/, "", line)
              if (line == heredoc) break
            }
            heredoc = ""
          }
          continue
        }
        if (index(";&|()", c)) { flush_segment(); i++; continue }
        if ((c == "<" || c == ">") && d == "(") { flush_word(); i = substitution(s, i); continue }
        if (c == "<" || c == ">") {
          if (in_word && word ~ /^[0-9]+$/) { word = ""; in_word = 0 }
          flush_word()
          if (substr(s, i, 3) == "<<<") { i += 3; drop_next = 1; continue }
          if (substr(s, i, 2) == "<<") {
            i += 2; if (substr(s, i, 1) == "-") i++
            while (substr(s, i, 1) == " ") i++
            heredoc = ""
            while (i <= n && substr(s, i, 1) !~ /[ \t\n;&|]/) {
              if (substr(s, i, 1) !~ /["\047\\]/) heredoc = heredoc substr(s, i, 1)
              i++
            }
            continue
          }
          while (i <= n && index("<>", substr(s, i, 1))) i++
          if (substr(s, i, 1) == "&") {
            i++
            if (substr(s, i, 1) ~ /[0-9-]/) { while (substr(s, i, 1) ~ /[0-9-]/) i++; continue }
          }
          drop_next = 1; continue
        }
        word = word c; in_word = 1; i++
      }
      flush_segment()
    }
    BEGIN {
      # From stdin, since a long command can exceed the environment limit.
      while ((getline line) > 0) text = text (lines++ ? "\n" : "") line
      tokenize(text)
      for (k = 1; k <= pending_count; k++) tokenize(pending[k])
    }' <<<"$1"
}

check_command() {
  local segment words
  while IFS= read -r segment; do
    IFS=$'\037' read -ra words <<<"$segment" || true
    [[ ${#words[@]} -gt 0 ]] && check_words "${words[@]}"
  done < <(tokenize "$1")
  return 0
}

# Skips what can come before a command (assignments, keywords, wrappers such
# as env, time, or xargs), then checks the command itself.
check_words() {
  while [[ $# -gt 0 ]]; do
    if [[ "$1" =~ ^[A-Za-z_][A-Za-z0-9_]*= ]]; then shift; continue; fi
    case "$1" in
      '!' | '{' | '}' | then | do | else | elif | if | while | until | time | command | builtin | nohup)
        shift
        while [[ "${1:-}" == -* ]]; do shift; done
        ;;
      exec | nice | sudo | timeout | env | xargs)
        # Which options take a value differs between platforms, so check
        # the command as if it started at each later word. env -S splits
        # its string into a command of its own.
        shift
        local words=("$@") k
        for ((k = 0; k < ${#words[@]}; k++)); do
          case "${words[k]}" in
            -S | --split-string) check_command "${words[k + 1]:-}" ;;
            --split-string=*) check_command "${words[k]#*=}" ;;
          esac
          check_words "${words[@]:k}"
        done
        return 0
        ;;
      *) break ;;
    esac
  done
  [[ $# -gt 0 ]] || return 0

  local name="${1##*/}" arg
  shift
  case "$name" in
    gh) check_gh "$@" ;;
    git) check_git "$@" ;;
    eval) check_command "$*" ;;
    bash | sh | zsh | dash | ksh)
      while [[ $# -gt 0 ]]; do
        arg="$1"
        shift
        if [[ "$arg" =~ ^-[a-zA-Z]*c[a-zA-Z]*$ ]]; then
          check_command "${1:-}"
          break
        fi
      done
      ;;
  esac
  return 0
}

check_gh() {
  local args=("$@") positional=() i arg flags
  for ((i = 0; i < ${#args[@]}; i++)); do
    case "${args[i]}" in
      -R | --repo | --hostname) i=$((i + 1)) ;;
      -*) ;;
      *) positional+=("${args[i]}") ;;
    esac
  done
  case "${positional[0]:-} ${positional[1]:-}" in
    "pr merge") block "gh pr merge" ;;
    "pr review")
      for arg in "${args[@]}"; do
        case "$arg" in
          --approve | -a) block "an approving review" ;;
          --approve=* | -a=*) [[ "${arg#*=}" == false ]] || block "an approving review" ;;
          --*) ;;
          -*)
            # Bundled short flags such as -ab: -a counts until a flag that
            # takes the rest as its value (-b, -F).
            flags="${arg#-}"
            [[ "$arg" =~ ^-[a-zA-Z]+$ && "${flags%%[bF]*}" == *a* ]] && block "an approving review"
            ;;
        esac
      done
      ;;
  esac
  [[ "${positional[0]:-}" == api ]] && check_api "${args[@]}"
  return 0
}

# gh api: merges through REST or GraphQL, approving reviews, and updates to
# the default branch's ref. The body is the fields plus any --input file, or
# the whole command when --input reads stdin.
# A file gh would send, which the guard has to read to check it.
readable() {
  [[ -f "$1" && -r "$1" ]] || block "a gh api call with a file the merge guard can't read ($1)"
}

check_api() {
  local args=() i arg endpoint="" seen_api=0 method="" writes=0 input="" body fields=() field
  # gh takes any flag's value after =, so --input=x and -f=x become two words.
  for arg in "$@"; do
    if [[ "$arg" =~ ^(--[A-Za-z][A-Za-z-]*|-[A-Za-z])=(.*)$ ]]; then
      args+=("${BASH_REMATCH[1]}" "${BASH_REMATCH[2]}")
    else
      args+=("$arg")
    fi
  done
  for ((i = 0; i < ${#args[@]}; i++)); do
    arg="${args[i]}"
    case "$arg" in
      -X | --method) method="${args[i + 1]:-}"; i=$((i + 1)) ;;
      -X*) method="${arg#-X}" ;;
      -f | -F | --field | --raw-field) writes=1; fields+=("${args[i + 1]:-}"); i=$((i + 1)) ;;
      # gh also takes the value attached: -fkey=value, --field=key=value.
      -f?* | -F?*) writes=1; fields+=("${arg:2}") ;;
      --input) input="${args[i + 1]:-}"; writes=1; i=$((i + 1)) ;;
      -H | --header | -q | --jq | -t | --template | --hostname | --cache | -p | --preview | -R | --repo) i=$((i + 1)) ;;
      -*) ;;
      *)
        if [[ $seen_api == 0 && "$arg" == api ]]; then
          seen_api=1
        elif [[ -z "$endpoint" ]]; then
          endpoint="$arg"
        fi
        ;;
    esac
  done
  body="${args[*]}"
  # -F key=@file reads the value from a file.
  for ((i = 0; i < ${#fields[@]}; i++)); do
    field="${fields[i]}"
    if [[ "$field" == *=@?* && -e "${field#*=@}" ]]; then
      readable "${field#*=@}"
      fields[i]="${field%%=*}=$(cat "${field#*=@}")"
      body+=" ${fields[i]}"
    fi
  done
  if [[ "$input" == - ]]; then
    body+=" $command"
  elif [[ -n "$input" && -e "$input" ]]; then
    readable "$input"
    body+=" $(cat "$input")"
  fi
  method="$(tr '[:lower:]' '[:upper:]' <<<"$method")"
  endpoint="${endpoint%%[?#]*}"
  endpoint="${endpoint#http*://*/}"
  endpoint="${endpoint#/}"
  endpoint="${endpoint%/}"

  if [[ "$endpoint" == graphql ]]; then
    # The query can come from a variable or a here-document inside $(...),
    # which the fields don't show, so the whole command counts.
    body+=" $command"
    [[ "$body" =~ (mergePullRequest|enablePullRequestAutoMerge|enqueuePullRequest|mergeBranch)[[:space:]]*\( ]] &&
      block "a merge through the GraphQL API"
    [[ "$body" =~ (addPullRequestReview|submitPullRequestReview)[[:space:]]*\( && "$body" == *APPROVE* ]] &&
      block "an approving review through the GraphQL API"
    return 0
  fi
  [[ "$endpoint" =~ (^|/)pulls/[0-9]+/merge$ ]] && block "a merge through the API"
  if [[ "$endpoint" =~ (^|/)merges$ ]] && [[ $writes == 1 || "$method" == POST ]]; then
    block "a merge through the API"
  fi
  if [[ "$endpoint" =~ (^|/)pulls/[0-9]+/reviews(/[0-9]+/events)?$ ]]; then
    for field in ${fields[@]+"${fields[@]}"}; do
      [[ "$field" == event=APPROVE ]] && block "an approving review through the API"
    done
    [[ -n "$input" && "$body" == *APPROVE* ]] && block "an approving review through the API"
  fi
  if [[ "$endpoint" =~ (^|/)git/refs/heads/(.+)$ ]] && [[ "${BASH_REMATCH[2]}" == "$(default_branch)" ]] &&
    [[ $writes == 1 || "$method" =~ ^(POST|PATCH|PUT|DELETE)$ ]]; then
    block "a change to the default branch through the API"
  fi
  return 0
}

check_git() {
  git_options=()
  while [[ $# -gt 0 && "$1" == -* ]]; do
    case "$1" in
      -C | -c | --git-dir | --work-tree | --namespace | --config-env | --super-prefix | --exec-path)
        git_options+=("$1" "${2:-}")
        shift 2 || shift
        ;;
      *) git_options+=("$1"); shift ;;
    esac
  done
  case "${1:-}" in
    push) shift; check_push "$@" ;;
    checkout | switch) shift; note_switch "$@" ;;
  esac
  return 0
}

# Remembers the branch `git checkout`/`git switch` moves to, for a later push
# in the same command. `git checkout -- <file>` moves nowhere. `-` and @{-1}
# go back to the branch before.
note_switch() {
  local arg target=""
  for arg in "$@"; do [[ "$arg" == -- ]] && return 0; done
  while [[ $# -gt 0 && -z "$target" ]]; do
    case "$1" in
      -b | -B | -c | -C | --orphan) target="${2:-}"; break ;;
      - | @{-1})
        target="$previous_branch"
        [[ -n "$target" ]] ||
          target="$(git ${git_options[@]+"${git_options[@]}"} rev-parse --abbrev-ref @{-1} 2>/dev/null || true)"
        break
        ;;
      -*) shift ;;
      *) target="$1" ;;
    esac
  done
  [[ -n "$target" ]] || return 0
  previous_branch="$(current_branch)"
  switched_branch="$target"
  return 0
}

check_push() {
  local force=0 arg remote="" refspecs=() branch default
  while [[ $# -gt 0 ]]; do
    arg="$1"
    shift
    case "$arg" in
      --) ;;
      --force | --force-with-lease | --force-with-lease=* | --force-if-includes) force=1 ;;
      --mirror | --all | --branches) block "git push $arg, which includes the default branch" ;;
      -o | --push-option | --repo | --receive-pack | --exec) shift || true ;;
      --*) ;;
      -*) [[ "$arg" == *f* ]] && force=1 ;;
      *) if [[ -z "$remote" ]]; then remote="$arg"; else refspecs+=("$arg"); fi ;;
    esac
  done
  branch="$(current_branch)"
  default="$(default_branch)"
  [[ ${#refspecs[@]} == 0 ]] && refspecs=("$branch")

  local refspec ref_force destination
  for refspec in "${refspecs[@]}"; do
    ref_force=$force
    if [[ "$refspec" == +* ]]; then
      ref_force=1
      refspec="${refspec#+}"
    fi
    # `:` pushes every branch both sides have, like --all.
    [[ "$refspec" == : ]] && block "git push :, which includes the default branch"
    destination="${refspec##*:}"
    [[ "$destination" == HEAD || "$destination" == @ ]] && destination="$branch"
    # git expands heads/<name> to refs/heads/<name> too.
    destination="${destination#refs/}"
    destination="${destination#heads/}"
    # shellcheck disable=SC2053 # a glob destination such as refs/heads/* matches
    [[ "$default" == $destination ]] && block "a push to the default branch ($default)"
    [[ $ref_force == 1 && "$destination" != agent/* ]] && block "a force-push to $destination"
  done
  return 0
}

check_command "$command"
exit 0
