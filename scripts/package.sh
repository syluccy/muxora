#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build/bundle
export TMPDIR="$PWD/.build/bundle"
scripts/build.sh
python3 scripts/bundle.py
app=dist/Muxora.app
version=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$app/Contents/Info.plist")
pkg="dist/Muxora-$version-arm64.pkg"
codesign --force --sign - "$app"
codesign --verify --deep --strict --verbose=2 "$app"
work=$(mktemp -d "$TMPDIR/pkg.XXXXXX")
mkdir -p "$work/root/Applications"
ditto "$app" "$work/root/Applications/Muxora.app"
pkgbuild --analyze --root "$work/root" "$work/components.plist"
/usr/libexec/PlistBuddy -c "Set :0:BundleIsRelocatable false" "$work/components.plist" 2>/dev/null || \
  /usr/libexec/PlistBuddy -c "Add :0:BundleIsRelocatable bool false" "$work/components.plist"
pkgbuild --root "$work/root" --component-plist "$work/components.plist" \
  --identifier com.syluccy.Muxora --version "$version" --install-location / "$pkg"
pkgutil --payload-files "$pkg" > "$work/payload.txt"
for tool in ffmpeg ffprobe mkvpropedit; do
  grep -F "Applications/Muxora.app/Contents/Helpers/$tool" "$work/payload.txt"
done
shasum -a 256 "$pkg"
