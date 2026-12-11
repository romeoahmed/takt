// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import CoreGraphics
import Foundation
import Testing

@testable import Takt

struct SubtitleTests {
  @Test func restoresActiveTextAndBitmapCues() async throws {
    let url = try TestMedia.url("Transit.mkv")
    let reader = MediaReader()
    let info = try await reader.open(url)
    let picture = try #require(try await reader.nextPicture())
    #expect(info.subtitleTracks.map(\.codec) == ["SubRip", "PGS", "VobSub"])
    for stream in info.subtitleTracks {
      let track = try await SubtitleTrack.load(.embedded(stream.id), for: info)
      func tiles(_ ms: Int64) throws -> [SubtitleTile]? {
        try track.tiles(at: ms, size: CGSize(width: 640, height: 360), picture: picture)
      }
      #expect(try tiles(500)?.isEmpty ?? true)
      let active = try #require(try tiles(2000))
      if stream.codec == "SubRip" {
        #expect(active.contains { $0.tint != nil && $0.bytes.contains { $0 > 0 } })
      } else {
        let tile = try #require(active.first)
        #expect(tile.width == 32 && tile.height == 8)
        #expect(tile.bytes.dropFirst(3).first == 255)
      }
      #expect(try tiles(2000) == nil)
      #expect(try tiles(3500)?.isEmpty == true)
      #expect(try tiles(1500)?.isEmpty == false)
    }
  }

  @Test func laysOutExternalSubtitlesInDisplayOrientation() async throws {
    let reader = MediaReader()
    func glyphWidths(in video: String) async throws -> (script: Int, caption: Int) {
      let info = try await reader.open(TestMedia.url(video))
      let picture = try #require(try await reader.nextPicture())
      return try await (
        glyphWidth(of: "glyph-width.ass", in: info, picture: picture),
        glyphWidth(of: "caption.srt", in: info, picture: picture)
      )
    }
    let reference = try await glyphWidths(in: "Transit.mkv")
    let portrait = try await glyphWidths(in: "Peak.mp4")
    let anamorphic = try await glyphWidths(in: "Orbit.mp4")
    #expect(abs(portrait.script - reference.script) <= 1)
    #expect(abs(anamorphic.script - reference.script * 4 / 3) <= 2)
    #expect(abs(portrait.caption - reference.caption) <= 1)
    #expect(abs(anamorphic.caption - reference.caption) <= 1)
  }

  private func glyphWidth(of filename: String, in media: MediaInfo, picture: VideoPicture)
    async throws -> Int
  {
    let track = try await SubtitleTrack.load(.external(TestMedia.url(filename)), for: media)
    let size = CGSize(
      width: (360 * picture.displaySize.width / picture.displaySize.height).rounded(), height: 360)
    let fill = try #require(try track.tiles(at: 2000, size: size, picture: picture)?.last)
    // Measure the ink in the fill mask. libass may pad either end of a row.
    func containsInk(_ x: Int) -> Bool {
      stride(from: x, to: fill.bytes.count, by: fill.width).contains { fill.bytes[$0] > 127 }
    }
    let columns = 0..<fill.width
    let first = try #require(columns.first(where: containsInk))
    let last = try #require(columns.last(where: containsInk))
    return last - first + 1
  }

  @Test func usesSubtitleCanvasOrVideoRasterForBitmaps() async throws {
    let reader = MediaReader()
    let info = try await reader.open(TestMedia.url("Seek.mpg"))
    let picture = try #require(try await reader.nextPicture())
    let dvd = try #require(info.subtitleTracks.first)
    for (selection, canvas) in [
      (SubtitleSelection.embedded(dvd.id), CGSize(width: 720, height: 480)),
      (.external(try TestMedia.url("marker.sup")), CGSize(width: 160, height: 90)),
    ] {
      let track = try await SubtitleTrack.load(selection, for: info)
      let tile = try #require(
        try track.tiles(at: 2000, size: picture.displaySize, picture: picture)?.first)
      #expect(
        tile.bounds
          == CGRect(
            x: 64 / canvas.width, y: 60 / canvas.height, width: 32 / canvas.width,
            height: 8 / canvas.height))
    }
  }
}
