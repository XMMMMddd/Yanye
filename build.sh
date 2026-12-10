#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"

mkdir -p .build dist
staging="$(mktemp -d .build/package.XXXXXX)"
trap 'rm -rf "$staging"' EXIT
app="$staging/砚页.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Helpers" "$app/Contents/Resources"

xcrun swiftc -O -swift-version 5 -target "$(uname -m)-apple-macos14.0" -parse-as-library \
    Sources/YanYe/*.swift -o "$app/Contents/MacOS/YanYe"
xcrun swiftc -O -swift-version 5 -target "$(uname -m)-apple-macos14.0" \
    Sources/YanYe/AcademicAudit.swift Sources/YanYe/AcademicReviewProfile.swift Sources/YanYe/ScholarWrite.swift \
    Sources/YanYeCLI/main.swift -o "$app/Contents/Helpers/yanye"
cp Packaging/Info.plist "$app/Contents/Info.plist"
cp LICENSE NOTICE "$app/Contents/Resources/"
cp Sources/YanYe/Resources/Example.tex "$app/Contents/Resources/Example.tex"
cp Sources/YanYe/Resources/LaTeXSuiteSnippets.json "$app/Contents/Resources/LaTeXSuiteSnippets.json"
cp Sources/YanYe/Resources/LaTeXSuiteSnippets.LICENSE.txt "$app/Contents/Resources/"
cp -R Sources/YanYe/Resources/MathPreview "$app/Contents/Resources/"
cp -R Sources/YanYe/Resources/Fonts "$app/Contents/Resources/"
cp -R Sources/YanYe/Resources/Templates "$app/Contents/Resources/"
bash Packaging/stage-academic-writing.sh "$app/Contents/Resources/AcademicWritingSkill"
cp -R Sources/YanYe/Resources/YanYeSkill "$app/Contents/Resources/"

mkdir "$staging/YanYe.iconset"
xcrun swift Packaging/DrawIcon.swift "$staging/icon.png"
for size in 16 32 128 256 512; do
    sips -z "$size" "$size" "$staging/icon.png" --out "$staging/YanYe.iconset/icon_${size}x${size}.png" >/dev/null
    double=$((size * 2))
    sips -z "$double" "$double" "$staging/icon.png" --out "$staging/YanYe.iconset/icon_${size}x${size}@2x.png" >/dev/null
done
iconutil -c icns "$staging/YanYe.iconset" -o "$app/Contents/Resources/YanYe.icns"

codesign --force --sign - "$app/Contents/Helpers/yanye"
codesign --force --sign - "$app"
codesign --verify --strict "$app"
destination="dist/砚页.app"
if [[ -d "$destination" ]]; then
    mv "$destination" "$staging/previous.app"
fi
mv "$app" "$destination"
printf 'Built %s/%s\n' "$PWD" "$destination"

if [[ "${1:-}" == "--dmg" ]]; then
    version="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' Packaging/Info.plist)"
    arch="$(uname -m)"
    dmg_stage="$staging/dmg"
    mkdir -p "$dmg_stage"
    cp -R "$destination" "$dmg_stage/砚页.app"
    ln -s /Applications "$dmg_stage/Applications"
    dmg_path="dist/砚页-${version}-macOS-${arch}.dmg"
    hdiutil create -quiet -ov -volname "砚页 $version" -fs HFS+ -format UDZO -srcfolder "$dmg_stage" "$dmg_path"
    printf 'Packaged %s/%s\n' "$PWD" "$dmg_path"
fi
