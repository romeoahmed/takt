// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import CFFmpeg
import CoreMedia
import Foundation

enum FrameStep: Int {
  case previous = -1
  case next = 1
}

actor MediaReader {
  private let executor: DispatchSerialQueue

  init(qos: DispatchQoS = .unspecified) {
    executor = DispatchSerialQueue(label: "Takt.media-reader", qos: qos)
  }
  nonisolated var unownedExecutor: UnownedSerialExecutor { executor.asUnownedSerialExecutor() }

  nonisolated let audio = AudioReader()
  private var video: TrackDecoder?
  private var nominalFrameDuration = CMTime.zero
  private var videoTarget = CMTime.zero
  private var lastFrameInterval = CMTime.zero
  private var stepTimes: [CMTime] = []
  private var lookahead: TrackDecoder.VideoFrame?

  func open(_ url: URL, allowingHardwareDecoding allowHardware: Bool = true) async throws
    -> MediaInfo
  {
    try Task.checkCancellation()
    let input = try MediaInput(url)
    var info = try input.inspect()
    resetVideo()
    if let index = info.videoTrack?.id {
      try openVideo(
        input, index: index, origin: info.origin, allowingHardwareDecoding: allowHardware)
      info.audioFrameDuration = try await audio.open(info)
    } else {
      info.audioFrameDuration = try await audio.open(info, reusing: input)
    }
    return info
  }

  // Previews and backward steps have their own cursor and never open an audio decoder.
  func openVideo(for info: MediaInfo) throws {
    try Task.checkCancellation()
    guard video == nil, let index = info.videoTrack?.id else { return }
    try openVideo(
      MediaInput(info.url), index: index, origin: info.origin, allowingHardwareDecoding: true)
  }

  private func openVideo(
    _ input: MediaInput, index: Int32, origin: CMTime, allowingHardwareDecoding allowHardware: Bool
  ) throws {
    do {
      video = try TrackDecoder(
        input, index: index, origin: origin, allowingHardwareDecoding: allowHardware)
    } catch  where allowHardware {
      try Task.checkCancellation()
      video = try TrackDecoder(input, index: index, origin: origin)
    }
    nominalFrameDuration = video?.nominalFrameDuration ?? .zero
  }

  func preview(at target: CMTime, precise: Bool) throws -> VideoPicture? {
    guard let video else { return nil }
    if let next = lookahead, next.time <= target,
      videoTarget == target || video.sharesKeyframe(next.time, target)
    {
      videoTarget = target
    } else {
      try seekVideo(to: target)
    }
    // Make progress during a continuous drag without decoding an entire GOP per event.
    return try nextPicture(coverGaps: true, frameBudget: precise ? .max : 3)
  }

  func adjacentTime(to time: CMTime, direction: FrameStep) throws -> CMTime? {
    if direction == .previous && time <= .zero { return nil }
    // Keep one run of consecutive PTS values, never the corresponding surfaces.
    if let index = stepTimes.firstIndex(of: time) {
      let neighbor = index + direction.rawValue
      if stepTimes.indices.contains(neighbor) { return stepTimes[neighbor] }
    }
    stepTimes.removeAll(keepingCapacity: true)
    let target = direction == .next ? time : time - CMTime(value: 1, timescale: 1_000_000_000)
    try seekVideo(to: target)
    while let current = lookahead {
      if direction == .previous && current.time >= time { return nil }
      if stepTimes.count == 256 { stepTimes.removeFirst(128) }
      stepTimes.append(current.time)
      if direction == .next && current.time > time { return current.time }
      lookahead = nil
      lookahead = try receiveVideo(after: current.time)
      if direction == .previous, (lookahead?.time ?? time) >= time {
        if let lookahead { stepTimes.append(lookahead.time) }
        return current.time
      }
    }
    return nil
  }

  func close() async {
    resetVideo()
    await audio.close()
  }

  private func resetVideo() {
    stepTimes.removeAll()
    videoTarget = .zero
    lastFrameInterval = .zero
    nominalFrameDuration = .zero
    video = nil
    lookahead = nil
  }

  func seekVideo(to time: CMTime) throws {
    try Task.checkCancellation()
    // A cancelled seek can invalidate the decoder's previous frame storage.
    lookahead = nil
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
    try nextPicture(coverGaps: false, frameBudget: .max)
  }

  private func nextPicture(coverGaps: Bool, frameBudget: Int) throws -> VideoPicture? {
    var remaining = frameBudget
    if lookahead == nil { lookahead = try receiveVideo() }
    while let frame = lookahead {
      // A cancelled receive can rotate the decoder's pair of buffers. A later
      // request must seek again rather than borrow the previous frame pointer.
      lookahead = nil
      lookahead = try receiveVideo(after: frame.time)
      if let next = lookahead, next.time > frame.time {
        lastFrameInterval = next.time - frame.time
      }
      // A sparse picture covers the gap up to its successor. Only convert the frame we return.
      remaining -= 1
      if remaining > 0, let next = lookahead, next.time <= videoTarget { continue }
      var duration = frame.duration
      let hasDuration = duration.isNumeric && duration > .zero
      if lookahead == nil, let end = video?.end, end.isNumeric && end > frame.time {
        // A MOV edit can end before the last decoded sample's declared duration.
        let remaining = end - frame.time
        duration = hasDuration ? min(duration, remaining) : remaining
      } else if coverGaps || !hasDuration {
        duration =
          if let next = lookahead { max(.zero, next.time - frame.time) } else {
            lastFrameInterval > .zero ? lastFrameInterval : nominalFrameDuration
          }
      }
      return try frame.picture(duration: duration)
    }
    return nil
  }
}

// A long video seek must not block PCM delivery. The audio cursor and its
// converter stay on this queue, including track changes and device flushes.
actor AudioReader {
  private let executor = DispatchSerialQueue(label: "Takt.audio-reader")
  nonisolated var unownedExecutor: UnownedSerialExecutor { executor.asUnownedSerialExecutor() }

  private var decoder: TrackDecoder?
  private var pcmConverter: PCMConverter?
  private var target = CMTime.zero
  private var delay = CMTime.zero

  fileprivate func open(_ info: MediaInfo, reusing input: sending MediaInput? = nil) throws
    -> CMTime?
  {
    close()
    guard let track = info.audioTrack else { return nil }
    try Task.checkCancellation()
    decoder = try TrackDecoder(input ?? MediaInput(info.url), index: track.id, origin: info.origin)
    return decoder?.audioFrameDuration
  }

  fileprivate func close() {
    decoder = nil
    pcmConverter = nil
    target = .zero
    delay = .zero
  }

  @discardableResult
  func seek(to time: CMTime, trackID: Int32? = nil, delay: CMTime = .zero) throws -> CMTime? {
    try Task.checkCancellation()
    if let decoder, let trackID, trackID != decoder.stream.pointee.index {
      self.decoder = try decoder.selectingAudioTrack(trackID)
    }
    target = time
    self.delay = delay
    try decoder?.seek(to: time - delay)
    pcmConverter = nil
    return decoder?.audioFrameDuration
  }

  var decodedEnd: CMTime {
    guard let decoder else { return .zero }
    return max(
      .zero, (decoder.end.isNumeric ? min(decoder.nextTime, decoder.end) : decoder.nextTime) + delay
    )
  }

  func nextBuffer() throws -> PCMSampleBuffer? {
    guard let decoder else { return nil }
    let end = decoder.end.isNumeric ? decoder.end + delay : .invalid
    while let frame = try decoder.receive() {
      let decoded = frame.pointee
      let time = decoder.presentationTime(
        decoded, duration: CMTime(value: Int64(decoded.nb_samples), timescale: decoded.sample_rate))
      if pcmConverter?.accepts(decoded) != true { pcmConverter = try PCMConverter(decoded) }
      if let sample = try pcmConverter?.output(
        frame, at: time + delay, from: target, until: end)
      {
        return sample
      }
    }
    return try pcmConverter?.output(nil, from: target, until: end)
  }
}
