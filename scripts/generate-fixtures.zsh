#!/bin/zsh -f
# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

setopt ERR_EXIT NO_UNSET POSIX_TRAPS

if (( $# > 1 )); then
  print -u2 "Usage: ${0:t} [output-directory]"
  exit 2
fi

project_dir=${0:A:h:h}
fixture_sources=$project_dir/Fixtures
output_dir=${1:-$project_dir/build/fixtures}
output_dir=${output_dir:a}

# Xcode's build environment may omit Homebrew's keg-only FFmpeg.
brew_prefix=${HOMEBREW_PREFIX:-/opt/homebrew}
path=("$brew_prefix/opt/ffmpeg-full/bin" $path "$brew_prefix/bin")
if (( ! $+commands[ffmpeg] || ! $+commands[MP4Box] )); then
  print -u2 "The fixture generator requires FFmpeg and MP4Box. Install them with 'brew install ffmpeg-full gpac'."
  exit 1
fi

# Use Xcode's sandbox-writable temporary directory, or stage beside the CLI outputs.
mkdir -p -- "$output_dir"
stage_root=${TEMP_DIR:-$output_dir}
stage=$(mktemp -d "${stage_root:a}/.takt-fixtures.XXXXXXXX")
trap 'rm -rf -- "$stage"' EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
cd -- "$stage"

threads=4
encode() {
  ffmpeg -hide_banner -loglevel error -nostdin -filter_threads "$threads" \
    -filter_complex_threads "$threads" -threads:v "$threads" "$@"
}

# Orbit supplies the picture for all six fixtures. A one-frame flash and
# a 10 ms click start together at 1, 2 and 3 seconds.
lamp='x=0:y=0:w=iw*.1:h=24:t=fill'
orbit_filter="
  scale=1920:1080:out_color_matrix=bt709, format=yuv420p,
  pseudocolor=preset=viridis:enable='lt(t,2)',
  pseudocolor=preset=magma:enable='gte(t,2)',
  drawbox=x=iw*.23:y=ih*.23:w=iw*.04:h=ih*.04:c=red:t=fill,
  drawbox=x=iw*.73:y=ih*.23:w=iw*.04:h=ih*.04:c=cyan:t=fill,
  drawtext=fontfile=/System/Library/Fonts/Helvetica.ttc:text='ORBIT   /   %{frame_num}':
           fontsize=36:fontcolor=white:box=1:boxcolor=black@0.7:boxborderw=12:x=w*.065:y=h*.87,
  drawbox=${lamp}:c=black,
  drawbox=${lamp}:c=white:enable='gt(n,0)*eq(mod(n,25),0)',
  scale=1440:1080, setsar=4/3,
  setparams=range=limited:color_primaries=bt709:color_trc=bt709:colorspace=bt709"
zoom='mandelbrot=s=1920x1080:r=25:maxiter=160:start_scale=2.8:end_scale=0.018:end_pts=99'
click="aevalsrc='0.5*sin(2*PI*1000*t)*gte(t,1)*lt(mod(t,1),0.01)':s=48000:d=4"
encode -f lavfi -i "$zoom" -f lavfi -i "$click" -t 4 -vf "$orbit_filter" \
  -c:v libx264 -threads:v "$threads" -preset veryfast -crf 17 -g 25 -c:a aac -b:a 128k Orbit.mp4

# Overlay repeats its last secondary frame. Generate the neutral strip once,
# in target code values, after converting the scene to PQ or HLG.
hdr_filter() {
  local transfer=$1 graphics_white=$2 highlight=$3
  local luma="if(lt(X,W/4),64,if(lt(X,W/2),283,if(lt(X,3*W/4),$graphics_white,$highlight)))"
  print -r -- "
    [in] zscale=w=1920:h=1080:p=2020:m=2020_ncl:t=${transfer}:r=limited:npl=203,
         format=yuv420p10le, setsar=1 [scene];
    nullsrc=s=1920x48:r=25:d=0.04, format=yuv420p10le,
         geq=lum='$luma':cb=512:cr=512 [strip];
    [scene][strip] overlay=format=yuv420p10,
         setparams=range=limited:color_primaries=bt2020:color_trc=${transfer}:colorspace=bt2020nc"
}

# Use a single four-second GOP for thumbnail seeking. Keep the raster in landscape. The player applies the aperture and track rotation.
mastering_display='G(8500,39850)B(6550,2300)R(35400,14600)WP(15635,16450)L(10000000,1)'
encode -noautorotate -display_rotation 90 -i Orbit.mp4 -map 0:v -vf "$(hdr_filter smpte2084 573 721)" \
  -c:v libx265 -preset ultrafast -crf 18 -tag:v hvc1 \
  -x265-params "pools=${threads}:log-level=error:keyint=100:scenecut=0:master-display=${mastering_display}:max-cll=1000,400" Peak.mp4
# GPAC's minimal in-memory profile suffices for a track metadata edit.
MP4Box -p=n -quiet -clap 1=1888,1,1062,1,0,1,0,1 Peak.mp4

# FFmpeg rebases the SUP input to zero. Restore the cue's one-second
# onset and use its clear event to set the transcoded DVD cue's duration.
av1_encoder=(-c:v libaom-av1 -cpu-used 8 -threads:v "$threads" -row-mt 1 -b:v 0)
stereo_tones="aevalsrc='0.12*sin(2*PI*880*t)|0.12*sin(2*PI*660*t)':s=48000:d=4:c=stereo"
encode -i Orbit.mp4 -f lavfi -i sine=f=440:r=48000:d=4 -f lavfi -i "$stereo_tones" \
  -i "$fixture_sources/caption.srt" -fix_sub_duration -itsoffset 1 -i "$fixture_sources/marker.sup" \
  -i "$fixture_sources/chapters.ffmeta" \
  -map 0:v -map 1:a -map 2:a -map 3:s -map 4:s -map 4:s -map_chapters 5 \
  -vf "$(hdr_filter arib-std-b67 721 896)" "$av1_encoder[@]" -usage realtime -crf 31 -g 25 \
  -c:a:0 libopus -metadata:s:a:0 'title=Low tone' -c:a:1 flac -metadata:s:a:1 'title=High tone' \
  -c:s:0 copy -c:s:1 copy -c:s:2 dvdsub Transit.mkv

# Keep three 40 ms pictures a second apart, with Vorbis audio across the gaps.
encode -t 3 -i Orbit.mp4 -f lavfi -i sine=f=440:r=48000:d=3 -map 0:v -map 1:a \
  -vf "select='not(mod(n,25))',scale=960:540,setsar=1,format=yuv444p12le" \
  -fps_mode:v passthrough -enc_time_base:v 1:25 "$av1_encoder[@]" -crf 24 -g 1 -c:a libvorbis Sparse.webm

# Both MPEG seek tests need B pictures and nonzero timestamps. Share the SD raster.
mpeg_video=(-g 15 -bf 2 -b:v 2500k -threads:v 2)
encode -i Orbit.mp4 -i Transit.mkv -filter_complex '[0:v]scale=720:480,split[ps][ts]' \
  -map '[ps]' -map 0:a -map 1:s:2 -c:s copy "$mpeg_video[@]" -c:v mpeg1video -c:a mp2 -f mpeg Seek.mpg \
  -map '[ts]' -map 0:a "$mpeg_video[@]" -c:v mpeg2video -c:a ac3 -mpegts_m2ts_mode 1 Seek.m2ts

mv -- Orbit.mp4 Peak.mp4 Transit.mkv Sparse.webm Seek.mpg Seek.m2ts "$output_dir/"
