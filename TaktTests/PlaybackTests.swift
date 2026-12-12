// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AVFoundation
import QuartzCore
import Testing

@testable import Takt

@MainActor
struct PlaybackTests {
  @Test func scrubbingAndLoopingPreservePlaybackIntent() async throws {
    let player = Playback()
    defer { player.close() }
    await player.open(try TestMedia.url("Orbit.mp4"))
    try await waitForPlayback(player) { player.picture != nil && player.synchronizer.rate > 0 }
    player.scrub(to: 1.5)
    let start = player.position
    player.scrub(to: 3.5)
    #expect(player.isPlaying && player.synchronizer.rate == 0)
    #expect(player.scrubPosition == 3.5 && player.position == start)
    player.setLoopStart(start)
    #expect(!player.canSetLoopEnd)
    player.cancelScrub()
    #expect(player.scrubPosition == nil && player.position == start)
    #expect(player.synchronizer.rate == 1)
    try await waitForPlayback(player) { player.canSetLoopEnd }
    player.setLoopEnd(start + CMTime(value: 1, timescale: 4))
    let midpoint = start + CMTime(value: 1, timescale: 8)
    try await waitForPlayback(player) { player.currentTime >= midpoint }
    try await waitForPlayback(player) { player.currentTime < midpoint }
    #expect(player.isPlaying && player.currentTime >= start)
    player.clearLoop()
    #expect(player.loopStart == nil && player.loopEnd == nil)

    // A media key can pause the player while the pointer is still dragging.
    player.scrub(to: 2)
    let anchor = player.position
    player.togglePlayPause()
    player.cancelScrub()
    #expect(!player.isPlaying && player.synchronizer.rate == 0)
    #expect(player.position == anchor)
  }

  @Test func muteRestoresAudibleVolume() {
    var volume = PlaybackVolume()
    volume.level = 0.4
    volume.isMuted.toggle()
    #expect(volume.level == 0)
    volume.isMuted.toggle()
    #expect(volume.level == 0.4)

    volume.level -= 0.5
    #expect(volume.isMuted)
    volume.isMuted.toggle()
    #expect(volume.level == 0.4)
    volume.isMuted = true
    volume.level = 0.2
    #expect(!volume.isMuted && volume.level == 0.2)
    volume.level += 1
    #expect(volume.level == 1)
  }

  @Test func unknownTimeUsesPlaceholder() {
    for seconds in [Double.nan, .infinity, -.infinity] {
      #expect(mediaTimeLabel(seconds) == "—" && preciseTime(seconds) == "—")
    }
  }

  @Test(arguments: [true, false])
  func pausedSeekResumeAndReplay(useHardware: Bool) async throws {
    let player = Playback()
    defer { player.close() }
    await player.open(try TestMedia.url("Orbit.mp4"), allowingHardwareDecoding: useHardware)
    try await waitForPlayback(player) { player.position.seconds > 0.1 }
    player.togglePlayPause()
    let target = CMTime(value: 3, timescale: 1)
    player.seek(to: CMTime(value: 1, timescale: 1))
    player.seek(to: target)
    #expect(player.presentationTime(at: CACurrentMediaTime()) == target)
    try await waitForPlayback(player) { player.picture?.time == target }
    let picture = try #require(player.picture)
    #expect(TestMedia.syncLampIsLit(in: picture))
    #expect(!player.isPlaying && player.synchronizer.rate == 0 && player.position == target)
    player.speed = 2
    player.togglePlayPause()
    #expect(player.synchronizer.rate == 2)
    try await waitForPlayback(player) { player.isFinished }
    #expect(player.position.seconds == 4 && player.picture?.time.seconds == 3.96)
    player.seek(to: player.duration)
    try await waitForPlayback(player) { player.isFinished && player.picture?.time.seconds == 3.96 }
    player.togglePlayPause()
    try await waitForPlayback(player) {
      player.isPlaying && player.position.seconds > 0 && player.position.seconds < 1
    }
  }

  @Test(arguments: [-50, 50])
  func offsetAloneDoesNotClearTheLastPicture(milliseconds: Int) async throws {
    let player = Playback()
    defer { player.close() }
    await player.open(try TestMedia.url("Orbit.mp4"), autoplay: false)
    player.setAudioDelay(milliseconds)
    player.seek(to: CMTime(value: 39, timescale: 10))
    player.togglePlayPause()
    try await waitForPlayback(player) { player.isFinished }
    #expect(abs(player.position.seconds - (4 + Double(max(milliseconds, 0)) / 1000)) < 0.001)
    #expect(player.picture?.time.seconds == 3.96)
  }

  @Test func switchesAudioAtTheCurrentPosition() async throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let url = directory.appending(path: "Original.mkv")
    try FileManager.default.copyItem(at: TestMedia.url("Transit.mkv"), to: url)
    let player = Playback()
    defer { player.close() }
    await player.open(url)
    let tracks = try #require(player.info?.audioTracks)
    try #require(tracks.count == 2)
    try await waitForPlayback(player) { player.picture != nil && player.position > .zero }
    // The open demux cursor can switch tracks even after the original path disappears.
    try FileManager.default.moveItem(at: url, to: directory.appending(path: "Moved.mkv"))

    player.setAudioDelay(50)
    let before = player.synchronizer.currentTime()
    let picture = try #require(player.picture)
    player.selectAudio(tracks[1].id)
    #expect(player.audioDelay == 0)
    #expect(player.synchronizer.rate == player.speed)
    #expect(player.picture?.id == picture.id)
    let switchTime = player.position
    #expect(before <= switchTime && switchTime <= player.synchronizer.currentTime())
    try await waitForPlayback(player) {
      player.synchronizer.rate > 0 && player.position > switchTime
    }
    #expect(player.info?.audioTrack?.id == tracks[1].id)

    player.togglePlayPause()
    let chapter = try #require(player.info?.chapters.last)
    player.seek(to: chapter.start)
    player.selectAudio(tracks[0].id)
    try await waitForPlayback(player) {
      guard let frame = player.picture else { return false }
      return frame.time <= chapter.start && chapter.start < frame.time + frame.duration
    }
    #expect(!player.isPlaying && player.synchronizer.rate == 0)
    #expect(player.info?.audioTrack?.id == tracks[0].id)
    #expect(player.position == chapter.start && player.currentChapterID == chapter.id)
  }

  @Test func closeDuringSeekReleasesSession() async throws {
    var session: Playback? = Playback()
    weak let released = session
    await session?.open(try TestMedia.url("Orbit.mp4"))
    session?.seek(to: CMTime(value: 2, timescale: 1))
    session?.close()
    #expect(session?.info == nil && session?.isPlaying == false)
    session = nil
    try await waitForPlayback(released) { released == nil }
  }

  // Remux the same fixture without re-encoding. Each track has its own start and end.
  private func excerpt(audio: Range<Double>?, video: Range<Double>?) async throws -> URL {
    let source = AVURLAsset(url: try TestMedia.url("Orbit.mp4"))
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
    try await waitForPlayback(player) { player.synchronizer.rate > 0 }
    #expect(player.info?.hasAudio == (audio != nil))
    #expect(player.info?.hasVideo == (video != nil))
    if video?.lowerBound == 1 {
      #expect(player.picture == nil)
      player.togglePlayPause()
      player.seek(to: CMTime(value: 3, timescale: 2))
      try await waitForPlayback(player) { player.picture != nil }
      player.seek(to: .zero)
      #expect(player.picture != nil)
      try await waitForPlayback(player) { player.picture == nil }
      player.togglePlayPause()
    }
    let end = max(audio?.upperBound ?? 0, video?.upperBound ?? 0)
    let target = CMTime(seconds: end - 0.25, preferredTimescale: 48_000)
    player.seek(to: target)
    try await waitForPlayback(player) { player.isFinished }
    #expect(abs(player.position.seconds - end) < 0.025)
    #expect((player.picture != nil) == holdsLastPicture)
    if let video, end > video.upperBound && holdsLastPicture {
      let last = try #require(player.picture)
      #expect(player.position > last.time + last.duration)
      player.seek(to: player.duration)
      try await waitForPlayback(player) { player.isFinished }
      #expect(player.picture?.time == last.time)
    }
  }
}
