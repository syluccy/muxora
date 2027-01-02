#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
base="$PWD/.build/tests"
mkdir -p "$base"
work=$(mktemp -d "$base/run.XXXXXX")
export TMPDIR="$work"
swiftc -swift-version 5 -target arm64-apple-macosx15 -module-cache-path "$base/cache" Sources/{Models,Engine,Comparison,AppModel,AppServices,Reports,ReportExport}.swift Tests/Power.swift -o "$work/power-tests"
"$work/power-tests"
swiftc -swift-version 5 -target arm64-apple-macosx15 -module-cache-path "$base/cache" Sources/{Models,Reports,ReportExport}.swift Tests/ReportTests.swift -o "$work/report-tests"
"$work/report-tests" "$work"
bin="$work/engine-tests"
helpers="/opt/homebrew/bin"
if [[ -d dist/Muxora.app/Contents/Helpers ]]; then
  helpers="$PWD/dist/Muxora.app/Contents/Helpers"
  mkdir -p "$work/Test.app/Contents/MacOS"
  ln -s "$helpers" "$work/Test.app/Contents/Helpers"
  ln -s "$PWD/dist/Muxora.app/Contents/Frameworks" "$work/Test.app/Contents/Frameworks"
  bin="$work/Test.app/Contents/MacOS/Test"
fi
swiftc -swift-version 5 -target arm64-apple-macosx15 -module-cache-path "$base/cache" Sources/{Models,Engine,Comparison}.swift Tests/main.swift Tests/ComparisonTests.swift -o "$bin"
printf '1\n00:00:00,000 --> 00:00:01,000\nTest\n' > "$work/sub.srt"
printf ';FFMETADATA1\ntitle=Example\n[CHAPTER]\nTIMEBASE=1/1000\nSTART=0\nEND=2000\ntitle=Intro\n' > "$work/chapters.txt"
"$helpers/ffmpeg" -v error -nostdin -f lavfi -i testsrc2=size=128x96:rate=12:duration=3 \
  -f lavfi -i sine=duration=3 -i "$work/sub.srt" -i "$work/chapters.txt" \
  -map 0:v -map 1:a -map 1:a -map 2:s -map_metadata 3 -map_chapters 3 \
  -metadata:s:a:0 language=eng -metadata:s:a:0 title=Main -metadata:s:a:1 language=hun \
  -metadata:s:s language=eng -disposition:s forced -c:v libx264 -g 12 -c:a aac -c:s srt "$work/Test H.264.mkv"
"$helpers/ffmpeg" -v error -nostdin -i "$work/Test H.264.mkv" -map 0 -c copy \
  -attach "$work/chapters.txt" -metadata:s:t mimetype=text/plain "$work/attachment.mkv"
quick=no
if [[ -d "$work/Test.app" ]]; then
  "$helpers/mkvpropedit" --version
  quick=yes
elif "$helpers/mkvpropedit" --version >/dev/null 2>&1; then
  quick=yes
fi
"$helpers/ffmpeg" -v error -nostdin -f lavfi -i 'color=red:s=320x240:r=12:d=4' \
  -f lavfi -i 'color=blue:s=320x240:r=12:d=4' -filter_complex '[0:v][1:v]concat=n=2:v=1:a=0' \
  -c:v libx264 -g 120 -sc_threshold 0 "$work/comparison.mkv"
hardware=no
if "$helpers/ffmpeg" -v error -nostdin -i "$work/comparison.mkv" -frames:v 1 \
    -c:v hevc_videotoolbox -allow_sw 0 -f null -; then
  hardware=yes
fi
"$bin" "$work" "$quick" "$hardware"
