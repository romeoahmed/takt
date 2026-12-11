// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AVFoundation
import AppKit
import XCTest

@MainActor
final class PlayerJourneyTests: XCTestCase {
  private let app = XCUIApplication()
  private let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  private var movie: URL { directory.appending(path: "Sync.mp4") }
  private var portrait: URL { directory.appending(path: "Aperture.mov") }
  private var picture: XCUIElement { app.descendants(matching: .any)["videoPicture"].firstMatch }

  override func setUp() async throws {
    continueAfterFailure = false
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    for file in [movie, portrait] {
      let fixture = try XCTUnwrap(
        Bundle(for: Self.self).url(forResource: file.lastPathComponent, withExtension: nil))
      try FileManager.default.copyItem(at: fixture, to: file)
    }
    configureLaunch(resetHistory: true)
    app.open(movie)
    XCTAssertTrue(picture.waitForExistence(timeout: 10))
  }

  override func tearDown() async throws {
    app.terminate()
    try FileManager.default.removeItem(at: directory)
  }

  private func configureLaunch(resetHistory: Bool) {
    app.launchArguments = [
      "-TaktTestHistory", resetHistory ? "reset" : "restore",
      "-AppleLanguages", "(en)", "-AppleLocale", "en_US", "-ApplePersistenceIgnoreState", "YES",
    ]
  }

  private func choose(_ url: URL, appending: Bool = false) {
    app.typeKey("o", modifierFlags: appending ? [.command, .shift] : .command)
    XCTAssertTrue(app.sheets.firstMatch.waitForExistence(timeout: 5))
    app.typeKey("2", modifierFlags: .command)  // List view.
    let names = [url.lastPathComponent, url.deletingPathExtension().lastPathComponent]
    let file = app.sheets.textFields.matching(NSPredicate(format: "value IN %@", names)).firstMatch
    XCTAssertTrue(file.waitForExistence(timeout: 5))
    file.doubleClick()
  }

  private func scrub(to fraction: CGFloat) {
    let slider = app.sliders["playbackPosition"]
    slider.valueIndicators.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
      .click(
        forDuration: 0.1,
        thenDragTo: slider.coordinate(withNormalizedOffset: CGVector(dx: fraction, dy: 0.5)))
  }

  func testPlayInspectAndEnterFullScreen() throws {
    let size = picture.frame.size
    XCTAssertEqual(size.width / size.height, 16.0 / 9.0, accuracy: 0.02)
    XCTAssertTrue(app.buttons["Replay"].waitForExistence(timeout: 8))
    app.buttons["Replay"].click()
    picture.click()
    app.typeKey(.space, modifierFlags: [])
    XCTAssertTrue(app.buttons["Play"].waitForExistence(timeout: 3))
    scrub(to: 0.66)
    XCTAssertTrue(app.buttons["Play"].exists)
    XCTAssertEqual(app.staticTexts["elapsedTime"].value as? String, "2 seconds")
    XCTAssertEqual(app.sliders["playbackPosition"].label, "Playback position")
    try assertColorBars(
      in: picture.screenshot(), redAt: CGPoint(x: 0.08, y: 0.25), cyanAt: CGPoint(x: 0.94, y: 0.25))
    try app.performAccessibilityAudit(for: [.action, .contrast])

    let window = app.windows["Sync.mp4"]
    window.buttons["File Details"].click()
    XCTAssertTrue(window.staticTexts["Display Size"].waitForExistence(timeout: 3))
    app.menuBarItems["View"].click()
    app.menuItems["Hide Inspector"].click()
    XCTAssertTrue(window.staticTexts["Display Size"].waitForNonExistence(timeout: 3))
    let originalSize = window.frame.size
    let widths = NSScreen.screens.map { $0.frame.width }
    app.menuBarItems["View"].click()
    app.menuItems["Enter Full Screen"].click()
    let fullScreen = NSPredicate { _, _ in
      let size = window.frame.size
      return widths.contains(size.width) && size != originalSize
    }
    XCTAssertEqual(
      XCTWaiter.wait(
        for: [XCTNSPredicateExpectation(predicate: fullScreen, object: nil)], timeout: 5),
      .completed)
    XCTAssertTrue(window.buttons["Play"].exists)
    window.buttons["Volume"].click()
    let volume = app.sliders["Volume"]
    XCTAssertTrue(volume.waitForExistence(timeout: 3))
    app.buttons["Mute"].click()
    XCTAssertTrue(app.buttons["Unmute"].exists)
    volume.coordinate(withNormalizedOffset: CGVector(dx: 0.4, dy: 0.5)).click()
    XCTAssertTrue(app.buttons["Mute"].waitForExistence(timeout: 3))
    app.typeKey(.escape, modifierFlags: [])
    XCTAssertTrue(volume.waitForNonExistence(timeout: 3))
    XCTAssertTrue(fullScreen.evaluate(with: nil))

    picture.click()
    app.typeKey(.escape, modifierFlags: [])
    XCTAssertTrue(
      window.wait(for: \.frame.size, toEqual: originalSize, timeout: 5),
      "\(window.frame.size), expected \(originalSize)")
  }

  func testReplaceRecoverAndBrowsePlaylist() async throws {
    app.typeKey("o", modifierFlags: .command)
    XCTAssertTrue(app.sheets.firstMatch.waitForExistence(timeout: 5))
    app.typeKey(.escape, modifierFlags: [])
    XCTAssertTrue(app.sheets.firstMatch.waitForNonExistence(timeout: 5))
    XCTAssertTrue(picture.exists)
    choose(portrait)
    let rotated = app.windows["Aperture.mov"].descendants(matching: .any)["videoPicture"].firstMatch
    XCTAssertTrue(rotated.waitForExistence(timeout: 5))
    let size = rotated.frame.size
    XCTAssertEqual(size.width / size.height, 144.0 / 256.0, accuracy: 0.02)
    try assertColorBars(
      in: rotated.screenshot(), redAt: CGPoint(x: 0.25, y: 0.96), cyanAt: CGPoint(x: 0.25, y: 0.04))

    let invalid = directory.appending(path: "Invalid.mp4")
    try Data("Invalid media".utf8).write(to: invalid)
    choose(invalid)
    XCTAssertTrue(app.staticTexts["Couldn’t Open File"].waitForExistence(timeout: 5))
    choose(movie)
    XCTAssertTrue(picture.waitForExistence(timeout: 5))
    XCTAssertTrue(app.windows["Sync.mp4"].exists)

    let second = directory.appending(path: "Second.mp4")
    try FileManager.default.copyItem(at: movie, to: second)
    let audio = directory.appending(path: "Audio.m4a")
    let export = try XCTUnwrap(
      AVAssetExportSession(asset: AVURLAsset(url: movie), presetName: AVAssetExportPresetAppleM4A))
    try await export.export(to: audio, as: .m4a)
    choose(second, appending: true)
    choose(audio, appending: true)
    app.outlines.staticTexts[movie.lastPathComponent].click()
    app.typeKey(.downArrow, modifierFlags: [])
    let next = app.windows[second.lastPathComponent]
    XCTAssertTrue(
      next.descendants(matching: .any)["videoPicture"].firstMatch.waitForExistence(timeout: 3))
    app.typeKey(.downArrow, modifierFlags: [])
    let audioWindow = app.windows[audio.lastPathComponent]
    XCTAssertTrue(audioWindow.buttons["Replay"].waitForExistence(timeout: 8))
    audioWindow.coordinate(withNormalizedOffset: CGVector(dx: 0.96, dy: 0.18)).click()
    app.typeKey(.leftArrow, modifierFlags: [])
    XCTAssertTrue(audioWindow.buttons["Play"].waitForExistence(timeout: 3))
    app.outlines.staticTexts[audio.lastPathComponent].click()
    app.typeKey(.upArrow, modifierFlags: [])
    XCTAssertTrue(next.waitForExistence(timeout: 3))
  }

  func testResumeAndRouteCommandsToFocusedWindow() {
    app.buttons["Pause"].click()
    scrub(to: 0.66)
    choose(movie)
    XCTAssertTrue(app.buttons["Play"].waitForExistence(timeout: 5))
    XCTAssertEqual(app.staticTexts["elapsedTime"].value as? String, "2 seconds")
    app.typeKey("q", modifierFlags: .command)
    XCTAssertTrue(app.wait(for: .notRunning, timeout: 5))
    configureLaunch(resetHistory: false)
    app.launch()
    let first = app.windows["Sync.mp4"]
    XCTAssertTrue(first.buttons["Play"].waitForExistence(timeout: 5))
    XCTAssertEqual(first.staticTexts["elapsedTime"].value as? String, "2 seconds")

    app.typeKey("n", modifierFlags: .command)
    XCTAssertTrue(app.buttons["Open File…"].waitForExistence(timeout: 5))
    choose(portrait)
    let second = app.windows["Aperture.mov"]
    XCTAssertTrue(second.waitForExistence(timeout: 5))
    app.menuBarItems["Window"].click()
    for key in "Sync" { app.typeKey(String(key), modifierFlags: []) }
    app.typeKey(.return, modifierFlags: [])
    XCTAssertTrue(app.menuItems["Play"].waitForExistence(timeout: 5))
    app.typeKey(.leftArrow, modifierFlags: .command)
    let rewound = first.staticTexts.matching(
      NSPredicate(format: "identifier == %@ AND value == %@", "elapsedTime", "0 seconds")
    ).firstMatch
    XCTAssertTrue(rewound.waitForExistence(timeout: 5))
    XCTAssertTrue(first.buttons["Play"].exists)
    app.typeKey("w", modifierFlags: .command)
    XCTAssertTrue(first.waitForNonExistence(timeout: 5))
    app.typeKey("w", modifierFlags: .command)
    XCTAssertTrue(second.waitForNonExistence(timeout: 5))
    choose(movie)
    XCTAssertTrue(picture.waitForExistence(timeout: 5))
  }

  private func assertColorBars(in shot: XCUIScreenshot, redAt: CGPoint, cyanAt: CGPoint) throws {
    let bitmap = NSBitmapImageRep(
      cgImage: try XCTUnwrap(shot.image.cgImage(forProposedRect: nil, context: nil, hints: nil)))
    func color(at point: CGPoint) throws -> NSColor {
      let x = Int(point.x * CGFloat(bitmap.pixelsWide))
      let y = Int(point.y * CGFloat(bitmap.pixelsHigh))
      return try XCTUnwrap(bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB))
    }
    let red = try color(at: redAt)
    let cyan = try color(at: cyanAt)
    XCTAssertGreaterThan(red.redComponent - red.blueComponent, 0.3)
    XCTAssertGreaterThan(cyan.greenComponent - cyan.redComponent, 0.3)
  }
}
