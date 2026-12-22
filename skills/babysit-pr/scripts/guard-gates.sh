#!/usr/bin/env bash
# PreToolUse hook on Bash. Inside the pr-babysitter agent, allows only the gh
# and git commands the agent needs (spec R10) and blocks every other one, so it
# can't merge, approve, push to the default branch, or force-push outside
# agent/*. Commands that run neither gh nor git pass. Lets every other session
# and agent through untouched. It matches command text, so it guards against
# mistakes; branch protection is the real gate.
#
# Usage: guard-gates.sh < hook-input.json
# Exit codes: 0 allowed, 2 blocked (reason on stderr), also when the guard
# fails while checking; 1 jq missing (shown, not blocking).
set -euo pipefail

if ! command -v jq >/dev/null; then
  echo "guard-gates: jq is missing, so the merge guard can't check this command" >&2
  exit 1
fi

input="$(cat)"
[[ "$(jq -r '.agent_type // ""' <<<"$input")" == skills:pr-babysitter ]] || exit 0

block() {
  echo "guard-gates: blocked $1. Inside pr-babysitter only the gh and git commands the agent needs are allowed, and it may not merge, approve, push to the default branch, or force-push outside agent/*. Leave the PR as it is, report it as ready, and ask the owner to merge or approve on GitHub." >&2
  exit 2
}
# From here on, a failure anywhere in the checks blocks the command.
set -E
trap 'block "a command the merge guard failed to check"' ERR

command="$(jq -r '.tool_input.command // ""' <<<"$input")"
cwd="$(jq -r '.cwd // ""' <<<"$input")"
if [[ -d "$cwd" ]]; then cd "$cwd"; fi

lower() { tr '[:upper:]' '[:lower:]' <<<"$1"; }

# The default branch: origin/HEAD, else what the remote says, else main.
git_options=()
default_branch() {
  local branch=""
  # A rename on GitHub leaves origin/HEAD pointing at a pruned branch.
  if git ${git_options[@]+"${git_options[@]}"} rev-parse -q --verify refs/remotes/origin/HEAD >/dev/null; then
    branch="$(git ${git_options[@]+"${git_options[@]}"} symbolic-ref --short refs/remotes/origin/HEAD 2>/dev/null || true)"
  fi
  branch="${branch#origin/}"
  if [[ -z "$branch" ]]; then
    branch="$(GIT_TERMINAL_PROMPT=0 git ${git_options[@]+"${git_options[@]}"} ls-remote --symref origin HEAD 2>/dev/null |
      awk '$1 == "ref:" { sub("^refs/heads/", "", $2); print $2; exit }' || true)"
  fi
  echo "${branch:-main}"
}

# Splits a shell command into simple commands, one per line, with words
# separated by \037 and quotes removed. Splits on ; & | ( ) and newlines
# outside quotes, joins backslash-continued lines, drops redirection targets
# and here-document bodies, and adds the commands inside $(...) and `...`.
# Each shell expansion leaves \036 in its word, so the checks can tell a
# value written out from one the shell fills in. A process substitution adds
# a line holding only \036<(.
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
      word = word "\036"; in_word = 1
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
        if (quote == "a") {
          # $'...': backslash escapes a character, \n is a newline.
          if (c == "\\") { word = word (d == "n" || d == "t" ? " " : d); i += 2; continue }
          if (c == "\047") quote = ""; else word = word (c == "\n" ? " " : c)
          i++; continue
        }
        if (quote == "\"") {
          if (c == "\"") { quote = ""; i++; continue }
          if (c == "\\" && d == "\n") { i += 2; continue }
          if (c == "\\" && index("\"\\$`", d)) { word = word d; i += 2; continue }
          if ((c == "$" && d == "(") || c == "`") { i = substitution(s, i); continue }
          if (c == "$" && d ~ /[A-Za-z0-9_{@*#?$!-]/) { word = word "\036"; i++; continue }
          word = word (c == "\n" ? " " : c); i++; continue
        }
        if (c == "\\") {
          if (d != "\n") { word = word d; in_word = 1 }
          i += 2; continue
        }
        if (c == "\047" || c == "\"") { quote = c; in_word = 1; i++; continue }
        if (c == "$" && d == "\047") { quote = "a"; in_word = 1; i += 2; continue }
        if (c == "$" && d == "\"") { quote = "\""; in_word = 1; i += 2; continue }
        if (c == "$" && d ~ /[A-Za-z0-9_{@*#?$!-]/) { word = word "\036"; in_word = 1; i++; continue }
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
        if ((c == "<" || c == ">") && d == "(") { flush_word(); procsub = 1; i = substitution(s, i); word = ""; in_word = 0; continue }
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
      if (procsub) print "\036<("
    }' <<<"$1"
}

check_command() {
  local tokens segment words
  tokens="$(tokenize "$1")" || block "a command the merge guard couldn't read"
  while IFS= read -r segment; do
    [[ -n "$segment" ]] || continue
    IFS=$'\037' read -ra words <<<"$segment" || true
    [[ "${words[0]}" != $'\036<(' ]] || block "a process substitution, which the merge guard can't follow"
    check_words "${words[@]}"
  done <<<"$tokens"
  return 0
}

# Blocks when gh or git appears among the words, since the guard can't tell
# how the command in front of them runs it.
hidden_tool() {
  local word name
  for word in "$@"; do
    name="${word##*/}"
    if [[ "$name" == gh || "$name" == git ]]; then
      block "a $name command behind $first, which the merge guard can't follow"
    fi
  done
  return 0
}

# Skips what can come before a command (assignments, keywords, env with
# assignments, timeout with a duration), then checks the command itself.
check_words() {
  local first=""
  while [[ $# -gt 0 ]]; do
    if [[ "$1" =~ ^[A-Za-z_][A-Za-z0-9_]*= ]]; then shift; continue; fi
    case "${1##*/}" in
      command)
        # command -v and -V only look a name up.
        [[ "${2:-}" != -v && "${2:-}" != -V ]] || return 0
        shift
        ;;
      '!' | '{' | '}' | then | do | else | elif | if | while | until | time | builtin | nohup) shift ;;
      timeout)
        shift
        if [[ "${1:-}" =~ ^[0-9.]+[smhd]?$ ]]; then shift; fi
        ;;
      env)
        first=env
        shift
        while [[ $# -gt 0 ]]; do
          if [[ "$1" =~ ^[A-Za-z_][A-Za-z0-9_]*= ]]; then
            shift
          elif [[ "$1" == -* ]]; then
            # env -S splits a string into a command of its own.
            if [[ "$1" =~ ^-[A-Za-z]*S || "$1" == --s* ]]; then
              block "env -S, which the merge guard can't follow"
            fi
            # Options can take values, so the command's place is unknown.
            hidden_tool "$@"
            shift
          else
            break
          fi
        done
        ;;
      *) break ;;
    esac
  done
  [[ $# -gt 0 ]] || return 0

  first="$1"
  local name="${1##*/}" arg
  [[ "$first" != *$'\036'* ]] || block "a command whose name comes from a shell expansion"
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
    # These never run their arguments, so naming gh or git is only a lookup.
    which | type | whereis | ls | file | stat | realpath | readlink | basename | dirname | \
      echo | printf | test | '[' | '[[' | grep | cat | head | tail | wc) ;;
    *) hidden_tool "$@" ;;
  esac
  return 0
}

check_gh() {
  local args=("$@") positional=() i
  for ((i = 0; i < ${#args[@]}; i++)); do
    case "${args[i]}" in
      -R | --repo | --hostname) i=$((i + 1)) ;;
      -*) ;;
      *) positional+=("${args[i]}") ;;
    esac
  done
  [[ ${#positional[@]} -gt 0 ]] || return 0
  case "${positional[0]} ${positional[1]:-}" in
    "pr view" | "pr checks" | "pr diff" | "pr list" | "pr status" | "pr comment" | \
      "run view" | "run list" | "run watch" | "repo view" | "issue view" | "auth status")
      return 0
      ;;
  esac
  if [[ "${positional[0]}" == api ]]; then
    check_api "$@"
    return 0
  fi
  block "gh ${positional[0]} ${positional[1]:-}, which isn't on the agent's allowlist"
}

# gh api: reads, and three writes: a reply to a review comment, a PR comment,
# and a GraphQL call whose only mutation is resolveReviewThread. Every field
# value has to be written out in the command.
check_api() {
  local args=() arg i endpoint="" seen_api=0 method="" fields=() field kind value query="" has_query=0
  # gh takes any flag's value after =, so -f=x and --method=x become two words.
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
      -X?*) method="${arg#-X}" ;;
      -f | --raw-field) fields+=("raw:${args[i + 1]:-}"); i=$((i + 1)) ;;
      -F | --field) fields+=("typed:${args[i + 1]:-}"); i=$((i + 1)) ;;
      -f?*) fields+=("raw:${arg:2}") ;;
      -F?*) fields+=("typed:${arg:2}") ;;
      --input) block "a gh api call with --input, which the merge guard can't read" ;;
      -H | --header | -q | --jq | -t | --template | --hostname | --cache | -p | --preview | -R | --repo) i=$((i + 1)) ;;
      -i | --include | --paginate | --slurp | --silent | --verbose) ;;
      -*) block "a gh api call with the flag $arg, which the merge guard doesn't recognize" ;;
      *)
        if [[ $seen_api == 0 && "$arg" == api ]]; then
          seen_api=1
        elif [[ -z "$endpoint" ]]; then
          endpoint="$arg"
        fi
        ;;
    esac
  done
  for field in ${fields[@]+"${fields[@]}"}; do
    kind="${field%%:*}"
    field="${field#*:}"
    value="${field#*=}"
    [[ "$field" != *$'\036'* ]] || block "a gh api field filled in by the shell"
    # -F reads key=@file from a file, and key=@- from stdin.
    [[ "$kind" != typed || "$value" != @* ]] || block "a gh api field read from a file or stdin"
    if [[ "${field%%=*}" == query ]]; then
      query="$value"
      has_query=1
    fi
  done
  [[ "$endpoint" != *$'\036'* ]] || block "a gh api endpoint filled in by the shell"
  endpoint="${endpoint%%[?#]*}"
  endpoint="${endpoint#http*://*/}"
  endpoint="${endpoint#/}"
  endpoint="${endpoint%/}"
  method="$(tr '[:lower:]' '[:upper:]' <<<"$method")"
  if [[ -z "$method" ]]; then
    if [[ ${#fields[@]} -gt 0 ]]; then method=POST; else method=GET; fi
  fi

  if [[ "$endpoint" == graphql ]]; then
    [[ $has_query == 1 ]] || block "a GraphQL call without its query written out"
    check_graphql "$query"
    return 0
  fi
  [[ "$method" != GET ]] || return 0
  if [[ "$method" == POST ]] &&
    [[ "$endpoint" =~ ^repos/[^/]+/[^/]+/pulls/[0-9]+/comments/[0-9]+/replies$ ||
      "$endpoint" =~ ^repos/[^/]+/[^/]+/issues/[0-9]+/comments$ ]]; then
    return 0
  fi
  block "a gh api $method to $endpoint, which isn't on the agent's allowlist"
}

# A GraphQL query passes; a mutation passes only as one operation whose only
# field is resolveReviewThread, with no aliases, fragments, or directives.
check_graphql() {
  local verdict
  verdict="$(awk '
    { s = s $0 "\n" }
    END {
      if (index(s, "\"\"\"") || index(s, "#")) { print "unclear"; exit }
      gsub(/"([^"\\]|\\.)*"/, "\"\"", s)
      if (s !~ /(^|[^A-Za-z0-9_])(mutation|subscription)([^A-Za-z0-9_]|$)/) { print "query"; exit }
      if (s ~ /(^|[^A-Za-z0-9_])subscription([^A-Za-z0-9_]|$)/) { print "subscription"; exit }
      n = length(s); depth = 0; paren = 0; ops = 0; fields = ""
      for (i = 1; i <= n; i++) {
        c = substr(s, i, 1)
        if (c == "(") { paren++; continue }
        if (c == ")") { paren--; continue }
        if (paren > 0) continue
        if (c == "{") { if (++depth == 1) ops++; continue }
        if (c == "}") { depth--; continue }
        if (depth != 1) continue
        if (c ~ /[A-Za-z_]/) {
          j = i; while (substr(s, j, 1) ~ /[A-Za-z0-9_]/) j++
          fields = fields substr(s, i, j - i) " "; i = j - 1; continue
        }
        if (c ~ /[:.@$]/) { print "unclear"; exit }
      }
      print (ops == 1 ? "fields " fields : "operations")
    }' <<<"$1")"
  [[ "$verdict" == query || "$verdict" == "fields resolveReviewThread " ]] ||
    block "a GraphQL mutation other than resolveReviewThread"
  return 0
}

check_git() {
  git_options=()
  local arg
  while [[ $# -gt 0 && "$1" == -* ]]; do
    case "$1" in
      -c)
        [[ "$(lower "${2:-}")" != alias.* ]] || block "a git alias, which the merge guard can't follow"
        git_options+=("$1" "${2:-}")
        shift 2 || shift
        ;;
      -c?*) [[ "$(lower "${1#-c}")" != alias.* ]] || block "a git alias, which the merge guard can't follow"; shift ;;
      --config-env | --config-env=*) block "git --config-env, which the merge guard can't follow" ;;
      -C | --git-dir | --work-tree | --namespace | --super-prefix | --exec-path)
        git_options+=("$1" "${2:-}")
        shift 2 || shift
        ;;
      *) git_options+=("$1"); shift ;;
    esac
  done
  case "${1:-}" in
    push) shift; check_push "$@" ;;
    config)
      for arg in "$@"; do
        [[ "$(lower "$arg")" != alias.* ]] || block "a git alias, which the merge guard can't follow"
      done
      ;;
    rebase)
      for arg in "$@"; do
        if [[ "$arg" =~ ^-[A-Za-z]*x || "$arg" == --ex* ]]; then
          block "git rebase --exec, which runs commands the merge guard can't see"
        fi
      done
      ;;
    submodule)
      for arg in "$@"; do
        [[ "$arg" != foreach ]] || block "git submodule foreach, which runs commands the merge guard can't see"
      done
      ;;
  esac
  return 0
}

# Only `git push [-u] [-q] [--force-with-lease] <remote> <refspec>`, where the
# refspec is <branch> or <source>:<branch>, the branch isn't the default one,
# and force goes only to agent/*.
check_push() {
  local force=0 arg remote="" refspecs=()
  while [[ $# -gt 0 ]]; do
    arg="$1"
    shift
    case "$arg" in
      -u | --set-upstream | -q | --quiet) ;;
      --force-with-lease | --force-with-lease=*) force=1 ;;
      -*) block "git push $arg, which isn't on the agent's allowlist" ;;
      *) if [[ -z "$remote" ]]; then remote="$arg"; else refspecs+=("$arg"); fi ;;
    esac
  done
  [[ -n "$remote" && ${#refspecs[@]} == 1 ]] ||
    block "a git push without a remote and exactly one branch named"
  local refspec="${refspecs[0]}" source destination
  [[ "$remote$refspec" != *$'\036'* ]] || block "a git push target filled in by the shell"
  if [[ "$refspec" == +* ]]; then
    force=1
    refspec="${refspec#+}"
  fi
  if [[ "$refspec" == *:* ]]; then
    source="${refspec%%:*}"
    destination="${refspec#*:}"
  else
    source="$refspec"
    destination="$refspec"
  fi
  [[ "$source" =~ ^[A-Za-z0-9._/-]+$ ]] || block "git push $refspec, whose source the merge guard can't check"
  destination="${destination#refs/heads/}"
  destination="${destination#heads/}"
  if ! [[ "$destination" =~ ^[A-Za-z0-9_][A-Za-z0-9._/-]*$ ]] ||
    [[ "$destination" == refs/* || "$destination" == HEAD ]]; then
    block "git push to $destination, which isn't a branch the merge guard can check"
  fi
  [[ "$destination" != "$(default_branch)" ]] || block "a push to the default branch ($destination)"
  [[ $force == 0 || "$destination" == agent/* ]] || block "a force-push to $destination"
  return 0
}

check_command "$command"
exit 0
