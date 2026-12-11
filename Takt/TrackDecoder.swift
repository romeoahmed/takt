// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import CFFmpeg
import CoreMedia
import Foundation

func checkFFmpeg(_ status: Int32) throws {
  guard status < 0 else { return }
  try Task.checkCancellation()
  let message = withUnsafeTemporaryAllocation(
    of: CChar.self, capacity: Int(AV_ERROR_MAX_STRING_SIZE)
  ) {
    String(cString: av_make_error_string($0.baseAddress, $0.count, status))
  }
  throw PlaybackError(message)
}

func mediaTime(_ ticks: Int64, in timeBase: AVRational) -> CMTime {
  guard ticks != TaktNoTimestamp else { return .invalid }
  return CMTimeMultiply(CMTime(value: ticks, timescale: timeBase.den), multiplier: timeBase.num)
}

/// One demux cursor and the sandbox access needed for its lifetime.
final class DemuxInput {
  private(set) var context: UnsafeMutablePointer<AVFormatContext>?
  private let scopedURL: URL?
  init(_ url: URL) throws {
    scopedURL = url.startAccessingSecurityScopedResource() ? url : nil
    guard url.isFileURL, try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true
    else {
      throw PlaybackError("Choose a local media file.")
    }
    context = avformat_alloc_context()
    guard let context else { throw PlaybackError("Could not allocate the media reader.") }
    context.pointee.interrupt_callback.callback = { _ in Task.isCancelled ? 1 : 0 }
    try url.withUnsafeFileSystemRepresentation {
      try checkFFmpeg(avformat_open_input(&self.context, $0, nil, nil))
    }
    try checkFFmpeg(avformat_find_stream_info(context, nil))
  }

  var streams: UnsafeBufferPointer<UnsafeMutablePointer<AVStream>?> {
    let format = context!.pointee
    return UnsafeBufferPointer(start: format.streams, count: Int(format.nb_streams))
  }

  deinit {
    avformat_close_input(&context)
    scopedURL?.stopAccessingSecurityScopedResource()
  }
}

/// Owns the reusable packet, frame and codec context for one selected stream.
final class TrackDecoder {
  let input: DemuxInput
  let stream: UnsafeMutablePointer<AVStream>
  private var codec: UnsafeMutablePointer<AVCodecContext>?
  private var packet: UnsafeMutablePointer<AVPacket>?
  private var frame: UnsafeMutablePointer<AVFrame>?
  private let origin: CMTime
  private let start: CMTime
  let end: CMTime
  private(set) var nextTime: CMTime

  init?(
    _ input: DemuxInput, mediaType: AVMediaType, codecID: AVCodecID, origin: CMTime,
    allowingHardwareDecoding allowHardware: Bool = false
  ) throws {
    var decoder: UnsafePointer<AVCodec>?
    let index = av_find_best_stream(input.context, mediaType, -1, -1, &decoder, 0)
    guard index >= 0, let decoder, decoder.pointee.id == codecID else { return nil }

    self.input = input
    self.origin = origin
    stream = input.streams[Int(index)]!
    for case let other? in input.streams where other != stream {
      other.pointee.discard = AVDISCARD_ALL
    }
    let timeBase = stream.pointee.time_base
    guard timeBase.num > 0, timeBase.den > 0 else {
      throw PlaybackError("The track has an invalid time base.")
    }
    let pts = mediaTime(stream.pointee.start_time, in: timeBase)
    start = pts.isNumeric ? pts - origin : .zero
    nextTime = start
    end =
      stream.pointee.duration > 0
      ? start + mediaTime(stream.pointee.duration, in: timeBase) : .invalid
    let parameters = stream.pointee.codecpar!
    packet = av_packet_alloc()
    frame = av_frame_alloc()
    codec = avcodec_alloc_context3(decoder)
    guard let codec, packet != nil, frame != nil else {
      throw PlaybackError("Could not allocate the decoder.")
    }
    try checkFFmpeg(avcodec_parameters_to_context(codec, parameters))
    codec.pointee.pkt_timebase = timeBase
    if parameters.pointee.codec_type == AVMEDIA_TYPE_VIDEO {
      codec.pointee.apply_cropping = 0
      if allowHardware {
        // FFmpeg's default format selector prefers this device, then a software format.
        _ = av_hwdevice_ctx_create(
          &codec.pointee.hw_device_ctx, AV_HWDEVICE_TYPE_VIDEOTOOLBOX, nil, nil, 0)
      }
    }
    try checkFFmpeg(avcodec_open2(codec, decoder, nil))
  }

  deinit {
    av_packet_free(&packet)
    av_frame_free(&frame)
    avcodec_free_context(&codec)
  }

  func seek(to time: CMTime) throws {
    let base = stream.pointee.time_base
    let context = codec!.pointee
    var anchor = time
    if context.seek_preroll > 0 {
      guard context.sample_rate > 0 else {
        throw PlaybackError("The audio sample rate is unknown.")
      }
      anchor = time - CMTime(value: Int64(context.seek_preroll), timescale: context.sample_rate)
    }
    anchor = max(start, anchor)
    if end.isNumeric { anchor = min(anchor, max(start, end - mediaTime(1, in: base))) }
    // Seek backward in stream ticks, then decode forward to the requested media time.
    let stamp = anchor + origin
    let ticks = av_rescale_q_rnd(
      stamp.value, AVRational(num: 1, den: stamp.timescale), base, AV_ROUND_DOWN)
    try checkFFmpeg(avformat_seek_file(input.context, stream.pointee.index, .min, ticks, ticks, 0))
    avcodec_flush_buffers(codec)
    nextTime = anchor
  }

  var audioFrameDuration: CMTime {
    let context = codec!.pointee
    guard context.sample_rate > 0 else { return .zero }
    let samples = context.frame_size > 0 ? context.frame_size : 1024
    return CMTime(value: Int64(samples), timescale: context.sample_rate)
  }

  /// The returned frame belongs to the decoder and is reused on the next receive.
  func receive() throws -> UnsafeMutablePointer<AVFrame>? {
    while true {
      try Task.checkCancellation()
      let result = avcodec_receive_frame(codec, frame)
      if result == 0 { return frame }
      if result == TaktEndOfFile { return nil }
      if result != TaktNeedsInput { try checkFFmpeg(result) }
      var read: Int32
      repeat {
        try Task.checkCancellation()
        av_packet_unref(packet)
        read = av_read_frame(input.context, packet)
      } while read >= 0 && packet!.pointee.stream_index != stream.pointee.index
      if read != TaktEndOfFile { try checkFFmpeg(read) }
      // Receive returned EAGAIN, so send can now accept this packet (or EOF).
      try checkFFmpeg(avcodec_send_packet(codec, read == TaktEndOfFile ? nil : packet))
    }
  }

  func presentationTime(_ frame: AVFrame, duration: CMTime) -> CMTime {
    let stamp = mediaTime(frame.best_effort_timestamp, in: stream.pointee.time_base)
    let time = stamp.isNumeric ? stamp - origin : nextTime
    nextTime = time + duration
    return time
  }
}
