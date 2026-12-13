#!/bin/bash
# Build only the public library. SwiftPM's package-wide graph dump also attempts
# to extract generated XCTest runner modules that don't exist on clean builds.
set -euo pipefail
cd "$(dirname "$0")/.."
out="${1:-.build/AppStoreTools.doccarchive}"
swift build --target AppStoreTools
bin=$(swift build --show-bin-path)
temp=$(mktemp -d)
trap 'rm -rf "$temp"' EXIT
if [[ $(uname -s) == Darwin ]]; then
    compiler=$(xcrun --find docc)
    extract=$(xcrun --find swift-symbolgraph-extract)
    # Match the macOS deployment target and Convey's system module used by SwiftPM.
    zlib="$PWD/.build/checkouts/Convey/Sources/system-zlib/include"
    platform=(-target "$(uname -m)-apple-macosx14.0" -sdk "$(xcrun --sdk macosx --show-sdk-path)"
              -Xcc "-fmodule-map-file=$zlib/module.modulemap" -Xcc -I -Xcc "$zlib")
else
    compiler=docc
    extract=swift-symbolgraph-extract
    platform=(-target "$(swift -print-target-info | python3 -c 'import json,sys; print(json.load(sys.stdin)["target"]["triple"])')")
fi
"$extract" -module-name AppStoreTools -I "$bin/Modules" "${platform[@]}" \
  -minimum-access-level public -skip-synthesized-members -omit-extension-block-symbols -output-dir "$temp"
test -s "$temp/AppStoreTools.symbols.json"
"$compiler" convert Sources/AppStoreTools/AppStoreTools.docc \
  --additional-symbol-graph-dir "$temp" --output-dir "$out" \
  --fallback-display-name AppStoreTools --fallback-bundle-identifier org.ios-tooling.AppStoreTools \
  --warnings-as-errors --transform-for-static-hosting --emit-lmdb-index
test -s "$out/data/documentation/appstoretools.json"
test -s "$out/index/navigator.index"
