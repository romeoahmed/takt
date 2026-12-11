// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import CoreVideo
import Foundation
import Testing

@testable import Takt

final class TaktTests {
  @Test func readsAnamorphicFirstPicture() async throws {
    let url = try #require(Bundle(for: Self.self).url(forResource: "Sync", withExtension: "mp4"))
    let picture = try await FirstPicture.read(from: url)
    #expect(picture.displaySize == CGSize(width: 320, height: 180))
    #expect(picture.image.planeCount == 2)
    // The decoder and input are already closed when these bytes are read.
    let hasContrast = picture.image.accessUnsafeRawPlaneBytes { planes in
      let luma = planes[0].bytes
      return (luma.min() ?? 255) < 64 && (luma.max() ?? 0) > 180
    }
    #expect(hasContrast)
  }

  @Test func appliesCleanApertureBeforeTrackRotation() async throws {
    let url = try #require(
      Bundle(for: Self.self).url(forResource: "Aperture", withExtension: "mov"))
    let picture = try await FirstPicture.read(from: url)
    #expect(picture.displaySize == CGSize(width: 144, height: 256))
    let topLeft = picture.vertices.topLeft
    #expect(topLeft.x == -1 && topLeft.y == -1)
    #expect(abs(topLeft.z - 0.1) < 0.001 && abs(topLeft.w - 0.1) < 0.001)
  }

  @Test func rejectsInvalidMovie() async throws {
    let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString + ".mp4")
    try Data("Not a movie".utf8).write(to: url)
    defer { try? FileManager.default.removeItem(at: url) }
    await #expect(throws: PictureError.self) { try await FirstPicture.read(from: url) }
  }
}
