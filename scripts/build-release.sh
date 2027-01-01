#!/usr/bin/env bash
# Builds the Swift app's Release Musix.app for Apple Silicon (ad-hoc signed), stamped with the version from the root
# Version file. The CI, nightly and release workflows and local release builds all use it. (The C++/Qt app is
# packaged by package-dmg.sh.) The first run downloads Python and builds ffmpeg (scripts/fetch-payload.sh).
#
#   scripts/build-release.sh <out-dir> [build-number]
#
# Leaves <out-dir>/Musix.app. The build number (CFBundleVersion) defaults to 1; CI passes its run number.
set -euo pipefail
root="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
[ $# -ge 1 ] || { echo "usage: $0 <out-dir> [build-number]" >&2; exit 2; }
mkdir -p "$1"
out="$(cd -- "$1" && pwd)"
build="${2:-1}"
derived="${MUSIX_DERIVED_DATA:-$root/.build/release-dd}"

cd "$root"
[ -f project.yml ] || { echo "no project.yml: there is no Swift app on this branch" >&2; exit 2; }
scripts/version.sh check
version="$(scripts/version.sh get)"
xcodegen generate --quiet
xcodebuild -project Musix.xcodeproj -scheme Musix -configuration Release -derivedDataPath "$derived" \
  -destination 'generic/platform=macOS' ARCHS=arm64 ONLY_ACTIVE_ARCH=NO \
  MARKETING_VERSION="$version" CURRENT_PROJECT_VERSION="$build" \
  build -quiet

app="$out/Musix.app"
rm -rf "$app"
ditto "$derived/Build/Products/Release/Musix.app" "$app"
# The Python helpers and what they run on, then the signature over all of it.
scripts/bundle-payload.sh "$app"
codesign --force --deep --sign - "$app"
codesign --verify --deep --strict "$app"
codesign --verify --deep --strict "$app"
info() { plutil -extract "$1" raw "$app/Contents/Info.plist"; }
binary="$app/Contents/MacOS/$(info CFBundleExecutable)"
[ "$(lipo -archs "$binary")" = arm64 ] || { echo "$binary is not arm64-only" >&2; exit 1; }
[ "$(info CFBundleShortVersionString)" = "$version" ] || { echo "the app says $(info CFBundleShortVersionString), Version says $version" >&2; exit 1; }
echo "built $app $version ($build), macOS $(info LSMinimumSystemVersion) or later"
