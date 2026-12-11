# Playback

The first milestone is a local H.264/AAC movie that stays in sync from
startup through the last sample, including after a seek. The same timing
model also supports files with only audio or only video.

## Open and read

Each player window owns a session. A main-actor model exposes its tracks,
transport state and actions to SwiftUI. The reader holds the selected file's
sandbox access until libavformat closes the input. When saving a resume
position, pair it with a read-only security-scoped bookmark. Resolve the
bookmark on reopen and renew it if stale. A user can grant access to an
external subtitle by choosing the file or its folder.
[Sandbox file access](https://developer.apple.com/documentation/security/accessing-files-from-the-macos-app-sandbox)

One reader owns the format context and discovers streams, chapters and
attachments. Each selected decoder owns its mutable codec context. Keep
synchronous FFmpeg calls off the main actor. A reader actor can run them
on a serial dispatch queue. Transfer packets and frames between owners
using FFmpeg's reference-counting APIs.

Audio and video share the send/receive loop. If sending a packet returns
`EAGAIN`, receive available frames and retry the same packet. After the
decoder accepts it, receive frames until it needs more input. At demuxer EOF,
send a null packet to each selected audio or video decoder and receive its
remaining frames through decoder EOF.
[FFmpeg decoding contract](https://github.com/FFmpeg/FFmpeg/blob/n9.1/libavcodec/avcodec.h)

Read on demand. Retain packets encountered for other selected streams within
a shared byte budget. A full video frame queue can stop video decoding while
audio consumes its queued packets. If interleaving exhausts the budget
during preroll, let either consumer make progress. Report the buffering
limit if neither can advance. Seek and close wake producers waiting for
packets or frame capacity.

## Audio and the playback clock

Convert FFmpeg timestamps from their stream time bases to `CMTime` using a
common file origin. This preserves offsets between tracks. Use decoded
presentation timestamps (PTS) for reordered video. If a timestamp is
missing, use decoder timing or advance from a known sample interval.

Feed linear PCM to `AVSampleBufferAudioRenderer`. Preserve the source sample
rate and channel layout when supported. Use libswresample for any required
conversion. Each `CMReadySampleBuffer` describes the PCM bytes it owns or
retains, the sample count per channel and the first output sample's PTS.
Keep those bytes immutable and advance time by the count actually produced.

One task owns the receiver returned by
`synchronizer.sampleBufferReceiver(adding:)`. Awaiting `enqueue` supplies
audio backpressure. Both `enqueued` and `enqueuedWithSuggestedFlush` accept
the sample. If a refill is needed, seek and preroll from the automatic
flush time, when supplied, or the current position after an output change.
Task cancellation throws `CancellationError`. A flush can instead return
`cancelledDueToFlush`. End the interrupted enqueue loop in either case.
Surface the renderer error from `cancelledDueToError`.
[Audio receiver](https://developer.apple.com/documentation/avfoundation/avsamplebufferaudiorenderer/receiver)

The synchronizer's timebase drives video, subtitles and progress. Its
default source is the audio renderer's clock when attached and the host
clock for video-only playback. Set the rate on the synchronizer and use the
audio renderer for volume, mute and time-pitch processing. Pausing sets
the rate to zero and keeps the current picture available for redraw.
[Timebase](https://developer.apple.com/documentation/avfoundation/avsamplebufferrendersynchronizer/timebase) · [Frame presentation](rendering.md)

## Seek, finish and close

**Seek.** Pause the clock, cancel old producers and serialize flushing the
receiver with enqueuing. Once the reader and decoders are idle, discard their
queued output. Call `avformat_seek_file` with an upper bound at the target,
expressed in the reference stream's time base (or `AV_TIME_BASE` units for
stream index −1). Flush codec buffers, reset resampler delay and restore
subtitles active at the target. Decode forward and trim overlapping PCM to
the first sample at or after the target. Show the video frame covering the
target when one exists. A seek before the first picture or into an audio-only
tail must still play the audio on time. Anchor the clock at the requested
position and restore the user's play or pause state. Track changes can reuse
this operation at the current position.
[FFmpeg seek contract](https://github.com/FFmpeg/FFmpeg/blob/n9.1/libavformat/avformat.h#L2551-L2577)

**Finish.** After draining the decoders, drain libswresample with zero input.
Playback ends at the latest sample end time across the selected audio and
video tracks. Estimate the final video frame's duration only when it is
unknown. If the end is still ahead, add a synchronizer boundary observer
and recheck the current time in case it passed during registration.
When the timeline reaches the end, retire expired frames, stop the clock and
keep the last picture. Once audio enqueuing ends, the receiver's event
sequence reports output changes, flushes and failures during the tail.
Remove the time observer and end event monitoring on finish, seek or close.
[Final frame timing](rendering.md#presentation) · [Resampler drain](https://github.com/FFmpeg/FFmpeg/blob/n9.1/libswresample/swresample.h) · [Boundary observer](https://developer.apple.com/documentation/avfoundation/avsamplebufferrendersynchronizer/addboundarytimeobserver%28fortimes%3Aqueue%3Ausing%3A%29) · [Receiver events](https://developer.apple.com/documentation/avfoundation/avsamplebufferaudiorenderer/receiver/renderingeventsafterfinishedenqueuing)

**Close or replace the file.** Stop new submissions and let each owner finish
before releasing its context. Order outstanding presents across a seek or
file change so an old picture cannot replace the new one. A late completion
can release its own resources. Discard its UI update if a newer seek or
file has superseded it.
