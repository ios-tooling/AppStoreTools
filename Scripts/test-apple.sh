#!/bin/bash
# Offline Apple-platform verification using the selected Xcode and an installed iPhone simulator.
set -euo pipefail
cd "$(dirname "$0")/.."
unset APPSTORETOOLS_LIVE

platform="${1:-all}"
case "$platform" in
    all|macos|ios) ;;
    *) echo "Usage: $0 [all|macos|ios]" >&2; exit 2 ;;
esac

if [[ "$platform" != ios ]]; then
    # Exercise the exact dependency selected by SwiftPM without editing its checkout.
    swift package resolve
    convey_tests=$(mktemp -d)
    trap 'rm -rf "$convey_tests"' EXIT
    git -C .build/checkouts/Convey archive HEAD | tar -x -C "$convey_tests"
    swift test --package-path "$convey_tests" --filter RedirectTests
    swift test
fi

if [[ "$platform" == macos ]]; then exit 0; fi

device="${IOS_SIMULATOR_UDID:-}"
if [[ -z "$device" ]]; then
    device=$(xcrun simctl list devices available --json | python3 -c '
import json, sys
devices = json.load(sys.stdin)["devices"]
phones = [(tuple(map(int, runtime.split("iOS-")[-1].split("-"))), d["udid"])
          for runtime, rows in devices.items() if ".iOS-" in runtime
          for d in rows if d["name"].startswith("iPhone") and d["isAvailable"]]
if not phones:
    sys.exit("Install an iPhone simulator runtime in Xcode or set IOS_SIMULATOR_UDID.")
print(max(phones)[1])
')
fi
xcodebuild -scheme AppStoreTools -destination "platform=iOS Simulator,id=$device" \
    -parallel-testing-enabled NO CODE_SIGNING_ALLOWED=NO test
