#!/usr/bin/env bash
# Gets what the Swift app carries for its helpers: a relocatable Python with the packages of helper/requirements.txt,
# and an LGPL ffmpeg built from source. Kept in .build/payload and reused only while it is exactly what a fresh one
# would be. Only this script writes there: a package installed by hand would ship.
#
#   scripts/fetch-payload.sh    prints the folder
set -euo pipefail
root="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
export MUSIX_PAYLOAD_DIR="${MUSIX_PAYLOAD_DIR:-$root/.build/payload}"
payload="$MUSIX_PAYLOAD_DIR"
python_release=20260901
python_version=3.11.16
export FFMPEG_VERSION=7.1
MACOSX_DEPLOYMENT_TARGET="$(sed -n 's/^ *macOS: *"\([0-9.]*\)".*/\1/p' "$root/project.yml" | head -n 1)"
export MACOSX_DEPLOYMENT_TARGET
mkdir -p "$payload"

runtime="$payload/python-runtime"
identity="python-$python_version+$python_release requirements-$(shasum -a 256 "$root/helper/requirements.txt" | cut -c1-16)"
packages() {
  "$runtime/bin/python3" -c "import importlib.metadata as m
print('\n'.join(sorted(f'{d.metadata[\"Name\"]} {d.version}' for d in m.distributions())))"
}
python_ready() {
  [ "$(cat "$runtime/.musix-payload" 2>/dev/null)" = "$identity" ] &&
    diff -q <(packages) "$payload/python-packages.txt" >/dev/null 2>&1 &&
    "$runtime/bin/python3" -c "from yt_dlp import YoutubeDL; from ytmusicapi import YTMusic" >/dev/null 2>&1
}
if ! python_ready; then
  echo "== Python $python_version and the helpers' packages" >&2
  archive="cpython-$python_version+$python_release-aarch64-apple-darwin-install_only_stripped.tar.gz"
  curl -fsSL --retry 3 -o "$payload/python.tar.gz" \
    "https://github.com/astral-sh/python-build-standalone/releases/download/$python_release/$archive"
  rm -rf "$runtime"
  mkdir -p "$runtime"
  tar -xzf "$payload/python.tar.gz" -C "$runtime" --strip-components=1
  # pip stays: it is how the app keeps yt-dlp up to date.
  PYTHONNOUSERSITE=1 "$runtime/bin/python3" -m pip install --disable-pip-version-check --quiet \
    --no-warn-script-location -r "$root/helper/requirements.txt" >&2
  packages > "$payload/python-packages.txt"
  printf '%s\n' "$identity" > "$runtime/.musix-payload"
  python_ready || { echo "the Python runtime does not work after installing" >&2; exit 1; }
fi

if [ "$(cat "$payload/ffmpeg-out/.musix-target" 2>/dev/null)" != "$("$root/scripts/build-ffmpeg.sh" --stamp)" ] ||
   [ ! -x "$payload/ffmpeg-out/bin/ffmpeg" ] || [ ! -x "$payload/ffmpeg-out/bin/ffprobe" ] ||
   [ ! -f "$payload/ffmpeg-$FFMPEG_VERSION/COPYING.LGPLv2.1" ]; then
  echo "== ffmpeg $FFMPEG_VERSION (log: $payload/ffmpeg.log)" >&2
  "$root/scripts/build-ffmpeg.sh" > "$payload/ffmpeg.log" 2>&1 || { tail -n 30 "$payload/ffmpeg.log" >&2; exit 1; }
fi
echo "$payload"
