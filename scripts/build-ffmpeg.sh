#!/usr/bin/env bash
# Minimal, pure-LGPL, arm64 static ffmpeg/ffprobe for bundling.
set -euo pipefail
root="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
here="${MUSIX_PAYLOAD_DIR:-$root/build-packaging}"
mkdir -p "$here"
ver="${FFMPEG_VERSION:-7.1}"
# The same floor as the app. Without it the compiler targets the build
# machine's own macOS and ffmpeg alone would keep the bundle off anything older.
target="${MACOSX_DEPLOYMENT_TARGET:-14.0}"
export MACOSX_DEPLOYMENT_TARGET="$target"
# Raised whenever the configure line below changes, so a tree or a cache built
# with the old one is rebuilt rather than reused. 3: raw float audio output,
# which the app reads to analyse songs ahead of playback. 4: the mp4 muxer,
# which rewrites YouTube's fragmented audio as an ordinary file the Mac's
# player measures correctly.
features=5
# The compiler is part of it: a cache kept across an Xcode update once held
# parts built by both, and a warm build then differed from a cold one.
stamp="$target features-$features $(xcrun clang --version | head -1)"
if [ "${1:-}" = "--stamp" ]; then echo "$stamp"; exit 0; fi
src="$here/ffmpeg-$ver"
out="$here/ffmpeg-out"
tarball="$here/ffmpeg-$ver.tar.xz"
# The tarball is checked separately from the tree it was extracted into: the
# release publishes it as the LGPL corresponding source, so a cache that kept
# only the tree still has to fetch it back. Downloading to .part first means an
# interrupted fetch cannot leave a truncated file that later looks cached.
if [ ! -f "$tarball" ]; then
  curl -fsSL "https://ffmpeg.org/releases/ffmpeg-$ver.tar.xz" -o "$tarball.part"
  mv "$tarball.part" "$tarball"
fi
[ -d "$src" ] || tar -xf "$tarball" -C "$here"
cd "$src"
# A tree configured for another deployment target is rebuilt from scratch.
if [ -f config.h ] && [ "$(cat .musix-target 2>/dev/null)" != "$stamp" ]; then
  make distclean >/dev/null 2>&1 || true
fi
[ -f config.h ] || ./configure \
  --prefix="$out" \
  --extra-cflags="-mmacosx-version-min=$target" \
  --extra-ldflags="-mmacosx-version-min=$target" \
  --disable-gpl --disable-nonfree --disable-autodetect \
  --disable-doc --disable-debug --enable-small \
  --enable-zlib \
  --disable-shared --enable-static \
  --disable-ffplay --disable-avdevice --disable-postproc \
  --disable-devices --disable-hwaccels --disable-bsfs \
  --disable-encoders --enable-encoder=mjpeg,png,pcm_f32le \
  --disable-muxers --enable-muxer=image2,mjpeg,pcm_f32le,mp4 \
  --disable-filters --enable-filter=scale,null,anull,aformat,aresample,format \
  --disable-protocols --enable-protocol=file,pipe \
  --enable-ffmpeg --enable-ffprobe
echo "$stamp" > .musix-target
make -j"$(sysctl -n hw.ncpu)"
make install
# configure accepts a component name it does not know without complaint, so
# what the app relies on is checked in the result rather than in the flags.
# PNG needs zlib, and --disable-autodetect leaves that out without a word: 0.19.x shipped unable to read PNG covers.
grep -q " png " <<< "$("$out/bin/ffmpeg" -hide_banner -decoders 2>/dev/null)" ||
  { echo "ffmpeg cannot read PNG" >&2; exit 1; }
grep -q " pcm_f32le " <<< "$("$out/bin/ffmpeg" -hide_banner -encoders 2>/dev/null)" ||
  { echo "ffmpeg was built without the pcm_f32le encoder" >&2; exit 1; }
grep -q " f32le " <<< "$("$out/bin/ffmpeg" -hide_banner -muxers 2>/dev/null)" ||
  { echo "ffmpeg was built without the f32le muxer" >&2; exit 1; }
grep -q " mp4 " <<< "$("$out/bin/ffmpeg" -hide_banner -muxers 2>/dev/null)" ||
  { echo "ffmpeg was built without the mp4 muxer" >&2; exit 1; }
echo "$stamp" > "$out/.musix-target"
ls -lh "$out/bin/"
