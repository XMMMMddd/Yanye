#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

mkdir -p .build
test_build="$(mktemp -d .build/preamble-math-tests.XXXXXX)"
trap 'rm -rf "$test_build"' EXIT

sources=()
for file in Sources/YanYe/*.swift; do
    if [[ "$file" != "Sources/YanYe/App.swift" ]]; then sources+=("$file"); fi
done
sed '/^@main$/,/^}$/d' Sources/YanYe/App.swift > "$test_build/WindowCode.swift"
xcrun swiftc -swift-version 5 -target "$(uname -m)-apple-macos14.0" -parse-as-library \
    "${sources[@]}" "$test_build/WindowCode.swift" Tests/PreambleInlineMath.swift -o "$test_build/check"
"$test_build/check"
