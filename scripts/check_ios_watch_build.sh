#!/usr/bin/env bash
set -euo pipefail

REPO_ROOT="$(git rev-parse --show-toplevel 2>/dev/null || (cd "$(dirname "$0")/.." && pwd))"
XCODEPROJ_PATH="$REPO_ROOT/OpenRally.xcodeproj"
DERIVED_DATA_PATH="${OPENRALLY_DERIVED_DATA:-$REPO_ROOT/DerivedData/precommit}"

BUILD_IOS=1
BUILD_WATCH=1

for arg in "$@"; do
  case "$arg" in
    --ios-only)
      BUILD_WATCH=0
      ;;
    --watch-only)
      BUILD_IOS=0
      ;;
    *)
      echo "Usage: $0 [--ios-only|--watch-only]" >&2
      exit 2
      ;;
  esac
done

if ! command -v xcodebuild >/dev/null 2>&1; then
  echo "error: xcodebuild is not available. Install Xcode command line tools." >&2
  exit 1
fi

if [[ ! -d "$XCODEPROJ_PATH" ]]; then
  echo "error: OpenRally.xcodeproj not found. Run 'xcodegen generate' first." >&2
  exit 1
fi

if [[ "$BUILD_IOS" -eq 1 ]]; then
  echo "==> Building OpenRallyiOS (generic/platform=iOS Simulator)..."
  xcodebuild \
    -project "$XCODEPROJ_PATH" \
    -scheme OpenRallyiOS \
    -configuration Debug \
    -destination "generic/platform=iOS Simulator" \
    -derivedDataPath "$DERIVED_DATA_PATH" \
    CODE_SIGNING_ALLOWED=NO \
    CODE_SIGNING_REQUIRED=NO \
    CODE_SIGN_IDENTITY="" \
    -quiet \
    build
  echo "✓ OpenRallyiOS build succeeded."
fi

if [[ "$BUILD_WATCH" -eq 1 ]]; then
  echo "==> Building OpenRallyWatch (generic/platform=watchOS Simulator)..."
  xcodebuild \
    -project "$XCODEPROJ_PATH" \
    -scheme OpenRallyWatch \
    -configuration Debug \
    -destination "generic/platform=watchOS Simulator" \
    -derivedDataPath "$DERIVED_DATA_PATH" \
    CODE_SIGNING_ALLOWED=NO \
    CODE_SIGNING_REQUIRED=NO \
    CODE_SIGN_IDENTITY="" \
    -quiet \
    build
  echo "✓ OpenRallyWatch build succeeded."
fi
