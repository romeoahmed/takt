// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AVFoundation
import CoreImage.CIFilterBuiltins

extension CMTimeRange {
  // Presentation intervals are half-open. The slider's right endpoint shows the last frame.
  func covers(_ time: CMTime, mediaEnd: CMTime) -> Bool {
    containsTime(time) || (time == end && time == mediaEnd)
  }
}

/// One private video cursor. A request never seeks either playback cursor.
actor VideoPreview {
  private let executor = DispatchSerialQueue(label: "Takt.video-preview", qos: .utility)
  nonisolated var unownedExecutor: UnownedSerialExecutor { executor.asUnownedSerialExecutor() }

  private let reader = MediaReader(qos: .utility)
  struct Thumbnail: Sendable {
    let image: CGImage
    let interval: CMTimeRange
    let isExact: Bool
    var cost: Int { image.bytesPerRow * image.height }
  }

  // A few dozen small thumbnails fit here. Lookup uses the actual presentation
  // interval, so hovering within a held frame doesn't seek its GOP again.
  private var cache: [Thumbnail] = []
  private var cachedBytes = 0
  private static let context = CIContext(options: [.cacheIntermediates: false])
  private var releaseTask: Task<Void, Never>?

  private func prepare(_ info: MediaInfo) async throws {
    try Task.checkCancellation()
    try await reader.openVideo(for: info)
    releaseTask?.cancel()
    releaseTask = Task { [reader] in
      do { try await Task.sleep(for: .seconds(10)) } catch { return }
      await reader.close()
    }
  }

  func adjacentTime(in info: MediaInfo, to time: CMTime, direction: FrameStep) async throws
    -> CMTime?
  {
    if direction == .previous && time <= .zero { return nil }
    try await prepare(info)
    return try await reader.adjacentTime(to: time, direction: direction)
  }

  func thumbnail(in info: MediaInfo, at time: CMTime, precise: Bool) async throws -> Thumbnail? {
    try Task.checkCancellation()
    let end = info.duration
    if let index = cache.lastIndex(where: { $0.interval.covers(time, mediaEnd: end) }) {
      let hit = cache[index]
      if index != cache.count - 1 {
        cache.remove(at: index)
        cache.append(hit)
      }
      return hit
    }
    try await prepare(info)
    try Task.checkCancellation()
    guard let picture = try await reader.preview(at: time, precise: precise),
      picture.time <= time
    else { return nil }
    try Task.checkCancellation()
    let interval = CMTimeRange(start: picture.time, duration: picture.duration)
    let coversTarget = interval.covers(time, mediaEnd: end)
    if precise && !coversTarget { return nil }
    guard let image = picture.preview(using: Self.context) else { return nil }
    let thumbnail = Thumbnail(image: image, interval: interval, isExact: coversTarget)
    if coversTarget {
      cache.append(thumbnail)
      cachedBytes += thumbnail.cost
      while cachedBytes > 16 * 1024 * 1024 { cachedBytes -= cache.removeFirst().cost }
    }
    return thumbnail
  }

  func close() async {
    releaseTask?.cancel()
    cache.removeAll()
    cachedBytes = 0
    await reader.close()
  }
}

extension VideoPicture {
  func preview(using context: CIContext) -> CGImage? {
    let scale = min(1, 480 / max(displaySize.width, displaySize.height))
    // Core Image measures from the lower left. The display matrix uses a top-left origin.
    let crop = CGRect(
      x: aperture.minX, y: CGFloat(image.size.height) - aperture.maxY,
      width: aperture.width, height: aperture.height)
    let matrix = CGAffineTransform(scaleX: pixelAspect, y: -1)
      .concatenating(transform).concatenating(CGAffineTransform(scaleX: scale, y: -scale))
    return image.withUnsafeBuffer { pixels in
      var frame = CIImage(cvPixelBuffer: pixels)
      if hdr != nil {
        if frame.contentHeadroom > 1 {
          let map = CIFilter.systemToneMap()
          map.inputImage = frame
          map.displayHeadroom = 1
          map.preferredDynamicRange = .standard
          guard let mapped = map.outputImage else { return nil }
          frame = mapped
        } else {
          frame = CIImage(cvPixelBuffer: pixels, options: [.toneMapHDRtoSDR: true])
        }
      }
      frame = frame.cropped(to: crop).transformed(by: matrix)
      return context.createCGImage(
        frame, from: frame.extent, format: .RGBA8,
        colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!)
    }
  }
}
