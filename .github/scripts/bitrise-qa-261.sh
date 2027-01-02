#!/usr/bin/env bash
set -euo pipefail
export MINICC_EXPECTED_SHA=531fb488c9023e8b897009e295de566997f0fd69
export MINICC_EXPECTED_VERSION=2.6.1
export MINICC_EXPECTED_BUILD=2060100
TREE=281f7b46e2028f6c91fd008f727fce6d0a966218
PARENT=a521afac94b090ea50d777e58ba37fabfbb1c969
cd "$BITRISE_SOURCE_DIR"
test "$(git rev-parse HEAD)" = "$MINICC_EXPECTED_SHA"
test "$(git rev-parse HEAD^{tree})" = "$TREE"
test "$(git cat-file -p HEAD | awk '$1=="parent" {print $2; exit}')" = "$PARENT"
test -z "$(git status --porcelain --untracked-files=no)"
mkdir -p "$BITRISE_DEPLOY_DIR"
export RUNNER_TEMP="$(mktemp -d)"
exec > >(tee "$BITRISE_DEPLOY_DIR/QA261.log") 2>&1
cleanup() { rc=$?; echo "RUN_END $rc"; if [[ -n "${FIXTURE_PID:-}" ]]; then kill "$FIXTURE_PID" 2>/dev/null || true; fi; rm -rf "$RUNNER_TEMP"; exit "$rc"; }
trap cleanup EXIT
trap 'echo "QA261 failed at line $LINENO" >&2' ERR
unset DEVELOPER_DIR
export DEVELOPER_DIR="$(xcode-select -p)"
test "$(xcodebuild -version)" = "$(printf 'Xcode 16.4\nBuild version 16F6')"
test "$(xcrun --sdk iphoneos --show-sdk-version)" = 18.5
xcrun swiftc --version | tee "$BITRISE_DEPLOY_DIR/swift-version"
grep -E '^Apple Swift version 6\.1\.2 ' "$BITRISE_DEPLOY_DIR/swift-version"
printf 'sha=%s\ntree=%s\nparent=%s\n' "$MINICC_EXPECTED_SHA" "$TREE" "$PARENT" > "$BITRISE_DEPLOY_DIR/provenance.txt"
echo '=== BUILD TOOL PREFLIGHT ==='
if ! command -v xcodegen || ! xcodegen --version | grep -Fq '2.44.1'; then
  curl --fail --silent --show-error --location https://github.com/yonaskolb/XcodeGen/releases/download/2.44.1/xcodegen.zip -o "$RUNNER_TEMP/xcodegen.zip"
  unzip -q "$RUNNER_TEMP/xcodegen.zip" -d "$RUNNER_TEMP"
  export PATH="$RUNNER_TEMP/xcodegen/bin:$PATH"
fi
hash -r
xcodegen --version | tee "$BITRISE_DEPLOY_DIR/xcodegen-version"
grep -F '2.44.1' "$BITRISE_DEPLOY_DIR/xcodegen-version"
command -v ffmpeg
echo "=== JS REGRESSIONS ==="
bash Tests/HostedGateRegression.sh
for f in Tests/*.js; do echo "TEST $f"; node "$f"; done
echo "=== NATIVE REGRESSIONS ==="
swiftc -O MiniBrowserCC/Diagnostics.swift Tests/DiagnosticsRegression.swift -o "$RUNNER_TEMP/diagnostics-tests"
"$RUNNER_TEMP/diagnostics-tests" | tee "$BITRISE_DEPLOY_DIR/diagnostics.log"

common=(MiniBrowserCC/Diagnostics.swift MiniBrowserCC/Models.swift MiniBrowserCC/VaultStorage.swift MiniBrowserCC/DataBackup.swift MiniBrowserCC/CCCLBImage.swift)
python3 - <<'PY_STATE'
from pathlib import Path
import os
source=Path('Tests/StateRegression.swift').read_text()
assert 'private static func verifyPersistence' in source
source=source.replace('precondition(', 'ciTracedPrecondition(')
source += r"""
private func ciTracedPrecondition(_ condition: @autoclosure () -> Bool,
    _ message: @autoclosure () -> String = "", file: StaticString = #file, line: UInt = #line) {
    if !condition() {
        let detail = "STATE ASSERT line \(line): \(message())\n"
        FileHandle.standardError.write(Data(detail.utf8))
        preconditionFailure(detail, file: file, line: line)
    }
}
"""
Path(os.environ['RUNNER_TEMP'],'StateRegression.instrumented.swift').write_text(source)
PY_STATE
swiftc -O -g "${common[@]}" "$RUNNER_TEMP/StateRegression.instrumented.swift" -o "$RUNNER_TEMP/state-tests"
"$RUNNER_TEMP/state-tests" "$RUNNER_TEMP/state.json" | tee "$BITRISE_DEPLOY_DIR/state.log"
swiftc -O -g "${common[@]}" Tests/VaultRegression.swift -o "$RUNNER_TEMP/vault-tests"
"$RUNNER_TEMP/vault-tests" "$RUNNER_TEMP/vault-fixtures" | tee "$BITRISE_DEPLOY_DIR/vault.log"
swiftc -O "${common[@]}" MiniBrowserCC/PersonalToolsWorkspace.swift MiniBrowserCC/MediaDiscovery.swift MiniBrowserCC/CCCLBJob.swift Tests/PersonalToolsRegression.swift -o "$RUNNER_TEMP/personal-tests"
"$RUNNER_TEMP/personal-tests" | tee "$BITRISE_DEPLOY_DIR/personal-tools.log"
swiftc -O MiniBrowserCC/CCCLBLab.swift MiniBrowserCC/LabHistory.swift MiniBrowserCC/LabIdentity.swift MiniBrowserCC/Diagnostics.swift Tests/LabHistoryRegression.swift -o "$RUNNER_TEMP/lab-history"
"$RUNNER_TEMP/lab-history" | tee "$BITRISE_DEPLOY_DIR/lab-history.log"
swiftc -O MiniBrowserCC/CCCLBLab.swift Tests/LabTraceRegression.swift -o "$RUNNER_TEMP/lab-trace"
"$RUNNER_TEMP/lab-trace"
swiftc -O MiniBrowserCC/CCCLBJob.swift MiniBrowserCC/CCCLBImage.swift Tests/CCCLBLifecycleRegression.swift -o "$RUNNER_TEMP/ccclb-tests"
"$RUNNER_TEMP/ccclb-tests"
swiftc -O MiniBrowserCC/ImageLibrary.swift Tests/AlbumRegression.swift -o "$RUNNER_TEMP/album-tests"
"$RUNNER_TEMP/album-tests" | tee "$BITRISE_DEPLOY_DIR/album.log"
echo "=== APPLE HOSTED QA ==="
FIXTURES="$RUNNER_TEMP/media-fixtures"; mkdir -p "$FIXTURES"
curl --fail --silent --show-error --location https://raw.githubusercontent.com/mdn/interactive-examples/13024db581b08fae11a0ca229497198b9b0534e7/live-examples/media/cc0-videos/flower.mp4 -o "$FIXTURES/flower.mp4"
test "$(shasum -a 256 "$FIXTURES/flower.mp4" | awk '{print $1}')" = 0cd83d944a6ca7822b4a8306cecc60a36e859b041f6702c6a1ad9ead78924451
ffmpeg -hide_banner -loglevel error -f lavfi -i testsrc2=size=320x180:rate=24 -t 20 -an -c:v libx264 -g 24 -hls_time 2 -hls_list_size 0 "$FIXTURES/fixture.m3u8"
python3 Tests/MediaRuntime/serve.py "$FIXTURES" >"$BITRISE_DEPLOY_DIR/fixture.log" 2>&1 &
FIXTURE_PID=$!
curl --retry 8 --retry-connrefused --retry-delay 1 -fsS http://127.0.0.1:8765/page -o /dev/null
xcrun simctl list devices available -j > "$RUNNER_TEMP/sim.json"
SIM_ID="$(python3 -c 'import json,sys; d=json.load(open(sys.argv[1]))["devices"]; a=[x for k,v in d.items() if k.endswith(".iOS-18-5") for x in v if x.get("isAvailable") and x["name"].startswith("iPhone")]; assert a; a.sort(key=lambda x:(x["state"]!="Booted",x["name"]!="iPhone 16")); print(a[0]["udid"])' "$RUNNER_TEMP/sim.json")"
xcrun simctl bootstatus "$SIM_ID" -b
xcodegen generate
RUNTIME_BUNDLE="$(xcrun simctl list runtimes -j | python3 -c 'import json,sys; r=[x for x in json.load(sys.stdin)["runtimes"] if x.get("identifier")=="com.apple.CoreSimulator.SimRuntime.iOS-18-5" and x.get("isAvailable")]; assert len(r)==1; print(r[0]["bundlePath"])')"
OVERLAY="$RUNTIME_BUNDLE/Contents/Resources/RuntimeRoot/System/Cryptexes/OS/usr/lib/swift"
test -f "$OVERLAY/libswiftWebKit.dylib"
export MINICC_WEBKIT_FALLBACK="$OVERLAY"
export SIMCTL_CHILD_DYLD_FALLBACK_LIBRARY_PATH="$OVERLAY"
xcrun simctl spawn "$SIM_ID" launchctl setenv DYLD_FALLBACK_LIBRARY_PATH "$OVERLAY" || true
python3 - <<'PY'
import os, xml.etree.ElementTree as E
from pathlib import Path
scheme=Path('MiniBrowserCC.xcodeproj/xcshareddata/xcschemes/MiniBrowserCC.xcscheme')
tree=E.parse(scheme)
for name in ('TestAction','LaunchAction'):
    action=tree.getroot().find(name)
    assert action is not None
    if name=='TestAction': action.set('shouldUseLaunchSchemeArgsEnv','NO')
    envs=action.find('EnvironmentVariables')
    if envs is None: envs=E.SubElement(action,'EnvironmentVariables')
    E.SubElement(envs,'EnvironmentVariable',key='DYLD_FALLBACK_LIBRARY_PATH',value=os.environ['MINICC_WEBKIT_FALLBACK'],isEnabled='YES')
tree.write(scheme,encoding='utf-8',xml_declaration=True)
PY
DERIVED="$RUNNER_TEMP/sim-derived"
flags=(-project MiniBrowserCC.xcodeproj -scheme MiniBrowserCC -configuration Release -destination "platform=iOS Simulator,id=$SIM_ID" -derivedDataPath "$DERIVED" CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO COMPILER_INDEX_STORE_ENABLE=NO -parallel-testing-enabled NO)
xcodebuild build-for-testing "${flags[@]}" ENABLE_TESTABILITY=YES 2>&1 | tee "$BITRISE_DEPLOY_DIR/sim-build.log"
PRODUCTS="$DERIVED/Build/Products/Release-iphonesimulator"
test -d "$PRODUCTS/MiniBrowserCC.app"
test -e "$PRODUCTS/libswiftWebKit.dylib" || ln -s "$OVERLAY/libswiftWebKit.dylib" "$PRODUCTS/libswiftWebKit.dylib"
rc=0
xcodebuild test-without-building "${flags[@]}" -only-testing:MediaRuntimeTests/MediaRuntimeTests/testRangeHeadersBeforeAcceptingBody -only-testing:MediaRuntimeTests/MediaRuntimeTests/testVaultLocalMediaRoundTrip -only-testing:MediaRuntimeTests/MediaRuntimeTests/testMountedDiscoveryAndStaleConfirmation -only-testing:MediaRuntimeTests/MediaRuntimeTests/testControllerPreviewAndDataLease -only-testing:MediaRuntimeTests/MediaRuntimeTests/testLABRecomposeAndExplicitSave -only-testing:MediaRuntimeTests/MediaRuntimeTests/testAVFoundationLocalMP4Feasibility -resultBundlePath "$RUNNER_TEMP/QA261.xcresult" 2>&1 | tee "$BITRISE_DEPLOY_DIR/sim-tests.log" || rc=$?
if [[ -d "$RUNNER_TEMP/QA261.xcresult" ]]; then
 xcrun xcresulttool get test-results summary --path "$RUNNER_TEMP/QA261.xcresult" > "$BITRISE_DEPLOY_DIR/hosted-summary.json"
 ditto -c -k --keepParent "$RUNNER_TEMP/QA261.xcresult" "$BITRISE_DEPLOY_DIR/QA261.xcresult.zip"
fi
test "$rc" -eq 0
python3 - "$BITRISE_DEPLOY_DIR/hosted-summary.json" <<'PY'
import json,sys
d=json.load(open(sys.argv[1])); assert d['passedTests']==6 and d['failedTests']==0 and d['skippedTests']==0 and d.get('totalTestCount',6)==6,d
print('Hosted QA PASS 6/6')
PY
# Build clean device project only after required tests pass.
echo "QA261 PASS; PRIVATE IPA"
test -z "$(git status --porcelain --untracked-files=no)"
test "$(git rev-parse HEAD)" = "$MINICC_EXPECTED_SHA"
test "$(git rev-parse HEAD^{tree})" = "$TREE"
xcodegen generate
export MINICC_BUILD_SCRIPT_SHA256="$(shasum -a 256 .github/scripts/build-ipa.sh | awk '{print $1}')"
python3 - <<'PY'
from pathlib import Path
import os
original=Path('.github/scripts/build-ipa.sh').read_text()
old='''    "sha": os.environ["GITHUB_SHA"], "worker": os.environ["GITHUB_RUN_ID"],
    "worker_attempt": os.environ["GITHUB_RUN_ATTEMPT"],
    "coordinator": os.environ["COORDINATOR"], "runner": os.environ["BUILD_RUNNER"],'''
new='''    "provider": "bitrise", "sha": run("git", "rev-parse", "HEAD"),
    "bitrise_build_slug": os.environ["BITRISE_BUILD_SLUG"],
    "bitrise_build_url": os.environ["BITRISE_BUILD_URL"],
    "runner": "bitrise-macos",
    "original_build_script_sha256": os.environ["MINICC_BUILD_SCRIPT_SHA256"],'''
assert original.count(old)==1
Path(os.environ["RUNNER_TEMP"],"build-ipa-bitrise.sh").write_text(original.replace(old,new).replace("-sdk iphoneos", 'LAB_SOURCE_SHA="$MINICC_EXPECTED_SHA" -sdk iphoneos'))
PY
bash "$RUNNER_TEMP/build-ipa-bitrise.sh"
python3 - <<'PY'
import json,os,hashlib,zipfile,plistlib
from pathlib import Path
p=Path('dist/provenance.json'); m=json.loads(p.read_text())
assert m['provider']=='bitrise' and m['sha']==os.environ['MINICC_EXPECTED_SHA']
assert m['version']=='2.6.1' and m['build']=='2060100'
assert m['ipa_sha256']==hashlib.sha256(Path('dist/MiniBrowserCC.ipa').read_bytes()).hexdigest()
with zipfile.ZipFile('dist/MiniBrowserCC.ipa') as z:
    assert z.testzip() is None
    pl=plistlib.loads(z.read('Payload/MiniBrowserCC.app/Info.plist'))
    assert pl['CFBundleIdentifier']=='local.minibrowser.cc.astra2'
    assert pl['LabSourceSHA']==os.environ['MINICC_EXPECTED_SHA']
    assert pl['CFBundleShortVersionString']=='2.6.1' and pl['CFBundleVersion']=='2060100'
    assert not any('_CodeSignature/' in n or n.endswith('embedded.mobileprovision') for n in z.namelist())
    for orig in Path('MiniBrowserCC/Resources/HLS').glob('*'):
        if orig.is_file() and orig.suffix in ('.txt','.js'):
            matches=[n for n in z.namelist() if n.endswith('/'+orig.name)]
            assert len(matches)==1 and z.read(matches[0])==orig.read_bytes(), orig.name
m.update(bundle_id=pl['CFBundleIdentifier'],tree='281f7b46e2028f6c91fd008f727fce6d0a966218',parent='a521afac94b090ea50d777e58ba37fabfbb1c969',device_validation='DEVICE_PENDING',candidate=True,qa_scope='native affected regressions and 6 hosted tests; no real device validation')
p.write_text(json.dumps(m,indent=2)+'\n')
PY
artifact="$BITRISE_DEPLOY_DIR/MiniCC-2.6.1-2060100-QA-PRIVATE.zip"
/usr/bin/zip -j -1 "$artifact" dist/MiniBrowserCC.ipa dist/provenance.json
unzip -t "$artifact"
echo 'PRIVATE IPA VERIFIED; DEVICE_PENDING; NO RELEASE'
