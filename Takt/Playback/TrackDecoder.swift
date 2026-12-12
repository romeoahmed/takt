// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import CFFmpeg
import CoreMedia
import Foundation
import VideoToolbox

/// Owns the codec and decode buffers for one stream on a local demux cursor.
final class TrackDecoder {
  private let input: MediaInput
  private let softwareDecoder: VideoPicture.Decoder
  let stream: UnsafeMutablePointer<AVStream>
  private var codec: UnsafeMutablePointer<AVCodecContext>?
  private lazy var surfaceConverter = VideoSurfaceConverter()
  private var resynchronizingAudio = false
  private var waitingForMPEGKeyframe = false
  private var packet: UnsafeMutablePointer<AVPacket>?
  private var frame: UnsafeMutablePointer<AVFrame>?
  private var previousVideoFrame: UnsafeMutablePointer<AVFrame>?
  private let origin: CMTime
  let start: CMTime
  private(set) var usesHardwareDevice = false
  let end: CMTime
  private(set) var nextTime: CMTime

  init(
    _ input: MediaInput, index: Int32, origin: CMTime,
    allowingHardwareDecoding allowHardware: Bool = false
  ) throws {
    self.input = input
    self.origin = origin
    guard let stream = input.selectStream(index) else {
      throw PlaybackError("The selected track is unavailable.")
    }
    self.stream = stream
    let parameters = stream.pointee.codecpar!
    let id = parameters.pointee.codec_id
    let tryHardware = allowHardware && Self.supportsSurface(parameters.pointee)
    let decoder: UnsafePointer<AVCodec>?
    if id == AV_CODEC_ID_AV1 {
      // FFmpeg’s native AV1 decoder needs hardware. dav1d supplies the software path.
      let useDevice = tryHardware && VTIsHardwareDecodeSupported(kCMVideoCodecType_AV1)
      decoder = avcodec_find_decoder_by_name(useDevice ? "av1" : "libdav1d")
    } else {
      decoder = avcodec_find_decoder(id)
    }
    guard let decoder else { throw PlaybackError("The track has no available decoder.") }

    softwareDecoder = String(cString: decoder.pointee.name) == "libdav1d" ? .dav1d : .ffmpeg

    let timeBase = stream.pointee.time_base
    guard timeBase.num > 0, timeBase.den > 0 else {
      throw PlaybackError("The track has an invalid time base.")
    }
    (start, end) = stream.pointee.bounds(relativeTo: origin)
    nextTime = start
    packet = av_packet_alloc()
    frame = av_frame_alloc()
    codec = avcodec_alloc_context3(decoder)
    guard let codec, packet != nil, frame != nil else {
      throw PlaybackError.decoding("Could not allocate the decoder.")
    }
    try checkFFmpeg(avcodec_parameters_to_context(codec, parameters))
    codec.pointee.pkt_timebase = timeBase
    if parameters.pointee.codec_type == AVMEDIA_TYPE_VIDEO {
      previousVideoFrame = av_frame_alloc()
      guard previousVideoFrame != nil else {
        throw PlaybackError.decoding("Could not allocate a video frame.")
      }
      codec.pointee.apply_cropping = 0
      var config: Int32 = 0
      while tryHardware, let hardware = avcodec_get_hw_config(decoder, config) {
        config += 1
        guard hardware.pointee.device_type == AV_HWDEVICE_TYPE_VIDEOTOOLBOX else { continue }
        // FFmpeg's default format selector prefers this device, then a software format.
        usesHardwareDevice =
          av_hwdevice_ctx_create(
            &codec.pointee.hw_device_ctx, AV_HWDEVICE_TYPE_VIDEOTOOLBOX, nil, nil, 0) == 0
        if id == AV_CODEC_ID_AV1 && !usesHardwareDevice {
          throw PlaybackError.decoding("The AV1 hardware decoder is unavailable.")
        }
        break
      }
      // Frame threading adds latency. Let VideoToolbox schedule its own work
      // and bound software parallelism when several windows are open.
      if !usesHardwareDevice {
        codec.pointee.thread_count = Int32(min(4, ProcessInfo.processInfo.activeProcessorCount))
      }
    }
    try checkFFmpeg(avcodec_open2(codec, decoder, nil))
  }

  // FFmpeg can request 4:2:2 or 4:4:4 surfaces from VideoToolbox. Route known
  // incompatible sources through the software converter before opening the codec.
  private static func supportsSurface(_ parameters: AVCodecParameters) -> Bool {
    guard let format = av_pix_fmt_desc_get(AVPixelFormat(parameters.format))?.pointee else {
      return true
    }
    return format.log2_chroma_w == 1 && format.log2_chroma_h == 1 && format.comp.0.depth <= 10
  }

  deinit {
    av_packet_free(&packet)
    av_frame_free(&frame)
    av_frame_free(&previousVideoFrame)
    avcodec_free_context(&codec)
  }

  func reopened(allowingHardwareDecoding: Bool = false) throws
    -> TrackDecoder
  {
    try TrackDecoder(
      MediaInput(input.url), index: stream.pointee.index, origin: origin,
      allowingHardwareDecoding: allowingHardwareDecoding)
  }

  func selectingAudioTrack(_ index: Int32) throws -> TrackDecoder {
    try TrackDecoder(input, index: index, origin: origin)
  }

  private func ticks(at time: CMTime) -> Int64 {
    let stamp = time + origin
    return av_rescale_q_rnd(
      stamp.value, AVRational(num: 1, den: stamp.timescale), stream.pointee.time_base, AV_ROUND_DOWN
    )
  }

  // The index may use DTS. It guides cursor reuse, never picture selection.
  func sharesKeyframe(_ first: CMTime, _ second: CMTime) -> Bool {
    let key = av_index_search_timestamp(stream, ticks(at: first), AVSEEK_FLAG_BACKWARD)
    return key >= 0
      && key == av_index_search_timestamp(stream, ticks(at: second), AVSEEK_FLAG_BACKWARD)
  }

  func seek(to time: CMTime) throws {
    let base = stream.pointee.time_base
    let context = codec!.pointee
    var anchor = time
    // Vorbis primes overlap with the first packet after a flush. Its largest
    // 8192-sample window contributes at most 4096 samples to the next packet.
    let frameSamples = context.codec_id == AV_CODEC_ID_VORBIS ? 4096 : context.frame_size
    let preroll = max(context.seek_preroll, frameSamples)
    if context.codec_type == AVMEDIA_TYPE_AUDIO && preroll > 0 {
      guard context.sample_rate > 0 else {
        throw PlaybackError("The audio sample rate is unknown.")
      }
      anchor = time - CMTime(value: Int64(preroll), timescale: context.sample_rate)
    }
    anchor = max(start, anchor)
    if end.isNumeric { anchor = min(anchor, max(start, end - mediaTime(1, in: base))) }
    // Seek backward in stream ticks, then decode forward to the requested media time.
    let ticks = ticks(at: anchor)
    try checkFFmpeg(avformat_seek_file(input.context, stream.pointee.index, .min, ticks, ticks, 0))
    avcodec_flush_buffers(codec)
    resynchronizingAudio = context.codec_type == AVMEDIA_TYPE_AUDIO
    waitingForMPEGKeyframe =
      context.codec_id == AV_CODEC_ID_MPEG1VIDEO || context.codec_id == AV_CODEC_ID_MPEG2VIDEO
    nextTime = anchor
  }

  var nominalFrameDuration: CMTime {
    let rate = av_guess_frame_rate(input.context, stream, nil)
    guard rate.num > 0 && rate.den > 0 else { return .zero }
    return CMTime(value: Int64(rate.den), timescale: rate.num)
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
      if result == 0 {
        resynchronizingAudio = false
        return frame
      }
      // Seeking in a packetized elementary stream can land inside an audio frame.
      // Skip incomplete data until the first complete frame.
      if result == TaktInvalidData && resynchronizingAudio { continue }
      if result == TaktEndOfFile { return nil }
      if result != TaktNeedsInput { try checkFFmpeg(result) }
      var read: Int32
      repeat {
        try Task.checkCancellation()
        av_packet_unref(packet)
        read = av_read_frame(input.context, packet)
      } while read >= 0 && packet!.pointee.stream_index != stream.pointee.index
      if read != TaktEndOfFile { try checkFFmpeg(read) }
      // A PES seek can land on a predicted picture before the sequence header.
      // Let the demuxer's parser find the first independent picture.
      if waitingForMPEGKeyframe && read >= 0 {
        if packet!.pointee.flags & AV_PKT_FLAG_KEY == 0 { continue }
        waitingForMPEGKeyframe = false
      }
      // Receive returned EAGAIN, so send can now accept this packet (or EOF).
      let sent = avcodec_send_packet(codec, read == TaktEndOfFile ? nil : packet)
      if sent == TaktInvalidData && resynchronizingAudio && read >= 0 { continue }
      try checkFFmpeg(sent)
    }
  }

  /// The decoder alternates two frame buffers so the reader can inspect the next
  /// timestamp before converting the current frame into a displayable surface.
  struct VideoFrame {
    fileprivate let decoder: TrackDecoder
    fileprivate let frame: UnsafeMutablePointer<AVFrame>
    let time: CMTime
    let duration: CMTime

    func picture(duration: CMTime) throws -> VideoPicture {
      // A hardware device can still negotiate a software frame.
      let hardware = frame.pointee.format == AV_PIX_FMT_VIDEOTOOLBOX.rawValue
      let surface = hardware ? frame : try decoder.surfaceConverter.convert(frame)
      return try VideoPicture(
        time: time, duration: duration, decoder: hardware ? .videoToolbox : decoder.softwareDecoder,
        surface: surface, frame: frame, stream: decoder.stream,
        input: decoder.input.context)
    }
  }

  func receiveVideo(nominalDuration: CMTime) throws -> VideoFrame? {
    swap(&frame, &previousVideoFrame)
    guard let frame = try receive() else { return nil }
    let duration = mediaTime(frame.pointee.duration, in: stream.pointee.time_base)
    let time = presentationTime(
      frame.pointee,
      duration: duration.isNumeric && duration > .zero ? duration : nominalDuration)
    return VideoFrame(decoder: self, frame: frame, time: time, duration: duration)
  }

  func presentationTime(_ frame: AVFrame, duration: CMTime) -> CMTime {
    let stamp = mediaTime(frame.best_effort_timestamp, in: stream.pointee.time_base)
    let time = stamp.isNumeric ? stamp - origin : nextTime
    nextTime = time + duration
    return time
  }
}
