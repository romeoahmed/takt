// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import SwiftUI

enum VideoScale: String, CaseIterable {
  case fit = "Fit"
  case fill = "Fill"
  case actual = "Actual Size"
}

@MainActor @Observable
final class WindowPresentation {
  weak var host: NSWindow?
  var inspector = false
  var fullScreen = false
  var floating = false { didSet { updateLevel() } }
  var scale = VideoScale.fit {
    didSet {
      zoom = 1
      pan = .zero
    }
  }
  var zoom: CGFloat = 1
  var pan = CGSize.zero
  var canvasSize = CGSize.zero
  private var savedFrame: NSRect?
  private static weak var systemUIOwner: WindowPresentation?
  var borderless: Bool { savedFrame != nil }
  var isExpanded: Bool { fullScreen || borderless }

  func videoSize(_ display: CGSize, in bounds: CGSize, backingScale: CGFloat) -> CGSize {
    let x = bounds.width / display.width
    let y = bounds.height / display.height
    let ratio =
      switch scale {
      case .fit: min(x, y)
      case .fill: max(x, y)
      case .actual: 1 / backingScale
      }
    return CGSize(width: display.width * ratio * zoom, height: display.height * ratio * zoom)
  }

  static let minimumCanvas = CGSize(width: 340, height: 200)

  // Keep the current window center and reserve the measured sidebar and inspector widths.
  static func fittedFrame(
    video: CGSize, canvas: CGSize, frame: CGRect, minimum: CGSize, visible: CGRect
  ) -> CGRect {
    let extra = CGSize(
      width: max(0, frame.width - canvas.width), height: max(0, frame.height - canvas.height))
    let minWidth = max(minimum.width, minimumCanvas.width + extra.width)
    let minHeight = max(minimum.height, minimumCanvas.height + extra.height)
    let lower = max(
      (minWidth - extra.width) / video.width, (minHeight - extra.height) / video.height)
    let upper = min(
      (visible.width - extra.width) / video.width, (visible.height - extra.height) / video.height)
    let factor = min(max(1, lower), upper)
    // An extreme aspect ratio can require letterboxing at the window's minimum size.
    let width = min(visible.width, max(minWidth, (video.width * factor + extra.width).rounded()))
    let height = min(
      visible.height, max(minHeight, (video.height * factor + extra.height).rounded()))
    return CGRect(
      x: min(max(visible.minX, (frame.midX - width / 2).rounded()), visible.maxX - width),
      y: min(max(visible.minY, (frame.midY - height / 2).rounded()), visible.maxY - height),
      width: width, height: height)
  }

  func fitWindow(to size: CGSize, opening: Bool = false) {
    guard let host, let screen = host.screen, !isExpanded, !host.styleMask.contains(.fullScreen),
      !host.inLiveResize, canvasSize.width > 0, canvasSize.height > 0
    else { return }
    let natural = host.convertFromBacking(CGRect(origin: .zero, size: size)).size
    let frame = Self.fittedFrame(
      video: natural, canvas: canvasSize, frame: host.frame,
      minimum: host.minSize, visible: screen.visibleFrame)
    scale = .fit
    host.setFrame(
      frame, display: true,
      animate: !opening && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
  }

  func toggleFullScreen() {
    if borderless { toggleBorderless() } else { host?.toggleFullScreen(nil) }
  }

  // Keep the camera housing outside the image on displays with a top inset.
  static func desktopFrame(on screen: NSScreen) -> CGRect {
    var frame = screen.frame
    frame.size.height -= screen.safeAreaInsets.top
    return frame
  }

  func toggleBorderless() {
    guard let host, !fullScreen else { return }
    if let savedFrame {
      self.savedFrame = nil
      restoreSystemUI()
      host.styleMask.insert(.resizable)
      hideChrome(false)
      host.setFrame(host.constrainFrameRect(savedFrame, to: host.screen), display: true)
    } else if let screen = host.screen {
      savedFrame = host.frame
      host.styleMask.remove(.resizable)
      hideChrome(true)
      updateSystemUI()
      host.setFrame(Self.desktopFrame(on: screen), display: true)
    }
    host.makeKeyAndOrderFront(nil)
    updateLevel()
    updateSystemUI()
  }

  func updateLevel() { host?.level = floating && !fullScreen && !borderless ? .floating : .normal }

  // Presentation options apply to the whole app. Only the key player owns them.
  private static let hiddenUI: NSApplication.PresentationOptions = [
    .autoHideDock, .autoHideMenuBar,
  ]

  func updateSystemUI() {
    guard borderless, host?.isKeyWindow == true, NSApp.isActive else {
      restoreSystemUI()
      return
    }
    Self.systemUIOwner = self
    NSApp.presentationOptions.formUnion(Self.hiddenUI)
  }

  func restoreSystemUI() {
    guard Self.systemUIOwner === self else { return }
    Self.systemUIOwner = nil
    NSApp.presentationOptions.subtract(Self.hiddenUI)
  }

  func hideChrome(_ hidden: Bool) {
    guard let host, !fullScreen else { return }
    for kind in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
      host.standardWindowButton(kind)?.isHidden = hidden || borderless
    }
  }
}

struct WindowHost: NSViewRepresentable {
  let presentation: WindowPresentation
  final class Probe: NSView {
    weak var presentation: WindowPresentation?
    private var observations: [NotificationCenter.ObservationToken] = []

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      let center = NotificationCenter.default
      observations.removeAll()
      guard let window else {
        presentation?.restoreSystemUI()
        return
      }
      window.titlebarAppearsTransparent = true
      window.styleMask.insert(.fullSizeContentView)
      observations = [
        center.addObserver(of: window, for: .willEnterFullScreen) { [weak presentation] _ in
          if presentation?.borderless == true { presentation?.toggleBorderless() }
        },
        center.addObserver(of: window, for: .didEnterFullScreen) { [weak presentation] _ in
          presentation?.fullScreen = true
        },
        center.addObserver(of: window, for: .didExitFullScreen) { [weak presentation] _ in
          presentation?.fullScreen = false
        },
        center.addObserver(of: window, for: .didBecomeKey) { [weak presentation] _ in
          presentation?.updateSystemUI()
        },
        center.addObserver(of: window, for: .didResignKey) { [weak presentation] _ in
          presentation?.restoreSystemUI()
        },
        center.addObserver(of: NSApplication.shared, for: .didChangeScreenParameters) {
          [weak presentation, weak window] _ in
          if presentation?.borderless == true, let window, let screen = window.screen {
            window.setFrame(WindowPresentation.desktopFrame(on: screen), display: true)
          }
        },
      ]
      Task { @MainActor in
        guard self.window === window else { return }
        presentation?.host = window
        presentation?.fullScreen = window.styleMask.contains(.fullScreen)
      }
    }
  }
  func makeNSView(context: Context) -> Probe {
    let view = Probe()
    view.presentation = presentation
    return view
  }
  func updateNSView(_ view: Probe, context: Context) {}
}
