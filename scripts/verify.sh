#!/usr/bin/env bash
# scripts/verify.sh [scanner|web|all] — the one gate. CI runs it once per job
# (`scanner`, `web`); the pre-PR and Stop hooks run `all`. Same script, so they
# can't drift apart. Uses scanner/.venv when present (make setup), else tools on PATH.
set -euo pipefail
cd "$(dirname "$0")/.."
part="${1:-all}"
step() { printf '\n== %s\n' "$1"; }

scanner() {
  local bin=""; [ -x scanner/.venv/bin/ruff ] && bin="$PWD/scanner/.venv/bin/"
  ( cd scanner
    step "Scanner: ruff check";  "${bin}ruff" check .
    step "Scanner: ruff format"; "${bin}ruff" format --check .
    step "Scanner: pytest";      "${bin}pytest" )
}

web() {
  ( cd apps/web
    step "Web: eslint"; npm run lint
    # tsconfig pulls in .next/types, which don't exist on a fresh checkout.
    # Two statements, not `a && b`: under set -e a failure on the left of && does not stop
    # the script, so a failed typegen would silently skip tsc.
    step "Web: typegen";  npx next typegen
    step "Web: tsc";      npx tsc --noEmit
    step "Web: vitest"; npm test
    # Builds without Supabase env vars on purpose: the app must degrade, not fail.
    step "Web: build"; npm run build )
}

case "$part" in
  scanner) scanner ;;
  web) web ;;
  all) scanner; web ;;
  *) echo "usage: scripts/verify.sh [scanner|web|all]" >&2; exit 64 ;;
esac
printf '\nverify (%s): all checks passed\n' "$part"
