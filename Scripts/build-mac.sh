#!/bin/bash
# Build an ad-hoc signed native Mac app without installing it.
set -euo pipefail
repo=$(cd "$(dirname "$0")/.." && pwd)
cd "$repo"
swift build -c release --product TriceMac "$@"
binary=$(swift build -c release --show-bin-path "$@")/TriceMac
app="$repo/build/Trice.app"
mkdir -p "$app/Contents/MacOS"
cp "$binary" "$app/Contents/MacOS/Trice"
cp App/MacInfo.plist "$app/Contents/Info.plist"
codesign --force --sign - --timestamp=none "$app"
codesign --verify --deep --strict "$app"
echo "$app"
