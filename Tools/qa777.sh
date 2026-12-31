#!/bin/bash
# Run from a clean clone. Builds only the selected commit in a scratch tree.
set -euo pipefail
[[ $(uname) == Darwin ]] || { echo 'Requires macOS with Xcode, XcodeGen, node and ffmpeg' >&2; exit 1; }
for tool in xcodegen node ffmpeg xcodebuild python3; do command -v "$tool" >/dev/null; done
out=$(mktemp -d "$PWD/build-777.XXXXXX")
echo "Candidate evidence in $out"
work=$(mktemp -d)
server=
cleanup() {
  if [[ -n $server ]]; then kill "$server" 2>/dev/null || true; fi
  rm -rf "$work"
}
trap cleanup EXIT
mkdir "$work/src" "$work/fixtures" "$work/Payload"
if [[ -f .git || -d .git ]]; then
  git diff --quiet HEAD -- || { echo 'Tracked files changed' >&2; exit 1; }
  sha=$(git rev-parse HEAD)
  git archive "$sha" | tar -xf - -C "$work/src"
else
  # Unmodified source archive produced with git archive and export-subst.
  sha=$(cat Docs/777/revision.txt)
  cp -R MiniBrowserCC Tests Tools project.yml "$work/src/"
fi
[[ $sha =~ ^[0-9a-f]{40}$ ]]
cd "$work/src"
echo "$sha" | tee "$out/revision.txt"
xcodebuild -version | tee "$out/xcode.txt"
xcodegen generate
# Compile the actual SwiftUI app even if a portable test or fixture later fails.
flags=(-project MiniBrowserCC.xcodeproj -scheme MiniBrowserCC -derivedDataPath "$work/build"
       CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO COMPILER_INDEX_STORE_ENABLE=NO LAB_SOURCE_SHA="$sha")
xcodebuild build "${flags[@]}" -sdk iphoneos -destination generic/platform=iOS -configuration Release \
    ARCHS=arm64 ONLY_ACTIVE_ARCH=NO SWIFT_COMPILATION_MODE=singlefile -quiet
app="$work/build/Build/Products/Release-iphoneos/MiniBrowserCC.app"
test "$(xcrun lipo -archs "$app/MiniBrowserCC")" = arm64
bash Tests/Independent/verify.sh | tee "$out/logic.log"
# Use the same silent CC0 fixture as the existing Apple integration suite.
curl -fsSL --retry 3 'https://raw.githubusercontent.com/mdn/interactive-examples/13024db581b08fae11a0ca229497198b9b0534e7/live-examples/media/cc0-videos/flower.mp4' -o "$work/fixtures/flower.mp4"
echo "0cd83d944a6ca7822b4a8306cecc60a36e859b041f6702c6a1ad9ead78924451  $work/fixtures/flower.mp4" | shasum -a 256 -c -
ffmpeg -hide_banner -loglevel error -f lavfi -i testsrc2=size=320x180:rate=24 -t 20 -an \
  -c:v libx264 -g 24 -hls_time 2 -hls_list_size 0 "$work/fixtures/fixture.m3u8"
python3 Tests/MediaRuntime/serve.py "$work/fixtures" &
server=$!
curl -fsS --retry 4 --retry-connrefused http://127.0.0.1:8765/flower.mp4 -o "$work/readback.mp4"
kill -0 "$server"
cmp "$work/fixtures/flower.mp4" "$work/readback.mp4"
udid=$(xcrun simctl list devices available -j | python3 -c '
import json,sys
devices = json.load(sys.stdin)["devices"]
phones = [d for k in sorted(devices,reverse=True) if "iOS-" in k for d in devices[k] if d["name"].startswith("iPhone")]
print(next((d for d in phones if d["name"] == "iPhone 11"),phones[0])["udid"])')
xcrun simctl list devices available | grep -F "$udid"
xcrun simctl bootstatus "$udid" -b
result="$out/Hosted.xcresult"
xcodebuild test "${flags[@]}" -configuration Debug -destination "platform=iOS Simulator,id=$udid" \
  -only-testing:MediaRuntimeTests/MediaRuntimeTests -parallel-testing-enabled NO -resultBundlePath "$result" \
  | tee "$out/hosted.log"
xcrun xcresulttool get test-results summary --path "$result" > "$out/summary.json"
python3 - "$out/summary.json" <<'PY'
import json,re,sys,pathlib
r=json.load(open(sys.argv[1]))
count=len(re.findall(r'(?m)^\s*func test\w+\(', pathlib.Path("Tests/MediaRuntime/MediaRuntimeTests.swift").read_text()))
if count < 12 or r['passedTests'] != count or r['failedTests'] or r['skippedTests']:
    raise SystemExit(f"Incomplete hosted run, expected {count}. {r}")
print("Simulator passed",count)
PY
ditto "$app" "$work/Payload/MiniBrowserCC.app"
ipa="$work/MiniCC-7.7.7-7070700.ipa"
(cd "$work" && zip -qr -1 "$ipa" Payload)
python3 Tools/verify777.py "$ipa" "$sha" | tee "$out/provenance.json"
mv "$ipa" "$out/"
echo "Unsigned candidate and test reports in $out"
