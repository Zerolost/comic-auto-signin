#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
python3 ios/test/build_assert.py
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
mkdir -p "$TMP/src" "$TMP/sandbox" "$TMP/images"
export QQ50_TEST_SANDBOX="$TMP/sandbox" QQ50_FIXTURES="$TMP/images"
python3 ios/test/prepare.py "$TMP" "$PWD/ios/ConsoleKit"
xcrun --sdk macosx swiftc -sdk "$(xcrun --sdk macosx --show-sdk-path)" -swift-version 5 -parse-as-library -O -module-name QQ50Offline "$TMP"/src/*.swift ios/test/integration.swift -o "$TMP/test"
"$TMP/test"
