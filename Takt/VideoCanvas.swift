// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AVFoundation
import AppKit
import CoreVideo
import Metal
import QuartzCore
import SwiftUI

struct VideoCanvas: View {
  let player: Playback
  let window: PlayerWindow
  let size: CGSize
  let controlsHeight: CGFloat
  @Environment(\.displayScale) private var backing
  @GestureState private var magnification: CGFloat = 1
  @GestureState private var drag = CGSize.zero

  var body: some View {
    let display = window.presentation
    let base = display.videoSize(player.displaySize, in: size, backingScale: backing)
    let scale = min(4, max(0.25, display.zoom * magnification)) / display.zoom
    let width = max(1, base.width * scale)
    let height = max(1, base.height * scale)
    let visibleHeight = min(height, size.height)
    let overlap = max(0, controlsHeight - (size.height - visibleHeight) / 2)
    let dx = max(0, (width - size.width) / 2)
    let dy = max(0, (height - size.height) / 2)
    func clampedPan(_ drag: CGSize) -> CGSize {
      CGSize(
        width: min(dx, max(-dx, display.pan.width + drag.width)),
        height: min(dy, max(-dy, display.pan.height + drag.height)))
    }
    let pan = clampedPan(drag)
    let fraction = CGRect(
      x: (dx - pan.width) / width, y: (dy - pan.height) / height, width: min(1, size.width / width),
      height: min(1, size.height / height))
    return ZStack {
      Color.clear.accessibilityHidden(true)
      VideoView(
        playback: player, window: window, visibleRect: fraction,
        bottomInset: overlap / max(1, visibleHeight)
      )
      .frame(width: min(width, size.width), height: min(height, size.height))
    }
    .frame(width: size.width, height: size.height).clipped()
    .onChange(of: CGSize(width: dx, height: dy)) {
      if magnification == 1 { display.pan = clampedPan(.zero) }
    }
    .simultaneousGesture(
      WindowDragGesture(),
      isEnabled: dx == 0 && dy == 0 && !display.borderless && !display.fullScreen
    )
    .gesture(
      MagnifyGesture().updating($magnification) { value, state, _ in state = value.magnification }
        .onEnded { value in
          display.pan = clampedPan(.zero)
          display.zoom = min(4, max(0.25, display.zoom * value.magnification))
        }
    )
    .simultaneousGesture(
      DragGesture().updating($drag) { value, state, _ in state = value.translation }
        .onEnded { display.pan = clampedPan($0.translation) }, isEnabled: dx > 0 || dy > 0)
  }
}

private struct VideoView: NSViewRepresentable {
  let playback: Playback
  let window: PlayerWindow
  let visibleRect: CGRect
  let bottomInset: CGFloat

  func makeNSView(context: Context) -> VideoDisplay {
    let view = VideoDisplay()
    do { try view.connect(playback) } catch { Task { playback.fail(error) } }
    view.setAccessibilityElement(true)
    view.setAccessibilityRole(.image)
    view.setAccessibilityLabel("Video")
    view.setAccessibilityIdentifier("videoPicture")
    view.playerWindow = window
    return view
  }

  func updateNSView(_ view: VideoDisplay, context: Context) {
    // Observe picture changes only while paused so a completed seek wakes the display link.
    if !playback.isPlaying { _ = playback.picture }
    _ = playback.subtitleDelay
    playback.statistics?.surface = view.surface
    view.setSubtitles(playback.subtitleTrack)
    view.visibleRectFraction = visibleRect
    view.bottomInset = bottomInset
    view.wake()
  }

  static func dismantleNSView(_ view: VideoDisplay, coordinator: ()) { view.stop() }
}

@MainActor
final class VideoDisplay: NSView, @preconcurrency CAMetalDisplayLinkDelegate {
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

  fileprivate let surface = CAMetalLayer()
  private var link: CAMetalDisplayLink?
  private var renderer: VideoRenderer?
  private weak var playback: Playback?
  private var lastPicture: VideoPicture?
  private var subtitleTrack: SubtitleTrack?
  private var subtitleTiles: [SubtitleTile]?
  private var hdr: HDRPresentation?
  private var needsRedraw = true
  var bottomInset: CGFloat = 0 {
    didSet {
      if oldValue != bottomInset && subtitleTrack?.followsViewport == true { needsRedraw = true }
    }
  }
  var visibleRectFraction = CGRect(x: 0, y: 0, width: 1, height: 1) {
    didSet { if oldValue != visibleRectFraction { needsRedraw = true } }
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

  func setSubtitles(_ track: SubtitleTrack?) {
    guard track !== subtitleTrack else { return }
    subtitleTrack = track
    subtitleTiles = []
    needsRedraw = true
  }

  func wake() { link?.isPaused = false }
  func stop() { link?.invalidate() }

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

  func metalDisplayLink(_ link: CAMetalDisplayLink, needsUpdate update: CAMetalDisplayLink.Update) {
    guard visibleRectFraction.width > 0, visibleRectFraction.height > 0 else { return }
    guard let playback, let renderer, !renderer.isDrawing else { return }
    let host = CMTime(
      seconds: update.targetPresentationTimestamp, preferredTimescale: 1_000_000_000)
    let time = CMSyncConvertTime(
      host, from: CMClockGetHostTimeClock(), to: playback.synchronizer.timebase)
    playback.selectPicture(at: time)
    let picture = playback.picture
    do {
      if let picture, let subtitleTrack, time.isNumeric,
        surface.drawableSize.width > 0, surface.drawableSize.height > 0,
        let tiles = try subtitleTrack.tiles(
          at: playback.subtitleTime(at: time),
          size: CGSize(
            width: surface.drawableSize.width / visibleRectFraction.width,
            height: surface.drawableSize.height / visibleRectFraction.height), picture: picture,
          // Authored cues move with Metal's viewport. Only plain captions need new positions.
          refresh: subtitleTiles != nil || picture.hdr != lastPicture?.hdr
            || picture.isFullRange != lastPicture?.isFullRange
            || picture.matrix != lastPicture?.matrix
            || (needsRedraw && subtitleTrack.followsViewport),
          viewport: visibleRectFraction,
          bottomInset: bottomInset)
      {
        subtitleTiles = tiles
      }
      let newPicture = picture?.id != lastPicture?.id
      if needsRedraw || newPicture || subtitleTiles != nil {
        let format: MTLPixelFormat =
          picture?.hdr != nil || picture?.isTenBit == true ? .rgba16Float : .bgra8Unorm
        let colorSpace =
          picture?.hdr == nil
          ? picture?.image.colorSpace ?? CGColorSpace(name: CGColorSpace.itur_709)
          : CGColorSpace(name: CGColorSpace.extendedLinearITUR_2020)
        if hdr != picture?.hdr || surface.colorspace != colorSpace || surface.pixelFormat != format
        {
          hdr = picture?.hdr
          surface.wantsExtendedDynamicRangeContent = hdr != nil
          surface.edrMetadata = hdr?.metadata
          surface.colorspace = colorSpace
          surface.pixelFormat = format
          // The next drawable inherits the layer configuration.
          return
        }
        guard update.drawable.texture.pixelFormat == format else { return }
        if newPicture, let picture, let stats = playback.statistics, playback.synchronizer.rate > 0
        {
          let generation = stats.generation
          let expected = picture.time
          let clock = playback.synchronizer.timebase
          update.drawable.addPresentedHandler { drawable in
            let actual = drawable.presentedTime
            Task { @MainActor in
              stats.record(actual, time: expected, clock: clock, generation: generation)
            }
          }
        }
        try renderer.draw(
          picture, newPicture: newPicture, subtitles: subtitleTiles,
          drawable: update.drawable,
          layer: surface, visibleRect: visibleRectFraction
        ) {
          [weak playback] message in
          if let message { playback?.fail(PlaybackError(message)) }
        }
        needsRedraw = false
        lastPicture = picture
        subtitleTiles = nil
      }
    } catch { playback.fail(error) }
    link.isPaused = !playback.isPlaying
  }
}
