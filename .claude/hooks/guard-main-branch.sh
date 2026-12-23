#!/usr/bin/env bash
# .claude/hooks/guard-main-branch.sh — PreToolUse/Bash: no commits or pushes to main, no skipped git hooks.
#
# From rajivjc/engineering-handbook onboarding/ (adapted from rajivjc/trend-join). See process/guardrails-over-prompts.md, layer 4.
#
# A guard against honest mistakes, not a replacement for branch protection: it
# reads command text, so a determined command (a script, an alias, `sh -c`) can
# get past it. Where branch protection is available, turn it on as well.
#
# How it reads a command: heredoc bodies and comments are dropped, quoted strings
# become a placeholder, redirections like 2>&1 are removed, and the command is
# split at newlines, ;, &&, || and |. Each part has leading `(`, `{`, `env`,
# `command`, `time` and VAR=value stripped, then is checked in order while
# tracking which branch each checkout/switch leaves HEAD on — so
# `git push && git checkout main` is fine and `git checkout main && git commit`
# is not.
#
# Known limits (it's a mistake guard): `cd` isn't tracked, so the project folder's
# branch is assumed; `git -C "<quoted path>"` falls back to the project folder's
# branch; sudo, xargs, exec, timeout, `env -i`, $(…) and backticks aren't
# unwrapped. Branch protection and CI are the real gate.
#
# Requires: jq. Without it this hook blocks every Bash call and says why, rather
# than silently allowing everything.
# No `set -u`: macOS ships bash 3.2, where it errors on empty arrays, and a crashed
# PreToolUse hook lets the command through.
set -o pipefail

PROTECTED="main"

if ! command -v jq >/dev/null 2>&1; then
  echo "guard-main-branch hook: jq is not installed, so this hook can't read the command. Install jq (see rajivjc/engineering-handbook onboarding/new-project-bootstrap.md, Step 6)." >&2
  exit 2
fi

cmd=$(jq -r '.tool_input.command // empty') || exit 0

# Cheap exit: nothing that mentions a git commit or push.
[[ "$cmd" == *commit* || "$cmd" == *push* ]] || exit 0

deny() {
  jq -n --arg r "$1" '{
    hookSpecificOutput: {
      hookEventName: "PreToolUse",
      permissionDecision: "deny",
      permissionDecisionReason: $r
    }
  }'
  exit 0
}

# 1. Drop heredoc bodies (a commit message is text, not commands).
body=""; delim=""; nl=$'\n'
while IFS= read -r line || [ -n "$line" ]; do
  if [ -n "$delim" ]; then
    trimmed="${line#"${line%%[![:space:]]*}"}"
    [ "$trimmed" = "$delim" ] && delim=""
    continue
  fi
  # (^|[^<]) so a here-string (<<<) isn't mistaken for a heredoc.
  if [[ "$line" =~ (^|[^\<])\<\<-?[[:space:]]*[\'\"]?([A-Za-z_][A-Za-z0-9_]*)[\'\"]? ]]; then
    delim="${BASH_REMATCH[2]}"
  fi
  body="$body$line$nl"
done <<< "$cmd"

# 2. Quoted strings -> Q; comments, then redirections like 2>&1, &> and >&2, removed.
#    (Splitting is done in bash, not sed, so it works with macOS's BSD sed too.)
parts=$(printf '%s' "$body" \
  | sed -E "s/\"([^\"\\\\]|\\\\.)*\"/Q/g; s/'[^']*'/Q/g" \
  | sed -E 's/(^|[[:space:]])#.*$//; s/[0-9]*[<>]&[0-9-]*//g; s/&(>>?)/ \1/g')
parts=${parts//&&/$nl}; parts=${parts//||/$nl}; parts=${parts//;/$nl}; parts=${parts//|/$nl}; parts=${parts//&/$nl}

project="${CLAUDE_PROJECT_DIR:-.}"
branch=$(git -C "$project" branch --show-current 2>/dev/null)
prev=$(git -C "$project" rev-parse --abbrev-ref '@{-1}' 2>/dev/null)

while IFS= read -r part; do
  read -ra raw <<< "$part"
  # Drop redirections (2>/dev/null, > file, <in) and an unbalanced trailing ) or } from each word.
  t=(); skip=0
  for w in "${raw[@]}"; do
    if [ $skip = 1 ]; then skip=0; continue; fi
    if [[ "$w" =~ ^[0-9]*[\<\>]{1,2}$ ]]; then skip=1; continue; fi
    if [[ "$w" =~ ^[0-9]*[\<\>]{1,2}. ]]; then continue; fi
    # Only an unbalanced closer: keeps @{-1} and @{u} intact.
    while { [[ "$w" == *")" ]] && [[ "$w" != *"("* ]]; } || { [[ "$w" == *"}" ]] && [[ "$w" != *"{"* ]]; }; do w="${w%?}"; done
    [ -n "$w" ] && t+=("$w")
  done
  # Strip leading ( { ! env command time nohup and VAR=value.
  while [ "${#t[@]}" -gt 0 ]; do
    first="${t[0]}"; stripped="${first#[({!]}"
    if [ "$stripped" != "$first" ]; then
      if [ -n "$stripped" ]; then t[0]="$stripped"; else t=("${t[@]:1}"); fi
      continue
    fi
    case "$first" in
      env|command|time|nohup) t=("${t[@]:1}") ;;
      *=*) if [[ "$first" =~ ^[A-Za-z_][A-Za-z0-9_]*= ]]; then t=("${t[@]:1}"); else break; fi ;;
      *) break ;;
    esac
  done
  [ "${#t[@]}" -gt 0 ] && [ "${t[0]}" = "git" ] || continue

  # Global options. -C <dir> retargets the repository; -c core.hooksPath skips hooks.
  i=1; cur="$branch"
  while [ $i -lt ${#t[@]} ]; do
    case "${t[$i]}" in
      -C)
        dir="${t[$((i+1))]}"
        if [ -n "$dir" ] && [ "$dir" != "Q" ] && [ "$dir" != "." ]; then
          cur=$(cd "$project" 2>/dev/null && git -C "$dir" branch --show-current 2>/dev/null)
          [ -n "$cur" ] || cur="?"
        fi
        i=$((i+2)) ;;
      -c)
        case "${t[$((i+1))]}" in
          core.hooksPath*|core.hookspath*)
            deny "Blocked: -c core.hooksPath skips the git hooks, like --no-verify. If a hook is wrong, fix the hook in its own PR." ;;
        esac
        i=$((i+2)) ;;
      --git-dir|--work-tree|--namespace) i=$((i+2)) ;;
      -*) i=$((i+1)) ;;
      *) break ;;
    esac
  done
  sub="${t[$i]}"; args=("${t[@]:$((i+1))}")

  # --no-verify, including the abbreviations git accepts (--no-ver, --no-veri, …).
  if [ "$sub" = "commit" ] || [ "$sub" = "push" ]; then
    for a in "${args[@]}"; do
      a="${a%%=*}"
      if [ ${#a} -ge 8 ] && [[ "--no-verify" == "$a"* ]]; then
        deny "Blocked: --no-verify skips the git hooks. If a hook is wrong, fix the hook in its own PR."
      fi
    done
  fi

  case "$sub" in
    checkout|switch)
      # Only a branch switch moves HEAD: one plain argument that names a branch,
      # -b/-c/-B <new>, or --track <remote>/<branch>. `checkout main -- file`,
      # `checkout main file` and `checkout file` restore files and don't.
      new=""; plain=(); saw_dashdash=0; k=0
      while [ $k -lt ${#args[@]} ]; do
        case "${args[$k]}" in
          -b|-B|-c|-C|--create|--force-create|--orphan) new="${args[$((k+1))]}"; k=$((k+1)) ;;
          -t|--track) [ -z "$new" ] && new="${args[$((k+1))]#*/}"; k=$((k+1)) ;;
          --track=*) [ -z "$new" ] && new="${args[$k]#--track=}" && new="${new#*/}" ;;
          --) saw_dashdash=1; break ;;
          -) plain+=("-") ;;
          -*) ;;
          *) plain+=("${args[$k]}") ;;
        esac
        k=$((k+1))
      done
      if [ -n "$new" ]; then
        prev="$branch"; branch="$new"
      elif [ ${#plain[@]} -eq 1 ] && [ $saw_dashdash = 0 ]; then
        x="${plain[0]}"
        if [ "$x" = "-" ] || [ "$x" = "@{-1}" ]; then
          tmp="$branch"; branch="${prev:-?}"; prev="$tmp"
        elif git -C "$project" rev-parse --verify -q "refs/heads/$x" >/dev/null 2>&1 \
          || [ -n "$(git -C "$project" for-each-ref --format=x "refs/remotes/*/$x" 2>/dev/null)" ] \
          || [ "$x" = "$PROTECTED" ]; then
          # A local branch, a remote branch checkout would create locally, or main itself.
          prev="$branch"; branch="$x"
        fi
        # Anything else (a file path, a commit) doesn't move to a named branch.
      fi ;;
    commit)
      for a in "${args[@]}"; do
        if [[ "$a" =~ ^-[A-Za-z]*n[A-Za-z]*$ ]]; then
          deny "Blocked: commit -n is --no-verify and skips the pre-commit hooks. If a hook is wrong, fix the hook in its own PR."
        fi
      done
      if [ "$cur" = "$PROTECTED" ] || [ "$cur" = "?" ]; then
        deny "Blocked: this commits on $PROTECTED (or on a branch this hook can't work out), which is never committed to directly. Create a branch first: git checkout -b <type>/<slug>."
      fi ;;
    push)
      positional=0
      for a in "${args[@]}"; do
        case "$a" in
          --all|--mirror)
            deny "Blocked: git push $a pushes every branch, including $PROTECTED. Push your branch by name." ;;
          -*) ;;
          *) positional=$((positional+1))
             [ $positional -eq 1 ] && continue          # the remote
             dst="${a##*:}"; dst="${dst#+}"
             if [ "$dst" = "HEAD" ] || [ "$dst" = "@" ]; then dst="$cur"; fi
             dst="${dst#refs/heads/}"
             if [ "$dst" = "$PROTECTED" ] || [ "$dst" = "?" ]; then
               deny "Blocked: this pushes to $PROTECTED (or to a branch this hook can't work out), which is never pushed to directly. Push your branch and open a PR."
             fi ;;
        esac
      done
      # A bare `git push` (or `git push origin`) pushes the current branch.
      if [ $positional -le 1 ] && { [ "$cur" = "$PROTECTED" ] || [ "$cur" = "?" ]; }; then
        deny "Blocked: this pushes $PROTECTED, which is never pushed to directly. Push your branch and open a PR."
      fi ;;
  esac
done <<< "$parts"

exit 0
