#!/bin/bash
# MobileVLCKit, VLC's player for iOS (LGPL 2.1, a dynamic framework the app carries), for the app's own film player (src-tauri/gen/apple/Sources/
# ag-horizon-ios/Player.swift). From VideoLAN, as its CocoaPods spec gives it, checked against the spec's SHA-256.
# Into src-tauri/gen/apple/VLCKit/ (git leaves it out). Run it once before building; again does nothing.
set -euo pipefail
VERSION=3.7.5
URL="https://download.videolan.org/pub/cocoapods/prod/MobileVLCKit-$VERSION-a213fd11-6de05adc.tar.xz"
SHA256=a76f7a6cfcde4209b56f943e6e18400659d8a7a93ff482f8b1d059468d11e6be

dir="$(cd "$(dirname "$0")/.." && pwd)/src-tauri/gen/apple/VLCKit"
if [ -f "$dir/.version" ] && [ "$(cat "$dir/.version")" = "$VERSION" ] && [ -d "$dir/MobileVLCKit.xcframework" ]; then
  echo "MobileVLCKit $VERSION is there"
  exit 0
fi
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
echo "downloading MobileVLCKit $VERSION"
curl -fL --retry 4 --retry-delay 5 -o "$tmp/vlckit.tar.xz" "$URL"
got=$(shasum -a 256 "$tmp/vlckit.tar.xz" | cut -d' ' -f1)
[ "$got" = "$SHA256" ] || { echo "MobileVLCKit: SHA-256 $got, expected $SHA256" >&2; exit 1; }
tar -xJf "$tmp/vlckit.tar.xz" -C "$tmp"
fw=$(find "$tmp" -maxdepth 4 -type d -name MobileVLCKit.xcframework | head -1)
[ -n "$fw" ] || { echo "no MobileVLCKit.xcframework in the download" >&2; find "$tmp" -maxdepth 3; exit 1; }
rm -rf "$dir"
mkdir -p "$dir"
mv "$fw" "$dir/"
cp "$(dirname "$fw")/COPYING.txt" "$dir/" 2>/dev/null || true
# the phone's part without its 32-bit code (armv7, armv7s): no iPhone that runs this app has it, and it is large
dev=$(ls -d "$dir"/MobileVLCKit.xcframework/ios-arm64_armv7* 2>/dev/null | head -1)
if [ -n "$dev" ] && lipo -archs "$dev/MobileVLCKit.framework/MobileVLCKit" | grep -q armv7; then
  lipo -thin arm64 "$dev/MobileVLCKit.framework/MobileVLCKit" -output "$tmp/MobileVLCKit"
  mv "$tmp/MobileVLCKit" "$dev/MobileVLCKit.framework/MobileVLCKit"
fi
echo "$VERSION" > "$dir/.version"
ls "$dir/MobileVLCKit.xcframework"
for b in "$dir"/MobileVLCKit.xcframework/*/MobileVLCKit.framework/MobileVLCKit; do file "$b"; done
