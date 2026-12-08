#!/bin/bash
# VLCKit 4, VLC's player (LGPL 2.1, a dynamic framework the app carries), for the app's own film player
# (src-tauri/gen/apple/Sources/ag-horizon-ios/Player.swift): version 4 for its Picture in Picture. VideoLAN still
# calls it unstable. From VideoLAN, as its CocoaPods spec (VLCKit 4.0.0a26) gives it, checked against its SHA-256.
# Into src-tauri/gen/apple/VLCKit/ (git leaves it out). Run it once before building; again does nothing.
set -euo pipefail
VERSION=4.0.0a26
URL="https://download.videolan.org/cocoapods/unstable/VLCKit-4.0-20261109-1916.zip"
SHA256=1fec7232f88e706f44d9a015133e08d742166eb2666cb44915c9f570bf339463

dir="$(cd "$(dirname "$0")/.." && pwd)/src-tauri/gen/apple/VLCKit"
if [ -f "$dir/.version" ] && [ "$(cat "$dir/.version")" = "$VERSION" ] && [ -d "$dir/VLCKit.xcframework" ]; then
  echo "VLCKit $VERSION is there"
  exit 0
fi
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
echo "downloading VLCKit $VERSION"
curl -fL --retry 4 --retry-delay 5 -o "$tmp/vlckit.zip" "$URL"
got=$(shasum -a 256 "$tmp/vlckit.zip" | cut -d' ' -f1)
[ "$got" = "$SHA256" ] || { echo "VLCKit: SHA-256 $got, expected $SHA256" >&2; exit 1; }
unzip -q "$tmp/vlckit.zip" -d "$tmp"
fw=$(find "$tmp" -maxdepth 4 -type d -name VLCKit.xcframework | head -1)
[ -n "$fw" ] || { echo "no VLCKit.xcframework in the download" >&2; find "$tmp" -maxdepth 3; exit 1; }
rm -rf "$dir"
mkdir -p "$dir"
mv "$fw" "$dir/"
cp "$(dirname "$fw")/COPYING.txt" "$dir/" 2>/dev/null || true
echo "$VERSION" > "$dir/.version"
ls "$dir/VLCKit.xcframework"
for b in "$dir"/VLCKit.xcframework/ios-*/VLCKit.framework/VLCKit; do file "$b"; done
