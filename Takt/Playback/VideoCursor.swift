// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import CFFmpeg
import CoreMedia

enum FrameStep: Int {
  case previous = -1
  case next = 1
}

/// A playback or preview reader owns this cursor on its own serial executor.
/// Lookahead borrows the decoder's second frame until the next receive.
final class VideoCursor {
  private var decoder: TrackDecoder
  private let nominalFrameDuration: CMTime
  private var targetTime = CMTime.zero
  private var lastFrameInterval = CMTime.zero
  private var stepTimes: [CMTime] = []
  private var lookahead: TrackDecoder.VideoFrame?
  var hasLookahead: Bool { lookahead != nil }

  init(
    _ input: MediaInput, track: MediaTrack, origin: CMTime, allowingHardwareDecoding: Bool = true
  ) throws {
    do {
      decoder = try TrackDecoder(
        input, index: track.id, origin: origin, allowingHardwareDecoding: allowingHardwareDecoding)
    } catch  where allowingHardwareDecoding {
      try Task.checkCancellation()
      decoder = try TrackDecoder(input, index: track.id, origin: origin)
    }
    nominalFrameDuration = decoder.nominalFrameDuration
  }

  func preview(at target: CMTime, precise: Bool) throws -> VideoPicture? {
    if let next = lookahead, next.time <= target,
      targetTime == target || decoder.sharesKeyframe(next.time, target)
    {
      targetTime = target
    } else {
      try seek(to: target)
    }
    // Make progress during a continuous drag without decoding an entire GOP per event.
    guard let picture = try nextPicture(coverGaps: true, frameBudget: precise ? .max : 3),
      picture.time <= target
    else { return nil }
    return picture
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
    try seek(to: target)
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

  func seek(to time: CMTime) throws {
    try Task.checkCancellation()
    // A cancelled seek can invalidate the decoder's previous frame storage.
    lookahead = nil
    targetTime = time
    lastFrameInterval = .zero
    lookahead = try firstFrameForSeek(to: time)
  }

  private func firstFrameForSeek(to time: CMTime) throws -> TrackDecoder.VideoFrame? {
    let start = decoder.start
    // A PES index can land inside a GOP. Back up until the decoder has a
    // sequence header and a picture at or before the requested time.
    var anchor = time
    var backoff = CMTime(value: 1, timescale: 1)
    while true {
      if let first = try probeVideo(at: anchor), first.time <= max(time, start) {
        return first
      }
      if anchor <= start { break }
      anchor = max(start, time - backoff)
      backoff = backoff + backoff
    }
    // A timestamp seek to the stream start can still skip its first sequence header.
    decoder = try decoder.reopened(allowingHardwareDecoding: decoder.usesHardwareDevice)
    return try receiveVideo()
  }

  private func probeVideo(at anchor: CMTime) throws -> TrackDecoder.VideoFrame? {
    do {
      try decoder.seek(to: anchor)
    } catch is FFmpegError { return nil }
    do {
      return try receiveVideo()
    } catch let error as FFmpegError where error.status == TaktInvalidData { return nil }
  }

  private func receiveVideo(after previousTime: CMTime? = nil) throws -> TrackDecoder.VideoFrame? {
    do {
      return try decoder.receiveVideo(nominalDuration: nominalFrameDuration)
    } catch is FFmpegError where decoder.usesHardwareDevice {
      // Unsupported hardware profiles can surface as ENOSYS on the first decode.
      try Task.checkCancellation()
      let resume = previousTime ?? decoder.nextTime
      decoder = try decoder.reopened()
      if resume > .zero { try decoder.seek(to: resume) }
      while let frame = try decoder.receiveVideo(nominalDuration: nominalFrameDuration) {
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
      let interval = lookahead.map { $0.time - frame.time }
      if let interval, interval > .zero { lastFrameInterval = interval }
      remaining -= 1
      if remaining > 0, let next = lookahead, next.time <= targetTime { continue }

      let duration = frame.duration
      let hasDuration = duration.isNumeric && duration > .zero
      let span: CMTime
      if let interval, coverGaps || !hasDuration {
        // A preview extends to the next PTS, even if this sample is shorter.
        span = max(.zero, interval)
      } else if interval == nil, decoder.end.isNumeric, decoder.end > frame.time {
        // An edit can trim the final sample. Never stretch it into an audio-only tail.
        let remaining = decoder.end - frame.time
        span = hasDuration ? min(duration, remaining) : remaining
      } else if hasDuration {
        span = duration
      } else {
        span = lastFrameInterval > .zero ? lastFrameInterval : nominalFrameDuration
      }
      return try frame.picture(duration: span)
    }
    return nil
  }
}
