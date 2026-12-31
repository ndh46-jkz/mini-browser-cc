#!/usr/bin/env bash
set -euo pipefail
root=$(mktemp -d)
trap 'rm -rf "$root"' EXIT
export RUNNER_TEMP="$root" BITRISE_DEPLOY_DIR="$root"
export PATH="$root:$PATH"
cat > "$root/xcodebuild" <<'MOCK'
#!/bin/bash
echo hosted
if [[ $CASE != missing ]]; then mkdir "$RUNNER_TEMP/B-hosted.xcresult"; fi
if [[ $CASE == failure ]]; then exit 65; fi
MOCK
cat > "$root/ditto" <<'MOCK'
#!/bin/bash
if [[ $CASE == archive ]]; then exit 9; fi
echo zip > "${!#}"
MOCK
cat > "$root/xcrun" <<'MOCK'
#!/bin/bash
n=32
if [[ $CASE == short ]]; then n=31; fi
echo "{\"passedTests\":$n,\"failedTests\":0,\"skippedTests\":0}"
MOCK
cat > "$root/tee" <<'MOCK'
#!/bin/bash
cat > "$1"
if [[ $CASE == tee ]]; then exit 7; fi
MOCK
chmod +x "$root"/{xcodebuild,ditto,xcrun,tee}
check() {
    export CASE=$1
    rm -rf "$root"/B-hosted*
    local rc=0
    bash -c 'set -euo pipefail; trap "echo failed >&2" ERR; bash Tools/hosted-qa.sh 32' || rc=$?
    [[ $rc == "$2" && -s "$root/B-hosted.log" ]]
    if [[ $CASE != missing ]]; then test -s "$root/B-hosted-summary.json"; fi
    if [[ $CASE != missing && $CASE != archive ]]; then test -s "$root/B-hosted.xcresult.zip"; fi
}
check failure 65
check tee 7
check archive 9
check missing 1
check short 1
check good 0
echo 'Hosted gate status and artifacts passed (stub commands)'
