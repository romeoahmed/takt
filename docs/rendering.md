# Video and subtitles

Hardware and software decoding feed one Metal 4 render pass on an AppKit-hosted
`CAMetalLayer`, where each timed picture carries its pixel buffer, presentation
time, duration when known, geometry and color description. The current
first-frame viewer draws an 8-bit SDR VideoToolbox surface on demand in an
`MTKView`, converting its two planes to RGB and tagging the layer with the
source color space.

## From decoder to texture

- **Hardware.** Use the decoder's hardware configuration and `get_format`
  to negotiate `AV_PIX_FMT_VIDEOTOOLBOX`. Retain the output `CVPixelBuffer`
  before releasing the FFmpeg frame. For AV1, open libdav1d when hardware
  decoding is unavailable. FFmpeg's native AV1 decoder requires a working
  hardware accelerator. [VideoToolbox decoder](https://github.com/FFmpeg/FFmpeg/blob/n9.1/libavcodec/videotoolbox.c) · [Native AV1 decoder](https://github.com/FFmpeg/FFmpeg/blob/n9.1/libavcodec/av1dec.c)
- **Software.** Let FFmpeg allocate the destination from its Core Video pool.
  Choose a supported layout and preserve bit depth and color range through
  conversion. Use `sws_scale_frame` between software frames if conversion
  is needed, then `av_hwframe_transfer_data` to upload matching planes.
  The VideoToolbox transfer sets pixel-buffer attachments from the source
  frame, so its metadata must describe the converted samples.
  [Pool and transfer implementation](https://github.com/FFmpeg/FFmpeg/blob/n9.1/libavutil/hwcontext_videotoolbox.c)

Create Metal textures from the IOSurface using the actual pixel format and
dimensions of each plane. NV12 maps to `r8Unorm` and `rg8Unorm`. P010 maps
to `r16Unorm` and `rg16Unorm`, with each 10-bit sample in the upper bits
of a 16-bit word. Convert unsupported layouts before submitting the draw.
Finish all pixel and attachment writes before handing the image to
another owner as a `CVReadOnlyPixelBuffer`.
[Metal plane textures](https://developer.apple.com/documentation/metal/mtldevice/maketexture%28descriptor%3Aiosurface%3Aplane%3A%29) · [Read-only buffer ownership](https://developer.apple.com/documentation/corevideo/cvreadonlypixelbuffer/init%28unsafebuffer%3A%29)

On an M5, FFmpeg 9.1 produced usable Metal plane textures from the same
8-bit H.264 picture through both paths. Passing a software source and a
VideoToolbox destination directly to `sws_scale_frame` returned `AVERROR(ENOTSUP)`.
If profiling justifies eliminating the upload copy, scale into a writable
software mapping of the pooled frame, set the attachments and unmap before
GPU use. The probe exercised this path with P010 storage and 8-bit input.
[swscale implementation](https://github.com/FFmpeg/FFmpeg/blob/n9.1/libswscale/swscale.c)

## Presentation

For each `CAMetalDisplayLink` update, convert `targetPresentationTimestamp`
from the host clock to the session timebase with `CMSyncConvertTime`. Select
the frame covering that media time. Use its duration if known. Otherwise,
use the next frame's presentation timestamp as the end. For a final frame
of unknown duration, use a reliable video-track end if available. Otherwise,
estimate the duration from the last positive frame interval or the nominal
frame rate. If neither is available, present the picture and use its timestamp
as the last known video time. Hold the current
picture between frames and retire pictures whose intervals have passed.
Apply crop, sample aspect ratio and rotation when fitting the video.

Use the update's drawable and the layer's `residencySet` for drawable
resources. Declare residency for the other resources used by the submission.
On the Metal queue, wait for the drawable, commit the commands and signal
the drawable, then call its `present()`. Keep the image, textures, uniforms
and subtitle masks alive and unmodified until the GPU finishes. Reset the
command allocator only after its preceding submission completes.
[Metal 4 submission](https://developer.apple.com/documentation/metal/drawing-a-triangle-with-metal-4) · [Layer residency](https://developer.apple.com/documentation/quartzcore/cametallayer/residencyset)

## Color and display

Interpret range, matrix, chroma location, transfer function and primaries
for the pixels actually sampled. Carry available mastering-display and
content-light metadata alongside them. The shader reconstructs chroma at
its signaled position and converts to linear BT.2020. Configure the layer
with `rgba16Float`, `CGColorSpace.extendedLinearITUR_2020` and extended
dynamic range enabled. Core Animation maps the result to the display.

| Content | Linear output and layer metadata                                                                                                    |
| ------- | ----------------------------------------------------------------------------------------------------------------------------------- |
| SDR     | Express RGB relative to reference white. Clear HDR metadata.                                                                        |
| HDR10   | Decode PQ to luminance. Match the scale in `CAEDRMetadata.hdr10`. At a scale of 100, a value of 1 represents 100 nits.              |
| HLG     | Apply the inverse OETF and preserve the nominal scene-linear range of 0–12. With HLG metadata, the system applies the display OOTF. |

Blend subtitles in the same linear space. Express subtitle reference white
in the active SDR, PQ-derived or HLG-derived scale before system tone mapping.
Set the layer metadata before acquiring the first drawable for a new format.
A display-link update arrives with its drawable already acquired.
[System tone mapping](https://developer.apple.com/documentation/metal/using-system-tone-mapping-on-video-content) · [HLG metadata](https://developer.apple.com/documentation/quartzcore/caedrmetadata/hlg)

## Subtitles

Load standalone ASS and SSA files with libass. For formats such as SubRip,
decode text to ASS with FFmpeg's `avcodec_decode_subtitle2`. Feed the
decoder's subtitle header and timed ASS events to libass, using milliseconds for
`ass_process_chunk`. Register embedded fonts and use Core Text for system
fonts. A fully loaded track can render at any seek position. For streamed
subtitles, restore events already active at the target.
[FFmpeg SubRip decoder](https://github.com/FFmpeg/FFmpeg/blob/n9.1/libavcodec/srtdec.c) · [libass API](https://github.com/libass/libass/blob/0.17.5/libass/ass.h)

Use libass's Unicode line breaking for converted text such as Japanese
SubRip subtitles. Build with libunibreak for this feature. Preserve the
authored wrapping of native ASS scripts.
[FFmpeg's subtitle wrapping policy](https://github.com/FFmpeg/FFmpeg/blob/n9.1/libavfilter/vf_subtitles.c#L468-L477)

Set libass's storage size to the video's original pixel dimensions and its
frame size to the output area in backing pixels, including any configured
margins. Update the output geometry on resize or display changes. At the
current media time, blend the masks from `ass_render_frame` in list order.
Step by stride and copy only the visible width of each row. Combine coverage
with inverted ASS transparency and honor the track's color matrix. Reuse
unchanged masks across GPU submissions. For PGS and VobSub, draw FFmpeg's
bitmap rectangles with their palette and display times in the same pass.
[libass image layout and geometry](https://github.com/libass/libass/blob/0.17.5/libass/ass.h) · [ASS color semantics](https://github.com/libass/libass/blob/0.17.5/libass/ass_types.h)
