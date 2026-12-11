#!/bin/sh
# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

set -eu
root=$(CDPATH='' cd "$(dirname "$0")/.." && pwd)
version=9.1
archive="ffmpeg-$version.tar.xz"
digest=1a4d394ae63d190a526cd052eb4415c156b5c5e2df37efab41a7de0b8fde2433
cache="$root/build/downloads"
prefix="$root/build/ffmpeg"

mkdir -p "$cache"
work=$(mktemp -d /tmp/takt-ffmpeg.XXXXXX)
trap 'rm -rf "$work"' EXIT
stage=$(mktemp -d "$root/build/.ffmpeg.XXXXXX")
trap 'rm -rf "$work" "$stage"' EXIT

if [ ! -f "$cache/$archive" ]; then
  curl --fail --location --retry 2 "https://ffmpeg.org/releases/$archive" -o "$stage/$archive"
  (cd "$stage" && echo "$digest  $archive" | shasum -a 256 --check)
  mv "$stage/$archive" "$cache/$archive"
fi
(cd "$cache" && echo "$digest  $archive" | shasum -a 256 --check)
tar -xf "$cache/$archive" -C "$work"
cd "$work/ffmpeg-$version"

SDKROOT=$(xcrun --sdk macosx --show-sdk-path)
export SDKROOT MACOSX_DEPLOYMENT_TARGET=27.0
./configure \
  --prefix="$work/install" --install-name-dir=@rpath \
  --cc="$(xcrun --sdk macosx --find clang)" --sysroot="$SDKROOT" \
  --arch=arm64 --extra-cflags="-arch arm64" --extra-ldflags="-arch arm64" \
  --enable-shared --disable-static --disable-programs --disable-doc \
  --disable-autodetect --disable-everything --disable-network \
  --disable-avdevice --disable-avfilter --disable-swscale --disable-swresample \
  --enable-protocol=file --enable-demuxer=mov --enable-parser=h264 --enable-decoder=h264 \
  --enable-videotoolbox --enable-hwaccel=h264_videotoolbox
make -j"$(sysctl -n hw.ncpu 2>/dev/null || echo 4)"
make install

mkdir "$stage/lib"
cp -R "$work/install/include" "$stage/"
# Xcode embeds and signs real files under their install names.
for lib in avformat.63 avcodec.63 avutil.61; do
  cp -L "$work/install/lib/lib$lib.dylib" "$stage/lib/"
done
cp COPYING.LGPLv2.1 "$stage/FFmpeg-LGPL-2.1.txt"

# Publish the whole directory. After a swap, the exit trap removes the old tree.
xcrun swift - "$stage" "$prefix" <<'SWIFT'
import Darwin

let stage = CommandLine.arguments[1], prefix = CommandLine.arguments[2]
if renamex_np(stage, prefix, UInt32(RENAME_EXCL)) != 0 {
    guard errno == EEXIST, renamex_np(stage, prefix, UInt32(RENAME_SWAP)) == 0 else {
        perror("Installing FFmpeg")
        exit(1)
    }
}
SWIFT
