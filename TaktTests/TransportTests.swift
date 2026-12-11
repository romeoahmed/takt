// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AVFoundation
import Testing

@testable import Takt

@MainActor
final class TransportTests {
  private func movie() throws -> URL {
    try #require(Bundle(for: Self.self).url(forResource: "Sync", withExtension: "mp4"))
  }

  private func wait(for player: Playback, until condition: () -> Bool) async throws {
    let deadline = ContinuousClock.now + .seconds(6)
    while !condition() {
      if let failure = player.failure { throw PlaybackError(failure) }
      guard ContinuousClock.now < deadline else {
        throw PlaybackError(
          "Timed out at \(player.position.seconds) s (rate \(player.clock.rate)).")
      }
      try await Task.sleep(for: .milliseconds(10))
    }
  }

  @Test(arguments: [true, false])
  func pausedSeekResumeAndReplay(hardware: Bool) async throws {
    let player = Playback()
    defer { player.close() }
    await player.open(try movie(), hardware: hardware)
    try await wait(for: player) { player.position.seconds > 0.1 }
    player.toggle()
    let target = CMTime(value: 3, timescale: 1)
    player.seek(to: CMTime(value: 1, timescale: 1))
    player.seek(to: target)
    try await wait(for: player) { player.picture?.time == target }
    #expect(player.picture?.image.accessUnsafeRawPlaneBytes { $0[0].bytes[10] > 210 } == true)
    #expect(!player.playing && player.clock.rate == 0 && player.position == target)
    player.toggle()
    try await wait(for: player) { player.finished }
    #expect(player.position.seconds == 4 && player.picture?.time.seconds == 3.96)
    player.seek(to: player.duration)
    try await wait(for: player) { player.finished && player.picture?.time.seconds == 3.96 }
    player.toggle()
    try await wait(for: player) {
      player.playing && player.position.seconds > 0 && player.position.seconds < 1
    }
  }

  @Test func closeDuringSeekReleasesSession() async throws {
    var session: Playback? = Playback()
    weak let released = session
    await session?.open(try movie())
    session?.seek(to: CMTime(value: 2, timescale: 1))
    session?.close()
    session = nil
    let deadline = ContinuousClock.now + .seconds(2)
    while released != nil && ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(10))
    }
    #expect(released == nil)
  }

  // Remux the same fixture without re-encoding. Each track has its own start and end.
  private func excerpt(audio: Range<Double>?, video: Range<Double>?) async throws -> URL {
    let source = AVURLAsset(url: try movie())
    let edit = AVMutableComposition()
    for (type, range) in [(AVMediaType.audio, audio), (.video, video)] {
      guard let range else { continue }
      let original = try #require(try await source.loadTracks(withMediaType: type).first)
      let track = try #require(
        edit.addMutableTrack(withMediaType: type, preferredTrackID: kCMPersistentTrackID_Invalid))
      let start = CMTime(seconds: range.lowerBound, preferredTimescale: 48_000)
      let end = CMTime(seconds: range.upperBound, preferredTimescale: 48_000)
      try track.insertTimeRange(
        CMTimeRange(start: .zero, duration: end - start), of: original, at: start)
    }
    let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString + ".mov")
    let export = try #require(
      AVAssetExportSession(asset: edit, presetName: AVAssetExportPresetPassthrough))
    try await export.export(to: url, as: .mov)
    return url
  }

  @Test(
    arguments: [
      (nil, 0..<2, true), (0..<2, nil, false), (0..<3, 1..<2, false),
      (1..<2, 0..<3, true), (0..<2.016, 0..<2, true),
    ] as [(Range<Double>?, Range<Double>?, Bool)])
  func finishesAtLastTrack(audio: Range<Double>?, video: Range<Double>?, holdsLastPicture: Bool)
    async throws
  {
    let url = try await excerpt(audio: audio, video: video)
    defer { try? FileManager.default.removeItem(at: url) }
    let player = Playback()
    defer { player.close() }
    await player.open(url)
    try await wait(for: player) { player.clock.rate > 0 }
    #expect(player.info?.hasAudio == (audio != nil))
    #expect(player.info?.hasVideo == (video != nil))
    if video?.lowerBound == 1 {
      #expect(player.picture == nil)
      player.toggle()
      player.seek(to: CMTime(value: 3, timescale: 2))
      try await wait(for: player) { player.picture != nil }
      player.seek(to: .zero)
      #expect(player.picture != nil)
      try await wait(for: player) { player.picture == nil }
      player.toggle()
    }
    let end = max(audio?.upperBound ?? 0, video?.upperBound ?? 0)
    let target = CMTime(seconds: end - 0.25, preferredTimescale: 48_000)
    player.seek(to: target)
    try await wait(for: player) { player.finished }
    #expect(abs(player.position.seconds - end) < 0.025)
    #expect((player.picture != nil) == holdsLastPicture)
    if let video, end > video.upperBound && holdsLastPicture {
      let last = try #require(player.picture)
      #expect(player.position > last.time + last.duration)
      player.seek(to: player.duration)
      try await wait(for: player) { player.finished }
      #expect(player.picture?.time == last.time)
    }
  }
}
