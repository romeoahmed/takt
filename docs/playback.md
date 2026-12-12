# Playback

Each window plays a local file on a single timeline. Audio, video,
subtitles and chapters share the same time origin.

## Local formats

| Media              | Supported formats                                                                                                                 |
| ------------------ | --------------------------------------------------------------------------------------------------------------------------------- |
| Containers         | MP4 (including M4A), QuickTime, Matroska, WebM, Ogg, AVI, MPEG program and transport streams, WAV and AIFF                        |
| Video              | AV1, VP8, VP9, H.264, HEVC, MPEG-1/2 and MPEG-4 Part 2                                                                            |
| Audio              | Opus, Vorbis, FLAC, ALAC, AAC, MP2/MP3, AC-3/E-AC-3, DTS, TrueHD and PCM (unsigned 8-bit, signed 16/24/32-bit or 32/64-bit float) |
| Embedded subtitles | ASS/SSA, SubRip, WebVTT, MP4 Timed Text, PGS and VobSub                                                                           |
| External subtitles | ASS/SSA, SRT, WebVTT and PGS (.sup)                                                                                               |

VideoToolbox can accelerate H.264, HEVC, VP9 and AV1. Software decoding uses
the same [Metal presentation path](rendering.md). Standalone audio inputs
include FLAC, MP3, AAC, AC-3 and E-AC-3.

## Open and read

The main actor owns playback state. Audio and video readers run on
separate serial queues so a long video decode cannot block PCM delivery.
For audio-only files, the audio reader takes ownership of the original
input. Each input retains sandbox access until it closes.
[Sandbox file access](https://developer.apple.com/documentation/security/accessing-files-from-the-macos-app-sandbox)

The reader chooses from decodable streams, excludes cover art from video
selection and starts with FFmpeg's preferred audio and video tracks when
available. It converts timestamps to `CMTime` relative to the file's start,
preserving offsets between tracks. Chapter entries with valid start times
are sorted on this timeline. For decoded frames it uses the best-effort
presentation timestamp, falling back to the expected next frame time.

For audio-only files with a single track, stream tags fill gaps in the
container metadata. Takt prefers a tagged front cover and otherwise takes
the first readable attached picture, skipping timed chapter thumbnails.
On the reader queue, Image I/O applies the orientation and limits the
longest edge to 1024 pixels. The window and Now Playing share the result.
Takt does not search nearby folders or online services.
[Image I/O](https://developer.apple.com/documentation/imageio/cgimagesourcecreatethumbnailatindex%28_%3A_%3A_%3A%29) · [MusicContent](https://developer.apple.com/documentation/nowplaying/musiccontent)

Each selected audio or video track has a demux cursor and a producer
task. The decoder tries to receive a frame first. On `EAGAIN`, it reads
and sends the next packet for its stream. At EOF, it sends a null packet
and receives the remaining frames. Audio continues to feed the renderer
even when the four-picture video queue is full.
[FFmpeg decoding contract](https://github.com/FFmpeg/FFmpeg/blob/n9.1/libavcodec/avcodec.h)

The video decoder alternates two frame buffers so the reader can inspect
the next timestamp before selecting the current picture. A software frame
discarded during a seek never needs an IOSurface conversion. The display
link advances the picture queue. A periodic observer also advances it when
an occluded window receives no display updates.

## Audio and the playback clock

[PCMConverter](../Takt/Playback/PCMConverter.swift) uses libswresample to
produce interleaved Float32 PCM at the source sample rate. It preserves
native speaker layouts that match Core Audio's bitmap order and otherwise
outputs mono or stereo.

The converter writes directly into a [Core Media block buffer](https://developer.apple.com/documentation/coremedia/cmmutabledatablockbuffer).
It passes the filled range to `CMReadySampleBuffer` as read-only storage,
along with the sample count per channel and the first sample's presentation
time. A seek target or a declared track end can trim the range. Both cut
points round up to the next sample boundary.

The `AVSampleBufferRenderSynchronizer` timebase drives the picture and
progress display. It follows the audio renderer's clock when attached
and the host clock for video-only playback. The clock starts once each
selected track is ready or has reached its end. Pausing sets the rate to
zero and keeps the displayed picture available for redraw. Speed changes
update the running clock's rate. The audio renderer handles pitch and volume.
[Timebase](https://developer.apple.com/documentation/avfoundation/avsamplebufferrendersynchronizer/timebase)

Awaiting `enqueue` on the audio renderer's receiver paces the producer.
A suggested flush accepts the sample and requests a refill from the
reported flush time or the current position. After the last enqueue,
the producer listens for output changes, flushes and failures while
playback continues. A flush cancels a pending enqueue. A renderer error
ends playback.
[Audio receiver](https://developer.apple.com/documentation/avfoundation/avsamplebufferaudiorenderer/receiver) · [Receiver events](https://developer.apple.com/documentation/avfoundation/avsamplebufferaudiorenderer/receiver/renderingeventsafterfinishedenqueuing)

Switching audio tracks opens the selected decoder on the existing audio
cursor. Both a track switch and an output change refill the receiver at
the current media time. During playback the clock, queued pictures, speed
and volume carry through the switch.

Audio delay shifts PCM timestamps and the track end. Seeking subtracts
the delay from the source target and trims against the playback clock.
Subtitle delay shifts the cue lookup time. Switching tracks resets the
corresponding adjustment.

## Timeline navigation

The slider and horizontal trackpad gesture share a temporary position.
Scrubbing freezes the clock at the last accepted position. Releasing
commits one seek. Cancelling keeps the original position. Both respect
play or pause commands received during the drag.

[VideoPreview](../Takt/Rendering/VideoPreview.swift) decodes and scales
images on one serial utility queue. It opens its own [video cursor](../Takt/Playback/VideoCursor.swift)
on demand and releases it after ten idle seconds or when the file closes.
Playback and previews use the same decoder selection and fallback rules.

The preview cache keeps up to 16 MiB of scaled pixel data and evicts
the least recently used images first. It indexes each image by its actual
presentation interval. A picture covers the gap up to its successor.
At EOF, the last sample covers the endpoint if it ends with the media.
It never inherits the preceding gap when it has its own duration.

On a miss, the reader checks FFmpeg's keyframe index to decide whether
to decode forward or seek. The fast pass considers up to three pictures
plus lookahead after locating a decodable frame. If a seek lands on a
previously scaled approximation, the cache supplies that image again.
After 100 ms without another request, the reader refines the approximation
to the picture covering the target. A new request cancels obsolete work.
[FFmpeg index lookup](https://github.com/FFmpeg/FFmpeg/blob/n9.1/libavformat/avformat.h#L3058-L3074)

Stepping pauses playback and seeks to a neighboring presentation timestamp.
Forward steps can use an already queued timestamp. The preview reader
finds other neighbors by decoding from a seek point. It keeps a short run
of consecutive timestamps for repeated steps without retaining additional
video surfaces. A backward step at zero returns immediately. A single task
processes repeated steps in order. Seeking, resuming or replacing the file
cancels pending steps.

An A–B repeat uses a boundary observer at B to seek back to A, including
when B coincides with EOF.

## Seek, finish and close

**Seek.** Takt stops the clock at the target, cancels both producers,
flushes audio and clears the picture queue. The displayed picture stays
visible during preroll. Each replacement producer waits for its
predecessor before seeking with `avformat_seek_file` and flushing the
decoder.

Audio backs up by the greater of the decoder's declared preroll and one
codec frame. Vorbis allows 4096 samples for overlap. The audio reader
resets the resampler and trims PCM to the first sample at or after the
target.

For a coarse MPEG index, the video reader seeks progressively farther
back to find a decodable picture at or before the target. If the earliest
timestamp skips the sequence header, it reopens the file. The player
shows the picture covering the target and clears the display before video
starts or during an audio-only tail. Playback resumes if it was running.
[FFmpeg seek contract](https://github.com/FFmpeg/FFmpeg/blob/n9.1/libavformat/avformat.h#L2551-L2577) · [AAC preroll](https://github.com/FFmpeg/FFmpeg/blob/n9.1/libavcodec/aac/aacdec.c#L1299-L1322) · [Vorbis I specification](https://www.xiph.org/vorbis/doc/Vorbis_I_spec.html)

**Finish.** Track and container durations give an initial estimate. Takt
drains the decoders and resampler, trimming PCM to the declared audio end
when the stream has a positive duration. The latest decoded track end
sets the final duration. After registering a boundary observer, Takt
checks whether the clock has already crossed that boundary.

The final picture stays visible if audio extends past video by at most
one audio frame. For codecs without a fixed frame size, Takt uses 1024
samples when the sample rate is known. It subtracts any positive audio
delay before comparing endpoints. A longer tail clears the picture at
the video end. Replay starts at zero.
[Final picture timing](rendering.md#presentation) · [Resampler drain](https://github.com/FFmpeg/FFmpeg/blob/n9.1/libswresample/swresample.h) · [Boundary observer](https://developer.apple.com/documentation/avfoundation/avsamplebufferrendersynchronizer/addboundarytimeobserver%28fortimes%3Aqueue%3Ausing%3A%29)

**Close or replace.** Takt stops the clock, cancels producers and removes
time observers. Once outstanding reads finish, the inputs close and
release their sandbox access. Each file gets a new clock and reader.
An in-flight video draw retains its resources until GPU completion.
