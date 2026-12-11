// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import CFFmpeg
import CoreMedia
import Foundation

struct MediaInfo: Sendable {
  let audioFrameDuration: CMTime?
  var hasAudio: Bool { audioFrameDuration != nil }
  let hasVideo: Bool
  let duration: CMTime
  let artwork: Data?
}

actor MediaReader {
  private let executor = DispatchSerialQueue(label: "Takt.media-reader")
  nonisolated var unownedExecutor: UnownedSerialExecutor { executor.asUnownedSerialExecutor() }

  private var audio: TrackDecoder?
  private var video: TrackDecoder?
  private lazy var uploader = VideoSurfaceUploader()
  private var pcmConverter: PCMConverter?
  private var nominalFrameDuration = CMTime.zero
  private var seekTarget = CMTime.zero
  private var lastFrameInterval = CMTime.zero
  private var lookaheadPicture: VideoPicture?

  func open(_ url: URL, allowingHardwareDecoding allowHardware: Bool = true) throws -> MediaInfo {
    try Task.checkCancellation()
    let input = try DemuxInput(url)
    let format = input.context!.pointee
    let origin =
      format.start_time == TaktNoTimestamp
      ? CMTime.zero : CMTime(value: format.start_time, timescale: AV_TIME_BASE)
    let video = try TrackDecoder(
      input, mediaType: AVMEDIA_TYPE_VIDEO, codecID: AV_CODEC_ID_H264, origin: origin,
      allowingHardwareDecoding: allowHardware)
    let audio: TrackDecoder?
    if input.streams.contains(where: { $0?.pointee.codecpar.pointee.codec_id == AV_CODEC_ID_AAC }) {
      // A separate cursor lets audio preroll while the video queue is full.
      let audioInput = video == nil ? input : try DemuxInput(url)
      audio = try TrackDecoder(
        audioInput, mediaType: AVMEDIA_TYPE_AUDIO, codecID: AV_CODEC_ID_AAC, origin: origin)
    } else {
      audio = nil
    }
    guard video != nil || audio != nil else {
      throw PlaybackError("Choose a file with H.264 video or AAC audio.")
    }
    self.video = video
    self.audio = audio
    if let video {
      let rate = av_guess_frame_rate(input.context, video.stream, nil)
      if rate.num > 0 { nominalFrameDuration = CMTime(value: Int64(rate.den), timescale: rate.num) }
    }
    let containerDuration = CMTime(value: max(0, format.duration), timescale: AV_TIME_BASE)
    let duration =
      [video, audio].compactMap { $0?.end }
      .map { $0.isNumeric ? $0 : containerDuration }.max() ?? .zero
    let artwork = input.streams.lazy.compactMap { stream -> Data? in
      guard let stream = stream?.pointee,
        stream.disposition & AV_DISPOSITION_ATTACHED_PIC != 0,
        let bytes = stream.attached_pic.data, stream.attached_pic.size > 0
      else { return nil }
      return Data(bytes: bytes, count: Int(stream.attached_pic.size))
    }.first
    return MediaInfo(
      audioFrameDuration: audio?.audioFrameDuration, hasVideo: video != nil, duration: duration,
      artwork: artwork)
  }

  func close() {
    video = nil
    audio = nil
    lookaheadPicture = nil
  }

  func seek(to time: CMTime) throws {
    try Task.checkCancellation()
    try video?.seek(to: time)
    try audio?.seek(to: time)
    pcmConverter = nil
    seekTarget = time
    lastFrameInterval = .zero
    lookaheadPicture = nil
  }

  private func readVideo(_ track: TrackDecoder) throws -> VideoPicture? {
    guard let frame = try track.receive() else { return nil }
    let duration = mediaTime(frame.pointee.duration, in: track.stream.pointee.time_base)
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

  func nextPicture() throws -> VideoPicture? {
    guard let video else { return nil }
    if lookaheadPicture == nil { lookaheadPicture = try readVideo(video) }
    while var picture = lookaheadPicture {
      lookaheadPicture = try readVideo(video)
      if let next = lookaheadPicture, next.time > picture.time {
        lastFrameInterval = next.time - picture.time
      }
      if !picture.duration.isNumeric || picture.duration <= .zero {
        if let next = lookaheadPicture {
          picture.duration = max(.zero, next.time - picture.time)
        } else if video.end.isNumeric && video.end > picture.time {
          picture.duration = video.end - picture.time
        } else {
          picture.duration = lastFrameInterval > .zero ? lastFrameInterval : nominalFrameDuration
        }
      }
      // Return the last frame even for a seek to EOF. Playback decides whether an audio tail clears it.
      if lookaheadPicture == nil || picture.time >= seekTarget
        || picture.time + picture.duration > seekTarget
      {
        return picture
      }
    }
    return nil
  }

  var decodedAudioEnd: CMTime {
    guard let audio else { return .zero }
    return audio.end.isNumeric ? min(audio.nextTime, audio.end) : audio.nextTime
  }

  func nextAudioBuffer() throws -> PCMSampleBuffer? {
    guard let audio else { return nil }
    while let frame = try audio.receive() {
      let decoded = frame.pointee
      let time = audio.presentationTime(
        decoded, duration: CMTime(value: Int64(decoded.nb_samples), timescale: decoded.sample_rate))
      if pcmConverter?.accepts(decoded) != true { pcmConverter = try PCMConverter(decoded) }
      if let sample = try pcmConverter?.output(frame, at: time, from: seekTarget, until: audio.end)
      {
        return sample
      }
    }
    return try pcmConverter?.output(nil, from: seekTarget, until: audio.end)
  }
}
