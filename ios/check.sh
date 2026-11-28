#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
if ! command -v xcrun >/dev/null 2>&1; then
  echo "ERROR: ios/check.sh requires macOS with Xcode command-line tools (xcrun). No app/network request was made." >&2
  exit 2
fi
python3 ios/test/build_assert.py
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
mkdir -p "$TMP/src" "$TMP/sandbox" "$TMP/images"
export QQ50_TEST_SANDBOX="$TMP/sandbox" QQ50_FIXTURES="$TMP/images"
python3 ios/test/prepare.py "$TMP" "$PWD/ios/ConsoleKit"
xcrun --sdk macosx swiftc -sdk "$(xcrun --sdk macosx --show-sdk-path)" -swift-version 5 -parse-as-library -O -module-name QQ50Offline "$TMP"/src/*.swift ios/test/integration.swift -o "$TMP/test"
"$TMP/test"
