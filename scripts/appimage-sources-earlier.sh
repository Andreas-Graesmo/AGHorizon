#!/bin/bash
# Which source packages an earlier "Third-party sources for the Linux AppImage" release already has, so the next one
# fetches and uploads only what changed (scripts/appimage-sources.sh, SOURCES_HAVE). Most Ubuntu updates change a
# handful of the ~220 source packages; publishing all ~700 files again each time took 30-45 minutes per release.
# From the newest complete earlier release (MANIFEST.txt is uploaded last): its MANIFEST says where each source package
# is (or, before that section existed, that all are in it). Each one is kept only if its .dsc is really there.
# Usage (in GitHub Actions, GH_TOKEN and GH_REPO set): scripts/appimage-sources-earlier.sh <this tag> <out file>
# The out file: "<source package> <version> <release URL>" lines; empty when there is no earlier release.
set -euo pipefail
TAG="${1:?usage: scripts/appimage-sources-earlier.sh <this tag> <out file>}"
OUT="${2:?usage: scripts/appimage-sources-earlier.sh <this tag> <out file>}"
PREFIX="${TAG%-*}-"
WORK="$(mktemp -d)"
trap 'rm -rf -- "$WORK"' EXIT
: > "$OUT"
url() { echo "https://github.com/$GH_REPO/releases/tag/$1"; }

prev="$(gh api "repos/$GH_REPO/releases?per_page=100" --paginate --jq ".[]
  | select(.tag_name | startswith(\"$PREFIX\")) | select(.tag_name != \"$TAG\") | select(.draft | not)
  | select(any(.assets[]; .name == \"MANIFEST.txt\")) | [.published_at, .tag_name] | @tsv" | sort -r | head -1 | cut -f2)"
[ -n "$prev" ] || { echo "no earlier release: every source package is fetched"; exit 0; }
echo "earlier release: $prev"
id="$(gh api "repos/$GH_REPO/releases/tags/$prev" --jq '.assets[] | select(.name == "MANIFEST.txt") | .id')"
gh api -H 'Accept: application/octet-stream' "repos/$GH_REPO/releases/assets/$id" > "$WORK/MANIFEST.txt"
if grep -q "^== where each source package" "$WORK/MANIFEST.txt"; then
  awk -v here="$(url "$prev")" '/^== where each source package/ { on = 1; next } on && NF == 0 { on = 0 }
    on && NF >= 3 { w = $3; for (i = 4; i <= NF; i++) w = w " " $i; print $1 " " $2 " " (w == "this release" ? here : w) }' "$WORK/MANIFEST.txt" > "$WORK/have.txt"
else
  awk -v here="$(url "$prev")" '/^== source packages/ { on = 1; next } on && NF == 0 { on = 0 } on && NF == 2 { print $1 " " $2 " " here }' "$WORK/MANIFEST.txt" > "$WORK/have.txt"
fi

# keep a source package only if the release named for it has its .dsc (<package>_<version without epoch>.dsc; GitHub
# writes a "~" in an asset's name as ".")
for t in $(awk '{ n = $3; sub(/.*\/releases\/tag\//, "", n); print n }' "$WORK/have.txt" | sort -u); do
  gh api "repos/$GH_REPO/releases/tags/$t" --jq '.assets[].name' | sed "s#^#$(url "$t") #" >> "$WORK/assets.txt"
done
awk 'FILENAME == ARGV[1] { a[$1 " " $2] = 1; next } { v = $2; sub(/^[0-9]+:/, "", v); n = $1 "_" v ".dsc"; gsub(/~/, ".", n); if ((($3 " " n) in a)) print; else print "missing: " $0 > "/dev/stderr" }' \
  "$WORK/assets.txt" "$WORK/have.txt" > "$OUT"
echo "$(wc -l < "$OUT") source packages published already"
