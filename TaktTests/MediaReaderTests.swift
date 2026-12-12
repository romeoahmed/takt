// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import CoreMedia
import Foundation
import Testing

@testable import Takt

struct MediaReaderTests {
  @Test(arguments: [true, false])
  func decodesAndSeeksInSync(useHardware: Bool) async throws {
    let reader = MediaReader()
    let info = try await reader.open(
      TestMedia.url("Orbit.mp4"), allowingHardwareDecoding: useHardware)
    #expect(info.hasAudio && info.hasVideo && info.duration.seconds == 4)
    var flashes = [CMTime]()
    var videoEnd = CMTime.zero
    var frames = 0
    while let frame = try await reader.nextPicture() {
      #expect(frame.decoder == (useHardware ? .videoToolbox : .ffmpeg))
      #expect(frame.displaySize == CGSize(width: 1920, height: 1080))
      #expect(frame.time == videoEnd)
      if TestMedia.syncLampIsLit(in: frame) { flashes.append(frame.time) }
      videoEnd = frame.time + frame.duration
      frames += 1
    }
    #expect(frames == 100)
    #expect(flashes.map(\.seconds) == [1, 2, 3])
    #expect(videoEnd == info.duration)
    var audioEnd = CMTime.zero
    var peaks = [CMTime]()
    while let sample = try await reader.audio.nextBuffer() {
      #expect(sample.presentationTimeStamp == audioEnd)
      audioEnd = sample.presentationTimeStamp + sample.duration
      let offset =
        sample.content.withContiguousStorageIfAvailable {
          $0.bindMemory(to: Float.self).firstIndex { abs($0) > 0.025 }
        } ?? nil
      if let offset {
        let time = sample.presentationTimeStamp + CMTime(value: Int64(offset), timescale: 48_000)
        if peaks.last.map({ time.seconds - $0.seconds > 0.1 }) ?? true { peaks.append(time) }
      }
    }
    #expect(audioEnd == videoEnd)
    #expect(peaks.count == flashes.count)
    for (tone, flash) in zip(peaks, flashes) { #expect(abs((tone - flash).seconds) < 0.002) }

    for second in [3, 1, 2] {
      let target = CMTime(value: Int64(second * 48_000 + 23), timescale: 48_000)
      try await reader.seekVideo(to: target)
      try await reader.audio.seek(to: target)
      let frame = try #require(try await reader.nextPicture())
      #expect(TestMedia.syncLampIsLit(in: frame))
      #expect(frame.time <= target && frame.time + frame.duration > target)
      let pcm = try #require(try await reader.audio.nextBuffer())
      #expect(pcm.presentationTimeStamp == target)
      #expect(
        pcm.content.withContiguousStorageIfAvailable {
          $0.bindMemory(to: Float.self).contains { abs($0) > 0.025 }
        } == true)
    }

    try await reader.seekVideo(to: CMTime(value: 1, timescale: 1))
    let retained = try #require(try await reader.nextPicture())
    _ = try await reader.open(TestMedia.url("Orbit.mp4"), allowingHardwareDecoding: useHardware)
    let first = try #require(try await reader.nextPicture())
    #expect(first.time == .zero && !TestMedia.syncLampIsLit(in: first))
    #expect(TestMedia.syncLampIsLit(in: retained))
  }

  @Test(arguments: [true, false])
  func appliesCleanApertureBeforeTrackRotation(useHardware: Bool) async throws {
    let reader = MediaReader()
    let info = try await reader.open(
      TestMedia.url("Peak.mp4"), allowingHardwareDecoding: useHardware)
    #expect(!info.hasAudio)
    let picture = try #require(try await reader.nextPicture())
    #expect(picture.displaySize == CGSize(width: 1062, height: 1888))
    let topLeft = picture.vertices.topLeft
    #expect(topLeft.x == -1 && topLeft.y == -1)
    #expect(abs(topLeft.z * Float(picture.image.size.width) - 16) < 0.001)
    #expect(abs(topLeft.w * Float(picture.image.size.height) - 9) < 0.001)
  }

  @Test func seeksBetweenSparsePictures() async throws {
    let reader = MediaReader()
    _ = try await reader.open(TestMedia.url("Sparse.webm"), allowingHardwareDecoding: false)
    // Each picture declares 40 ms of samples. The following picture starts a second later.
    for second in [1, 0] {
      let target = CMTime(value: Int64(second * 2 + 1), timescale: 2)
      try await reader.seekVideo(to: target)
      let picture = try #require(try await reader.nextPicture())
      #expect(picture.time.seconds == Double(second))
      #expect(picture.time + picture.duration < target)
    }
  }

  @Test func rejectsInvalidMovie() async throws {
    let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString + ".mp4")
    try Data("Not a movie".utf8).write(to: url)
    defer { try? FileManager.default.removeItem(at: url) }
    let reader = MediaReader()
    await #expect(throws: FFmpegError.self) { try await reader.open(url) }
  }

  @Test func shiftsAudioAndTrimsAgainstThePresentationTime() async throws {
    let reader = MediaReader()
    _ = try await reader.open(TestMedia.url("Orbit.mp4"))
    let offset = CMTime(value: 150, timescale: 1000)
    try await reader.audio.seek(to: .zero, delay: offset)
    let delayed = try #require(try await reader.audio.nextBuffer())
    #expect(abs((delayed.presentationTimeStamp - offset).seconds) < 0.001)
    try await reader.audio.seek(to: .zero, delay: .zero - offset)
    let early = try #require(try await reader.audio.nextBuffer())
    #expect(abs(early.presentationTimeStamp.seconds) < 0.001)
  }
}
