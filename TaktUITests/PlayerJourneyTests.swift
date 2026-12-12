// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AVFoundation
import AppKit
import XCTest

extension XCUIElement {
  // Most controls are already visible when an action returns. Avoid waiting
  // for XCTest's first polling interval unless the UI is still changing.
  fileprivate func appears() -> Bool { exists || waitForExistence(timeout: 5) }
  fileprivate func disappears() -> Bool { !exists || waitForNonExistence(timeout: 5) }

  fileprivate func showsElapsedTime(_ value: String) -> Bool {
    buttons.matching(NSPredicate(format: "identifier == %@ AND value == %@", "elapsedTime", value))
      .firstMatch.appears()
  }
}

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
    // XCTest can interrupt a main-actor test while it still holds the executor.
    // Keep cleanup synchronous so a failed assertion can finish tearing down.
    addTeardownBlock { [app, directory] in
      app.terminate()
      try FileManager.default.removeItem(at: directory)
    }
    configureLaunch(resetHistory: true)
  }

  private func copyFixture(to file: URL, named name: String? = nil) throws {
    let fixture = try XCTUnwrap(
      Bundle(for: Self.self).url(
        forResource: name ?? file.lastPathComponent, withExtension: nil))
    try FileManager.default.copyItem(at: fixture, to: file)
  }

  private func open(_ file: URL) {
    app.open(file)
    app.activate()
  }

  private func openFixture(_ file: URL, paused: Bool = false) throws {
    try copyFixture(to: file)
    open(file)
    XCTAssertTrue(picture(in: file).appears())
    if paused {
      let window = app.windows[file.lastPathComponent]
      app.typeKey(.space, modifierFlags: [])
      XCTAssertTrue(window.buttons["Play"].appears())
    }
  }

  private func configureLaunch(resetHistory: Bool) {
    app.launchArguments = [
      "-TaktTestHistory", resetHistory ? "reset" : "restore",
      "-AppleLanguages", "(en)", "-AppleLocale", "en_US", "-ApplePersistenceIgnoreState", "YES",
    ]
  }

  private func chooseInPanel(_ url: URL, also other: URL? = nil) {
    XCTAssertTrue(app.sheets.firstMatch.appears())
    app.typeKey("2", modifierFlags: .command)  // List view.
    func file(_ url: URL) -> XCUIElement {
      let names = [url.lastPathComponent, url.deletingPathExtension().lastPathComponent]
      return app.sheets.textFields.matching(NSPredicate(format: "value IN %@", names)).firstMatch
    }
    let first = file(url)
    XCTAssertTrue(first.appears())
    if let other {
      first.click()
      XCUIElement.perform(withKeyModifiers: .command) { file(other).click() }
      app.typeKey(.return, modifierFlags: [])
    } else {
      first.doubleClick()
    }
  }

  private func scrub(to fraction: CGFloat) {
    let slider = app.sliders["playbackPosition"]
    slider.valueIndicators.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
      .click(
        forDuration: 0.1,
        thenDragTo: slider.coordinate(withNormalizedOffset: CGVector(dx: fraction, dy: 0.5)),
        withVelocity: .fast, thenHoldForDuration: 0)
  }

  func testPlaybackAndWindowPresentation() throws {
    try openFixture(movie, paused: true)
    verifyTimeEntryAndDesktopPresentation()
    try verifyReplayAndTimeline()
    try auditPlaybackControls()
    verifyFullScreenAndInspector()
  }

  private func verifyTimeEntryAndDesktopPresentation() {
    let window = app.windows[movie.lastPathComponent]
    let initial = window.frame
    let canvas = picture(in: movie).frame
    XCTAssertEqual(initial.width, canvas.width, accuracy: 1)
    XCTAssertEqual(initial.height, canvas.height, accuracy: 1)
    XCTAssertTrue(
      NSScreen.screens.contains { screen in
        let size = CGSize(
          width: 1920 / screen.backingScaleFactor, height: 1080 / screen.backingScaleFactor)
        let scale = min(
          1, screen.visibleFrame.width / size.width, screen.visibleFrame.height / size.height)
        return abs(initial.width - size.width * scale) <= 1
          && abs(initial.height - size.height * scale) <= 1
      }, "Unexpected opening frame \(initial)")
    XCTAssertTrue(window.toolbars.staticTexts[movie.lastPathComponent].exists)
    app.typeKey("i", modifierFlags: [.command, .shift])
    let overlay = window.descendants(matching: .any)["playbackInfo"].firstMatch
    XCTAssertTrue(overlay.appears())
    XCTAssertTrue(overlay.staticTexts["1440 × 1080"].appears())
    app.typeKey("i", modifierFlags: [.command, .shift])
    XCTAssertTrue(overlay.disappears())
    app.typeKey("j", modifierFlags: .command)
    let entry = app.sheets.textFields.firstMatch
    XCTAssertTrue(entry.appears())
    app.typeText("2.96")
    app.typeKey(.return, modifierFlags: [])
    picture(in: movie).click()
    app.typeKey(".", modifierFlags: [])
    XCTAssertTrue(window.showsElapsedTime("3 seconds"))
    app.typeKey("f", modifierFlags: [.control, .option, .command])
    let screens = NSScreen.screens.map {
      CGSize(width: $0.frame.width, height: $0.frame.height - $0.safeAreaInsets.top)
    }
    let fillsScreen = NSPredicate { _, _ in
      let size = window.frame.size
      // AppKit may reserve one additional point for the menu bar separator.
      return screens.contains { $0.width == size.width && abs($0.height - size.height) <= 1 }
    }
    XCTAssertEqual(
      XCTWaiter.wait(
        for: [XCTNSPredicateExpectation(predicate: fillsScreen, object: nil)], timeout: 4),
      .completed, "\(window.frame)")
    app.typeKey(.escape, modifierFlags: [])
    XCTAssertTrue(window.wait(for: \.frame.size, toEqual: initial.size, timeout: 4))
  }

  private func verifyReplayAndTimeline() throws {
    app.buttons["Play"].click()
    let picture = self.picture(in: movie)
    let size = picture.frame.size
    XCTAssertEqual(size.width / size.height, 16.0 / 9.0, accuracy: 0.02)
    XCTAssertTrue(app.buttons["Replay"].waitForExistence(timeout: 8))
    app.buttons["Replay"].click()
    picture.click()
    app.typeKey(.space, modifierFlags: [])
    XCTAssertTrue(app.buttons["Play"].appears())
    scrub(to: 0.66)
    XCTAssertTrue(app.buttons["Play"].exists)
    XCTAssertTrue(app.showsElapsedTime("2 seconds"))
    let timeline = app.sliders["playbackPosition"]
    XCTAssertEqual(timeline.label, "Playback position")
    let track = timeline.frame
    app.buttons["Duration"].click()
    XCTAssertTrue(app.buttons["Remaining time"].appears())
    XCTAssertEqual(timeline.frame, track)
    try assertOrientationMarks(in: picture.screenshot(), portrait: false)
  }

  private func auditPlaybackControls() throws {
    let menus = [
      ("speedMenu", "1.5×"), ("trackMenu", "Open Subtitle File…"),
      ("moreMenu", "Go to Time…"),
    ]
    // XCTest flags SwiftUI menu buttons as missing a press action. Open each
    // of these menus and verify its contents directly.
    let menuIDs = Set(menus.map(\.0))
    try app.performAccessibilityAudit(for: [.action, .contrast]) { issue in
      guard issue.auditType == .action, let element = issue.element,
        element.elementType == .menuButton
      else { return false }
      return menuIDs.contains(element.identifier)
    }
    for (identifier, item) in menus {
      app.menuButtons[identifier].click()
      XCTAssertTrue(app.menuItems[item].appears())
      app.typeKey(.escape, modifierFlags: [])
    }
  }

  private func verifyFullScreenAndInspector() {
    let window = app.windows[movie.lastPathComponent]
    let originalSize = window.frame.size
    let widths = NSScreen.screens.map { $0.frame.width }
    app.typeKey("f", modifierFlags: .function)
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
    XCTAssertTrue(volume.appears())
    app.buttons["Mute"].click()
    XCTAssertTrue(app.buttons["Unmute"].appears())
    volume.coordinate(withNormalizedOffset: CGVector(dx: 0.4, dy: 0.5)).click()
    XCTAssertTrue(app.buttons["Mute"].appears())
    app.typeKey(.escape, modifierFlags: [])
    XCTAssertTrue(volume.disappears())
    XCTAssertTrue(fullScreen.evaluate(with: nil))

    picture(in: movie).click()
    app.typeKey(.escape, modifierFlags: [])
    XCTAssertTrue(
      window.wait(for: \.frame.size, toEqual: originalSize, timeout: 5),
      "\(window.frame.size), expected \(originalSize)")

    app.typeKey("i", modifierFlags: [.command, .control])
    let video = window.disclosureTriangles.matching(NSPredicate(format: "label BEGINSWITH 'Video'"))
      .firstMatch
    XCTAssertTrue(video.appears())
    video.click()
    // Orbit has non-square pixels. Check that the inspector distinguishes both sizes.
    for value in ["1440 × 1080", "1920 × 1080", "4:3"] {
      XCTAssertTrue(window.staticTexts[value].firstMatch.appears(), value)
    }
    app.typeKey("i", modifierFlags: [.command, .control])
    XCTAssertTrue(video.disappears())
  }

  func testReplaceRecoverAndBrowsePlaylist() async throws {
    let invalid = directory.appending(path: "Invalid.mp4")
    try Data("Invalid media".utf8).write(to: invalid)
    try copyFixture(to: portrait)
    open(invalid)
    XCTAssertTrue(app.staticTexts["Couldn’t Open File"].appears())
    app.buttons["Show Details"].click()
    XCTAssertTrue(
      app.staticTexts.matching(NSPredicate(format: "value BEGINSWITH 'FFmpeg'")).firstMatch
        .appears())
    // Keep the inspector open to verify it follows the replacement file.
    app.typeKey("o", modifierFlags: .command)
    chooseInPanel(portrait)
    app.windows[portrait.lastPathComponent].buttons["Pause"].click()
    app.typeKey("o", modifierFlags: .command)
    XCTAssertTrue(app.sheets.firstMatch.appears())
    app.typeKey(.escape, modifierFlags: [])
    XCTAssertTrue(app.sheets.firstMatch.disappears())
    let rotated = picture(in: portrait)
    XCTAssertTrue(rotated.appears())
    // Accessibility can expose the new video before the first frame resizes its window.
    let window = app.windows[portrait.lastPathComponent]
    let copyDetails = window.buttons["Copy Details"]
    XCTAssertTrue(copyDetails.appears())
    let fitted = NSPredicate { _, _ in
      let picture = rotated.frame
      let frame = window.frame
      return abs(picture.width / picture.height - 9.0 / 16.0) <= 0.02
        && abs(picture.minX - frame.minX) <= 1 && abs(picture.height - frame.height) <= 1
        && picture.maxX <= copyDetails.frame.minX
    }
    XCTAssertEqual(
      XCTWaiter.wait(
        for: [XCTNSPredicateExpectation(predicate: fitted, object: nil)], timeout: 5),
      .completed, "Picture \(rotated.frame), window \(window.frame)")
    try assertOrientationMarks(in: rotated.screenshot(), portrait: true)
    app.typeKey("i", modifierFlags: [.command, .control])
    XCTAssertTrue(copyDetails.disappears())

    try copyFixture(to: movie)
    let audio = directory.appending(path: "Sound.m4a")
    let export = try XCTUnwrap(
      AVAssetExportSession(asset: AVURLAsset(url: movie), presetName: AVAssetExportPresetAppleM4A))
    try await export.export(to: audio, as: .m4a)
    app.typeKey("o", modifierFlags: [.command, .shift])
    chooseInPanel(movie, also: audio)
    app.outlines.staticTexts[portrait.lastPathComponent].click()
    app.typeKey(.downArrow, modifierFlags: [])
    let next = app.windows[movie.lastPathComponent]
    XCTAssertTrue(picture(in: movie).appears())
    app.typeKey(.downArrow, modifierFlags: [])
    let audioWindow = app.windows[audio.lastPathComponent]
    XCTAssertTrue(audioWindow.buttons["Pause"].appears())
    audioWindow.buttons["Pause"].click()
    scrub(to: 0.6)
    audioWindow.descendants(matching: .any)["audioDetails"].firstMatch.click()
    app.typeKey(.leftArrow, modifierFlags: [])
    XCTAssertTrue(audioWindow.showsElapsedTime("0 seconds"))
    app.outlines.staticTexts[audio.lastPathComponent].click()
    app.typeKey(.upArrow, modifierFlags: [])
    XCTAssertTrue(next.appears())
  }

  func testChooseAudioSubtitlesAndChapter() throws {
    let url = directory.appending(path: "Transit.mkv")
    let subtitles = directory.appending(path: "Captions.srt")
    try copyFixture(to: subtitles, named: "caption.srt")
    try openFixture(url, paused: true)

    func chooseMenu(_ title: String, submenu: String? = nil, item: String) {
      app.menuBarItems[title].click()
      if let submenu { app.menuItems[submenu].hover() }
      app.menuItems.matching(NSPredicate(format: "title ENDSWITH %@", item)).firstMatch.click()
    }
    picture(in: url).click()
    app.typeKey("a", modifierFlags: [])
    chooseMenu("Subtitles", item: "Track 2 (PGS)")
    chooseMenu("Playback", submenu: "Chapters", item: "Return")
    XCTAssertTrue(app.showsElapsedTime("2 seconds"))
    chooseMenu("Subtitles", item: "Open Subtitle File…")
    chooseInPanel(subtitles)
    XCTAssertTrue(app.sheets.firstMatch.disappears())
    app.menuBarItems["Subtitles"].click()
    XCTAssertTrue(app.menuItems["Captions.srt"].appears())
    app.typeKey(.escape, modifierFlags: [])
    app.typeKey("i", modifierFlags: [.command, .control])
    let details = app.windows[url.lastPathComponent]
    XCTAssertTrue(details.buttons["Copy Details"].appears())
    for value in ["FLAC", "HLG", "Captions.srt"] {
      XCTAssertTrue(
        details.staticTexts.matching(NSPredicate(format: "value CONTAINS %@", value)).firstMatch
          .exists, value)
    }
  }

  func testResumeAndRouteCommandsToFocusedWindow() throws {
    try copyFixture(to: movie)
    try openFixture(portrait)
    app.typeKey("o", modifierFlags: .command)
    chooseInPanel(movie)
    let first = app.windows[movie.lastPathComponent]
    first.buttons["Pause"].click()
    scrub(to: 0.66)
    XCTAssertTrue(app.buttons["Play"].appears())
    XCTAssertTrue(app.showsElapsedTime("2 seconds"))
    app.typeKey("q", modifierFlags: .command)
    XCTAssertTrue(app.wait(for: .notRunning, timeout: 5))
    configureLaunch(resetHistory: false)
    app.launch()
    XCTAssertTrue(first.buttons["Play"].appears())
    XCTAssertTrue(first.showsElapsedTime("2 seconds"))

    app.typeKey("n", modifierFlags: .command)
    XCTAssertTrue(app.buttons["Open File…"].appears())
    app.buttons.matching(NSPredicate(format: "label CONTAINS %@", portrait.lastPathComponent))
      .firstMatch.click()
    let second = app.windows[portrait.lastPathComponent]
    XCTAssertTrue(second.appears())
    app.menuBarItems["Window"].click()
    app.menuBarItems["Window"].menuItems[movie.lastPathComponent].click()
    // Menu commands follow focus after the Window menu finishes switching windows.
    XCTAssertTrue(app.menuBarItems["Playback"].menuItems["Play"].appears())
    app.typeKey(.leftArrow, modifierFlags: .command)
    XCTAssertTrue(first.showsElapsedTime("0 seconds"))
    XCTAssertTrue(first.buttons["Play"].exists)
    app.typeKey("w", modifierFlags: .command)
    XCTAssertTrue(first.disappears())
    app.typeKey("w", modifierFlags: .command)
    XCTAssertTrue(second.disappears())
    app.menuBarItems["File"].click()
    app.menuItems["Open Recent"].hover()
    app.menuBarItems["File"].menuItems[movie.lastPathComponent].click()
    XCTAssertTrue(picture(in: movie).appears())
    app.typeKey("w", modifierFlags: .command)
    XCTAssertTrue(first.disappears())
    app.typeKey("o", modifierFlags: .command)
    XCTAssertTrue(app.sheets.firstMatch.appears())
    app.typeKey(.escape, modifierFlags: [])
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
