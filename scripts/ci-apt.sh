#!/bin/bash
# apt-get install on GitHub's Ubuntu runners, with the downloaded packages kept in ~/apt-debs (restored and saved by
# actions/cache in the workflow). Ubuntu's mirror gave the runners ~430 kB/s: WebKitGTK and GStreamer (~150 MB)
# took close to 6 minutes to download and 16 seconds to install. Installed with apt as before, so dpkg knows every
# package (scripts/appimage-sources.sh reads that); only the download is skipped for those already in the cache.
# Afterwards the cache keeps exactly the versions installed now, so it doesn't grow with each Ubuntu update.
# Usage: scripts/ci-apt.sh <package>...
set -euo pipefail
D="$HOME/apt-debs"
mkdir -p "$D"
sudo apt-get update
if compgen -G "$D/*.deb" > /dev/null; then
  echo "$(ls "$D"/*.deb | wc -l) packages from the cache"
  sudo cp "$D"/*.deb /var/cache/apt/archives/
fi
# download first and keep a copy: an apt set up to delete what it installed (docker-clean) would empty the folder
sudo apt-get install -y --download-only "$@"
rm -rf "$D.new" && mkdir -p "$D.new"
compgen -G "/var/cache/apt/archives/*.deb" > /dev/null && cp /var/cache/apt/archives/*.deb "$D.new/"
sudo apt-get install -y "$@"
rm -rf "$D" && mkdir -p "$D"
for f in "$D.new"/*.deb; do
  [ -e "$f" ] || continue
  read -r p v < <(dpkg-deb -W --showformat '${Package} ${Version}\n' "$f")
  dpkg-query -W -f='${Version}\n' "$p" 2> /dev/null | grep -qxF "$v" && mv "$f" "$D/"  || true
done
rm -rf "$D.new"
echo "cache: $(ls "$D" | wc -l) packages, $(du -sh "$D" | cut -f1)"
