#!/bin/bash
# Use a disposable simulator. The UI suite changes the app's preferences,
# imports Shortcuts and exercises fixture clipboard and notification flows.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
device=${1:?Supply an iPhone simulator UDID}
shift
build=${SR_BUILD_DIR:-$(mktemp -d "${TMPDIR:-/tmp}/Screenreader.XXXXXX")}
mkdir -p "$build"
build=$(cd "$build" && pwd)
echo "Build and results in $build"
if [ "${SR_REUSE_BUILD:-0}" != 1 ]; then
    # Keep Xcode source and products outside cloud-coordinated folders.
    stage=$(mktemp -d "$build/src.XXXXXX")
    cd "$root"
    rsync -a --exclude __pycache__ --exclude xcuserdata ScreenTranslate Tests Scripts Package.swift ScreenTranslate.xcodeproj "$stage/"
    cd "$stage"
    python3 Scripts/generate_project.py
    xcodebuild build-for-testing -scheme ScreenTranslate -project ScreenTranslate.xcodeproj \
        -derivedDataPath "$build" -destination "platform=iOS Simulator,id=$device" \
        ONLY_ACTIVE_ARCH=YES ARCHS="$(uname -m)" -jobs "${SR_JOBS:-4}"
fi
cd "$build"
runs=("$build"/Build/Products/ScreenTranslate*.xctestrun)
if [ "${#runs[@]}" -ne 1 ] || [ ! -f "${runs[0]}" ]; then
    echo 'Expected one ScreenTranslate xctestrun in the build directory.' >&2
    exit 2
fi
xcrun simctl bootstatus "$device" -b
result=$(mktemp -d "$build/check.XXXXXX")/tests.xcresult
status=0
xcodebuild test-without-building -xctestrun "${runs[0]}" \
    -destination "platform=iOS Simulator,id=$device" -parallel-testing-enabled NO \
    -testLanguage zh-Hans -testRegion CN -test-timeouts-enabled YES \
    -maximum-test-execution-time-allowance 600 -resultBundlePath "$result" "$@" || status=$?
echo "Results in $result"
if [ -d "$result" ]; then
    xcrun xcresulttool get test-results summary --path "$result" > "${result%.xcresult}.json"
fi
exit "$status"
