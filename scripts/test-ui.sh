#!/usr/bin/env bash
# Runs the Swift app's UI tests (MusixUITests) and then the snapshot goldens, which are recorded on this kind of
# display. Both need a logged-in GUI session. The tests drive a build of their own (configuration UITest, bundle id
# com.imanmontajabi.MusixPlayer.uitest) on a scratch profile, so your running Musix, its library and its settings are never
# touched. The first run asks to allow UI automation (an administrator prompt).
#
# Keep your hands off the keyboard and mouse while it runs: the tests type into the app in front, through the
# current keyboard layout. This script never changes that layout, because it is a system setting: with a non-Latin
# one it stops and asks you to switch.
#
#   scripts/test-ui.sh                                                    everything
#   scripts/test-ui.sh -only-testing:MusixUITests/MusixUITests/testName   one test
set -euo pipefail
root="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$root"
[ -f project.yml ] || { echo "no project.yml: there is no Swift app on this branch" >&2; exit 2; }
derived="${MUSIX_DERIVED_DATA:-$root/.build/uitest-dd}"
mkdir -p "$derived"

swiftc -o "$derived/input-source" scripts/input-source.swift
layout="$("$derived/input-source")"
case "$layout" in
  com.apple.keylayout.US|com.apple.keylayout.ABC|com.apple.keylayout.USExtended|com.apple.keylayout.USInternational-PC|com.apple.keylayout.British) ;;
  *) echo "the keyboard layout is $layout: switch to U.S., ABC or British, then run this again" >&2; exit 2 ;;
esac

profile="$(mktemp -d "${TMPDIR:-/tmp}/musix-uitest.XXXXXX")"
trap 'rm -rf "$profile"' EXIT
# Two silent songs in a library of 0.19.x, for the tests that need something to play.
/usr/bin/python3 - "$profile/old" <<'PY'
import json, pathlib, sys, wave
old = pathlib.Path(sys.argv[1]); (old / 'data').mkdir(parents=True)
songs = []
for name in ('First Song', 'Second Song'):
    path = old / (name + '.wav')
    with wave.open(str(path), 'wb') as sound:
        sound.setnchannels(2); sound.setsampwidth(2); sound.setframerate(44100); sound.writeframes(bytes(4 * 44100 * 60))
    songs.append(dict(id='local_' + name, title=name, artist='Test Artist', album='Test Album', localPath=str(path), localStamp='1', seconds=60))
(old / 'data' / 'library.json').write_text(json.dumps(dict(localTracks=songs)))
PY
export TEST_RUNNER_MUSIX_IMPORT_FROM="$profile/old"
export TEST_RUNNER_MUSIX_PROFILE="$profile" # the tests see MUSIX_PROFILE, and must pass it to the app they launch

xcodegen generate --quiet
status=0
xcodebuild -project Musix.xcodeproj -scheme MusixUITests -destination 'platform=macOS,arch=arm64' \
  -derivedDataPath "$derived" -resultBundlePath "$derived/MusixUITests-$(date +%Y%m%d-%H%M%S).xcresult" test "$@" || status=$?
if [ $# -eq 0 ] && [ -f AppTests/SnapshotTests.swift ] && [ -z "${TEST_RUNNER_MUSIX_SKIP_GOLDENS:-}" ]; then
  xcodebuild -project Musix.xcodeproj -scheme Musix -destination 'platform=macOS,arch=arm64' \
    -derivedDataPath "$derived" test -only-testing:MusixTests/SnapshotTests || status=$?
fi
if [ "$status" -eq 0 ]; then echo "UI tests passed"; else echo "UI tests failed (results in $derived)" >&2; fi
exit "$status"
