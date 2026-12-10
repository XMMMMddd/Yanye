#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

mkdir -p .build
test_build="$(mktemp -d .build/academic-bridge-tests.XXXXXX)"
trap 'rm -rf "$test_build"' EXIT
test_app="$test_build/AcademicBridgeTests.app"
mkdir -p "$test_app/Contents/MacOS" "$test_app/Contents/Helpers" "$test_app/Contents/Resources"
cp Packaging/Info.plist "$test_app/Contents/Info.plist"
/usr/libexec/PlistBuddy -c 'Set :CFBundleIdentifier app.yanye.academic-bridge-tests' "$test_app/Contents/Info.plist"
cp -R Sources/YanYe/Resources/MathPreview "$test_app/Contents/Resources/"
cp -R Sources/YanYe/Resources/Fonts "$test_app/Contents/Resources/"
bash Packaging/stage-academic-writing.sh "$test_app/Contents/Resources/AcademicWritingSkill"
cp -R Sources/YanYe/Resources/YanYeSkill "$test_app/Contents/Resources/"
sed '/^@main$/,/^}$/d' Sources/YanYe/App.swift > "$test_build/WindowCode.swift"
sources=()
for file in Sources/YanYe/*.swift; do
    if [[ "$file" != "Sources/YanYe/App.swift" ]]; then sources+=("$file"); fi
done
xcrun swiftc -swift-version 5 -target "$(uname -m)-apple-macos14.0" -parse-as-library \
    "${sources[@]}" "$test_build/WindowCode.swift" Tests/AcademicSkillAndBridge.swift \
    -o "$test_app/Contents/MacOS/YanYe"
xcrun swiftc -swift-version 5 -target "$(uname -m)-apple-macos14.0" \
    Sources/YanYe/AcademicAudit.swift Sources/YanYe/AcademicReviewProfile.swift Sources/YanYe/ScholarWrite.swift \
    Sources/YanYeCLI/main.swift -o "$test_app/Contents/Helpers/yanye"
"$test_app/Contents/MacOS/YanYe"
