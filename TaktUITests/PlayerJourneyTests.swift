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
  private var movie: URL { directory.appending(path: "Orbit.mp4") }
  private var portrait: URL { directory.appending(path: "Peak.mp4") }

  private func picture(in file: URL) -> XCUIElement {
    app.windows[file.lastPathComponent].descendants(matching: .any)["videoPicture"].firstMatch
  }

  override func setUp() async throws {
    continueAfterFailure = false
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    configureLaunch(resetHistory: true)
  }

  private func copyFixture(to file: URL, named name: String? = nil) throws {
    let fixture = try XCTUnwrap(
      Bundle(for: Self.self).url(
        forResource: name ?? file.lastPathComponent, withExtension: nil))
    try FileManager.default.copyItem(at: fixture, to: file)
  }

  private func openFixture(_ file: URL, paused: Bool = false) throws {
    try copyFixture(to: file)
    app.open(file)
    XCTAssertTrue(picture(in: file).waitForExistence(timeout: 10))
    if paused {
      let window = app.windows[file.lastPathComponent]
      let pause = window.buttons["Pause"]
      if pause.exists { pause.click() }
      XCTAssertTrue(window.buttons["Play"].waitForExistence(timeout: 3))
    }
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
    chooseInPanel(url)
  }

  private func chooseInPanel(_ url: URL) {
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
    try openFixture(movie)
    let picture = self.picture(in: movie)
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
    try assertOrientationMarks(in: picture.screenshot(), portrait: false)
    try app.performAccessibilityAudit(for: [.action, .contrast])

    let window = app.windows[movie.lastPathComponent]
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
    try copyFixture(to: portrait)
    try openFixture(movie)
    app.typeKey("o", modifierFlags: .command)
    XCTAssertTrue(app.sheets.firstMatch.waitForExistence(timeout: 5))
    app.typeKey(.escape, modifierFlags: [])
    XCTAssertTrue(app.sheets.firstMatch.waitForNonExistence(timeout: 5))
    XCTAssertTrue(picture(in: movie).exists)
    choose(portrait)
    let rotated = picture(in: portrait)
    XCTAssertTrue(rotated.waitForExistence(timeout: 5))
    let size = rotated.frame.size
    XCTAssertEqual(size.width / size.height, 9.0 / 16.0, accuracy: 0.02)
    try assertOrientationMarks(in: rotated.screenshot(), portrait: true)

    let invalid = directory.appending(path: "Invalid.mp4")
    try Data("Invalid media".utf8).write(to: invalid)
    choose(invalid)
    XCTAssertTrue(app.staticTexts["Couldn’t Open File"].waitForExistence(timeout: 5))
    choose(movie)
    XCTAssertTrue(picture(in: movie).waitForExistence(timeout: 5))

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
    XCTAssertTrue(picture(in: second).waitForExistence(timeout: 3))
    app.typeKey(.downArrow, modifierFlags: [])
    let audioWindow = app.windows[audio.lastPathComponent]
    XCTAssertTrue(audioWindow.buttons["Pause"].waitForExistence(timeout: 3))
    audioWindow.buttons["Pause"].click()
    scrub(to: 0.6)
    audioWindow.coordinate(withNormalizedOffset: CGVector(dx: 0.96, dy: 0.18)).click()
    app.typeKey(.leftArrow, modifierFlags: [])
    XCTAssertEqual(audioWindow.staticTexts["elapsedTime"].value as? String, "0 seconds")
    app.outlines.staticTexts[audio.lastPathComponent].click()
    app.typeKey(.upArrow, modifierFlags: [])
    XCTAssertTrue(next.waitForExistence(timeout: 3))
  }

  func testChooseAudioSubtitlesAndChapter() throws {
    let url = directory.appending(path: "Transit.mkv")
    let subtitles = directory.appending(path: "Captions.srt")
    try copyFixture(to: subtitles, named: "caption.srt")
    try openFixture(url, paused: true)

    func chooseMenu(_ submenu: String, _ item: String) {
      app.menuBarItems["Playback"].click()
      app.menuItems[submenu].hover()
      app.menuItems[item].click()
    }
    chooseMenu("Audio Track", "High tone (FLAC)")
    chooseMenu("Subtitles", "Track 2 (PGS)")
    chooseMenu("Chapters", "0:02  Return")
    XCTAssertEqual(app.staticTexts["elapsedTime"].value as? String, "2 seconds")
    chooseMenu("Subtitles", "Open Subtitle File…")
    chooseInPanel(subtitles)
    XCTAssertTrue(app.sheets.firstMatch.waitForNonExistence(timeout: 5))
    app.menuBarItems["Playback"].click()
    app.menuItems["Subtitles"].hover()
    XCTAssertTrue(app.menuItems["Captions.srt"].waitForExistence(timeout: 3))
    app.typeKey(.escape, modifierFlags: [])
    app.typeKey(.escape, modifierFlags: [])
    app.buttons["File Details"].click()
    XCTAssertTrue(app.staticTexts["FLAC"].waitForExistence(timeout: 3))
    XCTAssertTrue(app.staticTexts["HLG"].exists)
    XCTAssertTrue(app.staticTexts["Captions.srt"].exists)
  }

  func testResumeAndRouteCommandsToFocusedWindow() throws {
    try copyFixture(to: portrait)
    try openFixture(movie, paused: true)
    scrub(to: 0.66)
    choose(movie)
    XCTAssertTrue(app.buttons["Play"].waitForExistence(timeout: 5))
    XCTAssertEqual(app.staticTexts["elapsedTime"].value as? String, "2 seconds")
    app.typeKey("q", modifierFlags: .command)
    XCTAssertTrue(app.wait(for: .notRunning, timeout: 5))
    configureLaunch(resetHistory: false)
    app.launch()
    let first = app.windows[movie.lastPathComponent]
    XCTAssertTrue(first.buttons["Play"].waitForExistence(timeout: 5))
    XCTAssertEqual(first.staticTexts["elapsedTime"].value as? String, "2 seconds")

    app.typeKey("n", modifierFlags: .command)
    XCTAssertTrue(app.buttons["Open File…"].waitForExistence(timeout: 5))
    choose(portrait)
    let second = app.windows[portrait.lastPathComponent]
    XCTAssertTrue(second.waitForExistence(timeout: 5))
    app.menuBarItems["Window"].click()
    for key in "Orbit" { app.typeKey(String(key), modifierFlags: []) }
    app.typeKey(.return, modifierFlags: [])
    // Menu commands follow focus after the Window menu finishes switching windows.
    XCTAssertTrue(app.menuBarItems["Playback"].menuItems["Play"].waitForExistence(timeout: 5))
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
    XCTAssertTrue(picture(in: movie).waitForExistence(timeout: 5))
  }

  private func assertOrientationMarks(in shot: XCUIScreenshot, portrait: Bool) throws {
    add(XCTAttachment(screenshot: shot))
    let bitmap = NSBitmapImageRep(
      cgImage: try XCTUnwrap(shot.image.cgImage(forProposedRect: nil, context: nil, hints: nil)))
    let bounds = CGRect(x: 0, y: 0, width: bitmap.pixelsWide, height: bitmap.pixelsHigh)
    let aspect = portrait ? CGSize(width: 9, height: 16) : CGSize(width: 16, height: 9)
    let image = AVMakeRect(aspectRatio: aspect, insideRect: bounds)
    func color(x: CGFloat, y: CGFloat) throws -> NSColor {
      try XCTUnwrap(
        bitmap.colorAt(
          x: Int(image.minX + x * image.width), y: Int(image.minY + y * image.height)
        )?.usingColorSpace(.sRGB))
    }
    let red = try color(x: 0.25, y: portrait ? 0.75 : 0.25)
    let cyan = try color(x: portrait ? 0.25 : 0.75, y: 0.25)
    XCTAssertGreaterThan(red.redComponent - red.blueComponent, 0.3)
    XCTAssertGreaterThan(cyan.greenComponent - cyan.redComponent, 0.3)
  }
}
