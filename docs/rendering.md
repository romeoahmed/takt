# Video and subtitles

Takt displays 8-bit SDR H.264 on a `CAMetalLayer` hosted by AppKit. Hardware
and software decoding feed the same Metal 4 render pass. Each picture
carries its pixel buffer, presentation time, duration, geometry and color
description.

## From decoder to texture

- **Hardware.** FFmpeg's default format selector negotiates
  `AV_PIX_FMT_VIDEOTOOLBOX` with the supplied device. The decoded frame
  already contains a Core Video pixel buffer. [VideoToolbox decoder](https://github.com/FFmpeg/FFmpeg/blob/n9.1/libavcodec/videotoolbox.c)
- **Software.** `sws_scale_frame` converts planar 4:2:0 to NV12.
  `av_hwframe_transfer_data` uploads the planes to a buffer from FFmpeg's
  VideoToolbox pool and sets its attachments. The converted frame and pool
  must agree on range. In particular, `YUVJ420P` supplies full-range
  samples even when the frame omits the range tag.
  [FFmpeg pixel formats](https://github.com/FFmpeg/FFmpeg/blob/n9.1/libswscale/format.c) · [Pool and transfer](https://github.com/FFmpeg/FFmpeg/blob/n9.1/libavutil/hwcontext_videotoolbox.c)

After upload or decode, expose the finished image as a
`CVReadOnlyPixelBuffer`. Retain the frame's `AVBufferRef` while the picture
is queued, displayed or in flight on the GPU. FFmpeg recycles pool entries
by that reference count, independently of Core Video's retain count.
[Read-only buffer ownership](https://developer.apple.com/documentation/corevideo/cvreadonlypixelbuffer/init%28unsafebuffer%3A%29)

The SDR pass samples the IOSurface's luma and chroma planes at their actual
dimensions as `r8Unorm` and `rg8Unorm`. It applies the sample range, matrix
and chroma offset to produce RGB for a `bgra8Unorm` drawable. The layer uses
the pixel buffer's color space, with BT.709 as the fallback. Fit the clean
aperture using the sample aspect ratio and display transform. Clamp both
planes' filter footprints to the visible image so padded pixels stay out
of the picture.
[Metal plane textures](https://developer.apple.com/documentation/metal/mtldevice/maketexture%28descriptor%3Aiosurface%3Aplane%3A%29)

## Presentation

For each `CAMetalDisplayLink` update, convert `targetPresentationTimestamp`
from the host clock to the session timebase with `CMSyncConvertTime`. Select
the frame covering that media time. Use its duration if known. Otherwise,
use the next frame's presentation timestamp as the end. For a final frame
of unknown duration, use a reliable video-track end if available. Otherwise,
estimate the duration from the last positive frame interval or the nominal
frame rate. If neither is available, present the picture and use its timestamp
as the last known video time. Hold the current picture between frames.
[Seeking and end of playback](playback.md#seek-finish-and-close)

Use the update's drawable and the layer's `residencySet` for drawable
resources. Declare residency for the other resources used by the submission.
On the Metal queue, wait for the drawable, commit the commands and signal
the drawable, then call its `present()`. Keep the image, textures and
uniforms alive and unmodified until GPU completion. Only then reuse the
command allocator. A color-space change takes effect on the next drawable.
[Metal 4 submission](https://developer.apple.com/documentation/metal/drawing-a-triangle-with-metal-4) · [Layer residency](https://developer.apple.com/documentation/quartzcore/cametallayer/residencyset)

## Planned AV1 and HDR support

For AV1, try the native FFmpeg decoder with hardware acceleration and use
libdav1d for software fallback. For 10-bit P010, map the two planes to
`r16Unorm` and `rg16Unorm`. Each sample occupies the upper ten bits of a
16-bit word. [Native AV1 decoder](https://github.com/FFmpeg/FFmpeg/blob/n9.1/libavcodec/av1dec.c)

For HDR, convert the source transfer function and primaries to linear
BT.2020. Use an `rgba16Float` layer with `CGColorSpace.extendedLinearITUR_2020`
and extended dynamic range enabled. Set the layer's metadata before acquiring
the drawable. Core Animation applies the display tone mapping.

| Content | Linear output and layer metadata                                                                                                                                |
| ------- | --------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| SDR     | Express RGB relative to reference white. Clear HDR metadata.                                                                                                    |
| HDR10   | Decode PQ to luminance. Pass available mastering-display and content-light metadata to `CAEDRMetadata.hdr10`. At an optical output scale of 100, 1 is 100 nits. |
| HLG     | Apply the inverse OETF and preserve the nominal scene-linear range of 0–12. With HLG metadata, the system applies the display OOTF.                             |

Blend subtitles in the same linear space before tone mapping, with
reference white expressed in the active SDR, PQ or HLG scale. Compare
black level, reference white, highlights and subtitle brightness against
AVFoundation on the same display.
[System tone mapping](https://developer.apple.com/documentation/metal/using-system-tone-mapping-on-video-content) · [HLG metadata](https://developer.apple.com/documentation/quartzcore/caedrmetadata/hlg)

## Planned subtitles

Use the session timebase for subtitle presentation. For external subtitles,
let the user grant read access to the file or its folder. Load standalone
ASS and SSA files with libass. For formats such as SubRip,
decode text to ASS with FFmpeg's `avcodec_decode_subtitle2`. Feed the
decoder's subtitle header and timed ASS events to libass, using milliseconds for
`ass_process_chunk`. Register embedded fonts and use Core Text for system
fonts. A fully loaded track can render at any seek position. For streamed
subtitles, restore events already active at the target so a seek into the
middle of a line shows it immediately.
[FFmpeg SubRip decoder](https://github.com/FFmpeg/FFmpeg/blob/n9.1/libavcodec/srtdec.c) · [libass API](https://github.com/libass/libass/blob/0.17.5/libass/ass.h)

Use libass's Unicode line breaking for converted text such as Japanese
SubRip subtitles. Build with libunibreak for this feature. Preserve the
authored wrapping of native ASS scripts.
[FFmpeg's subtitle wrapping policy](https://github.com/FFmpeg/FFmpeg/blob/n9.1/libavfilter/vf_subtitles.c#L512-L522)

Set libass's storage size to the video's original pixel dimensions and its
frame size to the output area in backing pixels, including any configured
margins. Update the output geometry on resize or display changes. At the
current media time, blend the masks from `ass_render_frame` in list order.
Step by stride and copy only the visible width of each row. Combine coverage
with inverted ASS transparency and honor the track's color matrix. Reuse
unchanged masks across GPU submissions. For PGS and VobSub, draw FFmpeg's
bitmap rectangles with their palette and display times in the same pass.
[libass image layout and geometry](https://github.com/libass/libass/blob/0.17.5/libass/ass.h) · [ASS color semantics](https://github.com/libass/libass/blob/0.17.5/libass/ass_types.h)
