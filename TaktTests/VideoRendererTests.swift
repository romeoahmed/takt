// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import MetalFX
import Testing

@testable import Takt

@MainActor
struct VideoRendererTests {
  @Test(arguments: ["Orbit.mp4", "Peak.mp4", "Transit.mkv"])
  func copiesDisplayPixels(file: String) async throws {
    let (_, picture) = try await TestMedia.firstPicture(file)
    let frame = RenderedFrame(
      renderer: try VideoRenderer(), picture: picture,
      subtitles: .tiles([caption(tint: picture.hdr == nil ? [1, 0, 0, 1] : [1, 1, 1, 1])]),
      quality: .high)
    let data = try await frame.png(includingSubtitles: false)
    let image = try #require(NSBitmapImageRep(data: data))
    #expect(image.pixelsWide == Int(picture.displaySize.width.rounded()))
    #expect(image.pixelsHigh == Int(picture.displaySize.height.rounded()))
    #expect(image.colorSpace == .sRGB)
    let overlay = try #require(
      NSBitmapImageRep(data: try await frame.png(includingSubtitles: true)))
    // The pixels are already sRGB. colorAt returns a calibrated color that would convert them again.
    func corner(_ bitmap: NSBitmapImageRep) -> [Int] {
      var components = [Int](repeating: 0, count: bitmap.samplesPerPixel)
      bitmap.getPixel(&components, atX: 10, y: 10)
      return Array(components.prefix(3))
    }
    if picture.hdr == nil {
      #expect(corner(image) == [0, 0, 0])
      #expect(corner(overlay) == [255, 0, 0])
    } else {
      func strip(_ bitmap: NSBitmapImageRep) -> [Int] {
        [1, 3, 5, 7].map { index in
          let x = file == "Peak.mp4" ? bitmap.pixelsWide / 64 : bitmap.pixelsWide * index / 8
          let y = file == "Peak.mp4" ? bitmap.pixelsHigh * (8 - index) / 8 : bitmap.pixelsHigh / 64
          var components = [Int](repeating: 0, count: bitmap.samplesPerPixel)
          bitmap.getPixel(&components, atX: x, y: y)
          return components[0]
        }
      }
      let levels = strip(image)
      // Subtitle white and the reference patch represent the same graphics white.
      for component in corner(overlay) {
        #expect(abs(component - levels[2]) <= 3)
      }
      let preview = try #require(picture.preview())
      let reference = strip(NSBitmapImageRep(cgImage: preview))
      // Allow a few sRGB codes for independent sampling and half-float conversion.
      for (copied, thumbnail) in zip(levels, reference) {
        #expect(abs(copied - thumbnail) <= 4)
      }
      #expect(levels[0] < 8 && levels[0] < levels[1])
      #expect(levels[1] < levels[2] && levels[2] < levels[3])
      #expect(
        SpatialScaler.Configuration(
          picture: picture, output: VideoOutput(picture), target: CGSize(width: 3840, height: 2160))
          == nil)
    }
  }

  private func caption(tint: SIMD4<Float>) -> SubtitleTile {
    SubtitleTile(
      width: 1, height: 1, bounds: CGRect(x: 0, y: 0, width: 0.1, height: 0.1),
      pixels: SubtitlePixels(Data([255])), tint: tint)
  }

  @Test func captionedCopyMatchesFullFrameLayout() async throws {
    let (info, picture) = try await TestMedia.firstPicture("Orbit.mp4")
    let track = try await SubtitleTrack.load(.external(TestMedia.url("caption.srt")), for: info)
    let full = try #require(try track.tiles(at: 2000, size: picture.displaySize, picture: picture))
    let viewport = CGRect(x: 0.1, y: 0.2, width: 0.4, height: 0.6)
    let cropped = try #require(
      try track.tiles(
        at: 2000, size: picture.displaySize, picture: picture,
        viewport: viewport, bottomInset: 0.25))
    #expect(cropped.map(\.bounds) != full.map(\.bounds))
    let renderer = try VideoRenderer()
    func copy(_ subtitles: RenderedFrame.Subtitles) async throws -> Data {
      try await RenderedFrame(
        renderer: renderer, picture: picture, subtitles: subtitles, quality: .standard
      )
      .png(includingSubtitles: true)
    }
    let script = try #require(track.captions)
    let result = try await copy(.captions(script, at: 2000))
    let reference = try await copy(.tiles(full))
    // Compare decoded pixels, independent of PNG compression and metadata.
    func pixels(_ data: Data) throws -> Data {
      let image = try #require(NSBitmapImageRep(data: data)?.cgImage)
      return try #require(image.dataProvider?.data) as Data
    }
    #expect(try pixels(result) == pixels(reference))
    #expect(
      try track.tiles(at: 2000, size: picture.displaySize, picture: picture, viewport: viewport)
        == nil)
  }

  @Test func reconstructsAndIntegratesEdges() async throws {
    // Transit's neutral strip has a sharp signal change at each quarter.
    let (_, picture) = try await TestMedia.firstPicture("Transit.mkv")
    let renderer = try VideoRenderer()
    let output = VideoOutput(picture)
    let pipelines = try await renderer.compiler.pipelines(for: output)
    func red(_ quality: VideoQuality, width: Int, x: Int) async throws -> Float {
      let descriptor = MTLTextureDescriptor.texture2DDescriptor(
        pixelFormat: output.format, width: width, height: width * 9 / 16, mipmapped: false)
      descriptor.storageMode = .shared
      descriptor.usage = .renderTarget
      let target = try #require(renderer.device.makeTexture(descriptor: descriptor))
      try await renderer.render(
        picture, pipelines: pipelines, quality: quality, subtitles: [], target: target)
      var pixel = SIMD4<Float16>()
      target.getBytes(&pixel, bytesPerRow: 8, from: MTLRegionMake2D(x, 2, 1, 1), mipmapLevel: 0)
      return Float(pixel.x)
    }
    // Just before graphics white, cubic interpolation preserves a steeper edge.
    let linear = try await red(.standard, width: 3840, x: 1919)
    let cubic = try await red(.high, width: 3840, x: 1919)
    #expect(cubic > 0 && cubic < linear - 0.01)
    // At 321 pixels, the last transition lies three quarters across pixel 240.
    // Its center misses the highlight but its footprint includes a quarter of it.
    let center = try await red(.standard, width: 321, x: 240)
    let average = try await red(.high, width: 321, x: 240)
    #expect(abs(center - 1) < 0.04)
    #expect(average > center + 0.1 && average < 2)
  }

  @Test func compositesSubtitlesAfterScaling() async throws {
    let (_, picture) = try await TestMedia.firstPicture("Orbit.mp4")
    let renderer = try VideoRenderer()
    let output = VideoOutput(picture)
    let pipelines = try await renderer.compiler.pipelines(for: output)
    let size = try #require(
      SpatialScaler.Configuration(
        picture: picture, output: output, target: CGSize(width: 2560, height: 1440)))
    let scaler = try await renderer.compiler.makeScaler(size)
    if MTLFXSpatialScalerDescriptor.supportsMetal4FX(renderer.device) { #expect(scaler != nil) }
    let descriptor = MTLTextureDescriptor.texture2DDescriptor(
      pixelFormat: output.format, width: 2560, height: 1440, mipmapped: false)
    descriptor.storageMode = .shared
    descriptor.usage = [.renderTarget]
    @MainActor func sample(_ tiles: [SubtitleTile]) async throws -> [UInt8] {
      let target = try #require(renderer.device.makeTexture(descriptor: descriptor))
      try await renderer.render(
        picture, pipelines: pipelines, quality: .metalFX, scaler: scaler, subtitles: tiles,
        target: target)
      var bytes = [UInt8](repeating: 0, count: 4)
      target.getBytes(&bytes, bytesPerRow: 4, from: MTLRegionMake2D(10, 10, 1, 1), mipmapLevel: 0)
      return bytes
    }
    let bare = Task { @MainActor in try await sample([]) }
    let withCaption = try await sample([caption(tint: [1, 0, 0, 1])])
    let original = try await bare.value
    #expect(original.last == 255)
    #expect(withCaption == [0, 0, 255, 255])
    #expect(try await sample([]) == original)
  }
}
