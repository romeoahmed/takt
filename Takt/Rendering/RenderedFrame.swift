// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import CoreImage.CIFilterBuiltins
import Metal

extension CIContext {
  // Thumbnails and frame copies share the context, but never reuse a frame's intermediates.
  static let videoStills = CIContext(options: [.cacheIntermediates: false])
}

extension CIImage {
  func toneMappedToSDR() -> CIImage? {
    let map = CIFilter.systemToneMap()
    map.inputImage = self
    map.displayHeadroom = 1
    map.preferredDynamicRange = .standard
    return map.outputImage
  }
}

/// A copy refers to the submitted frame, even if playback advances while encoding the PNG.
@MainActor struct RenderedFrame {
  let renderer: VideoRenderer
  let picture: VideoPicture
  enum Subtitles {
    case tiles([SubtitleTile])
    case captions(CaptionScript, at: Int64)
  }

  let subtitles: Subtitles
  let quality: VideoQuality

  func png(includingSubtitles: Bool) async throws -> Data {
    let output = VideoOutput(picture)
    let pipelines = try await renderer.compiler.pipelines(for: output)
    try Task.checkCancellation()
    let size = picture.displaySize
    let descriptor = MTLTextureDescriptor.texture2DDescriptor(
      pixelFormat: output.format,
      width: max(1, Int(size.width.rounded())), height: max(1, Int(size.height.rounded())),
      mipmapped: false)
    descriptor.usage = [.renderTarget, .shaderRead]
    descriptor.storageMode = .private
    guard let target = renderer.device.makeTexture(descriptor: descriptor) else {
      throw PlaybackError.frameCopy("Could not allocate the frame image.")
    }
    // Exclude window zoom, MetalFX enlargement and any offset for the playback controls.
    let tiles: [SubtitleTile]
    switch includingSubtitles ? subtitles : .tiles([]) {
    case .tiles(let submitted): tiles = submitted
    case .captions(let script, let time):
      tiles = try await script.tiles(at: time, picture: picture)
    }
    try Task.checkCancellation()
    try await renderer.render(
      picture, pipelines: pipelines, quality: quality, subtitles: tiles, target: target)
    try Task.checkCancellation()
    guard let image = CIImage(mtlTexture: target, options: [.colorSpace: output.space]),
      let data = await Self.encode(image, hdr: output.hdr)
    else {
      throw PlaybackError.frameCopy("Could not encode the video frame.")
    }
    return data
  }

  @concurrent private static func encode(_ source: CIImage, hdr: HDRPresentation?) async -> Data? {
    var image = source.oriented(.downMirrored)
    if let hdr {
      // A Metal texture carries no headroom. Set it on the CIImage before system tone mapping.
      let peak: Float
      switch hdr {
      case .hlg: peak = 1000
      case .pq(let display, let light):
        if let light, light.maxCLL > 0 {
          peak = Float(light.maxCLL)
        } else if let display, display.maximum > 0 {
          peak = Float(display.maximum) / 10_000
        } else {
          peak = 1000
        }
      }
      image = image.settingContentHeadroom(max(1, peak / 203))
      guard let mapped = image.toneMappedToSDR() else { return nil }
      image = mapped
    }
    return CIContext.videoStills.pngRepresentation(
      of: image, format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!)
  }
}
