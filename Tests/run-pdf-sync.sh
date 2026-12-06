#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

mkdir -p .build
test_build="$(mktemp -d .build/pdf-sync-tests.XXXXXX)"
# Reuse the real window controller with the test entry point.
sed '/^@main$/,/^}$/d' Sources/YanYe/App.swift > "$test_build/WindowCode.swift"
sources=()
for file in Sources/YanYe/*.swift; do
    if [[ "$file" != "Sources/YanYe/App.swift" ]]; then sources+=("$file"); fi
done
xcrun swiftc -swift-version 5 -target "$(uname -m)-apple-macos14.0" -parse-as-library \
    "${sources[@]}" "$test_build/WindowCode.swift" Tests/PDFForwardSync.swift -o "$test_build/check"
"$test_build/check"
