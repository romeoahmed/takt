// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AVFoundation
import AppKit
import CoreVideo
import Metal
import QuartzCore
import SwiftUI

struct VideoView: NSViewRepresentable {
  let playback: Playback

  func makeNSView(context: Context) -> VideoDisplay {
    let view = VideoDisplay()
    do { try view.connect(playback) } catch { Task { playback.fail(error) } }
    return view
  }

  func updateNSView(_ view: VideoDisplay, context: Context) {
    // Observe picture changes only while paused so a completed seek wakes the display link.
    if !playback.isPlaying { _ = playback.picture }
    view.setSubtitles(playback.subtitleTrack)
    view.wake()
  }

  static func dismantleNSView(_ view: VideoDisplay, coordinator: ()) { view.stop() }
}

@MainActor
final class VideoDisplay: NSView, @preconcurrency CAMetalDisplayLinkDelegate {
  private let surface = CAMetalLayer()
  private var link: CAMetalDisplayLink?
  private var renderer: VideoRenderer?
  private weak var playback: Playback?
  private var lastPicture: VideoPicture?
  private var subtitleTrack: SubtitleTrack?
  private var subtitleTiles: [SubtitleTile]?
  private var hdr: HDRPresentation?
  private var needsRedraw = true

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
    guard let playback, let renderer, !renderer.isDrawing else { return }
    let host = CMTime(
      seconds: update.targetPresentationTimestamp, preferredTimescale: 1_000_000_000)
    let time = CMSyncConvertTime(
      host, from: CMClockGetHostTimeClock(), to: playback.synchronizer.timebase)
    playback.selectPicture(at: time)
    let picture = playback.picture
    do {
      let colorChanged =
        picture?.hdr != lastPicture?.hdr || picture?.isFullRange != lastPicture?.isFullRange
        || picture?.matrix != lastPicture?.matrix
      if let picture, let subtitleTrack, time.isNumeric,
        surface.drawableSize.width > 0, surface.drawableSize.height > 0,
        let tiles = try subtitleTrack.tiles(
          at: time.convertScale(1000, method: .roundTowardZero).value,
          size: surface.drawableSize, picture: picture, refresh: colorChanged)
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
        try renderer.draw(
          picture, newPicture: newPicture, subtitles: subtitleTiles, on: update.drawable,
          layer: surface
        ) {
          [weak playback] message in
          playback?.fail(PlaybackError(message))
        }
        needsRedraw = false
        lastPicture = picture
        subtitleTiles = nil
      }
    } catch { playback.fail(error) }
    link.isPaused = !playback.isPlaying
  }
}
