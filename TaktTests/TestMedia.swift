// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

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

  static func syncLampIsLit(in picture: VideoPicture) -> Bool {
    // Orbit's sync lamp occupies the upper-left corner of the luma plane.
    picture.image.accessUnsafeRawPlaneBytes { $0[0].bytes[10] > 210 }
  }
}
