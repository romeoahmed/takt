// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import CFFmpeg
import CoreMedia
import Foundation

/// Owns the playback cursors. Audio can keep feeding the renderer during a long video seek.
actor MediaReader {
  private let executor = DispatchSerialQueue(label: "Takt.media-reader")
  nonisolated var unownedExecutor: UnownedSerialExecutor { executor.asUnownedSerialExecutor() }

  nonisolated let audio = AudioReader()
  private var video: VideoCursor?

  func open(_ url: URL, allowingHardwareDecoding allowHardware: Bool = true) async throws
    -> MediaInfo
  {
    try Task.checkCancellation()
    let input = try MediaInput(url)
    var info = try input.inspect()
    if let track = info.videoTrack {
      video = try VideoCursor(
        input, track: track, origin: info.origin, allowingHardwareDecoding: allowHardware)
      info.audioFrameDuration = try await audio.open(info)
    } else {
      video = nil
      info.audioFrameDuration = try await audio.open(info, reusing: input)
    }
    return info
  }

  func seekVideo(to time: CMTime) throws { try video?.seek(to: time) }
  func nextPicture() throws -> VideoPicture? { try video?.nextPicture() }

  func close() async {
    video = nil
    await audio.close()
  }
}

/// The decoder and resampler stay on the audio queue across track changes and device flushes.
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
