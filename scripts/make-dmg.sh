#!/usr/bin/env bash
# Packs the Swift app's Musix.app into a disk image with an Applications link and writes its SHA-256 next to it.
# Uses create-dmg (brew install create-dmg) and falls back to a plain image when Finder cannot be scripted (a CI
# runner without a GUI session).
#
#   scripts/make-dmg.sh <path/to/Musix.app> <out.dmg>
#
# Leaves <out.dmg> and <out.dmg>.sha256 ("<hash>  <file name>", checkable with shasum -c).
set -euo pipefail
[ $# -eq 2 ] || { echo "usage: $0 <Musix.app> <out.dmg>" >&2; exit 2; }
app="$1"
dmg="$2"
work="$(mktemp -d "${TMPDIR:-/tmp}/musix-dmg.XXXXXX")"
trap 'rm -rf "$work"' EXIT
stage="$work/stage"
mkdir "$stage"

ditto "$app" "$stage/Musix.app"
rm -f "$dmg"
style=plain
if command -v create-dmg >/dev/null 2>&1; then
  # create-dmg exits 2 when only the cosmetic Finder step failed; the image is then discarded and rebuilt plain.
  if create-dmg --volname Musix --window-pos 200 120 --window-size 640 400 --icon-size 112 --text-size 13 \
       --icon Musix.app 160 170 --hide-extension Musix.app --app-drop-link 480 170 \
       --hdiutil-quiet --no-internet-enable "$dmg" "$stage" > "$work/log" 2>&1; then
    style=styled
  else
    echo "create-dmg failed, building a plain image:" >&2
    tail -n 5 "$work/log" >&2
    rm -f "$dmg"
  fi
fi
if [ "$style" = plain ]; then
  ln -s /Applications "$stage/Applications"
  hdiutil create -volname Musix -srcfolder "$stage" -ov -format UDZO -quiet "$dmg"
fi
hdiutil verify -quiet "$dmg"
name="$(basename "$dmg")"
(cd -- "$(dirname "$dmg")" && shasum -a 256 "$name" > "$name.sha256")
echo "$dmg ($style): $(cut -d' ' -f1 "$dmg.sha256")"
