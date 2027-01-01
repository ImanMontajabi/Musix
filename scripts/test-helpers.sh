#!/usr/bin/env bash
# The helpers' Python tests, on the Python and ffmpeg that ship with the Swift app. Offline.
# The ffmpeg that ships cannot make test sounds and pictures, so the fixtures need a full one: brew install ffmpeg.
#
#   scripts/test-helpers.sh
set -euo pipefail
root="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$root"
full="$(dirname "$(command -v ffmpeg)")" || { echo "no ffmpeg to make fixtures with: brew install ffmpeg" >&2; exit 2; }
payload="$(scripts/fetch-payload.sh)"
env -i HOME="$HOME" PATH="/usr/bin:/bin:/usr/sbin:/sbin:$full" TMPDIR="${TMPDIR:-/tmp}" \
  PYTHONDONTWRITEBYTECODE=1 PYTHONNOUSERSITE=1 SUNG_FFMPEG_DIR="$payload/ffmpeg-out/bin" \
  "$payload/python-runtime/bin/python3" -m unittest \
  tests.test_catalog tests.test_follow_releases tests.test_local_artwork tests.test_online_artwork \
  tests.test_product_features tests.test_telegram
