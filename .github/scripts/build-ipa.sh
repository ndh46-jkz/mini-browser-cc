#!/usr/bin/env bash
set -euo pipefail

flags=(
  -project MiniBrowserCC.xcodeproj -scheme MiniBrowserCC -configuration Release
  LAB_SOURCE_SHA="$GITHUB_SHA" -sdk iphoneos -destination 'generic/platform=iOS' -derivedDataPath build
  ARCHS=arm64 ONLY_ACTIVE_ARCH=NO DEBUG_INFORMATION_FORMAT=dwarf
  ENABLE_BITCODE=NO COMPILER_INDEX_STORE_ENABLE=NO SWIFT_COMPILATION_MODE=singlefile
  SWIFT_OPTIMIZATION_LEVEL=-O CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO
  CODE_SIGN_IDENTITY=
)
mkdir -p dist Payload
xcodebuild -showBuildSettings -json "${flags[@]}" > "$RUNNER_TEMP/build-settings.json"
xcodebuild build "${flags[@]}"
app=build/Build/Products/Release-iphoneos/MiniBrowserCC.app
test "$(xcrun lipo -archs "$app/MiniBrowserCC")" = arm64
cp -R "$app" Payload/
zip -qr -1 dist/MiniBrowserCC.ipa Payload

python3 - "${flags[@]}" <<'PY'
import hashlib
import json
import os
import pathlib
import plistlib
import subprocess
import sys

def run(*command):
    return subprocess.check_output(command, text=True).strip()

settings_file = pathlib.Path(os.environ["RUNNER_TEMP"]) / "build-settings.json"
settings = next(item["buildSettings"] for item in json.loads(settings_file.read_text())
                if item["target"] == "MiniBrowserCC")
keys = ("ARCHS", "SWIFT_OPTIMIZATION_LEVEL", "SWIFT_COMPILATION_MODE",
        "SWIFT_VERSION", "IPHONEOS_DEPLOYMENT_TARGET", "CODE_SIGNING_ALLOWED")
ipa = pathlib.Path("dist/MiniBrowserCC.ipa")
with open("Payload/MiniBrowserCC.app/Info.plist", "rb") as source:
    plist = plistlib.load(source)
if (plist["CFBundleShortVersionString"] != settings["MARKETING_VERSION"]
        or plist["CFBundleVersion"] != settings["CURRENT_PROJECT_VERSION"]):
    raise ValueError("IPA version differs from project build settings")
manifest = {
    "sha": os.environ["GITHUB_SHA"], "worker": os.environ["GITHUB_RUN_ID"],
    "worker_attempt": os.environ["GITHUB_RUN_ATTEMPT"],
    "coordinator": os.environ["COORDINATOR"], "runner": os.environ["BUILD_RUNNER"],
    "host_arch": run("uname", "-m"), "os": run("sw_vers"),
    "runner_image": os.environ.get("ImageVersion"), "xcode": run("xcodebuild", "-version"),
    "swift": run("xcrun", "swiftc", "--version").splitlines()[0],
    "sdk": run("xcrun", "--sdk", "iphoneos", "--show-sdk-version"),
    "sdk_build": run("xcrun", "--sdk", "iphoneos", "--show-sdk-build-version"),
    "xcodegen": run("xcodegen", "--version"), "flags": sys.argv[1:],
    "settings": {key: settings[key] for key in keys},
    "version": plist["CFBundleShortVersionString"], "build": plist["CFBundleVersion"],
    "ipa_sha256": hashlib.sha256(ipa.read_bytes()).hexdigest(),
}
pathlib.Path("dist/provenance.json").write_text(json.dumps(manifest, indent=2) + "\n")
print(json.dumps(manifest, indent=2))
PY
