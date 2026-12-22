#!/usr/bin/env bash
# PreToolUse hook on Bash. Inside the pr-babysitter agent, allows only plain
# commands (spec R10): words, quotes the guard reads in full, && || ; | and
# output redirections. Any other shell syntax, any command that runs other
# commands, and any gh or git command outside the agent's allowlist is
# blocked, so the agent can't merge, approve, push to the default branch, or
# force-push outside agent/*. Lets every other session and agent through
# untouched. It reads command text, so it guards against mistakes; branch
# protection is the real gate.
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
  echo "guard-gates: blocked $1. Inside pr-babysitter only plain commands and the gh and git commands the agent needs are allowed, and it may not merge, approve, push to the default branch, or force-push outside agent/*. Leave the PR as it is, report it as ready, and ask the owner to merge or approve on GitHub." >&2
  exit 2
}
# From here on, a failure anywhere in the checks blocks the command.
set -E
trap 'block "a command the merge guard failed to check"' ERR

command="$(jq -r '.tool_input.command // ""' <<<"$input")"
cwd="$(jq -r '.cwd // ""' <<<"$input")"
if [[ -d "$cwd" ]]; then cd "$cwd"; fi
# Set when a cd goes somewhere the guard can't follow; a later push is blocked.
cwd_unknown=0

# A check that runs longer than the hook's timeout lets the command through,
# so overlong commands are blocked before any work.
[[ ${#command} -le 100000 ]] || block "a command too long for the merge guard to check"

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

# Splits a plain command into simple commands, one per line, with words
# separated by \037, quotes removed, and newlines inside a word turned into
# \036. Output redirections and their targets are dropped. Anything that isn't
# plain prints \035 and the reason instead. Plain means: an unquoted word uses
# only letters, digits and -_./:,@%+=~^ and doesn't start with =; a
# single-quoted word holds no control byte but a newline; a double-quoted word
# also holds no $, backtick, backslash or !. Commands are joined by && || ; |
# and newlines; redirections are >, >>, 2>, and >&1 or >&2.
lex() {
  printf '%s' "$1" | LC_ALL=C awk '
    function bad(reason) { printf "\035%s\n", reason; failed = 1; exit }
    function endword() {
      if (!hasword) return
      if (target) { target = 0 } else {
        gsub(/\n/, "\036", word)
        line = line (nwords++ ? "\037" : "") word
      }
      word = ""; hasword = 0
    }
    function endcmd() {
      if (target) bad("a redirection without a target")
      if (nwords) out = out line "\n"
      line = ""; nwords = 0
    }
    BEGIN {
      safe = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_./:,@%+=~^"
      for (k = 1; k < 32; k++) if (k != 10) control = control sprintf("%c", k)
      control = control sprintf("%c", 127)
    }
    { s = (NR == 1 ? $0 : s "\n" $0) }
    END {
      if (failed) exit
      n = length(s); mode = 0
      for (i = 1; i <= n; i++) {
        c = substr(s, i, 1)
        if (index(control, c)) bad("a control character")
        if (mode == 1) { if (c == "\047") mode = 0; else word = word c; continue }
        if (mode == 2) {
          if (c == "\"") mode = 0
          else if (index("$`\\!", c)) bad("the character " c " inside double quotes")
          else word = word c
          continue
        }
        if (c == " " || c == "\t") { endword(); continue }
        if (c == "\n" || c == ";") { endword(); endcmd(); continue }
        if (c == "&") {
          if (substr(s, i + 1, 1) != "&") bad("a & that runs a command in the background")
          endword(); endcmd(); i++; continue
        }
        if (c == "|") {
          endword(); endcmd()
          if (substr(s, i + 1, 1) == "|") i++
          else if (substr(s, i + 1, 1) == "&") bad("|&")
          continue
        }
        if (c == "\047") { mode = 1; hasword = 1; continue }
        if (c == "\"") { mode = 2; hasword = 1; continue }
        if (c == ">") {
          if (target) bad("a redirection without a target")
          if (hasword && word == "2") { word = ""; hasword = 0 } else endword()
          if (substr(s, i + 1, 1) == ">") i++
          if (substr(s, i + 1, 1) == "&") {
            d = substr(s, i + 2, 1)
            if (d != "1" && d != "2") bad("a redirection the merge guard does not read")
            i += 2; continue
          }
          target = 1; continue
        }
        if (index(safe, c)) {
          if (!hasword && c == "=") bad("a word starting with =")
          word = word c; hasword = 1; continue
        }
        bad("the character " c " outside single quotes")
      }
      if (mode) bad("an unclosed quote")
      endword(); endcmd()
      printf "%s", out
    }'
}

check_command() {
  local tokens line words count=0
  tokens="$(lex "$1")" || block "a command the merge guard failed to read"
  if [[ "$tokens" == $'\035'* ]]; then
    block "${tokens#$'\035'}, which isn't a plain command"
  fi
  while IFS= read -r line; do
    [[ -n "$line" ]] || continue
    count=$((count + 1))
    [[ $count -le 200 ]] || block "a command with too many parts for the merge guard to check"
    IFS=$'\037' read -r -a words <<<"$line"
    check_words ${words[@]+"${words[@]}"}
  done <<<"$tokens"
}

# Names whose setting changes what gh or git does, or where they look.
check_setting() {
  local name
  name="$(lower "$1")"
  case "$name" in
    git_* | gh_* | home | path | xdg_*) block "a setting of $1, which changes what gh or git does" ;;
  esac
  return 0
}

# Is this word gh or git, by basename and without regard to case?
is_tool() {
  case "${1##*/}" in
    [Gg][Hh] | [Gg][Ii][Tt]) return 0 ;;
  esac
  return 1
}

check_words() {
  local words=("$@") i=0 settings=0 name arg
  while [[ $i -lt ${#words[@]} ]]; do
    case "${words[i]}" in
      if | then | do | else | elif | while | until) i=$((i + 1)) ;;
      *) break ;;
    esac
  done
  while [[ $i -lt ${#words[@]} && "${words[i]}" =~ ^[A-Za-z_][A-Za-z0-9_]*= ]]; do
    check_setting "${words[i]%%=*}"
    settings=1
    i=$((i + 1))
  done
  [[ $i -lt ${#words[@]} ]] || return 0
  name="$(lower "${words[i]##*/}")"
  local rest=("${words[@]:i+1}")
  case "$name" in
    gh | git)
      [[ $settings == 0 ]] || block "settings in front of $name"
      if [[ "$name" == gh ]]; then check_gh ${rest[@]+"${rest[@]}"}; else check_git ${rest[@]+"${rest[@]}"}; fi
      return 0
      ;;
    sh | bash | zsh | dash | ksh | fish | csh | tcsh | eval | exec | source | . | xargs | env | nohup | \
      command | builtin | nice | timeout | gtimeout | time | trap | sudo | doas | watch | parallel | \
      stdbuf | script | caffeinate | alias | unalias | hash | fc | awk | gawk | nawk | mawk)
      block "$name, which runs other commands the merge guard can't see"
      ;;
    python | python2 | python3 | perl | ruby | node | bun | deno | php | osascript)
      check_interpreter "$name" ${rest[@]+"${rest[@]}"}
      return 0
      ;;
    npx | npm)
      for arg in ${rest[@]+"${rest[@]}"}; do
        [[ "$arg" != -c && "$arg" != --call* ]] || block "$name --call, which runs a command the merge guard can't see"
      done
      ;;
    find)
      for arg in ${rest[@]+"${rest[@]}"}; do
        case "$arg" in -exec | -execdir | -ok | -okdir) block "find $arg, which runs a command the merge guard can't see" ;; esac
      done
      return 0
      ;;
    export | declare | typeset | readonly | local | unset)
      for arg in ${rest[@]+"${rest[@]}"}; do
        [[ "$arg" == -* ]] || check_setting "${arg%%=*}"
      done
      return 0
      ;;
    cd | pushd | popd)
      follow_cd ${rest[@]+"${rest[@]}"}
      return 0
      ;;
    which | type | whereis | ls | file | stat | realpath | readlink | basename | dirname | echo | printf | \
      test | grep | egrep | fgrep | rg | cat | head | tail | wc | mkdir | man | brew)
      return 0
      ;;
  esac
  # Any other command that names gh or git among its words could run it.
  for arg in ${rest[@]+"${rest[@]}"}; do
    ! is_tool "$arg" || block "gh or git behind $name"
  done
  return 0
}

# An interpreter runs code from its arguments with -c, -e or -p, and from
# stdin when it gets no script.
check_interpreter() {
  local name="$1" arg script=""
  shift
  for arg in "$@"; do
    if [[ "$arg" != -* ]]; then script="$arg"; break; fi
    if [[ "$arg" =~ ^-[A-Za-z]*[ceEp] || "$arg" == --eval* || "$arg" == --print* || "$arg" == - ]]; then
      block "$name $arg, which runs code the merge guard can't see"
    fi
  done
  [[ -n "$script" && "$script" != eval ]] || block "$name without a script, which runs code the merge guard can't see"
  return 0
}

# Follows cd into a directory that exists; anything else makes later pushes
# unknown.
follow_cd() {
  local target=""
  [[ $# -gt 0 ]] || target="$HOME"
  while [[ $# -gt 0 ]]; do
    case "$1" in
      -L | -P) shift ;;
      *) target="$1"; break ;;
    esac
  done
  target="${target/#\~/$HOME}"
  if [[ -n "$target" && "$target" != - && -d "$target" ]] && cd "$target" 2>/dev/null; then
    return 0
  fi
  cwd_unknown=1
  return 0
}

check_gh() {
  [[ $# -gt 0 ]] || return 0
  [[ "$1" != -* ]] || block "gh $1 before the subcommand"
  if [[ "$1" == api ]]; then
    check_api "$@"
    return 0
  fi
  case "$1 ${2:-}" in
    "pr view" | "pr checks" | "pr diff" | "pr list" | "pr status" | "pr comment" | \
      "run view" | "run list" | "run watch" | "repo view" | "issue view" | "auth status")
      return 0
      ;;
  esac
  block "gh $1 ${2:-}, which isn't on the agent's allowlist"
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
    # -F reads key=@file from a file, and key=@- from stdin.
    [[ "$kind" != typed || "$value" != @* ]] || block "a gh api field read from a file or stdin"
    if [[ "${field%%=*}" == query ]]; then
      query="$value"
      has_query=1
    fi
  done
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

# git: no option before the subcommand but -C <path>, and only the
# subcommands the agent needs.
check_git() {
  git_options=()
  local sub arg read=0
  while [[ $# -gt 0 && "$1" == -* ]]; do
    [[ "$1" == -C && $# -ge 2 ]] || block "git $1 before the subcommand"
    git_options+=(-C "$2")
    shift 2
  done
  sub="${1:-}"
  [[ $# -eq 0 ]] || shift
  case "$sub" in
    "" | status | diff | log | show | add | rm | mv | commit | restore | switch | checkout | branch | \
      merge-base | rev-parse | ls-files | blame | stash | reset | cherry-pick | revert) ;;
    fetch | pull)
      for arg in "$@"; do
        [[ "$arg" != --upl* ]] || block "git $sub --upload-pack, which runs a command the merge guard can't see"
      done
      ;;
    rebase)
      for arg in "$@"; do
        if [[ "$arg" =~ ^-[A-Za-z]*[xi] || "$arg" == --e* || "$arg" == --i* ]]; then
          block "git rebase $arg, which runs commands or an editor the merge guard can't see"
        fi
      done
      ;;
    config)
      for arg in "$@"; do
        case "$arg" in
          --get | --get-all | --get-regexp | --list | -l) read=1 ;;
          --global | --local | --system | --show-origin | --show-scope | --name-only | -z | --null | --includes | --no-includes) ;;
          -*) block "git config $arg" ;;
        esac
      done
      [[ $read == 1 ]] || block "git config that writes a setting"
      ;;
    grep)
      for arg in "$@"; do
        if [[ "$arg" =~ ^-[A-Za-z0-9]*O || "$arg" == --o* ]]; then
          block "git grep $arg, which runs a pager the merge guard can't see"
        fi
      done
      ;;
    push)
      [[ $cwd_unknown == 0 ]] || block "a git push after a cd the merge guard can't follow"
      check_push "$@"
      ;;
    *) block "git $sub, which isn't on the agent's allowlist" ;;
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
