#!/usr/bin/env bash
set -euo pipefail

REPO_ROOT="$(git rev-parse --show-toplevel 2>/dev/null || (cd "$(dirname "$0")/.." && pwd))"
PACKAGE_DIR="$REPO_ROOT/Packages/OpenRallyCore"

if [[ ! -f "$PACKAGE_DIR/Package.swift" ]]; then
  echo "error: Packages/OpenRallyCore/Package.swift not found." >&2
  exit 1
fi

echo "==> Running Swift tests for OpenRallyCore..."
swift test --package-path "$PACKAGE_DIR"
echo "✓ OpenRallyCore Swift tests passed."
