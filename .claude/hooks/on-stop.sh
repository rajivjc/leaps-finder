#!/usr/bin/env bash
# .claude/hooks/on-stop.sh — Stop hook: the session isn't done until the gate passes.
#
# From rajivjc/engineering-handbook onboarding/. See process/guardrails-over-prompts.md, layer 4.
#
# Exit codes, as Claude Code reads them:
#   0  checks passed (or skipped) — the agent may stop
#   2  checks failed — stderr goes back to the agent and it keeps working
#   anything else — treated as a BROKEN HOOK; the agent stops anyway.
#   So a failing check must become exit 2, never fall through as 1.
#
# Hooks run outside the sandbox, so by default this only acts in cloud sessions
# (CLAUDE_CODE_REMOTE=true). Locally it does nothing unless you opt in with
# ON_STOP_LOCAL=1 — locally, the pre-PR hook and CI carry the gate instead.
#
# Requires: bash. Uses jq if present (to read the session id); works without it.

[ "${CLAUDE_CODE_REMOTE:-}" = "true" ] || [ "${ON_STOP_LOCAL:-}" = "1" ] || exit 0

# The gate, run with `bash -c`, so a multi-word command works.
GATE="bash scripts/verify.sh all"

input=$(cat 2>/dev/null || true)

# Per-session state, so two repos or two sessions never share a retry count or log.
sid=""
command -v jq >/dev/null 2>&1 && sid=$(printf '%s' "$input" | jq -r '.session_id // empty' 2>/dev/null)
key=${sid:-$(printf '%s' "${CLAUDE_PROJECT_DIR:-$PWD}" | cksum | cut -d' ' -f1)}
key=${key//[^A-Za-z0-9_-]/_}
STATE_DIR="${TMPDIR:-/tmp}/claude-on-stop"
mkdir -p "$STATE_DIR" 2>/dev/null || STATE_DIR="${TMPDIR:-/tmp}"
LOG="$STATE_DIR/$key.log"
TRIES="$STATE_DIR/$key.tries"

say() {  # systemMessage JSON on stdout. tr, not ${//}, so bash 3.2 escapes the same way.
  local m; m=$(printf '%s' "$1" | tr -d '\\' | tr '"' "'")
  printf '{"systemMessage": "%s"}\n' "$m"
}

if ! cd "${CLAUDE_PROJECT_DIR:-.}"; then
  say "on-stop hook: cannot cd to the project directory; gate not run"
  exit 0
fi

# Checks pass, so the agent can stop.
if bash -c "$GATE" > "$LOG" 2>&1 < /dev/null; then
  rm -f "$TRIES"
  exit 0
fi

# Still failing after three tries: let the agent stop, but say so loudly.
echo try >> "$TRIES"
if [ "$(wc -l < "$TRIES")" -gt 3 ]; then
  rm -f "$TRIES"
  say "$GATE is still failing after three tries"
  exit 0
fi

# Show the agent what failed and send it back.
echo "$GATE failed:" >&2
tail -n 80 "$LOG" | tail -c 8000 >&2
echo "If a check is wrong or you can't reach something, don't work around it. Say what's blocking you." >&2
# Keep this stdout line: an empty stdout with "no such file" on stderr makes
# Claude Code think the hook script itself is missing.
echo "Checks failed"
exit 2
