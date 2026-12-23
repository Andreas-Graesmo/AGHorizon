#!/bin/bash
# The app's version for xcodebuild, from package.json like every other system (android/app/build.gradle.kts):
# 3.6.0-beta.1 gives MARKETING_VERSION=3.6.0 CURRENT_PROJECT_VERSION=30600 AGH_VERSION=3.6.0-beta.1.
# iOS wants a plain number in CFBundleShortVersionString, so the full one (with -beta.N) goes in AGHVersion.
# Usage: xcodebuild ... $(bash apple/scripts/version.sh) build
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
v=$(sed -nE 's/^  "version": "([^"]+)".*/\1/p' "$here/../../package.json" | head -1)
[ -n "$v" ] || { echo "no version in package.json" >&2; exit 1; }
IFS=. read -r major minor patch <<< "${v%%-*}"
echo "MARKETING_VERSION=${v%%-*} CURRENT_PROJECT_VERSION=$((major * 10000 + minor * 100 + patch)) AGH_VERSION=$v"
