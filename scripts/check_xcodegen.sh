#!/usr/bin/env bash
set -euo pipefail

REPO_ROOT="$(git rev-parse --show-toplevel 2>/dev/null || (cd "$(dirname "$0")/.." && pwd))"
SPEC_PATH="$REPO_ROOT/project.yml"
XCODEPROJ_PATH="$REPO_ROOT/OpenRally.xcodeproj"

if [[ ! -f "$SPEC_PATH" ]]; then
  echo "error: project.yml not found at $SPEC_PATH" >&2
  exit 1
fi

echo "==> Validating project.yml YAML syntax..."
python3 - "$SPEC_PATH" <<'PY'
import sys
spec_path = sys.argv[1]
try:
    import yaml
except ImportError:
    print("Note: PyYAML not installed; skipping Python YAML pre-check.")
    sys.exit(0)

with open(spec_path, "r", encoding="utf-8") as fh:
    data = yaml.safe_load(fh)

if not isinstance(data, dict) or "name" not in data or "targets" not in data:
    print("error: project.yml must define top-level 'name' and 'targets' keys.", file=sys.stderr)
    sys.exit(1)
PY

if ! command -v xcodegen >/dev/null 2>&1; then
  echo "error: xcodegen is not installed. Install with: brew install xcodegen" >&2
  exit 1
fi

if [[ ! -d "$REPO_ROOT/Apps" ]]; then
  echo "Note: Apps/ directory not present yet; project.yml syntax validated (skipping XcodeGen sync check)."
  exit 0
fi

TMP_DIR="$(mktemp -d "${TMPDIR:-/tmp}/openrally-xcodegen.XXXXXX")"
trap 'rm -rf "$TMP_DIR"' EXIT

WORK_DIR="$TMP_DIR/work"
mkdir -p "$WORK_DIR"
cp "$SPEC_PATH" "$WORK_DIR/project.yml"
ln -s "$REPO_ROOT/Apps" "$WORK_DIR/Apps"
if [[ -d "$REPO_ROOT/Packages" ]]; then
  ln -s "$REPO_ROOT/Packages" "$WORK_DIR/Packages"
fi

echo "==> Running XcodeGen validation..."
xcodegen generate --quiet --spec "$WORK_DIR/project.yml" --project-root "$WORK_DIR" --project "$WORK_DIR"

GENERATED_PROJ="$WORK_DIR/OpenRally.xcodeproj"
if [[ ! -f "$XCODEPROJ_PATH/project.pbxproj" ]]; then
  echo "error: OpenRally.xcodeproj is missing. Run 'xcodegen generate' and commit the generated project." >&2
  exit 1
fi

if ! diff -u "$XCODEPROJ_PATH/project.pbxproj" "$GENERATED_PROJ/project.pbxproj" >/dev/null; then
  echo "error: OpenRally.xcodeproj/project.pbxproj is out of sync with project.yml." >&2
  echo "Run 'xcodegen generate' and stage the updated OpenRally.xcodeproj." >&2
  exit 1
fi

if [[ -d "$GENERATED_PROJ/xcshareddata/xcschemes" ]]; then
  if [[ ! -d "$XCODEPROJ_PATH/xcshareddata/xcschemes" ]] || ! diff -ru "$XCODEPROJ_PATH/xcshareddata/xcschemes" "$GENERATED_PROJ/xcshareddata/xcschemes" >/dev/null; then
    echo "error: OpenRally.xcodeproj shared schemes are out of sync with project.yml." >&2
    echo "Run 'xcodegen generate' and stage the updated OpenRally.xcodeproj." >&2
    exit 1
  fi
fi

echo "✓ project.yml is valid and OpenRally.xcodeproj is in sync."
