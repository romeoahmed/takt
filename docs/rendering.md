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
The shader decodes the transfer function and converts BT.709 or Display P3
primaries to BT.2020 when signaled. Core Animation tone maps the result.

| Source | Linear output and layer metadata                                                                                                                               |
| ------ | -------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| HDR10  | The PQ EOTF maps 100 cd/m² to 1. `CAEDRMetadata.hdr10` receives available mastering-display and content-light SEI. Takt omits an incomplete mastering display. |
| HLG    | The inverse HLG OETF produces nominal scene-linear values from 0 to 12. With `CAEDRMetadata.hlg`, the system applies the display OOTF.                         |

[System tone mapping](https://developer.apple.com/documentation/metal/using-system-tone-mapping-on-video-content) · [HLG metadata](https://developer.apple.com/documentation/quartzcore/caedrmetadata/hlg)

## Presentation

On each `CAMetalDisplayLink` update, the view converts
`targetPresentationTimestamp` from host time to the playback timebase
with `CMSyncConvertTime`. It selects the latest picture due and holds
it until its successor starts, even across a gap. At EOF the reader
limits the last picture's duration to the remaining track time when a
later track end is known. If the duration is missing, it uses that track
end, the last positive frame interval or the nominal frame rate, in that
order. Without any of those, the last timestamp marks the known end.
[Seeking and end of playback](playback.md#seek-finish-and-close)

Windows share compiled pipelines on the default Metal device. A drawable
format gets its subtitle pipeline on first use. Each view owns its frame
resources, command buffer and allocator and allows one draw in flight.
The command uses the layer's `residencySet` for the drawable and the
renderer's set for textures and uniforms. The queue waits for the drawable,
commits the commands and signals the drawable before presentation. GPU
completion releases the frame lease held by the submission and permits
allocator reuse. Layer color-space, format and metadata changes take
effect on the next drawable.
[Metal 4 submission](https://developer.apple.com/documentation/metal/drawing-a-triangle-with-metal-4) · [Layer residency](https://developer.apple.com/documentation/quartzcore/cametallayer/residencyset)

The drawable covers the visible region. Zoom and pan change the Metal
viewport. Authored subtitles follow the picture, so panning alone
requires no new bitmap decompression or texture upload.

### Playback Info

The optional overlay refreshes twice a second. Presented FPS uses the
last second of nonzero `presentedTime` values for new pictures. Redrawing
subtitles on a held picture adds no frame. Skipped counts pictures
superseded in one selection pass. Dropped counts submitted pictures with
a zero presentation time. A pause, scrub, seek or rate change resets the
timing interval and invalidates pending measurements.
[Drawable presentation time](https://developer.apple.com/documentation/metal/mtldrawable/presentedtime)

## Timeline previews

Core Image crops and orients [thumbnails](../Takt/VideoPreview.swift),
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

Unchanged cues keep their textures and parameters. When a cue changes,
the renderer reuses textures with matching dimensions and pixel formats.
It writes parameters directly into a shared buffer sized for the current
tile count. The previous draw must finish before either resource changes.
Each draw snapshots the tile's texture and buffer offset from the same
Metal 4 argument table.

In HDR the shader converts subtitle sRGB to linear BT.2020 at graphics
white (203 cd/m² for PQ, 75% signal for HLG). Core Animation tone maps
the combined picture.
[Metal argument tables](https://developer.apple.com/documentation/metal/mtl4rendercommandencoder/setargumenttable%28_%3Astages%3A%29) · [ASS image layout](https://github.com/libass/libass/blob/0.17.5/libass/ass.h) · [ASS color semantics](https://github.com/libass/libass/blob/0.17.5/libass/ass_types.h)
