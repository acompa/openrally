#!/usr/bin/env bash
set -euo pipefail

if [[ $# -lt 1 || ! -f "$1" ]]; then
  echo "Usage: $0 <commit-msg-file>" >&2
  exit 2
fi

MSG_FILE="$1"
FIRST_LINE="$(grep -vE '^[[:space:]]*(#|$)' "$MSG_FILE" | head -n 1 || true)"

# Allow standard Git automated merge, revert, fixup, and squash commits.
if [[ "$FIRST_LINE" =~ ^Merge\ (branch|pull\ request|remote-tracking\ branch|tag)\  ]] || \
   [[ "$FIRST_LINE" =~ ^Revert\ \" ]] || \
   [[ "$FIRST_LINE" =~ ^(fixup|squash)! ]]; then
  exit 0
fi

# Require a non-empty Docs-Audit trailer line (ignoring commented lines).
if grep -vE '^[[:space:]]*#' "$MSG_FILE" | grep -Eq '^[[:space:]]*Docs-Audit:[[:space:]]+[^[:space:]].*'; then
  exit 0
fi

cat >&2 <<'EOF'
error: Commit message is missing a required 'Docs-Audit:' trailer.

Before committing, audit README.md, AGENTS.md, and docs/ to ensure they are
not contradicted by this change, then include a trailer such as:

  Docs-Audit: updated README.md and docs/architecture-and-plan.md
  Docs-Audit: checked README.md and docs/; no user-visible doc changes needed
EOF
exit 1
