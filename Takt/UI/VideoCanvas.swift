// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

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
      VideoSurface(
        playback: player, window: window, viewport: fraction,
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
      isEnabled: dx == 0 && dy == 0 && !display.isExpanded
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

private struct VideoSurface: NSViewRepresentable {
  let playback: Playback
  let window: PlayerWindow
  let viewport: CGRect
  let bottomInset: CGFloat

  func makeNSView(context: Context) -> MetalVideoView {
    let view = MetalVideoView()
    do { try view.connect(playback) } catch { Task { playback.fail(error) } }
    view.setAccessibilityElement(true)
    view.setAccessibilityRole(.image)
    view.setAccessibilityLabel(String(localized: "Video"))
    view.setAccessibilityIdentifier("videoPicture")
    view.playerWindow = window
    return view
  }

  func updateNSView(_ view: MetalVideoView, context: Context) {
    // A stopped link needs a wakeup after a seek. Running video bypasses SwiftUI.
    if !playback.isPlaying || playback.isScrubbing { _ = playback.picture }
    _ = playback.subtitleDelay
    view.setStatistics(playback.statistics)
    view.quality = window.presentation.effectiveQuality
    view.isComparingOriginal = window.presentation.showsOriginal
    view.setSubtitles(playback.subtitleTrack)
    view.viewport = viewport
    view.bottomInset = bottomInset
    view.wake()
  }

  static func dismantleNSView(_ view: MetalVideoView, coordinator: ()) { view.stop() }
}
