#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
export TMPDIR="$PWD/.build/tmp"
export CLANG_MODULE_CACHE_PATH="$PWD/.build/modules"
app="$PWD/dist/Muxora.app/Contents"
mkdir -p "$TMPDIR" "$CLANG_MODULE_CACHE_PATH" "$app/MacOS" "$app/Resources"
plutil -lint Resources/Info.plist
swiftc -swift-version 5 -target arm64-apple-macosx15.0 -module-cache-path "$CLANG_MODULE_CACHE_PATH" \
    scripts/Icon.swift -o .build/icon
.build/icon
cp .build/Muxora.icns "$app/Resources/Muxora.icns"
swiftc -swift-version 5 -target arm64-apple-macosx15.0 -module-cache-path "$CLANG_MODULE_CACHE_PATH" \
    -O -whole-module-optimization -module-name Muxora Sources/*.swift -o .build/Muxora
cp Resources/Info.plist "$app/"
install -m 755 .build/Muxora "$app/MacOS/Muxora"
echo "Built dist/Muxora.app"
