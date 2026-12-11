# Playback

Takt plays local H.264/AAC movies on one timeline from the first sample to
the last. Either track can play alone.

## Open and read

Each window owns a playback session. Its main-actor model exposes transport
state and actions to SwiftUI. The native Open panel grants read-only access
to the selected file. Each FFmpeg input holds that security scope until
it closes.
[Sandbox file access](https://developer.apple.com/documentation/security/accessing-files-from-the-macos-app-sandbox)

A reader actor on a serial dispatch queue owns the FFmpeg contexts.
Each track uses the decoder returned by `av_find_best_stream`. For
indexed local MP4 and QuickTime files, audio and video use independent
demux cursors. Each discards the other streams and pulls packets only when
its decoder needs input. The second file handle and index let audio
preroll even when the video queue is full or the tracks are poorly interleaved.

Each decoder tries to receive a frame first. On `EAGAIN`, read and send the
next packet for that track, then try again. At demuxer EOF, send a null
packet and receive the remaining frames through decoder EOF.
[FFmpeg decoding contract](https://github.com/FFmpeg/FFmpeg/blob/n9.1/libavcodec/avcodec.h)

Video keeps up to four queued pictures plus one frame of lookahead for
timing. Selecting a picture frees queue space. A periodic observer advances
the queue even when an occluded window receives no display updates.

## Audio and the playback clock

The reader converts each stream's timestamps to `CMTime` relative to a
common file origin, preserving track offsets. For reordered frames it
uses FFmpeg's best-effort presentation timestamp. When a timestamp is
missing, the reader continues from the expected time of the next frame.

libswresample converts decoded AAC to interleaved Float32 PCM at the source
sample rate. The converter preserves channel layouts it can represent with
a Core Audio speaker bitmap and otherwise outputs mono or stereo. Each
`CMReadySampleBuffer` carries immutable PCM bytes, the sample count per
channel and the first output sample's presentation time.

One task feeds the `AVSampleBufferAudioRenderer` receiver attached to the
synchronizer. Awaiting `enqueue` paces decoding. Both `enqueued` and
`enqueuedWithSuggestedFlush` accept the sample. A suggested flush starts
preroll at the reported flush time, or at the current position if no time
is available. Cancellation and `cancelledDueToFlush` end the old loop.
`cancelledDueToError` carries the renderer error. After the last enqueue,
the receiver's event sequence reports output changes, flushes and failures.
An output change triggers a refill at the current position.
[Audio receiver](https://developer.apple.com/documentation/avfoundation/avsamplebufferaudiorenderer/receiver) · [Receiver events](https://developer.apple.com/documentation/avfoundation/avsamplebufferaudiorenderer/receiver/renderingeventsafterfinishedenqueuing)

The synchronizer's timebase drives video and progress. It follows the
audio renderer's clock when attached and the host clock for video-only
playback. Once each selected track is ready or has reached its end,
playback can start. Pausing sets the rate to zero and keeps the current
picture available for redraw.
[Timebase](https://developer.apple.com/documentation/avfoundation/avsamplebufferrendersynchronizer/timebase) · [Frame presentation](rendering.md)

## Seek, finish and close

**Seek.** Stop the clock at the target, cancel the producers, flush the
audio receiver and discard queued pictures. Keep the displayed picture
during preroll. Once the old producers finish, the reader seeks each cursor
with `avformat_seek_file`. For AAC, back up by the decoder's
`seek_preroll` samples before converting the upper bound to stream ticks.
Flush codec buffers, reset the resampler and decode forward. Trim overlapping
PCM to the first sample at or after the target. Show the picture covering
the target, or clear the display before video starts or in an audio-only
tail. Resume only if playback was running.
[FFmpeg seek contract](https://github.com/FFmpeg/FFmpeg/blob/n9.1/libavformat/avformat.h#L2551-L2577) · [AAC preroll](https://github.com/FFmpeg/FFmpeg/blob/n9.1/libavcodec/aac/aacdec.c#L1299-L1322)

**Finish.** The file duration is an estimate until the decoders drain and
libswresample returns its remaining PCM with zero input. Trim PCM to the
audio track's declared end only when its duration is positive. Once all
selected tracks have drained, use the latest sample end as the stop
time. Register a synchronizer boundary observer and recheck the clock in
case it has already passed. Keep the final picture if audio extends past
video by at most one AAC frame. For a longer audio tail, clear the
picture at the video end. Replay starts at zero.
[Final frame timing](rendering.md#presentation) · [Resampler drain](https://github.com/FFmpeg/FFmpeg/blob/n9.1/libswresample/swresample.h) · [Boundary observer](https://developer.apple.com/documentation/avfoundation/avsamplebufferrendersynchronizer/addboundarytimeobserver%28fortimes%3Aqueue%3Ausing%3A%29)

**Close or replace.** Stop the clock, cancel producers and remove time
observers. Once outstanding reads finish, close the inputs and release
their sandbox access. Each file gets a new playback clock and reader.
Replacing video also replaces its Metal view. An in-flight draw retains
its resources until GPU completion.
