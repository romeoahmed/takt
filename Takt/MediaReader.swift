// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import CFFmpeg
import CoreMedia
import Foundation

actor MediaReader {
  private let executor = DispatchSerialQueue(label: "Takt.media-reader")
  nonisolated var unownedExecutor: UnownedSerialExecutor { executor.asUnownedSerialExecutor() }

  private var audio: TrackDecoder?
  private var video: TrackDecoder?
  private var pcmConverter: PCMConverter?
  private var nominalFrameDuration = CMTime.zero
  private var videoTarget = CMTime.zero
  private var audioTarget = CMTime.zero
  private var lastFrameInterval = CMTime.zero
  private var lookahead: TrackDecoder.VideoFrame?

  func open(_ url: URL, allowingHardwareDecoding allowHardware: Bool = true) throws -> MediaInfo {
    try Task.checkCancellation()
    let input = try MediaInput(url)
    var info = try input.inspect()
    let video = try info.videoTrack.map { track in
      do {
        return try TrackDecoder(
          input, index: track.id, origin: info.origin, allowingHardwareDecoding: allowHardware)
      } catch  where allowHardware {
        try Task.checkCancellation()
        return try TrackDecoder(input, index: track.id, origin: info.origin)
      }
    }
    let audio = try info.audioTrack.map {
      try TrackDecoder(video == nil ? input : MediaInput(url), index: $0.id, origin: info.origin)
    }
    close()
    self.video = video
    self.audio = audio
    if let video {
      let rate = av_guess_frame_rate(input.context, video.stream, nil)
      if rate.num > 0 { nominalFrameDuration = CMTime(value: Int64(rate.den), timescale: rate.num) }
    }
    info.audioFrameDuration = audio?.audioFrameDuration
    return info
  }

  func close() {
    videoTarget = .zero
    audioTarget = .zero
    lastFrameInterval = .zero
    nominalFrameDuration = .zero
    pcmConverter = nil
    video = nil
    audio = nil
    lookahead = nil
  }

  @discardableResult
  func seekAudio(to time: CMTime, trackID: Int32? = nil) throws -> CMTime? {
    try Task.checkCancellation()
    if let audio, let trackID, trackID != audio.stream.pointee.index {
      self.audio = try audio.selectingAudioTrack(trackID)
    }
    audioTarget = time
    try audio?.seek(to: time)
    pcmConverter = nil
    return audio?.audioFrameDuration
  }

  func seekVideo(to time: CMTime) throws {
    try Task.checkCancellation()
    videoTarget = time
    lastFrameInterval = .zero
    lookahead = try firstFrameForSeek(to: time)
  }

  private func firstFrameForSeek(to time: CMTime) throws -> TrackDecoder.VideoFrame? {
    guard let track = video else { return nil }
    // A PES index can land inside a GOP. Back up until the decoder has a
    // sequence header and a picture at or before the requested time.
    var anchor = time
    var backoff = CMTime(value: 1, timescale: 1)
    while true {
      if let first = try probeVideo(at: anchor), first.time <= max(time, track.start) {
        return first
      }
      if anchor <= track.start { break }
      anchor = max(track.start, time - backoff)
      backoff = backoff + backoff
    }
    // A timestamp seek to the stream start can still skip its first sequence header.
    video = try track.reopened(allowingHardwareDecoding: video?.usesHardwareDevice == true)
    return try receiveVideo()
  }

  private func probeVideo(at anchor: CMTime) throws -> TrackDecoder.VideoFrame? {
    do {
      try video?.seek(to: anchor)
    } catch is FFmpegError { return nil }
    do {
      return try receiveVideo()
    } catch let error as FFmpegError where error.status == TaktInvalidData { return nil }
  }

  private func receiveVideo(after previousTime: CMTime? = nil) throws -> TrackDecoder.VideoFrame? {
    guard let video else { return nil }
    do {
      return try video.receiveVideo(nominalDuration: nominalFrameDuration)
    } catch is FFmpegError where video.usesHardwareDevice {
      // Unsupported hardware profiles can surface as ENOSYS on the first decode.
      try Task.checkCancellation()
      let software = try video.reopened()
      self.video = software
      let resume = previousTime ?? video.nextTime
      if resume > .zero { try software.seek(to: resume) }
      while let frame = try software.receiveVideo(nominalDuration: nominalFrameDuration) {
        // Replaying the keyframe group must not requeue a picture already delivered.
        if let previousTime, frame.time <= previousTime { continue }
        return frame
      }
      return nil
    }
  }

  func nextPicture() throws -> VideoPicture? {
    if lookahead == nil { lookahead = try receiveVideo() }
    while let frame = lookahead {
      lookahead = try receiveVideo(after: frame.time)
      if let next = lookahead, next.time > frame.time {
        lastFrameInterval = next.time - frame.time
      }
      // A sparse picture covers the gap up to its successor. Only convert the frame we return.
      if let next = lookahead, frame.time < videoTarget && next.time <= videoTarget { continue }
      var duration = frame.duration
      let hasDuration = duration.isNumeric && duration > .zero
      if lookahead == nil, let end = video?.end, end.isNumeric && end > frame.time {
        // A MOV edit can end before the last decoded sample's declared duration.
        let remaining = end - frame.time
        duration = hasDuration ? min(duration, remaining) : remaining
      } else if !hasDuration {
        duration =
          if let next = lookahead { max(.zero, next.time - frame.time) } else {
            lastFrameInterval > .zero ? lastFrameInterval : nominalFrameDuration
          }
      }
      return try frame.picture(duration: duration)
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
      if let sample = try pcmConverter?.output(frame, at: time, from: audioTarget, until: audio.end)
      {
        return sample
      }
    }
    return try pcmConverter?.output(nil, from: audioTarget, until: audio.end)
  }
}
