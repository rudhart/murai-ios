#!/bin/sh
# Run on a Mac with Xcode, an iOS 17+ Simulator, and its runtime installed.
set -eu
here=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
if ! command -v xcodebuild >/dev/null; then
    echo "This test requires Xcode on macOS." >&2
    exit 1
fi
if [ "$#" -ne 1 ]; then
    echo "Usage: $0 SIMULATOR_UDID" >&2
    xcrun simctl list devices available >&2
    exit 2
fi
cd "$here"
exec xcodebuild -project MagpieRemote.xcodeproj -scheme MagpieRemote -configuration Debug \
    -destination "platform=iOS Simulator,id=$1" -destination-timeout 180 \
    -parallel-testing-enabled NO CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO test
