#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

mkdir -p .build
test_build="$(mktemp -d .build/block-formula-tests.XXXXXX)"
trap 'rm -rf "$test_build"' EXIT
test_app="$test_build/BlockFormulaTests.app"
mkdir -p "$test_app/Contents/MacOS" "$test_app/Contents/Resources"
cp Packaging/Info.plist "$test_app/Contents/Info.plist"
/usr/libexec/PlistBuddy -c 'Set :CFBundleIdentifier app.yanye.block-formula-tests' "$test_app/Contents/Info.plist"
cp -R Sources/YanYe/Resources/MathPreview "$test_app/Contents/Resources/"
cp Sources/YanYe/Resources/LaTeXSuiteSnippets.json "$test_app/Contents/Resources/"
sed '/^@main$/,/^}$/d' Sources/YanYe/App.swift > "$test_build/WindowCode.swift"
sources=()
for file in Sources/YanYe/*.swift; do
    if [[ "$file" != "Sources/YanYe/App.swift" ]]; then sources+=("$file"); fi
done
xcrun swiftc -swift-version 5 -target "$(uname -m)-apple-macos14.0" -parse-as-library \
    "${sources[@]}" "$test_build/WindowCode.swift" Tests/BlockFormulaTyping.swift \
    -o "$test_app/Contents/MacOS/YanYe"
"$test_app/Contents/MacOS/YanYe"
