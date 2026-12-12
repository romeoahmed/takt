// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import CoreMedia
import SwiftUI

extension Playback {
  var playPauseAction: (title: LocalizedStringResource, symbol: String) {
    if isFinished {
      ("Replay", "arrow.counterclockwise")
    } else if isPlaying {
      ("Pause", "pause.fill")
    } else {
      ("Play", "play.fill")
    }
  }
}

enum PlayerFocus { case canvas, play, timeline, volume }

struct PlayerView: View {
  let window: PlayerWindow
  let playback: Playback
  private var display: WindowPresentation { window.presentation }
  private var hasVideo: Bool { playback.info?.hasVideo == true }
  @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
  @Environment(\.colorScheme) private var colorScheme
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.controlActiveState) private var activeState
  @FocusState private var focus: PlayerFocus?
  @State private var isIdle = false
  @State private var lastActivity = ContinuousClock.now
  @State private var isHoveringControls = false
  @State private var pointerInside = false
  @State private var menuTracking = false
  @State private var controlsHeight: CGFloat = 0
  @State private var showsVolume = false

  private var showsControls: Bool {
    !hasVideo || playback.isFinished || !isIdle || isHoveringControls || menuTracking || showsVolume
      || playback.isScrubbing || (focus != nil && focus != .canvas) || voiceOver
  }

  private var hidesChrome: Bool {
    playback.isPlaying && !showsControls && window.sidebarVisibility == .detailOnly
      && !display.inspector
  }

  private var content: some View {
    GeometryReader { geometry in
      ZStack(alignment: .bottom) {
        canvas(size: geometry.size)
          .contentShape(Rectangle()).focusable().focusEffectDisabled()
          .focused($focus, equals: .canvas)
          .onTapGesture(count: 2) {
            guard hasVideo else { return }
            display.toggleFullScreen()
          }
          .onTapGesture {
            focus = .canvas
            revealControls()
          }
          .onKeyPress(phases: [.down, .repeat], action: keyPressed)
          .contextMenu { PlaybackContextMenu(window: window, player: playback) }
        // Remove the timeline's clock dependency while the player is idle.
        Group {
          if playback.info != nil && showsControls {
            PlaybackControls(
              window: window, player: playback, focus: $focus,
              showsVolume: $showsVolume
            )
            .environment(\.colorScheme, hasVideo ? .dark : colorScheme)
            .onHover {
              isHoveringControls = $0
              revealControls()
            }
            .transition(.opacity)
            .padding(.horizontal, 16).padding(.bottom, geometry.size.width > 900 ? 24 : 16)
            .frame(maxWidth: hasVideo ? 1000 : 580)
            .onGeometryChange(for: CGFloat.self) {
              $0.size.height
            } action: {
              controlsHeight = $0
            }
          }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: showsControls)
      }
      .frame(width: geometry.size.width, height: geometry.size.height)
      .overlay(alignment: .topLeading) {
        if let stats = playback.statistics {
          PlaybackHUD(player: playback, window: display.host, statistics: stats)
            .padding(16).padding(.top, 40)
        }
      }
      .overlay(alignment: .top) { feedback.padding(.top, 58) }
      .onGeometryChange(for: CGSize.self) {
        $0.size
      } action: {
        display.canvasSize = $0
      }
    }
    .background { if hasVideo { Color.black } }
    .ignoresSafeArea(.container, edges: hasVideo ? .top : [])
  }

  private var openingSize: CGSize? {
    guard window.shouldFitOnOpen, display.host != nil, display.canvasSize.width > 0 else {
      return nil
    }
    return playback.openingSize
  }

  private var interactiveContent: some View {
    content
      .onKeyPress(.escape) {
        if showsVolume {
          showsVolume = false
        } else if display.isExpanded {
          display.toggleFullScreen()
        } else {
          return .ignored
        }
        return .handled
      }
      .onContinuousHover { phase in
        if case .active = phase {
          pointerInside = true
          revealControls()
        } else {
          pointerInside = false
        }
      }
      .onReceive(NotificationCenter.default.publisher(for: NSMenu.didBeginTrackingNotification)) {
        _ in
        if display.host?.isKeyWindow == true { menuTracking = true }
      }
      .onReceive(NotificationCenter.default.publisher(for: NSMenu.didEndTrackingNotification)) {
        _ in
        if menuTracking {
          menuTracking = false
          revealControls()
        }
      }
      .defaultFocus($focus, .canvas)
      .onAppear { if window.sidebarVisibility == .detailOnly { focus = .canvas } }
      .onDisappear {
        window.hidesWindowChrome = false
      }
      // Only an explicit open sizes the window. Restoration, playlist navigation
      // and subsequent resolution changes preserve the user's layout.
      .onChange(of: openingSize, initial: true) { _, size in
        guard let size else { return }
        window.shouldFitOnOpen = false
        display.fitWindow(to: size, opening: true)
      }
      .onChange(of: playback.id) {
        showsVolume = false
        revealControls()
      }
      .onChange(of: playback.isPlaying) { revealControls() }
      .onChange(of: display.isExpanded) { revealControls() }
      .onChange(of: activeState) { revealControls() }
      .onChange(of: hidesChrome) { _, hidden in
        window.hidesWindowChrome = hidden
        if pointerInside && display.host?.isKeyWindow == true {
          NSCursor.setHiddenUntilMouseMoves(hidden)
        }
      }
      .task(id: hasVideo && !isIdle) {
        guard hasVideo && !isIdle else { return }
        while !Task.isCancelled {
          do {
            try await Task.sleep(until: lastActivity.advanced(by: .seconds(3)), clock: .continuous)
          } catch { return }
          if ContinuousClock.now - lastActivity >= .seconds(3) {
            isIdle = true
            return
          }
        }
      }
  }

  var body: some View {
    interactiveContent
      .onChange(of: playback.speed) {
        window.notify("\(playback.speed.formatted())×", symbol: "speedometer")
      }
      .onChange(of: playback.volume.level) {
        if !showsVolume {
          window.notify(
            playback.volume.isMuted
              ? "Muted" : playback.volume.level.formatted(.percent.precision(.fractionLength(0))),
            symbol: playback.volume.isMuted ? "speaker.slash.fill" : "speaker.wave.3.fill",
            level: playback.volume.level)
        }
      }
      .onChange(of: playback.subtitleSelection) {
        window.notify(playback.subtitleLabel, symbol: "captions.bubble")
      }
      .onChange(of: playback.info?.audioTrack?.id) { old, _ in
        if old != nil, let audio = playback.info?.audioTrack {
          window.notify(audio.label, symbol: "waveform")
        }
      }
      .onChange(of: display.zoom) {
        window.notify(
          Double(display.zoom).formatted(.percent.precision(.fractionLength(0))),
          symbol: "magnifyingglass")
      }
      .onChange(of: display.scale) { window.notify(display.scale.rawValue, symbol: "aspectratio") }
  }

  @ViewBuilder private var feedback: some View {
    if let notice = window.notice {
      HStack(spacing: 8) {
        Image(systemName: notice.symbol, variableValue: notice.level.map(Double.init))
        if let level = notice.level {
          ProgressView(value: level).progressViewStyle(.linear).frame(width: 78)
            .tint(.primary).accessibilityHidden(true)
        }
        Text(notice.text)
      }
      .font(.callout.weight(.medium)).lineLimit(2)
      .padding(.horizontal, 16).padding(.vertical, 10)
      .glassEffect(hasVideo ? .videoControls : .regular, in: .capsule)
      .environment(\.colorScheme, hasVideo ? .dark : colorScheme)
      .allowsHitTesting(false)
      .task(id: notice.id) {
        do {
          try await Task.sleep(for: .milliseconds(notice.text.count > 25 ? 2200 : 1050))
        } catch { return }
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.15)) { window.notice = nil }
      }
    }
  }

  @ViewBuilder private func canvas(size: CGSize) -> some View {
    ZStack {
      if let info = playback.info {
        if info.hasVideo {
          VideoCanvas(
            player: playback, window: window, size: size,
            controlsHeight: showsControls ? controlsHeight : 0
          )
          .id(playback.id)
        } else {
          AudioCanvas(title: info.title ?? window.title, byline: info.byline, artwork: info.artwork)
            .padding(.bottom, controlsHeight)
        }
      } else {
        ProgressView("Opening file…")
      }
    }.frame(width: size.width, height: size.height)
  }

  private func keyPressed(_ press: KeyPress) -> KeyPress.Result {
    guard focus == .canvas, press.modifiers.intersection([.command, .option, .control]).isEmpty
    else { return .ignored }
    let delta: Double = press.modifiers.contains(.shift) ? 30 : 5
    switch press.key {
    case .tab where !showsControls:
      revealControls()
      focus = .play
    case .space: window.togglePlayPause()
    case .leftArrow: window.skip(by: -delta)
    case .rightArrow: window.skip(by: delta)
    case .upArrow, .downArrow:
      guard playback.info?.hasAudio == true else { return .ignored }
      playback.volume.level = min(
        1, max(0, playback.volume.level + (press.key == .upArrow ? 0.05 : -0.05)))
    case "m":
      guard playback.info?.hasAudio == true else { return .ignored }
      playback.volume.isMuted.toggle()
    case "[", "]":
      let steps = Playback.speeds
      if let index = steps.firstIndex(of: playback.speed) {
        playback.speed = steps[min(steps.count - 1, max(0, index + (press.key == "[" ? -1 : 1)))]
      }
    case "\\": playback.speed = 1
    case ".", ",": window.step(press.key == "." ? .next : .previous)
    case "a":
      if let info = playback.info,
        let index = info.audioTracks.firstIndex(where: { $0.id == info.audioTrack?.id })
      {
        playback.selectAudio(info.audioTracks[(index + 1) % info.audioTracks.count].id)
      }
    case "s":
      let options = (playback.info?.subtitleTracks ?? []).map { SubtitleSelection.embedded($0.id) }
      let next =
        playback.subtitleSelection.flatMap { options.firstIndex(of: $0) }.map { $0 + 1 } ?? 0
      playback.selectSubtitle(next < options.count ? options[next] : nil)
    default: return .ignored
    }
    return .handled
  }

  private func revealControls() {
    lastActivity = .now
    isIdle = false
  }
}
