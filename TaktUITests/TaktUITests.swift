// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import XCTest

@MainActor
final class TaktUITests: XCTestCase {
  func testOpenReplaceAndCloseMovie() throws {
    continueAfterFailure = false
    let files = FileManager.default
    let directory = files.temporaryDirectory.appending(path: UUID().uuidString)
    try files.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? files.removeItem(at: directory) }
    func copyFixture(_ filename: String) throws -> URL {
      let fixture = try XCTUnwrap(
        Bundle(for: Self.self).url(forResource: filename, withExtension: nil))
      let copy = directory.appending(path: filename)
      try files.copyItem(at: fixture, to: copy)
      return copy
    }
    let movie = try copyFixture("Sync.mp4")
    let portrait = try copyFixture("Aperture.mov")
    let invalid = directory.appending(path: "Invalid.mp4")
    try Data("Invalid movie".utf8).write(to: invalid)

    let app = XCUIApplication()
    app.launchArguments = ["-TaktSoftwareDecoding", "YES"]
    app.launch()
    XCTAssertTrue(app.buttons["Open File…"].waitForExistence(timeout: 5))
    var firstOpen = true
    func choose(_ url: URL) {
      app.typeKey("o", modifierFlags: .command)
      XCTAssertTrue(app.sheets.firstMatch.waitForExistence(timeout: 5))
      app.typeKey("2", modifierFlags: .command)  // List view.
      if firstOpen {
        app.typeKey("g", modifierFlags: [.command, .shift])
        let path = app.textFields["PathTextField"]
        XCTAssertTrue(path.waitForExistence(timeout: 5))
        path.typeKey("a", modifierFlags: .command)
        for key in directory.path { app.typeKey(String(key), modifierFlags: []) }
        app.typeKey(.return, modifierFlags: [])
        XCTAssertTrue(path.waitForNonExistence(timeout: 5))
        firstOpen = false
      }
      let names = [url.lastPathComponent, url.deletingPathExtension().lastPathComponent]
      let file = app.sheets.textFields.matching(NSPredicate(format: "value IN %@", names))
        .firstMatch
      XCTAssertTrue(file.waitForExistence(timeout: 5))
      file.doubleClick()
    }
    choose(movie)
    let picture = app.descendants(matching: .any)["videoPicture"].firstMatch
    XCTAssertTrue(picture.waitForExistence(timeout: 10))
    XCTAssertEqual(picture.frame.width / picture.frame.height, 16.0 / 9.0, accuracy: 0.02)
    let replay = app.buttons["Replay"]
    XCTAssertTrue(replay.waitForExistence(timeout: 8))
    replay.click()
    app.typeKey(.space, modifierFlags: [])
    XCTAssertTrue(app.buttons["Play"].waitForExistence(timeout: 3))
    let slider = app.sliders["playbackPosition"]
    let knob = slider.valueIndicators.firstMatch.coordinate(
      withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
    knob.click(
      forDuration: 0.1,
      thenDragTo: slider.coordinate(withNormalizedOffset: CGVector(dx: 0.66, dy: 0.5)))
    XCTAssertEqual(app.staticTexts["elapsedTime"].value as? String, "0:02")
    XCTAssertTrue(app.buttons["Play"].exists)
    let shot = picture.screenshot()
    try assertColorBars(
      in: shot, redAt: CGPoint(x: 0.08, y: 0.25), cyanAt: CGPoint(x: 0.94, y: 0.25))
    let image = XCTAttachment(screenshot: shot)
    image.name = "Paused H.264 picture after seeking"
    image.lifetime = .keepAlways
    add(image)

    app.typeKey("o", modifierFlags: .command)
    XCTAssertTrue(app.sheets.firstMatch.waitForExistence(timeout: 5))
    app.typeKey(.escape, modifierFlags: [])
    XCTAssertTrue(app.sheets.firstMatch.waitForNonExistence(timeout: 5))
    XCTAssertTrue(picture.exists)

    choose(portrait)
    let rotated = app.windows["Aperture.mov"].descendants(matching: .any)["videoPicture"].firstMatch
    XCTAssertTrue(rotated.waitForExistence(timeout: 10))
    XCTAssertEqual(rotated.frame.width / rotated.frame.height, 144.0 / 256.0, accuracy: 0.02)
    try assertColorBars(
      in: rotated.screenshot(), redAt: CGPoint(x: 0.25, y: 0.96), cyanAt: CGPoint(x: 0.25, y: 0.04))

    choose(invalid)
    XCTAssertTrue(
      app.staticTexts["Couldn’t Open Movie"].waitForExistence(timeout: 5))
    choose(movie)
    XCTAssertTrue(picture.waitForExistence(timeout: 5))
    XCTAssertTrue(app.windows["Sync.mp4"].exists)
    app.typeKey("w", modifierFlags: .command)
    XCTAssertTrue(app.windows["Sync.mp4"].waitForNonExistence(timeout: 5))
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
