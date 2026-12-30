#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
root="$(pwd -P)"
version=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' Resources/Info.plist)
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]
pkg="Muxora-$version-arm64.pkg"
sources=Muxora-ThirdParty-Sources.tar.gz
output="$root/dist/release/$version"
for path in dist dist/release .build .build/vendor .build/sources "$output"; do
  [[ ! -L "$path" ]] || { echo "Refusing symlink: $path" >&2; exit 1; }
done
mkdir -p dist/release .build/vendor .build/sources
head=$(git rev-parse HEAD)
status=$(git status --porcelain)
[[ "$(uname -m)" == arm64 ]] || { echo "Requires an arm64 Mac" >&2; exit 1; }
work=$(mktemp -d "$root/.build/release.XXXXXX")
trap 'cd "$root" && rm -rf "$work"' EXIT
mkdir "$work/.build" "$work/assets" "$work/scripts"
for cache in vendor sources; do
  ln -s "$root/.build/$cache" "$work/.build/$cache"
done
cp -R Sources Resources Tests LICENSE THIRD_PARTY_NOTICES.md "$work/"
cp scripts/{build.sh,package.sh,test.sh,Icon.swift,bundle.py,vendor-lock.json,release.sh,release_sources.py,verify_release.py,upload_release.py} "$work/scripts/"
cd "$work"
export TMPDIR="$work/.build"
python3 -B -m unittest discover -s Tests -p 'test_*.py'
scripts/package.sh
scripts/test.sh
cp "dist/$pkg" THIRD_PARTY_NOTICES.md assets/
pkgutil --expand-full "assets/$pkg" expanded
python3 scripts/verify_release.py expanded
python3 scripts/release_sources.py "assets/$sources"
cd assets
tar -tzf "$sources" > ../sources.list
test -s ../sources.list
shasum -a 256 "$pkg" "$sources" THIRD_PARTY_NOTICES.md > SHA256SUMS.txt
shasum -a 256 -c SHA256SUMS.txt
cd "$root"
if [[ -z "$status" && "$(git rev-parse HEAD)" == "$head" && -z "$(git status --porcelain)" ]]; then
  checksum=$(shasum -a 256 "$work/assets/SHA256SUMS.txt")
  echo "$head ${checksum%% *}" > "$work/receipt"
else
  echo "Local preview only. Rebuild from a clean checkout before uploading."
  echo "preview" > "$work/receipt"
fi
if [[ -e "$output" ]]; then
  previous=$(mktemp -d "$root/.build/previous.XXXXXX")
  mv "$output" "$previous/"
  echo "Previous release retained in $previous/$version"
fi
mv "$work/assets" "$output"
mv "$work/receipt" ".build/release-$version.txt"
echo "Prepared $output"
