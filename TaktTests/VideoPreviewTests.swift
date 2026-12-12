// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import CoreMedia
import Testing

@testable import Takt

struct VideoPreviewTests {
  @Test func previewRefinesTheKeyframeWithoutMovingPlayback() async throws {
    let url = try TestMedia.url("Orbit.mp4")
    let reader = MediaReader()
    let info = try await reader.open(url)
    let preview = try VideoCursor(
      MediaInput(url), track: #require(info.videoTrack), origin: info.origin)
    #expect(try preview.adjacentTime(to: .zero, direction: .previous) == nil)
    #expect(try preview.nextPicture()?.time == .zero)
    let target = CMTime(value: 37, timescale: 25)
    let coarse = try #require(try preview.preview(at: target, precise: false))
    let exact = try #require(try preview.preview(at: target, precise: true))
    #expect(coarse.time <= target)
    #expect(exact.time == target)
    #expect(!TestMedia.syncLampIsLit(in: exact))
    for index in (24...30).reversed() {
      let previous = try preview.adjacentTime(
        to: CMTime(value: Int64(index + 1), timescale: 25), direction: .previous)
      #expect(previous == CMTime(value: Int64(index), timescale: 25))
    }
    #expect(try await reader.nextPicture()?.time == .zero)
  }

  @Test func reusesTheLastThumbnailAtTheTimelineEndpoint() async throws {
    let info = try await TestMedia.inspect("Orbit.mp4")
    let preview = VideoPreview()
    let last = try #require(
      try await preview.thumbnail(in: info, at: info.duration, precise: true))
    #expect(last.interval.end == info.duration)
    let hit = try await preview.thumbnail(in: info, at: info.duration, precise: false)
    #expect(hit?.image === last.image)
    await preview.close()
  }

  @Test func refinesLongGOPWithoutRestartingAtTheKeyframe() async throws {
    let info = try await TestMedia.inspect("Peak.mp4")
    let reader = try VideoCursor(
      MediaInput(info.url), track: #require(info.videoTrack), origin: info.origin)
    let target = CMTime(value: 84, timescale: 25)
    let first = try #require(try reader.preview(at: target, precise: false))
    let next = try #require(
      try reader.preview(at: target + CMTime(value: 1, timescale: 25), precise: false))
    #expect(first.decoder == .videoToolbox)
    #expect(first.time < next.time && next.time < target)
    let exact = try #require(try reader.preview(at: target, precise: true))
    #expect(exact.time == target)
  }

  @Test func reusesCoarsePreviewsAtTheirActualTime() async throws {
    let info = try await TestMedia.inspect("Peak.mp4")
    let preview = VideoPreview()
    let target = CMTime(value: 3, timescale: 1)
    let coarse = try #require(try await preview.thumbnail(in: info, at: target, precise: false))
    #expect(coarse.interval.end < target)
    let hit = try await preview.thumbnail(in: info, at: coarse.interval.start, precise: true)
    #expect(hit?.image === coarse.image)
    let refined = try await preview.thumbnail(in: info, at: target, precise: true)
    #expect(refined?.interval.containsTime(target) == true)
    let earlier = CMTime(value: 2, timescale: 1)
    let backtrack = try await preview.thumbnail(in: info, at: earlier, precise: false)
    #expect(backtrack?.image === coarse.image)
    await preview.close()
  }

  @Test func stepsByPresentationTimeAcrossSparseFrames() async throws {
    let info = try await TestMedia.inspect("Sparse.webm")
    let preview = VideoPreview()
    let middle = CMTime(value: 1, timescale: 1)
    let held = try #require(try await preview.thumbnail(in: info, at: middle, precise: true))
    let nearEnd = CMTime(value: 1999, timescale: 1000)
    let cached = try #require(try await preview.thumbnail(in: info, at: nearEnd, precise: false))
    #expect(held.interval.end.seconds == 2)
    #expect(held.image === cached.image)
    let boundary = try #require(
      try await preview.thumbnail(in: info, at: held.interval.end, precise: true))
    #expect(boundary.image !== held.image && boundary.interval.start == held.interval.end)
    // The last 40 ms sample has no successor. The remainder is audio only.
    #expect(boundary.interval.end == CMTime(value: 2040, timescale: 1000))
    let edge = try await preview.thumbnail(in: info, at: boundary.interval.end, precise: false)
    #expect(edge == nil)
    let tail = CMTime(value: 5, timescale: 2)
    #expect(try await preview.thumbnail(in: info, at: tail, precise: false) == nil)
    #expect(try await preview.thumbnail(in: info, at: tail, precise: true) == nil)
    #expect(try await preview.adjacentTime(in: info, to: middle, direction: .next)?.seconds == 2)
    #expect(try await preview.adjacentTime(in: info, to: middle, direction: .previous) == .zero)
    #expect(try await preview.adjacentTime(in: info, to: .zero, direction: .previous) == nil)
    await preview.close()
  }

  @Test(arguments: ["Orbit.mp4", "Peak.mp4", "Transit.mkv"])
  func previewUsesDisplayGeometry(file: String) async throws {
    let info = try await TestMedia.inspect(file)
    let preview = VideoPreview()
    let image = try #require(try await preview.thumbnail(in: info, at: .zero, precise: true)?.image)
    let ratio = file == "Peak.mp4" ? 9.0 / 16 : 16.0 / 9
    #expect(abs(Double(image.width) / Double(image.height) - ratio) < 0.02)
    #expect(max(image.width, image.height) <= 481)
    await preview.close()
  }

  @Test(arguments: ["Seek.mpg", "Seek.m2ts"])
  func previewUsesTheMovieTimeline(file: String) async throws {
    let info = try await TestMedia.inspect(file)
    let preview = VideoPreview()
    for time in [CMTime(value: 37, timescale: 25), CMTime(value: 7, timescale: 25)] {
      let frame = try #require(try await preview.thumbnail(in: info, at: time, precise: true))
      #expect(frame.interval.containsTime(time))
    }
    await preview.close()
  }
}
