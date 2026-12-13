#!/bin/bash
# Build the public Swift reference alongside the authored articles.
set -euo pipefail
cd "$(dirname "$0")/.."
out="${1:-.build/AppStoreTools.doccarchive}"
swift package dump-symbol-graph --minimum-access-level public --skip-synthesized-members
graphs="$(dirname "$(swift build --show-bin-path)")/symbolgraph"
temp=$(mktemp -d)
trap 'rm -rf "$temp"' EXIT
cp "$graphs/AppStoreTools.symbols.json" "$temp/"
if command -v docc >/dev/null; then compiler=docc; else compiler=$(xcrun --find docc); fi
"$compiler" convert Sources/AppStoreTools/AppStoreTools.docc \
  --additional-symbol-graph-dir "$temp" --output-dir "$out" \
  --fallback-display-name AppStoreTools --fallback-bundle-identifier org.ios-tooling.AppStoreTools \
  --warnings-as-errors --transform-for-static-hosting
test -s "$out/data/documentation/appstoretools.json"
