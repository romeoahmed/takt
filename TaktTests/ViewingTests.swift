// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import CoreGraphics
import CoreMedia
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

  @Test func measuresOnlyPresentationsFromTheCurrentInterval() throws {
    let stats = PlaybackStatistics()
    let clock = try CMTimebase(sourceClock: .hostTimeClock)
    try clock.setTime(CMTime(value: 17, timescale: 1000))
    let generation = stats.generation
    let now = CACurrentMediaTime()
    for hostTime in [now - 0.04, 0, now] {
      stats.recordPresentation(
        at: hostTime, pictureTime: .zero, clock: clock, generation: generation)
    }
    #expect(abs(stats.presentedFPS - 25) < 0.01)
    #expect(stats.frameAgeMilliseconds == 17)
    #expect(stats.dropped == 1)
    stats.resetInterval()
    stats.recordPresentation(at: now, pictureTime: .zero, clock: clock, generation: generation)
    stats.recordPresentation(at: 0, pictureTime: .zero, clock: clock, generation: generation)
    #expect(stats.presentedFPS == 0 && stats.frameAgeMilliseconds == nil && stats.dropped == 1)
  }

  @Test func inspectorStateSurvivesChangesToDisplayedContent() {
    let initial = DetailGroup(id: .color, subtitle: "HDR10", sections: [])
    let updated = DetailGroup(id: .color, subtitle: "HLG", sections: [])
    #expect(initial.storageKey == updated.storageKey)
    #expect(!initial.storageKey.contains(initial.title.key))
    #expect(initial.storageKey != DetailGroup(id: .video, sections: []).storageKey)
  }

  @Test func comparesQualityWithoutLosingTheSelection() {
    let display = WindowPresentation()
    display.quality = .metalFX
    display.showsOriginal = true
    #expect(display.effectiveQuality == .standard)
    #expect(display.qualityLabel.key == "Original")
    display.showsOriginal = false
    #expect(display.effectiveQuality == .metalFX)
    display.showsOriginal = true
    display.quality = .high
    #expect(!display.showsOriginal && display.effectiveQuality == .high)
  }

  @Test func timeEntry() {
    #expect(TimeEntry.seconds("1:23:45.25", from: 0) == 5025.25)
    #expect(TimeEntry.seconds("−30", from: 45) == 15)
    #expect(TimeEntry.seconds("+1:15", from: 15) == 90)
    #expect(TimeEntry.seconds("١:٢٣٫٥", from: 0) == 83.5)
    #expect(TimeEntry.seconds("\u{061C}−٠,٢٥", from: 1) == 0.75)
    #expect(TimeEntry.seconds(preciseTime(3723.456), from: 0) == 3723.456)
    for malformed in ["", "2:60", "1::45", "nan", "1.5:20", "1:02.0:30", "1e6", "++5"] {
      #expect(TimeEntry.seconds(malformed, from: 0) == nil)
    }
  }
}
