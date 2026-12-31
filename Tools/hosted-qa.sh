#!/usr/bin/env bash
# Usage: bash Tools/hosted-qa.sh EXPECTED_TEST_COUNT "${flags[@]}"
# Run in a subprocess so the caller's ERR trap cannot overwrite PIPESTATUS.
set -euo pipefail
expected=${1:?expected test count}
shift
out=${BITRISE_DEPLOY_DIR:?}
bundle=${RUNNER_TEMP:?}/B-hosted.xcresult
summary="$out/B-hosted-summary.json"
archive="$out/B-hosted.xcresult.zip"
if [[ -e "$bundle" || -e "$summary" || -e "$archive" ]]; then
    echo 'Use a fresh hosted result directory' >&2
    exit 1
fi

status=0
if xcodebuild test-without-building "$@" \
    -only-testing:MediaRuntimeTests/MediaRuntimeTests \
    -only-testing:MediaRuntimeTests/BannerPiPPreflightTests \
    -resultBundlePath "$bundle" 2>&1 | tee "$out/B-hosted.log"; then
    :
else
    codes=("${PIPESTATUS[@]}")
    status=${codes[0]}
    if (( status == 0 )); then status=${codes[1]}; fi
fi

# Attempt both exports even for failed tests or a broken archiver.
export_status=0
if [[ -d "$bundle" ]]; then
    ditto -c -k --keepParent "$bundle" "$archive" || export_status=$?
    xcrun xcresulttool get test-results summary --path "$bundle" > "$summary" || export_status=$?
else
    echo 'Missing hosted xcresult' >&2
    export_status=1
fi
if (( status != 0 )); then exit "$status"; fi
if (( export_status != 0 )); then exit "$export_status"; fi
test -s "$archive"
python3 - "$summary" "$expected" <<'PY'
import json, sys
with open(sys.argv[1]) as f:
    d = json.load(f)
expected = int(sys.argv[2])
if (expected <= 0 or d.get("failedTests") != 0 or d.get("passedTests") != expected
        or d.get("skippedTests") != 0 or d.get("totalTestCount", expected) != expected
        or d.get("result", "Passed") != "Passed"):
    sys.exit("Hosted QA failed or incomplete: " + str(d))
print("HOSTED QA PASS", expected)
PY
