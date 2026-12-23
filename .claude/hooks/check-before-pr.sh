#!/usr/bin/env bash
# .claude/hooks/check-before-pr.sh — PreToolUse/Bash: the gate must be green before a PR opens.
#
# From rajivjc/engineering-handbook onboarding/ (adapted from rajivjc/trend-join). See process/guardrails-over-prompts.md, layer 4.
#
# Deliberately narrow: it fires only on `gh pr create` / `gh pr new`, which happens
# once per change. A hook that ran the full gate on every edit would be switched off
# within a day, and a disabled hook guards nothing.
#
# Draft PRs are exempt, so work in progress can still get CI.
#
# A guard against mistakes, not a security boundary: a command built to dodge a
# string match will dodge it. CI and branch protection are the real gate.
#
# Requires: jq. Without it this hook blocks every Bash call and says why, rather
# than silently allowing everything.
# No `set -u`: macOS ships bash 3.2, where it errors on empty arrays, and a crashed
# PreToolUse hook lets the command through.
set -o pipefail

# The gate, run with `bash -c`, so a multi-word command works.
GATE="bash scripts/verify.sh all"

if ! command -v jq >/dev/null 2>&1; then
  echo "check-before-pr hook: jq is not installed, so this hook can't read the command. Install jq (see rajivjc/engineering-handbook onboarding/new-project-bootstrap.md, Step 6)." >&2
  exit 2
fi

cmd=$(jq -r '.tool_input.command // empty') || exit 0

# Quoted strings -> Q (so a title like "fix -d flag" can't look like a flag) and
# redirections like 2>&1 removed, then split at newlines, ;, &&, || and | so only
# the `gh pr create` part is read.
# (Splitting is done in bash, not sed, so it works with macOS's BSD sed too.)
parts=$(printf '%s\n' "$cmd" | sed -E "s/\"([^\"\\\\]|\\\\.)*\"/Q/g; s/'[^']*'/Q/g" | sed -E 's/[0-9]*[<>]&[0-9-]*//g; s/&(>>?)/ \1/g')
nl=$'\n'
parts=${parts//&&/$nl}; parts=${parts//||/$nl}; parts=${parts//;/$nl}; parts=${parts//|/$nl}; parts=${parts//&/$nl}

needs_gate=0
while IFS= read -r part; do
  read -ra raw <<< "$part"
  # Drop redirections (2>/dev/null, > file) and an unbalanced trailing ) or } from each word.
  t=(); skip=0
  for w in "${raw[@]}"; do
    if [ $skip = 1 ]; then skip=0; continue; fi
    if [[ "$w" =~ ^[0-9]*[\<\>]{1,2}$ ]]; then skip=1; continue; fi
    if [[ "$w" =~ ^[0-9]*[\<\>]{1,2}. ]]; then continue; fi
    # Only an unbalanced closer: keeps @{-1} and @{u} intact.
    while { [[ "$w" == *")" ]] && [[ "$w" != *"("* ]]; } || { [[ "$w" == *"}" ]] && [[ "$w" != *"{"* ]]; }; do w="${w%?}"; done
    [ -n "$w" ] && t+=("$w")
  done
  # Strip leading ( { ! env command time nohup and VAR=value, so `GH_REPO=o/r gh pr create`
  # and `(gh pr create)` are still recognised.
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
  [ "${#t[@]}" -ge 3 ] && [ "${t[0]}" = "gh" ] && [ "${t[1]}" = "pr" ] || continue
  [ "${t[2]}" = "create" ] || [ "${t[2]}" = "new" ] || continue
  draft=0
  for a in "${t[@]:3}"; do
    # Draft: -d, --draft or --draft=true. --draft=false is not a draft.
    case "$a" in -d|--draft|--draft=true) draft=1 ;; esac
  done
  [ $draft = 1 ] || needs_gate=1
done <<< "$parts"

[ $needs_gate = 1 ] || exit 0

cd "${CLAUDE_PROJECT_DIR:-.}" || exit 0

if out=$(bash -c "$GATE" 2>&1 < /dev/null); then
  exit 0
fi

jq -n --arg gate "$GATE" --arg tail "$(printf '%s' "$out" | tail -n 30)" '{
  hookSpecificOutput: {
    hookEventName: "PreToolUse",
    permissionDecision: "deny",
    permissionDecisionReason: ("Blocked: `" + $gate + "` is red, so this PR would open on a known-failing tree. Fix it, or open the PR as --draft.\n\nLast 30 lines:\n" + $tail)
  }
}'
exit 0
