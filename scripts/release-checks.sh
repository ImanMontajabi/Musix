#!/usr/bin/env bash
# Every suite, before a release. Any failure stops the release.
#
# 0.14.1 and 0.15.0 shipped with UI suites failing, because nothing in the
# release ran them: package-dmg.sh runs the smoke test, test.sh runs ctest and
# the Python tests, and the fifty UI suites lived only in diagnostics builds.
# This runs all of it: ctest and the Python tests, then verify.py with the live
# stages, which builds a diagnostics app and runs every UI suite headless, each
# on a profile of its own. It needs the network for the live stages.
#
# The live stages fetch songs with the ffmpeg in build-packaging/ffmpeg-out/bin;
# what a user's Mac runs is the copy inside the DMG. package-dmg.sh compares the
# two byte for byte (scripts/check-dmg-ffmpeg.sh) and fails the build if they
# differ, so no DMG exists without that. `--dmg-only` makes the same comparison
# again on the DMG for this version, to re-check it later, and the full gate
# does it too when that DMG is already built; without one it says it did not.
set -uo pipefail
root="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
out="$root/verification/release-$(date +%Y%m%d-%H%M%S)"

# 0 identical, 1 differ or unreadable, 2 no DMG for this version yet.
dmg_ffmpeg() {
  local version dmg
  version="$(sed -n 's/^project(Musix VERSION \([0-9.]*\).*/\1/p' "$root/CMakeLists.txt")"
  dmg="$root/Musix-$version-arm64.dmg"
  [ -f "$dmg" ] || { echo "no $dmg" >&2; return 2; }
  "$root/scripts/check-dmg-ffmpeg.sh" "$dmg"
}
if [ "${1:-}" = "--dmg-only" ]; then dmg_ffmpeg; rc=$?; [ $rc -eq 2 ] && echo "build the DMG first" >&2; exit $rc; fi

# The live stages fetch songs the way the packaged app does, with the ffmpeg
# that ships; this builds it if it is not already built (a no-op otherwise).
"$root/scripts/build-ffmpeg.sh" > "$root/build-packaging/ffmpeg-check.log" 2>&1 || { echo "building the packaged ffmpeg failed; see build-packaging/ffmpeg-check.log" >&2; exit 1; }
export SUNG_PACKAGED_FFMPEG_DIR="$root/build-packaging/ffmpeg-out/bin"
# Against the Qt that ships, not Homebrew's: in December 2026 Homebrew moved to
# 6.12.1 by itself while the DMG kept 6.11.2, and the suites were then testing a
# Qt no user has. CMake remembers the Qt it found, so these builds are separate.
CMAKE_PREFIX_PATH="$("$root/scripts/fetch-qt.sh" | tail -1)" || { echo "fetching the packaged Qt failed" >&2; exit 1; }
export CMAKE_PREFIX_PATH
# Qt's own binaries prefer an FFmpeg media backend that the DMG leaves out.
export QT_MEDIA_BACKEND=darwin
MUSIX_TEST_BUILD="$root/build-tests-release" "$root/scripts/test.sh"
unit=$?
python3 "$root/tests/verify.py" --build-dir "$root/build-diag-release" --output "$out"
suites=$?

# 0.14.1 through 0.15.1 showed every YouTube song at twice its length for anyone
# who opened Musix from Finder, and every suite was green: the length check only
# runs if the live search returned a song, and not at all under --offline. So
# the release does not pass unless that check ran, under a bare PATH with the
# ffmpeg that ships, and passed. verify.py's own summary can't say that.
streamed=1
if grep -q '^PASS a streamed song shows its real length$' "$out/ui-playback.log" 2>/dev/null &&
   grep -q '^STREAMED_LENGTH shown ' "$out/ui-playback.log"; then
  streamed=0
  grep '^STREAMED_LENGTH' "$out/ui-playback.log"
else
  echo "the streamed-song length check did not run and pass in $out/ui-playback.log; a release needs it" >&2
fi

# Every Qt the builds found has to be the packaged one.
qt_wrong="$(sed -n 's/^Qt6_DIR:PATH=//p' "$root/build-tests-release/CMakeCache.txt" "$root/build-diag-release/CMakeCache.txt" | grep -vF "$CMAKE_PREFIX_PATH/")"

dmg_ffmpeg; dmgff=$?

echo
echo "ctest and Python:  $([ $unit -eq 0 ] && echo passed || echo "FAILED (exit $unit)")"
echo "UI and live suites: $([ $suites -eq 0 ] && echo passed || echo "FAILED, see $out/report.txt")"
[ $suites -ne 0 ] && grep -v '^PASS' "$out/report.txt"
echo "Streamed song length: $([ $streamed -eq 0 ] && echo passed || echo "MISSING")"
echo "Qt tested:          $([ -z "$qt_wrong" ] && echo "the packaged one" || echo "WRONG: $qt_wrong")"
echo "ffmpeg in the DMG:  $([ $dmgff -eq 0 ] && echo identical || [ $dmgff -eq 2 ] && echo "NOT CHECKED, no DMG yet: run release-checks.sh --dmg-only after package-dmg.sh" || echo "DIFFERS")"
[ $unit -eq 0 ] && [ $suites -eq 0 ] && [ $streamed -eq 0 ] && [ -z "$qt_wrong" ] && [ $dmgff -ne 1 ]
