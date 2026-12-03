#!/bin/bash
# The source of every Ubuntu package the Linux AppImage bundles:
# WebKitGTK, GTK, GLib, GStreamer and its plugins, gst-libav with libavcodec, x264, x265 and the rest. Several are
# GPL or LGPL, which oblige us to offer their source with the program. It must run on the system that built the
# AppImage (the same packages, at the same versions, are installed there).
#   MANIFEST.txt   each bundled file → the package it came from → that package's source package and version
#   <source package files>   .dsc, .orig.tar.*, .debian.tar.* (or .diff.gz), from Ubuntu's archive (apt-get source)
#   SHA256SUMS
# Source packages an earlier release already published are not fetched again: SOURCES_HAVE names a file of
# "<source package> <version> <where>" lines (the release that has its files), and MANIFEST.txt then says, for each
# source package, where its files are: that earlier release, or SOURCES_HERE (this release).
# Not covered here: the app's own programs (ag-horizon, aghorizon-server) and ffmpeg (BtbN's: its source is the
# ffmpeg source release, scripts/ffmpeg-source.sh).
# Usage: scripts/appimage-sources.sh <AppImage> <out dir> [--list-only]
set -euo pipefail

APPIMAGE="$(realpath "${1:?usage: scripts/appimage-sources.sh <AppImage> <out dir> [--list-only]}")"
OUT="$(realpath -m "${2:?usage: scripts/appimage-sources.sh <AppImage> <out dir> [--list-only]}")"
LIST_ONLY="${3:-}"
WORK="$(mktemp -d)"
trap 'rm -rf -- "$WORK"' EXIT
mkdir -p "$OUT"

echo "== what the AppImage bundles"
(cd "$WORK" && "$APPIMAGE" --appimage-extract > /dev/null)
ROOT="$WORK/squashfs-root"
# every file in it but the app's own programs and BtbN's ffmpeg, the page (public/) and the desktop file and icons
find "$ROOT/usr" -type f \
  ! -path "$ROOT/usr/bin/ag-horizon" ! -path "$ROOT/usr/bin/aghorizon-server" ! -path "$ROOT/usr/bin/ffmpeg" \
  ! -path "$ROOT/usr/lib/AG Horizon/*" ! -path "$ROOT/usr/share/applications/*" ! -path "$ROOT/usr/share/icons/*" \
  | sed "s#^$ROOT/##" | sort > "$WORK/files.txt"
echo "$(wc -l < "$WORK/files.txt") files"

echo "== which package each came from"
# every installed package's files: by full path (files kept where they were, e.g. usr/share/doc/<package>/copyright)
# and, for those linuxdeploy moved (libraries: /usr/lib/x86_64-linux-gnu/x → usr/lib/x), by file name
for l in /var/lib/dpkg/info/*.list; do
  pkg="$(basename "$l" .list)"
  sed "s#^#$pkg\t#" "$l"
done > "$WORK/all.tsv"
awk -F'\t' '!($2 in seen) { seen[$2] = 1; print $2 "\t" $1 }' "$WORK/all.tsv" > "$WORK/bypath.tsv"
# where the dynamic linker (and so linuxdeploy) finds a library first: the system's library folders. A program may
# ship its own copy under the same name (Firefox, on GitHub's runners, has libnss3.so and others in /usr/lib/firefox),
# and that copy is not the one bundled. Anything else only if no system folder has the name.
awk -F'\t' '
  $2 ~ /\/lib\// { n = $2; sub(/.*\//, "", n); if (n == "") next
    sys = ($2 ~ /^\/(usr\/)?lib\/(x86_64-linux-gnu\/)?[^\/]+$/ || $2 ~ /^\/(usr\/)?lib\/x86_64-linux-gnu\/(gstreamer-1\.0|gstreamer1\.0\/gstreamer-1\.0|gdk-pixbuf-2\.0|gtk-3\.0|gio|webkit2gtk-4\.1)\//)
    if (sys && !(n in s)) s[n] = $1; else if (!sys && !(n in o)) o[n] = $1 }
  END { for (n in s) print n "\t" s[n]; for (n in o) if (!(n in s)) print n "\t" o[n] }' "$WORK/all.tsv" > "$WORK/byname.tsv"
: > "$WORK/unknown.txt"
# one pass (a lookup per file took minutes): by full path, then libraries and programs by file name
awk -F'\t' -v map="$WORK/map.tsv" -v unk="$WORK/unmatched.txt" '
  FILENAME == ARGV[1] { bypath[$1] = $2; next }
  FILENAME == ARGV[2] { byname[$1] = $2; next }
  { f = $0; p = bypath["/" f]
    if (p == "" && f ~ /^usr\/(lib|bin)\//) { n = f; sub(/.*\//, "", n); p = byname[n] }
    if (p != "") print f "\t" p > map; else print f > unk }' "$WORK/bypath.tsv" "$WORK/byname.tsv" "$WORK/files.txt"
touch "$WORK/map.tsv" "$WORK/unmatched.txt"
while IFS= read -r f; do
  # usr/share/doc/<package>/…: a package's own copyright file, under a folder Ubuntu may have made a symlink
  if [[ "$f" =~ ^usr/share/doc/([^/]+)/ ]] && dpkg-query -W "${BASH_REMATCH[1]}" > /dev/null 2>&1; then
    printf '%s\t%s\n' "$f" "${BASH_REMATCH[1]}" >> "$WORK/map.tsv"
  else
    echo "$f" >> "$WORK/unknown.txt"
  fi
done < "$WORK/unmatched.txt"
sort -o "$WORK/map.tsv" "$WORK/map.tsv"

# each binary package's source package and version
cut -f2 "$WORK/map.tsv" | sort -u > "$WORK/pkgs.txt"
: > "$WORK/sources.tsv"
while IFS= read -r p; do
  printf '%s\t%s\n' "$p" "$(dpkg-query -W -f='${source:Package}\t${source:Version}' "$p")" >> "$WORK/sources.tsv"
done < "$WORK/pkgs.txt"
cut -f2,3 "$WORK/sources.tsv" | sort -u > "$WORK/srcpkgs.tsv"

# where each source package's files are: an earlier release that has them (SOURCES_HAVE), else this one
awk -v here="${SOURCES_HERE:-this release}" '
  FILENAME == ARGV[1] { if (NF >= 3) have[$1 " " $2] = $3; next }
  { k = $1 " " $2; print $1 "\t" $2 "\t" ((k in have) ? have[k] : here) }' "${SOURCES_HAVE:-/dev/null}" FS='\t' "$WORK/srcpkgs.tsv" > "$WORK/where.tsv"

{
  echo "Third-party software bundled in the AG Horizon Linux AppImage ($(basename "$APPIMAGE"))"
  echo "Built on $(. /etc/os-release && echo "$PRETTY_NAME"); every file below comes from that system's packages."
  echo "The source of each source package below is published next to this file (apt-get source, Ubuntu's archive)."
  echo
  echo "== source packages ($(wc -l < "$WORK/srcpkgs.tsv"))"
  sed 's/\t/ /' "$WORK/srcpkgs.tsv"
  echo
  echo "== bundled file → binary package → source package version"
  awk -F'\t' 'FILENAME == ARGV[1] { src[$1] = $2 " " $3; next } { print $1 "\t" $2 "\t" src[$2] }' "$WORK/sources.tsv" "$WORK/map.tsv"
  if [ -s "$WORK/unknown.txt" ]; then
    echo
    echo "== bundled files from no package (added by the AppImage tools: linuxdeploy, its GTK/GStreamer hooks, AppRun)"
    cat "$WORK/unknown.txt"
  fi
  echo
  echo "== where each source package's files are (this release, or an earlier one that has the same version)"
  sed 's/\t/ /g' "$WORK/where.tsv"
} > "$OUT/MANIFEST.txt"
echo "$(wc -l < "$WORK/map.tsv") files from $(wc -l < "$WORK/pkgs.txt") packages, $(wc -l < "$WORK/srcpkgs.tsv") source packages; $(wc -l < "$WORK/unknown.txt") from no package"

if [ "$LIST_ONLY" = "--list-only" ]; then exit 0; fi

# Ubuntu's archive index only lists a package's newest version. When the build machine has an older one installed (a
# runner image made before the latest update), apt-get can't find it: then take that exact version from Launchpad,
# which keeps every version Ubuntu published, and check each file against the .dsc's SHA-256.
launchpad_source() {
  local src="$1" ver="$2" bare="${2#*:}" base dsc
  for v in "$ver" "$bare"; do
    base="https://launchpad.net/ubuntu/+archive/primary/+sourcefiles/$src/$v"
    dsc="${src}_${bare}.dsc"
    curl -fsSL --retry 3 --connect-timeout 20 --max-time 900 -o "$dsc" "$base/$dsc" || continue
    awk '/^Checksums-Sha256:/ { on = 1; next } /^[^ ]/ { on = 0 } on && NF == 3 { print $1 "  " $3 }' "$dsc" > "$WORK/dsc.sha256"
    [ -s "$WORK/dsc.sha256" ] || { echo "no checksums in $dsc"; return 1; }
    while read -r _ f; do curl -fsSL --retry 3 --connect-timeout 20 --max-time 900 -o "$f" "$base/$f" || return 1; done < "$WORK/dsc.sha256"
    sha256sum -c --quiet "$WORK/dsc.sha256" || return 1
    return 0
  done
  return 1
}

echo "== their sources (apt-get source, needs deb-src entries; else Launchpad)"
cd "$OUT"
while IFS=$'\t' read -r src ver where; do
  [ "$where" = "${SOURCES_HERE:-this release}" ] || continue   # an earlier release has it
  # time limits: a stalled download from Launchpad once held up a release for 48 minutes
  timeout 900 apt-get source --download-only -qq "$src=$ver" 2> /dev/null && continue
  echo "$src $ver: not in the archive's index, from Launchpad"
  launchpad_source "$src" "$ver" || { echo "could not fetch the source of $src $ver"; exit 1; }
done < "$WORK/where.tsv"
echo "$(awk -F'\t' -v h="${SOURCES_HERE:-this release}" '$3 != h' "$WORK/where.tsv" | wc -l) source packages already published in an earlier release"
sha256sum -- * | grep -v ' SHA256SUMS$' > SHA256SUMS
du -sh "$OUT"
