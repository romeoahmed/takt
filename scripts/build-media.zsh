#!/bin/zsh -f
# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

# The EXIT trap must run even when errexit stops the script inside a build function.
setopt ERR_EXIT NO_UNSET PIPE_FAIL POSIX_TRAPS

script=${0:A}
build=${script:h:h}/build
archives=$build/downloads
output=$build/media

if [[ $# -gt 1 || ( $# -eq 1 && $1 != --force ) ]]; then
  print -u2 "Usage: ${0:t} [--force]"
  exit 2
fi
if [[ $(uname -m) != arm64 ]]; then
  print -u2 "Run this script in a native arm64 shell on Apple silicon."
  exit 1
fi
for tool in meson ninja pkg-config; do
  if ! command -v "$tool" >/dev/null; then
    print -u2 "Missing $tool. Install Meson, Ninja and pkg-config to build the media libraries."
    exit 1
  fi
done

sdk=$(xcrun --sdk macosx --show-sdk-path)
clang=$(xcrun --sdk macosx --find clang)
build_info=$(
  shasum -a 256 < "$script"
  "$clang" --version
  xcodebuild -version
  xcrun --sdk macosx --show-sdk-build-version
  meson --version
  ninja --version
  pkg-config --version
)
if (( $# == 0 )) && [[ -f $output/.build-info && "$(<"$output/.build-info")" == "$build_info" ]] &&
  (cd "$output" && shasum -a 256 --status --check .checksums); then
  print "Media libraries are up to date."
  exit 0
fi

mkdir -p "$archives"
# FFmpeg's makefiles need a prefix without spaces. Stage the final tree on its destination volume.
work=$(mktemp -d /tmp/takt-media.XXXXXXXX)
stage=''
trap 'rm -rf -- "$work" "$stage"' EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
stage=$(mktemp -d "$build/.media.XXXXXXXX")
prefix=$work/install
mkdir -p "$stage"/{include,lib,Notices}

prepare() {
  local name=$1 notice=$2 url=$3 digest=$4
  local archive=$archives/${url:t}
  local input=$archive
  if [[ ! -f $input ]]; then
    input=$stage/${url:t}
    curl --disable --fail --location --retry 2 --output "$input" "$url"
  fi
  printf '%s  %s\n' "$digest" "$input" | shasum -a 256 --check
  if [[ $input != $archive ]]; then
    mv "$input" "$archive"
  fi

  mkdir "$work/$name"
  tar -xf "$archive" -C "$work/$name" --strip-components 1
  # Each archive is a versioned .tar.* release. Keep that version with its notice in the app.
  cp "$work/$name/$notice" "$stage/Notices/${archive:t:r:r}.txt"
}

prepare dav1d COPYING \
  https://code.videolan.org/videolan/dav1d/-/archive/1.5.5/dav1d-1.5.5.tar.bz2 \
  afc5378daba30eafd11d7b4f0ec863270d7b175f38393a2e1e0ff76f3a45c8b9
prepare fribidi COPYING \
  https://github.com/fribidi/fribidi/releases/download/v1.0.18/fribidi-1.0.18.tar.xz \
  1de5e8073d035388b71d0b2d452b1da1f8caeea8a7702997b401fe1b6250727f
prepare freetype docs/FTL.TXT \
  https://downloads.sourceforge.net/project/freetype/freetype2/2.15.0/freetype-2.15.0.tar.xz \
  93cd47eb719c325107f2d3cf087d06299e944c3b48a40b55537302304dea1dd5
prepare harfbuzz COPYING \
  https://github.com/harfbuzz/harfbuzz/releases/download/15.2.0/harfbuzz-15.2.0.tar.xz \
  e2ec49090744383cdbe7df808c1cedaafba06a97be8dc4211fe546ba585f12cb
prepare libunibreak LICENCE \
  https://github.com/adah1972/libunibreak/releases/download/libunibreak_8_0_1/libunibreak-8.0.1.tar.gz \
  ac0dcc96c395bc86ff7f86f6b91d8b45bc8c39db775f3f1e73f947a11520737b
prepare libass COPYING \
  https://github.com/libass/libass/releases/download/0.17.5/libass-0.17.5.tar.xz \
  2dca25c0e0c837ddf00b52011b3f82cac1e4ddd3ad018227806b0c2288864acc
prepare FFmpeg COPYING.LGPLv2.1 \
  https://ffmpeg.org/releases/ffmpeg-9.1.tar.xz \
  1a4d394ae63d190a526cd052eb4415c156b5c5e2df37efab41a7de0b8fde2433

jobs=$(getconf NPROCESSORS_ONLN)
# Use Xcode's compilers and keep the calling shell's package paths and flags out of the build.
build_env=(env -i HOME="$work" PATH="${clang:h}:$PATH" LC_ALL=C
  DEVELOPER_DIR="$(xcode-select -p)" SDKROOT="$sdk" MACOSX_DEPLOYMENT_TARGET=27.0
  CC=clang CXX=clang++ PKG_CONFIG_LIBDIR="$prefix/lib/pkgconfig")

build_meson() {
  local source=$work/$1 objects=$work/$1-build
  shift
  "$build_env[@]" meson setup "$objects" "$source" --prefix="$prefix" --libdir=lib \
    --buildtype=release --wrap-mode=nofallback -Dauto_features=disabled "$@"
  "$build_env[@]" meson compile -C "$objects" -j "$jobs"
  "$build_env[@]" meson install -C "$objects" --no-rebuild
}

build_configure() (
  cd "$work/$1"
  shift
  "$build_env[@]" ./configure --prefix="$prefix" --disable-static "$@"
  "$build_env[@]" make -j"$jobs" install
)

build_meson dav1d -Denable_tools=false -Denable_tests=false
build_meson fribidi -Dbin=false -Ddocs=false -Dtests=false
build_meson freetype -Dharfbuzz=disabled -Dzlib=system -Dmmap=enabled
build_meson harfbuzz -Dtests=disabled -Dutilities=disabled -Dsubset=disabled \
  -Draster=disabled -Dvector=disabled -Dgpu=disabled

build_configure libunibreak CFLAGS=-O2
build_configure libass CFLAGS=-O2 --disable-fontconfig --enable-coretext --enable-libunibreak

build_configure FFmpeg \
  --arch=arm64 --cc=clang --sysroot="$sdk" --install-name-dir=@rpath \
  --enable-shared --disable-programs --disable-doc --disable-debug \
  --disable-autodetect --disable-everything --disable-network --disable-avdevice --disable-avfilter \
  --enable-protocol=file --enable-zlib --enable-libdav1d --enable-videotoolbox \
  --enable-demuxer=mov,matroska,ogg,avi,mpegps,mpegts,mpegvideo \
  --enable-demuxer=flac,mp3,wav,aiff,aac,ac3,eac3 --enable-demuxer=ass,srt,webvtt,sup \
  --enable-parser=h264,hevc,av1,vp9,mpegvideo,mpeg4video \
  --enable-parser=opus,vorbis,flac,mpegaudio,aac,ac3,dca,mlp \
  --enable-decoder=h264,hevc,av1,libdav1d,vp8,vp9,mpeg1video,mpeg2video,mpeg4 \
  --enable-decoder=aac,mp3,mp2,opus,vorbis,flac,alac,ac3,eac3,dca,truehd \
  --enable-decoder=pcm_u8,pcm_s16le,pcm_s24le,pcm_s32le,pcm_f32le,pcm_f64le \
  --enable-decoder=pcm_s16be,pcm_s24be,pcm_s32be,pcm_f32be,pcm_f64be \
  --enable-decoder=ass,ssa,subrip,movtext,webvtt,pgssub,dvdsub \
  --enable-hwaccel=h264_videotoolbox,hevc_videotoolbox,av1_videotoolbox,vp9_videotoolbox

# Xcode embeds real files named for their ABI. Redirect build-prefix links before signing.
stage_library() {
  local file=$1 id target links line dependency
  local -a edits=()
  id=$(otool -DX "$file")
  target=$stage/lib/${id:t}
  links=$(otool -LX "$file")
  if [[ $id != @rpath/${id:t} ]]; then
    edits+=(-id "@rpath/${id:t}")
  fi
  for line in ${(f)links}; do
    dependency=${line#$'\t'}
    dependency=${dependency% \(compatibility version*}
    case $dependency in
      "$id"|/usr/lib/*|/System/Library/*) ;;
      "$prefix"/lib/*) edits+=(-change "$dependency" "@rpath/${dependency:t}") ;;
      @rpath/*)
        if [[ ! -f $prefix/lib/${dependency#@rpath/} ]]; then
          print -u2 "Missing dependency in ${file:t}: $dependency"
          return 1
        fi
        ;;
      *)
        print -u2 "Unexpected dependency in ${file:t}: $dependency"
        return 1
        ;;
    esac
  done
  cp "$file" "$target"
  if (( ${#edits} )); then
    install_name_tool "${edits[@]}" "$target"
  fi
}

for library in "$prefix"/lib/*.dylib(.); do
  stage_library "$library"
done
mv "$prefix/include"/{ass,libavcodec,libavformat,libavutil,libswresample,libswscale} "$stage/include/"
(cd "$stage" && shasum -a 256 include/**/*(.) lib/*.dylib Notices/*.txt > .checksums)
print -r -- "$build_info" > "$stage/.build-info"

# Darwin can exchange complete directories atomically. The exit trap removes the previous build.
chmod 755 "$stage"
xcrun swift - "$stage" "$output" <<'SWIFT'
import Darwin

let source = CommandLine.arguments[1], destination = CommandLine.arguments[2]
if renamex_np(source, destination, UInt32(RENAME_EXCL)) != 0 {
    guard errno == EEXIST, renamex_np(source, destination, UInt32(RENAME_SWAP)) == 0 else {
        perror("Installing media libraries")
        exit(1)
    }
}
SWIFT
