// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AVFoundation
import CoreVideo
import Foundation
import Testing

@testable import Takt

final class TestMedia {
  static func url(_ filename: String) throws -> URL {
    try #require(
      Bundle(for: TestMedia.self).url(forResource: filename, withExtension: nil),
      "Missing test resource: \(filename)")
  }

  // Preview-only cases need stream metadata but no playback decoders.
  @concurrent static func inspect(_ filename: String) async throws -> MediaInfo {
    try MediaInput(url(filename)).inspect()
  }

  static func syncLampIsLit(in picture: VideoPicture) -> Bool {
    // Orbit's sync lamp occupies the upper-left corner of the luma plane.
    picture.image.accessUnsafeRawPlaneBytes { $0[0].bytes[10] > 210 }
  }
}

@MainActor
func waitForPlayback(
  _ player: @autoclosure () -> Playback?, error: @autoclosure () -> (any Error)? = nil,
  sourceLocation: SourceLocation = #_sourceLocation, until condition: () -> Bool
) async throws {
  let deadline = ContinuousClock.now + .seconds(6)
  while !condition() {
    if let failure = error() ?? player()?.error { throw failure }
    if ContinuousClock.now >= deadline {
      let current = player()
      try #require(
        condition(),
        "Timed out at \(current?.position.seconds ?? -1) s (rate \(current?.synchronizer.rate ?? -1)).",
        sourceLocation: sourceLocation)
      return
    }
    try await Task.sleep(for: .milliseconds(10))
  }
}
