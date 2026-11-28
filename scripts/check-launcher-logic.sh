#!/bin/zsh
set -euo pipefail

if (( $# > 1 )) || [[ "${1:-}" != "" && "${1:-}" != "--layout" ]]; then
  print -u2 "Usage: $0 [--layout]"
  exit 2
fi

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
TEST_BUILD_DIR="$(mktemp -d "${TMPDIR:-/tmp}/mac-launcher-logic.XXXXXX")"
trap 'rm -rf "$TEST_BUILD_DIR"' EXIT

CLANG_MODULE_CACHE_PATH="$TEST_BUILD_DIR/module-cache" clang \
  -fobjc-arc -Os -mmacosx-version-min=13.0 -Wall -Wextra -Werror \
  "$SCRIPT_DIR/../tests/LauncherLogicTests.m" \
  -framework Cocoa -framework QuartzCore \
  -framework Accelerate -framework ImageIO -framework CoreServices -framework Carbon \
  -o "$TEST_BUILD_DIR/launcher-logic-tests"

"$TEST_BUILD_DIR/launcher-logic-tests"

if [[ "${1:-}" != "--layout" ]]; then
  exit 0
fi

# Optional AppKit layout check: creates window objects and requires a graphical session.
CLANG_MODULE_CACHE_PATH="$TEST_BUILD_DIR/module-cache" clang \
  -fobjc-arc -Os -mmacosx-version-min=13.0 -Wall -Wextra -Werror \
  "$SCRIPT_DIR/../tests/LauncherLayoutTests.m" \
  -framework Cocoa -framework QuartzCore \
  -framework Accelerate -framework ImageIO -framework CoreServices -framework Carbon \
  -o "$TEST_BUILD_DIR/launcher-layout-tests"

"$TEST_BUILD_DIR/launcher-layout-tests"
