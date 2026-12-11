// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AVFoundation
import Testing

@testable import Takt

final class MediaReaderTests {
  private func fixture(_ name: String = "Sync.mp4") throws -> URL {
    try #require(Bundle(for: Self.self).url(forResource: name, withExtension: nil))
  }

  private func isFlash(_ picture: VideoPicture) -> Bool {
    picture.image.accessUnsafeRawPlaneBytes { planes in
      // The leftmost bar is red except during the one-frame white flash.
      planes[0].bytes[10] > 210
    }
  }

  @Test(arguments: [true, false])
  func decodesAndSeeksInSync(useHardware: Bool) async throws {
    let reader = MediaReader()
    let info = try await reader.open(fixture(), allowingHardwareDecoding: useHardware)
    #expect(info.hasAudio && info.hasVideo && info.duration.seconds == 4)
    var flashes = [CMTime]()
    var videoEnd = CMTime.zero
    var frames = 0
    while let frame = try await reader.nextPicture() {
      #expect(frame.isHardwareDecoded == useHardware)
      #expect(frame.displaySize == CGSize(width: 320, height: 180))
      #expect(frame.time == videoEnd)
      if isFlash(frame) { flashes.append(frame.time) }
      videoEnd = frame.time + frame.duration
      frames += 1
    }
    #expect(frames == 100)
    #expect(flashes.map(\.seconds) == [1, 2, 3])
    #expect(videoEnd == info.duration)
    var audioEnd = CMTime.zero
    var peaks = [CMTime]()
    while let sample = try await reader.nextAudioBuffer() {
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
      try await reader.seek(to: target)
      let frame = try #require(try await reader.nextPicture())
      #expect(isFlash(frame) && frame.time <= target && frame.time + frame.duration > target)
      let pcm = try #require(try await reader.nextAudioBuffer())
      #expect(pcm.presentationTimeStamp == target)
      #expect(
        pcm.content.withContiguousStorageIfAvailable {
          $0.bindMemory(to: Float.self).contains { abs($0) > 0.025 }
        } == true)
    }
  }

  @Test(arguments: [true, false])
  func appliesCleanApertureBeforeTrackRotation(useHardware: Bool) async throws {
    let reader = MediaReader()
    let info = try await reader.open(fixture("Aperture.mov"), allowingHardwareDecoding: useHardware)
    #expect(!info.hasAudio)
    let picture = try #require(try await reader.nextPicture())
    #expect(picture.displaySize == CGSize(width: 144, height: 256))
    let topLeft = picture.vertices.topLeft
    #expect(topLeft.x == -1 && topLeft.y == -1)
    #expect(abs(topLeft.z * Float(picture.image.size.width) - 24) < 0.001)
    #expect(abs(topLeft.w * Float(picture.image.size.height) - 18) < 0.001)
  }

  @Test func rejectsInvalidMovie() async throws {
    let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString + ".mp4")
    try Data("Not a movie".utf8).write(to: url)
    defer { try? FileManager.default.removeItem(at: url) }
    let reader = MediaReader()
    await #expect(throws: PlaybackError.self) { try await reader.open(url) }
  }
}
