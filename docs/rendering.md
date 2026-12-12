# Video and subtitles

Hardware and software decoders feed the same Metal renderer. Each
picture carries a bi-planar pixel buffer, presentation time, display
geometry and color metadata.

## From decoder to texture

FFmpeg negotiates VideoToolbox with the supplied device. Known 4:2:2,
4:4:4 and 12-bit sources go directly to the software converter. Software
video decoding uses up to four threads per decoder. For AV1, Takt
selects FFmpeg's native decoder when hardware decoding is enabled and
VideoToolbox reports AV1 support. dav1d supplies the software path. If a
hardware decoder fails while reading frames, the reader reopens in software
and decodes forward from a seek point, skipping pictures already delivered.
[FFmpeg VideoToolbox](https://github.com/FFmpeg/FFmpeg/blob/n9.1/libavcodec/videotoolbox.c) · [dav1d](https://www.videolan.org/projects/dav1d.html)

For software video, the converter maps an NV12 or P010 surface from a
VideoToolbox pool with `av_hwframe_map`. `sws_scale_frame` writes directly
into its planes. The pool and conversion use the same sample range,
including full range for legacy YUVJ formats. The converter sets Core
Video attachments and releases the CPU mapping before display.
[Pixel formats](https://github.com/FFmpeg/FFmpeg/blob/n9.1/libswscale/format.c) · [VideoToolbox mapping and attachments](https://github.com/FFmpeg/FFmpeg/blob/n9.1/libavutil/hwcontext_videotoolbox.c)

A picture exposes its image as a `CVReadOnlyPixelBuffer` and retains the
frame's `AVBufferRef` while queued, displayed or in flight. FFmpeg uses
that reference count to recycle surfaces, independently of Core Video
retains. [Read-only buffer ownership](https://developer.apple.com/documentation/corevideo/cvreadonlypixelbuffer/init%28unsafebuffer%3A%29)

Metal reads the IOSurface's luma and chroma planes as `r8Unorm` and
`rg8Unorm` for NV12 or their 16-bit equivalents for P010. P010 stores ten
bits in the high bits of each word. The shader applies sample range,
chroma offset and the YCbCr matrix, with both filter footprints clamped to
the clean aperture. When neither the frame nor the stream specifies a
matrix, Takt uses BT.2020 for HDR, BT.601 for SDR up to 576 visible lines
and BT.709 for taller SDR pictures. Display geometry accounts for sample
aspect ratio and the display transform.
[Metal plane textures](https://developer.apple.com/documentation/metal/mtldevice/maketexture%28descriptor%3Aiosurface%3Aplane%3A%29)

## Color and dynamic range

SDR uses the buffer's color space, defaulting to BT.709, and clamps RGB
to the unit range. The drawable format is BGRA8 for eight-bit SDR and
RGBA16Float for ten-bit SDR and HDR. HDR uses extended linear BT.2020.
For HDR, the shader decodes the transfer function and converts BT.709 or
Display P3 primaries to BT.2020 when signaled. Core Animation tone maps
the result.

| Source | Linear output and layer metadata                                                                                                                               |
| ------ | -------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| HDR10  | The PQ EOTF maps 100 cd/m² to 1. `CAEDRMetadata.hdr10` receives available mastering-display and content-light SEI. Takt omits an incomplete mastering display. |
| HLG    | The inverse HLG OETF produces nominal scene-linear values from 0 to 12. With `CAEDRMetadata.hlg`, the system applies the display OOTF.                         |

[System tone mapping](https://developer.apple.com/documentation/metal/using-system-tone-mapping-on-video-content) · [HLG metadata](https://developer.apple.com/documentation/quartzcore/caedrmetadata/hlg)

[HDRPresentation](../Takt/Rendering/HDRPresentation.swift) keeps mastering
chromaticities and luminance in HEVC units. The inspector reads those
values directly. Only the layer needs a binary payload, with coordinates
in green, blue, red and white order followed by maximum and minimum
luminance. All fields are big-endian.

## Presentation

During playback, [MetalVideoView](../Takt/UI/MetalVideoView.swift) converts
each display link's target timestamp from host time to the media timebase.
While paused, picture and subtitle selection use the accepted seek position
because [the timebase updates asynchronously](https://developer.apple.com/documentation/avfoundation/avsamplebufferrendersynchronizer/setrate%28_%3Atime%3A%29).
The view holds each picture until its successor starts, even across a gap.
At EOF the reader trims the last sample to the track end if it falls
within that sample. For a sample with no duration, it uses the remaining
track time, the last positive frame interval or the nominal frame rate,
in that order. Otherwise the final timestamp marks the known end.
[Seeking and end of playback](playback.md#seek-finish-and-close)

Windows share a [compiler and pipeline cache](../Takt/Rendering/VideoPipelines.swift)
on a dedicated serial queue. A function constant specializes the picture
shader for SDR, PQ or HLG. The layer and spatial scaler use the same
output format and color space. Changes to layer format, color space or
metadata take effect on the next drawable.

Each window has two frame slots. Each owns an allocator, uniforms, plane
textures, a frame lease and subtitle storage. The queue keeps the uniforms
resident. The command uses the layer's residency set for the drawable and
a slot's set for changing allocations. The renderer commits that set only
when its membership changes.

The display link selects the due picture even when both slots are busy.
It stays active and checks again on the next callback. Only a free slot
can consume a subtitle update, because querying libass or a bitmap track
advances its change tracking. The queue waits for the drawable,
commits, then signals the drawable before presentation. Metal feedback
releases the slot directly. Successful display submissions only report
back to the main actor when Playback Info is open.
[Metal 4 submission](https://developer.apple.com/documentation/metal/drawing-a-triangle-with-metal-4) · [Layer residency](https://developer.apple.com/documentation/quartzcore/cametallayer/residencyset)

The drawable covers the visible region. Zoom and pan change the Metal
viewport. Authored subtitles follow the picture, so panning alone
requires no new bitmap decompression or texture upload.

### Scaling

Standard and High Quality draw directly into the target in one pass.
Standard samples both planes bilinearly. High Quality uses Catmull–Rom
reconstruction for enlargement and averages samples over the source
footprint for reduction, up to six samples per axis. Luma and chroma use
their own texel sizes.

For eligible BT.709 or sRGB enlargements, a conversion pass first writes
an oriented, square-pixel, linear SDR image. MetalFX scales it into a
second private RGBA16Float texture. A final pass restores the transfer
curve and composites subtitles at the destination resolution. The
conversion quad covers the input texture, so its load action is
`.dontCare`. A [queue barrier](https://developer.apple.com/documentation/metal/synchronizing-passes-with-consumer-barriers)
orders fragment writes after earlier reads. Further barriers separate
conversion, scaling and composition. Caption-only redraws reuse the
scaled picture. Show Original bypasses the scaler without discarding it.
The renderer falls back to High Quality during resizing, for transforms
that don't preserve the axes or when the scaler is unavailable. PQ and
HLG stay on the direct extended-range path.
[MetalFX spatial scaling](https://developer.apple.com/documentation/metalfx/mtl4fxspatialscaler)

### Playback Info

The [overlay](../Takt/UI/PlaybackHUD.swift) samples [presentation statistics](../Takt/Rendering/PlaybackStatistics.swift)
twice a second. Presented FPS uses nonzero `presentedTime` values for
new pictures over the last second. Redrawing subtitles on a held picture
adds no frame. Skipped counts pictures superseded in one selection pass.
Dropped counts submitted pictures with a zero presentation time. Frame Age
is the playback clock at presentation minus the picture's timestamp.
A pause, scrub, seek or rate change resets the timing interval and
invalidates pending measurements.
GPU time is the difference between the start and end timestamps in
Metal commit feedback. It includes subtitle redraws and excludes the
wait for physical presentation.
[Drawable presentation time](https://developer.apple.com/documentation/metal/mtldrawable/presentedtime)

## Frame copies and timeline previews

[Frame copies](../Takt/Rendering/RenderedFrame.swift) use the submitted
picture and the window's Metal queue. A temporary slot renders at the
source display size, leaving both playback slots available. ASS and
bitmap overlays reuse the submitted masks. For plain text, a separate
libass track and renderer lay out the active cues with the same fonts
at the captured subtitle time. This preserves the live track's collision
and change detection state.

For an HDR still, the shader maps [203 cd/m² reference white](https://developer.apple.com/videos/play/wwdc2023/10181/)
to 1 in linear BT.2020, including white subtitles. PQ headroom uses
MaxCLL, the mastering peak or a 1,000 cd/m² fallback, divided by 203.
For HLG, the shader applies the [BT.2100 reference OOTF](https://www.itu.int/rec/R-REC-BT.2100/en)
for a 1,000 cd/m² display with system gamma 1.2. The still supplies
headroom explicitly to Core Image before tone mapping to an sRGB PNG.

Core Image crops and orients [thumbnails](../Takt/Rendering/VideoPreview.swift),
corrects pixel aspect and maps HDR to sRGB without subtitles. For HDR
images with headroom above one, `CISystemToneMap` targets standard dynamic
range at display headroom 1. Otherwise the HDR input uses Core Image's
`toneMapHDRtoSDR` option. The longest edge targets at most 480 pixels.
[System tone mapping](https://developer.apple.com/documentation/coreimage/cisystemtonemap)

## Subtitles

Takt loads a replacement track before switching. A failed load leaves
the previous subtitles and delay intact. File access ends after reading.
Embedded cues use the movie's time origin. External cue times are relative
to playback zero.

FFmpeg reads embedded tracks and external SRT, WebVTT and PGS files on a
separate cursor. It passes text to libass as timed ASS events. Standalone
ASS/SSA scripts go directly to libass, preserving headers, styles and
embedded fonts. Takt registers attached fonts before selecting the Core
Text font provider and enables Unicode line breaking for converted text.
[FFmpeg subtitle decoding](https://github.com/FFmpeg/FFmpeg/blob/n9.1/libavfilter/vf_subtitles.c) · [libass API](https://github.com/libass/libass/blob/0.17.5/libass/ass.h)

At presentation time libass renders the active events into masks. The
raster keeps its aspect ratio and caps the long edge at 4096 pixels.
Metal scales the normalized tile bounds to the video viewport.
Native ASS/SSA uses the clean aperture in display orientation, before
sample-aspect correction. libass derives pixel aspect from that storage
size and the output dimensions unless the script specifies its own layout.
Converted plain text uses square pixels and stays within the visible area.
If the bottom of a plain caption crosses the control bar, the masks move
up together by the overlap, stopping at the top of the visible picture.
Captions above the bar stay in place. Font size and line breaks are stable.
Takt copies the visible bytes of each mask row and draws the masks in
script order. For SDR, script and video YCbCr conversions share FFmpeg's
luma coefficients.

PGS and VobSub rectangles use their decoded palette and canvas. DVD
streams without a declared canvas use the video raster. Takt keeps the
rectangles compressed and looks up the latest display set by start time,
including when seeking into a cue. An expired or empty set clears the
overlay.

When libass reports only a position change, Takt reuses the previous
masks. Each free slot uploads changed pixels, reusing textures with the
same dimensions and format. One shared buffer per slot holds the tile
parameters. Each draw snapshots the texture and buffer offset from the
same Metal 4 argument table.

In HDR the shader converts subtitle sRGB to linear BT.2020 at graphics
white (203 cd/m² for PQ, 75% signal for HLG). Core Animation tone maps
the combined picture.
[Metal argument tables](https://developer.apple.com/documentation/metal/mtl4rendercommandencoder/setargumenttable%28_%3Astages%3A%29) · [ASS image layout](https://github.com/libass/libass/blob/0.17.5/libass/ass.h) · [ASS color semantics](https://github.com/libass/libass/blob/0.17.5/libass/ass_types.h)
