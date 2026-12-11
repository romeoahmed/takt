# Playback

Takt plays local audio and video on a shared presentation timeline.

## Local formats

| Media      | Supported formats                                                                                                                 |
| ---------- | --------------------------------------------------------------------------------------------------------------------------------- |
| Containers | MP4 (including M4A), QuickTime, Matroska, WebM, Ogg, AVI, MPEG program and transport streams, WAV and AIFF                        |
| Video      | AV1, VP8, VP9, H.264, HEVC, MPEG-1/2 and MPEG-4 Part 2                                                                            |
| Audio      | Opus, Vorbis, FLAC, ALAC, AAC, MP2/MP3, AC-3/E-AC-3, DTS, TrueHD and PCM (unsigned 8-bit, signed 16/24/32-bit or 32/64-bit float) |
| Subtitles  | Embedded ASS/SSA, SubRip, WebVTT, MP4 Timed Text, PGS and VobSub. External ASS/SSA, SRT, WebVTT and PGS.                          |

VideoToolbox can accelerate H.264, HEVC, VP9 and AV1. Software decoding uses
the same Metal presentation path. Audio is decoded to PCM, including
multichannel tracks. [Video and subtitles](rendering.md)

## Open and read

Each window owns a main-actor playback model. Its reader runs on a serial
dispatch queue and owns the audio and video decoders. Each local input
holds its security-scoped file access until it closes.
[Sandbox file access](https://developer.apple.com/documentation/security/accessing-files-from-the-macos-app-sandbox)

The reader chooses from decodable streams, excludes cover art from video
selection and starts with FFmpeg's preferred audio and video tracks when
available. It converts timestamps to `CMTime` relative to the file's start,
preserving offsets between tracks. Chapter entries with valid start times
are sorted on this timeline. For decoded frames it uses the best-effort
presentation timestamp, falling back to the expected next frame time.

Audio and video each have a demux cursor and a producer task. Each decoder
first tries to receive a frame. On `EAGAIN`, it reads and sends the next
packet for its stream. At input EOF, it sends a null packet and receives
the remaining frames. Audio can continue feeding the renderer while the
video queue holds its maximum of four pictures.
[FFmpeg decoding contract](https://github.com/FFmpeg/FFmpeg/blob/n9.1/libavcodec/avcodec.h)

The video decoder alternates two frame buffers so the reader can inspect
the next timestamp before selecting the current picture. A software frame
discarded during a seek never needs an IOSurface conversion. The display
link advances the picture queue. A periodic observer also advances it when
an occluded window receives no display updates.

## Audio and the playback clock

libswresample converts audio to interleaved Float32 PCM at the source
sample rate. The converter preserves native speaker layouts that match
Core Audio's bitmap order and otherwise outputs mono or stereo. Each
`CMReadySampleBuffer` carries immutable PCM bytes, a sample count per
channel and the first sample's presentation time.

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

## Seek, finish and close

**Seek.** Stop the clock at the target, cancel the producers, flush audio
and discard queued pictures. Keep the displayed picture during preroll.
Each replacement producer waits for its predecessor before seeking its
cursor with `avformat_seek_file` and flushing the decoder.

Audio backs up by the greater of the decoder's declared preroll and one
codec frame. Vorbis allows 4096 samples for overlap. Reset the resampler
and trim PCM to the first sample at or after the target. For a coarse MPEG
index, seek progressively farther back to find a decodable picture at or
before the target. Reopen from the file header if the earliest timestamp
skips the sequence header. Show the picture covering the target or clear
the display before video starts or during an audio-only tail. Resume if
playback was running.
[FFmpeg seek contract](https://github.com/FFmpeg/FFmpeg/blob/n9.1/libavformat/avformat.h#L2551-L2577) · [AAC preroll](https://github.com/FFmpeg/FFmpeg/blob/n9.1/libavcodec/aac/aacdec.c#L1299-L1322) · [Vorbis I specification](https://www.xiph.org/vorbis/doc/Vorbis_I_spec.html)

**Finish.** Track and container durations give an initial estimate. Drain
the decoders and resampler, trimming PCM to the declared audio end when
the stream has a positive duration. The latest decoded track end sets the
final duration. Register a boundary observer and recheck the clock in case
it has already passed that point. Keep the last picture when audio extends
past video by at most one audio frame (1024 samples if the codec has no
fixed frame size and its sample rate is known). A longer audio tail clears
the picture at the video end. Replay starts at zero.
[Final picture timing](rendering.md#presentation) · [Resampler drain](https://github.com/FFmpeg/FFmpeg/blob/n9.1/libswresample/swresample.h) · [Boundary observer](https://developer.apple.com/documentation/avfoundation/avsamplebufferrendersynchronizer/addboundarytimeobserver%28fortimes%3Aqueue%3Ausing%3A%29)

**Close or replace.** Stop the clock, cancel producers and remove time
observers. Once outstanding reads finish, close the inputs and release
their sandbox access. Each file gets a new clock and reader. An in-flight
video draw retains its resources until GPU completion.
