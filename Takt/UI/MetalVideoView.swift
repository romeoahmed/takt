// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AVFoundation
import AppKit
import Metal
import QuartzCore

@MainActor
final class MetalVideoView: NSView, @preconcurrency CAMetalDisplayLinkDelegate {
  weak var playerWindow: PlayerWindow?

  override func scrollWheel(with event: NSEvent) {
    guard let playerWindow, let playback, event.momentumPhase.isEmpty else { return }
    if event.phase.contains(.cancelled) {
      playback.cancelScrub()
      return
    }
    guard playback.isScrubbing || abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY) else {
      super.scrollWheel(with: event)
      return
    }
    let delta = Double(event.scrollingDeltaX) * (event.hasPreciseScrollingDeltas ? 0.04 : 1)
    let target = (playback.scrubPosition ?? playback.currentTime.seconds) - delta
    if event.phase.contains(.ended) || event.phase.isEmpty {
      playerWindow.seek(to: target)
    } else {
      playerWindow.scrub(to: target)
    }
  }

  private let surface = CAMetalLayer()
  private var link: CAMetalDisplayLink?
  private var renderer: VideoRenderer?
  private weak var playback: Playback?
  private var subtitleTrack: SubtitleTrack?
  private var subtitleTiles: [SubtitleTile] = []
  private weak var statistics: PlaybackStatistics?
  private var needsSubtitleRefresh = true
  private var output: VideoOutput?
  private var pipelines: VideoPipelines?
  private var compilation: Task<Void, Never>?
  private var scalerTask: Task<Void, Never>?
  private var scalerConfiguration: SpatialScaler.Configuration?
  private var scaler: SpatialScaler?
  var isComparingOriginal = false {
    didSet { if oldValue != isComparingOriginal { needsRedraw = true } }
  }
  var quality = VideoQuality.standard {
    didSet { if oldValue != quality { needsRedraw = true } }
  }
  private var needsRedraw = true
  var bottomInset: CGFloat = 0 {
    didSet {
      if oldValue != bottomInset && subtitleTrack?.captions != nil { needsRedraw = true }
    }
  }
  var viewport = CGRect(x: 0, y: 0, width: 1, height: 1) {
    didSet { if oldValue != viewport { needsRedraw = true } }
  }

  func connect(_ playback: Playback) throws {
    self.playback = playback
    let renderer = try VideoRenderer()
    self.renderer = renderer
    surface.device = renderer.device
    surface.pixelFormat = .bgra8Unorm
    surface.colorspace = CGColorSpace(name: CGColorSpace.itur_709)
    layer = surface
    wantsLayer = true
    let link = CAMetalDisplayLink(metalLayer: surface)
    self.link = link
    link.delegate = self
    link.add(to: .main, forMode: .common)
  }

  func setStatistics(_ stats: PlaybackStatistics?) {
    guard statistics !== stats else { return }
    statistics = stats
    stats?.surface = surface
    if stats != nil { needsRedraw = true }
  }

  func setSubtitles(_ track: SubtitleTrack?) {
    guard track !== subtitleTrack else { return }
    subtitleTrack = track
    needsSubtitleRefresh = true
    subtitleTiles = []
    needsRedraw = true
  }

  func wake() { link?.isPaused = false }

  func stop() {
    playback?.submittedFrame = nil
    compilation?.cancel()
    scalerTask?.cancel()
    link?.invalidate()
  }

  private func configure(_ output: VideoOutput, compiler: VideoCompiler) {
    let previous = self.output
    self.output = output
    surface.wantsExtendedDynamicRangeContent = output.hdr != nil
    surface.edrMetadata = output.hdr?.metadata
    surface.colorspace = output.space
    surface.pixelFormat = output.format
    // A metadata change alone needs a new drawable but can use the same pipeline.
    guard previous?.format != output.format || previous?.hdr?.transfer != output.hdr?.transfer
    else { return }
    pipelines = nil
    compilation?.cancel()
    compilation = Task { [weak self] in
      do {
        let pipelines = try await compiler.pipelines(for: output)
        guard !Task.isCancelled else { return }
        self?.pipelines = pipelines
        self?.wake()
      } catch {
        if !Task.isCancelled { self?.playback?.fail(error) }
      }
    }
  }

  private func updateScaler(_ picture: VideoPicture?, compiler: VideoCompiler) {
    let requested: SpatialScaler.Configuration?
    if quality == .metalFX, let picture, let output {
      requested = SpatialScaler.Configuration(
        picture: picture, output: output, target: surface.drawableSize)
    } else {
      requested = nil
    }
    guard requested != scalerConfiguration else { return }
    scalerConfiguration = requested
    scalerTask?.cancel()
    scaler = nil
    guard let requested else { return }
    // Render directly while the window is resizing or the effect is loading.
    scalerTask = Task { [weak self] in
      do { try await Task.sleep(for: .milliseconds(120)) } catch { return }
      guard let scaler = try? await compiler.makeScaler(requested),
        !Task.isCancelled
      else { return }
      self?.scaler = scaler
      self?.needsRedraw = true
      self?.wake()
    }
  }

  override func accessibilityFrame() -> NSRect {
    window?.convertToScreen(convert(bounds, to: nil)) ?? .zero
  }

  override func layout() {
    super.layout()
    let size = convertToBacking(bounds).size
    if size.width > 0 && size.height > 0 && size != surface.drawableSize {
      surface.drawableSize = size
      needsRedraw = true
      wake()
    }
  }

  override func viewDidChangeBackingProperties() {
    super.viewDidChangeBackingProperties()
    needsLayout = true
  }

  private func updateSubtitles(at time: Int64, for picture: VideoPicture?, previous: VideoPicture?)
    throws
  {
    let size = surface.drawableSize
    guard let picture, let subtitleTrack, size.width > 0, size.height > 0 else { return }
    // Authored coordinates move with the viewport. Plain captions stay inside its visible area.
    let refresh =
      needsSubtitleRefresh || picture.hdr != previous?.hdr
      || picture.isFullRange != previous?.isFullRange || picture.matrix != previous?.matrix
      || (needsRedraw && subtitleTrack.captions != nil)
    if let tiles = try subtitleTrack.tiles(
      at: time,
      size: CGSize(width: size.width / viewport.width, height: size.height / viewport.height),
      picture: picture, refresh: refresh, viewport: viewport, bottomInset: bottomInset)
    {
      subtitleTiles = tiles
      needsRedraw = true
    }
  }

  func metalDisplayLink(_ link: CAMetalDisplayLink, needsUpdate update: CAMetalDisplayLink.Update) {
    guard viewport.width > 0, viewport.height > 0 else { return }
    guard let playback, let renderer else { return }
    let time = playback.presentationTime(at: update.targetPresentationTimestamp)
    playback.selectPicture(at: time)
    // Both libass and bitmap tracks advance incremental state. Read them only once a draw can proceed.
    guard renderer.hasCapacity else { return }
    let picture = playback.picture
    let lastPicture = playback.submittedFrame?.picture
    let newPicture = picture?.id != lastPicture?.id
    if newPicture || needsRedraw || output == nil {
      let next = VideoOutput(picture)
      if output != next {
        needsRedraw = true
        configure(next, compiler: renderer.compiler)
        return
      }
    }
    guard let pipelines, update.drawable.texture.pixelFormat == surface.pixelFormat else { return }
    // Keep the prepared scaler across a temporary comparison, including on a paused frame.
    if (needsRedraw || newPicture) && !isComparingOriginal {
      updateScaler(picture, compiler: renderer.compiler)
    }
    defer { link.isPaused = !playback.isPlaying || playback.isScrubbing }
    do {
      let subtitleTime =
        subtitleTrack != nil && time.isNumeric ? playback.subtitleTime(at: time) : nil
      if let subtitleTime {
        try updateSubtitles(at: subtitleTime, for: picture, previous: lastPicture)
      }
      guard needsRedraw || newPicture else { return }
      let stats = statistics
      if newPicture, let picture, let stats, playback.synchronizer.rate > 0 {
        stats.track(
          update.drawable, pictureTime: picture.time, clock: playback.synchronizer.timebase)
      }
      let generation = stats?.generation
      let activeQuality: VideoQuality = quality == .metalFX && scaler == nil ? .high : quality
      stats?.quality = activeQuality
      let effect = quality == .metalFX ? scaler : nil
      try renderer.draw(
        picture, pipelines: pipelines, quality: activeQuality, scaler: effect,
        subtitles: subtitleTiles,
        target: update.drawable.texture, drawable: update.drawable,
        viewport: viewport, measureGPUTime: stats != nil
      ) {
        [weak self, weak playback] error, milliseconds in
        guard let error else {
          if let stats, generation == stats.generation, milliseconds > 0 {
            stats.gpuMilliseconds = milliseconds
          }
          return
        }
        guard let effect else {
          playback?.fail(error)
          return
        }
        // Fall back to High Quality only if this is still the failed scaler.
        if self?.scaler === effect {
          self?.scaler = nil
          self?.needsRedraw = true
          self?.wake()
        }
      }
      needsRedraw = false
      needsSubtitleRefresh = false
      playback.submittedFrame = picture.map {
        let subtitles: RenderedFrame.Subtitles
        if let captions = subtitleTrack?.captions, let subtitleTime {
          subtitles = .captions(captions, at: subtitleTime)
        } else {
          subtitles = .tiles(subtitleTiles)
        }
        return RenderedFrame(
          renderer: renderer, picture: $0, subtitles: subtitles, quality: activeQuality)
      }
    } catch { playback.fail(error) }
  }
}
