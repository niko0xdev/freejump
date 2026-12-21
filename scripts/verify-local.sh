#!/bin/sh
set -eu

echo "=== FreeJump Local Verification ==="
sw_vers
swift --version

echo "--- Building all targets ---"
swift build

echo "--- Running test suite ---"
swift test

echo "--- Running FreeJumpEval ---"
swift run FreeJumpEval

echo "--- Bundling and verifying FreeJump.app ---"
TMP_OUT="$(mktemp -d /tmp/fj-verify-local.XXXXXX)"
trap 'rm -rf "$TMP_OUT"' EXIT
sh scripts/bundle.sh "$TMP_OUT"
codesign --verify --deep --strict "$TMP_OUT/FreeJump.app"
echo "LOCAL_VERIFY_OK"
