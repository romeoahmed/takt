// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AVFoundation
import AppKit
import QuartzCore
import Testing

@testable import Takt

@MainActor
struct ViewingTests {
  @Test func sizingSeparatesBackingPixelsFromWindowPoints() {
    let display = WindowPresentation()
    let video = CGSize(width: 1920, height: 1080)
    let window = CGSize(width: 800, height: 540)
    func size() -> CGSize { display.videoSize(video, in: window, backingScale: 2) }
    #expect(size() == CGSize(width: 800, height: 450))
    display.scale = .fill
    #expect(size() == CGSize(width: 960, height: 540))
    display.zoom = 2
    display.pan = CGSize(width: 40, height: 20)
    display.scale = .actual
    #expect(display.pan == .zero && size() == CGSize(width: 960, height: 540))
  }

  @Test func fittingReservesPanelsAndStaysOnTheCurrentDisplay() {
    let screen = CGRect(x: -1440, y: 30, width: 1440, height: 800)
    func fit(_ video: CGSize) -> CGRect {
      WindowPresentation.fittedFrame(
        video: video, canvas: CGSize(width: 600, height: 450),
        frame: CGRect(x: -900, y: 30, width: 900, height: 450), minimum: .zero, visible: screen)
    }
    let landscape = fit(CGSize(width: 960, height: 540))
    #expect(landscape.size == CGSize(width: 1260, height: 540))
    #expect(screen.contains(landscape))
    let portrait = fit(CGSize(width: 531, height: 944))
    #expect(portrait.size == CGSize(width: 750, height: 800))
    #expect(screen.contains(portrait))
    #expect(fit(CGSize(width: 160, height: 90)).size == CGSize(width: 656, height: 200))
  }

  @Test func measuresOnlyPresentationsFromTheCurrentInterval() {
    let stats = PlaybackStatistics()
    let player = Playback()
    let clock = player.synchronizer.timebase
    let generation = stats.generation
    let now = CACurrentMediaTime()
    for hostTime in [now - 0.04, 0, now] {
      stats.record(hostTime, time: .zero, clock: clock, generation: generation)
    }
    #expect(abs(stats.fps - 25) < 0.01)
    #expect(stats.dropped == 1)
    stats.resetInterval()
    stats.record(now, time: .zero, clock: clock, generation: generation)
    stats.record(0, time: .zero, clock: clock, generation: generation)
    #expect(stats.fps == 0 && stats.offset == nil && stats.dropped == 1)
  }

  @Test func timeEntry() {
    #expect(TimeEntry.seconds("1:23:45.25", from: 0) == 5025.25)
    #expect(TimeEntry.seconds("−30", from: 45) == 15)
    #expect(TimeEntry.seconds("+1:15", from: 15) == 90)
    for malformed in ["", "2:60", "1::45", "nan", "1.5:20", "1e6", "++5"] {
      #expect(TimeEntry.seconds(malformed, from: 0) == nil)
    }
  }

  @Test func previewRefinesTheKeyframeWithoutMovingPlayback() async throws {
    let url = try TestMedia.url("Orbit.mp4")
    let reader = MediaReader()
    let info = try await reader.open(url)
    let preview = MediaReader()
    try await preview.openVideo(for: info)
    #expect(try await preview.adjacentTime(to: .zero, direction: .previous) == nil)
    #expect(try await preview.nextPicture()?.time == .zero)
    let target = CMTime(value: 37, timescale: 25)
    let coarse = try #require(try await preview.preview(at: target, precise: false))
    let exact = try #require(try await preview.preview(at: target, precise: true))
    #expect(coarse.time <= target)
    #expect(exact.time == target)
    #expect(!TestMedia.syncLampIsLit(in: exact))
    for index in (24...30).reversed() {
      let previous = try await preview.adjacentTime(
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
    #expect(last.isExact && last.interval.end == info.duration)
    let hit = try await preview.thumbnail(in: info, at: info.duration, precise: false)
    #expect(hit?.image === last.image)
    await preview.close()
  }

  @Test func refinesLongGOPWithoutRestartingAtTheKeyframe() async throws {
    let info = try await TestMedia.inspect("Peak.mp4")
    let reader = MediaReader(qos: .utility)
    try await reader.openVideo(for: info)
    let target = CMTime(value: 84, timescale: 25)
    let first = try #require(try await reader.preview(at: target, precise: false))
    let next = try #require(
      try await reader.preview(at: target + CMTime(value: 1, timescale: 25), precise: false))
    #expect(first.decoder == .videoToolbox)
    #expect(first.time < next.time && next.time < target)
    let exact = try #require(try await reader.preview(at: target, precise: true))
    #expect(exact.time == target)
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
    if file != "Orbit.mp4" {
      let bitmap = NSBitmapImageRep(cgImage: image)
      let patches = try [1, 3, 5, 7].map { index in
        let x = file == "Peak.mp4" ? 4 : image.width * index / 8
        let y = file == "Peak.mp4" ? image.height * (8 - index) / 8 : 4
        return try #require(bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB)).redComponent
      }
      // Keep graphics white below the highlight in both PQ and HLG previews.
      #expect(patches[0] < 0.05 && patches[1] > patches[0])
      #expect(patches[2] > patches[1] && patches[3] > patches[2])
    }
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
