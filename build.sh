#!/bin/bash
set -euo pipefail
bash test.sh
sha=$(git rev-parse HEAD)
xcodegen generate
out=$(mktemp -d)
xcodebuild -project MediaLab.xcodeproj -scheme MediaLab -configuration Release -destination 'generic/platform=iOS' -derivedDataPath "$out" CODE_SIGNING_ALLOWED=NO LAB_SHA="$sha" build
mkdir -p "$out/Payload" dist
app="$out/Payload/MediaLab.app"
cp -R "$out/Build/Products/Release-iphoneos/MediaLab.app" "$app"
test "$(plutil -extract LabSHA raw "$app/Info.plist")" = "$sha"
test "$(plutil -extract CFBundleIdentifier raw "$app/Info.plist")" = local.minicc.research.medialab
test -s "$app/Probe.js"
test -s "$app/Fixtures/sample.mp4"
lipo -verify_arch arm64 "$app/MediaLab"
target="$PWD/dist/MediaLab.ipa"
(cd "$out" && zip -qry "$target" Payload)
unzip -tq "$target"
(cd dist && shasum -a 256 MediaLab.ipa > SHA256.txt && echo "$sha" > SOURCE.txt)
