// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import CoreImage
import CoreMedia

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

  struct Thumbnail: Sendable {
    let image: CGImage
    let interval: CMTimeRange
    var cost: Int { image.bytesPerRow * image.height }
  }

  // A few dozen small thumbnails fit here. Lookup uses the actual presentation
  // interval, so hovering within a held frame doesn't seek its GOP again.
  private var cache: [Thumbnail] = []
  private var cachedBytes = 0
  private var cursor: VideoCursor?
  private var idleDeadline = ContinuousClock.now
  private var releaseTask: Task<Void, Never>?

  private func videoCursor(for info: MediaInfo) throws -> VideoCursor? {
    try Task.checkCancellation()
    guard let track = info.videoTrack else { return nil }
    idleDeadline = .now + .seconds(10)
    if let cursor { return cursor }
    let cursor = try VideoCursor(MediaInput(info.url), track: track, origin: info.origin)
    self.cursor = cursor
    // One timer per cursor. Continuous scrubbing only moves the deadline.
    releaseTask = Task {
      while idleDeadline > .now {
        do { try await Task.sleep(until: idleDeadline, clock: .continuous) } catch { return }
      }
      if !Task.isCancelled { self.cursor = nil }
    }
    return cursor
  }

  func adjacentTime(in info: MediaInfo, to time: CMTime, direction: FrameStep) throws -> CMTime? {
    if direction == .previous && time <= .zero { return nil }
    guard let cursor = try videoCursor(for: info) else { return nil }
    return try cursor.adjacentTime(to: time, direction: direction)
  }

  private func cachedThumbnail(at time: CMTime, end: CMTime) -> Thumbnail? {
    guard let index = cache.lastIndex(where: { $0.interval.covers(time, mediaEnd: end) })
    else { return nil }
    if index != cache.count - 1 {
      let hit = cache.remove(at: index)
      cache.append(hit)
    }
    return cache.last
  }

  func thumbnail(in info: MediaInfo, at time: CMTime, precise: Bool) throws -> Thumbnail? {
    try Task.checkCancellation()
    let end = info.duration
    if let hit = cachedThumbnail(at: time, end: end) { return hit }
    guard let cursor = try videoCursor(for: info),
      let picture = try cursor.preview(at: time, precise: precise)
    else { return nil }
    try Task.checkCancellation()
    let interval = CMTimeRange(start: picture.time, duration: picture.duration)
    // At EOF even a quick preview must respect the start of an audio-only tail.
    if !interval.covers(time, mediaEnd: end) {
      guard !precise && cursor.hasLookahead else { return nil }
      // Backtracking within a long GOP can produce the same coarse picture again.
      if let hit = cachedThumbnail(at: picture.time, end: end) { return hit }
    }
    guard let image = picture.preview() else { return nil }
    // A coarse result is exact for its own interval, even if the pointer is farther ahead.
    let thumbnail = Thumbnail(image: image, interval: interval)
    cache.append(thumbnail)
    cachedBytes += thumbnail.cost
    while cachedBytes > 16 * 1024 * 1024 { cachedBytes -= cache.removeFirst().cost }
    return thumbnail
  }

  func close() {
    releaseTask?.cancel()
    cache.removeAll()
    cachedBytes = 0
    cursor = nil
  }
}

extension VideoPicture {
  func preview() -> CGImage? {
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
          guard let mapped = frame.toneMappedToSDR() else { return nil }
          frame = mapped
        } else {
          frame = CIImage(cvPixelBuffer: pixels, options: [.toneMapHDRtoSDR: true])
        }
      }
      frame = frame.cropped(to: crop).transformed(by: matrix)
      return CIContext.videoStills.createCGImage(
        frame, from: frame.extent, format: .RGBA8,
        colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!)
    }
  }
}
