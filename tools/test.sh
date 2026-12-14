#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
export CLANG_MODULE_CACHE_PATH="$PWD/.build/ModuleCache"
export SWIFTPM_MODULECACHE_OVERRIDE="$PWD/.build/ModuleCache"
GOATLING_TEST_ROOT="$(mktemp -d /private/tmp/goatling-tests-library.XXXXXX)"
export GOATLING_LIBRARY_ROOT="$GOATLING_TEST_ROOT"
trap 'rm -rf "$GOATLING_TEST_ROOT"' EXIT
swift test --disable-sandbox --config-path "$PWD/.build/swiftpm-config" --security-path "$PWD/.build/swiftpm-security" "$@"
