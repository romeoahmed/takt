// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import CFFmpeg
import CoreMedia
import Foundation

struct PlaybackError: LocalizedError {
  let errorDescription: String?
  init(_ message: String) { errorDescription = message }
}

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

private func mediaTime(_ ticks: Int64, _ base: AVRational) -> CMTime {
  guard ticks != TaktNoTimestamp else { return .invalid }
  return CMTimeMultiply(CMTime(value: ticks, timescale: base.den), multiplier: base.num)
}

private final class Input {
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
  func bestStream(_ type: AVMediaType, codec: AVCodecID) -> Int32? {
    var decoder: UnsafePointer<AVCodec>?
    let index = av_find_best_stream(context, type, -1, -1, &decoder, 0)
    return index >= 0 && decoder?.pointee.id == codec ? index : nil
  }

  deinit {
    avformat_close_input(&context)
    scopedURL?.stopAccessingSecurityScopedResource()
  }
}

private final class Track {
  let input: Input
  let stream: UnsafeMutablePointer<AVStream>
  private var codec: UnsafeMutablePointer<AVCodecContext>?
  private var packet = av_packet_alloc()
  private var frame = av_frame_alloc()
  let origin: CMTime
  let start: CMTime
  let end: CMTime
  var nextTime: CMTime

  init(_ input: Input, index: Int32, origin: CMTime, hardware: Bool) throws {
    self.input = input
    self.origin = origin
    let format = input.context!.pointee
    stream = format.streams[Int(index)]!
    for i in 0..<Int(format.nb_streams) where i != index {
      format.streams[i]?.pointee.discard = AVDISCARD_ALL
    }
    let s = stream.pointee
    guard s.time_base.num > 0, s.time_base.den > 0 else {
      throw PlaybackError("The track has an invalid time base.")
    }
    let pts = mediaTime(s.start_time, s.time_base)
    start = pts.isNumeric ? pts - origin : .zero
    nextTime = start
    end = s.duration > 0 ? start + mediaTime(s.duration, s.time_base) : .invalid
    let parameters = s.codecpar!
    guard let decoder = avcodec_find_decoder(parameters.pointee.codec_id) else {
      throw PlaybackError("No decoder is available for this track.")
    }
    codec = avcodec_alloc_context3(decoder)
    guard let codec, packet != nil, frame != nil else {
      throw PlaybackError("Could not allocate the decoder.")
    }
    try checkFFmpeg(avcodec_parameters_to_context(codec, parameters))
    codec.pointee.pkt_timebase = s.time_base
    if parameters.pointee.codec_type == AVMEDIA_TYPE_VIDEO {
      codec.pointee.apply_cropping = 0
      if hardware {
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
    if end.isNumeric { anchor = min(anchor, max(start, end - mediaTime(1, base))) }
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
    let stamp = mediaTime(frame.best_effort_timestamp, stream.pointee.time_base)
    let time = stamp.isNumeric ? stamp - origin : nextTime
    nextTime = time + duration
    return time
  }
}

struct MovieInfo: Sendable {
  let audioFrameDuration: CMTime?
  var hasAudio: Bool { audioFrameDuration != nil }
  let hasVideo: Bool
  let duration: CMTime
}

actor MediaReader {
  private let executor = DispatchSerialQueue(label: "Takt.media-reader")
  nonisolated var unownedExecutor: UnownedSerialExecutor { executor.asUnownedSerialExecutor() }

  private var audio: Track?
  private var video: Track?
  private lazy var uploader = VideoSurfaceUploader()
  private var pcm: PCMConverter?
  private var nominalFrameDuration = CMTime.zero
  private var target = CMTime.zero
  private var lastInterval = CMTime.zero
  private var lookahead: VideoPicture?

  func open(_ url: URL, hardware: Bool = true) throws -> MovieInfo {
    try Task.checkCancellation()
    let input = try Input(url)
    let format = input.context!.pointee
    let origin =
      format.start_time == TaktNoTimestamp
      ? CMTime.zero : CMTime(value: format.start_time, timescale: AV_TIME_BASE)
    let videoIndex = input.bestStream(AVMEDIA_TYPE_VIDEO, codec: AV_CODEC_ID_H264)
    let hasAudio = input.bestStream(AVMEDIA_TYPE_AUDIO, codec: AV_CODEC_ID_AAC) != nil
    if let index = videoIndex {
      let track = try Track(input, index: index, origin: origin, hardware: hardware)
      video = track
      let rate = av_guess_frame_rate(input.context, track.stream, nil)
      if rate.num > 0 { nominalFrameDuration = CMTime(value: Int64(rate.den), timescale: rate.num) }
    }
    if hasAudio {
      // Indexed local files give each decoder an independent, bounded pull path.
      let cursor = video == nil ? input : try Input(url)
      if let index = cursor.bestStream(AVMEDIA_TYPE_AUDIO, codec: AV_CODEC_ID_AAC) {
        audio = try Track(cursor, index: index, origin: origin, hardware: false)
      }
    }
    guard video != nil || audio != nil else {
      throw PlaybackError("Choose a file with H.264 video or AAC audio.")
    }
    let containerDuration = CMTime(value: max(0, format.duration), timescale: AV_TIME_BASE)
    let duration =
      [video, audio].compactMap { $0?.end }
      .map { $0.isNumeric ? $0 : containerDuration }.max() ?? .zero
    return MovieInfo(
      audioFrameDuration: audio?.audioFrameDuration, hasVideo: video != nil, duration: duration)
  }

  func close() {
    video = nil
    audio = nil
    lookahead = nil
  }

  func seek(to time: CMTime) throws {
    try Task.checkCancellation()
    try video?.seek(to: time)
    try audio?.seek(to: time)
    pcm = nil
    target = time
    lastInterval = .zero
    lookahead = nil
  }

  private func readVideo(_ track: Track) throws -> VideoPicture? {
    guard let frame = try track.receive() else { return nil }
    let duration = mediaTime(frame.pointee.duration, track.stream.pointee.time_base)
    let time = track.presentationTime(
      frame.pointee,
      duration: duration.isNumeric && duration > .zero ? duration : nominalFrameDuration)
    let surface =
      frame.pointee.format == AV_PIX_FMT_VIDEOTOOLBOX.rawValue
      ? frame : try uploader.upload(frame)
    return try VideoPicture(
      time: time, duration: duration, surface: surface, frame: frame, stream: track.stream,
      input: track.input.context)
  }

  func nextVideo() throws -> VideoPicture? {
    guard let video else { return nil }
    if lookahead == nil { lookahead = try readVideo(video) }
    while var picture = lookahead {
      lookahead = try readVideo(video)
      if let next = lookahead, next.time > picture.time { lastInterval = next.time - picture.time }
      if !picture.duration.isNumeric || picture.duration <= .zero {
        if let next = lookahead {
          picture.duration = max(.zero, next.time - picture.time)
        } else if video.end.isNumeric && video.end > picture.time {
          picture.duration = video.end - picture.time
        } else {
          picture.duration = lastInterval > .zero ? lastInterval : nominalFrameDuration
        }
      }
      // At EOF the presenter decides whether to hold the final picture through audio padding.
      if lookahead == nil || picture.time >= target || picture.time + picture.duration > target {
        return picture
      }
    }
    return nil
  }

  var decodedAudioEnd: CMTime {
    guard let audio else { return .zero }
    return audio.end.isNumeric ? min(audio.nextTime, audio.end) : audio.nextTime
  }

  func nextAudio() throws -> PCMSample? {
    guard let audio else { return nil }
    while let frame = try audio.receive() {
      let f = frame.pointee
      let time = audio.presentationTime(
        f, duration: CMTime(value: Int64(f.nb_samples), timescale: f.sample_rate))
      if pcm?.accepts(f) != true { pcm = try PCMConverter(f) }
      if let sample = try pcm?.output(frame, at: time, from: target, until: audio.end) {
        return sample
      }
    }
    return try pcm?.output(nil, from: target, until: audio.end)
  }
}
