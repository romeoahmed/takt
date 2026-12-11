// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import CoreMedia
import SwiftUI

func mediaTimeLabel(_ seconds: Double) -> String {
  guard seconds.isFinite else { return "—" }
  return Duration.seconds(seconds.rounded(.down)).formatted(
    .time(pattern: seconds >= 3600 ? .hourMinuteSecond : .minuteSecond))
}

func spokenMediaTime(_ seconds: Double) -> String {
  guard seconds.isFinite else { return String(localized: "Unknown") }
  return Duration.seconds(seconds.rounded(.down)).formatted(
    .units(allowed: [.hours, .minutes, .seconds], width: .wide))
}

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

private enum PlayerFocus { case canvas, play, timeline, volume }

struct PlayerView: View {
  let window: PlayerWindow
  let playback: Playback
  private var hasVideo: Bool { playback.info?.hasVideo == true }
  @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
  @Environment(\.colorScheme) private var colorScheme
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @FocusState private var focus: PlayerFocus?
  @State private var isIdle = false
  @State private var lastActivity = ContinuousClock.now
  @State private var isHoveringControls = false
  @State private var isMenuTracking = false
  @State private var showsVolume = false
  @State private var scrubPosition: Double?

  private var showsControls: Bool {
    !hasVideo || !playback.isPlaying || !isIdle || isHoveringControls || isMenuTracking
      || showsVolume
      || scrubPosition != nil || (focus != nil && focus != .canvas) || voiceOver
  }

  var body: some View {
    ZStack(alignment: .bottom) {
      canvas
        .contentShape(Rectangle())
        .focusable()
        .focusEffectDisabled()
        .focused($focus, equals: .canvas)
        .onTapGesture {
          focus = .canvas
          revealControls()
        }
        .onKeyPress(.tab) {
          guard !showsControls else { return .ignored }
          revealControls()
          focus = .play
          return .handled
        }
        .onKeyPress(.space) {
          window.togglePlayPause()
          revealControls()
          return .handled
        }
        .onKeyPress(.leftArrow) {
          window.skip(by: -5)
          revealControls()
          return .handled
        }
        .onKeyPress(.rightArrow) {
          window.skip(by: 5)
          revealControls()
          return .handled
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background { if hasVideo { Color.black } }

      if playback.info != nil {
        TransportBar(
          window: window, playback: playback, focus: $focus, scrubPosition: $scrubPosition,
          showsVolume: $showsVolume
        )
        .padding(.horizontal, 14).padding(.vertical, 8)
        .glassEffect(hasVideo ? .regular.tint(.black.opacity(0.7)) : .regular, in: .capsule)
        .environment(\.colorScheme, hasVideo ? .dark : colorScheme)
        .onHover {
          isHoveringControls = $0
          revealControls()
        }
        .opacity(showsControls ? 1 : 0)
        .allowsHitTesting(showsControls)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: showsControls)
        .padding(12).frame(maxWidth: hasVideo ? 680 : 540)
      }
    }
    .onKeyPress(.escape) {
      if showsVolume {
        showsVolume = false
        return .handled
      }
      guard focus == .canvas, let window = NSApp.keyWindow, window.styleMask.contains(.fullScreen)
      else { return .ignored }
      window.toggleFullScreen(nil)
      return .handled
    }
    .onContinuousHover { if case .active = $0 { revealControls() } }
    .onReceive(NotificationCenter.default.publisher(for: NSMenu.didBeginTrackingNotification)) {
      _ in isMenuTracking = true
    }
    .onReceive(NotificationCenter.default.publisher(for: NSMenu.didEndTrackingNotification)) { _ in
      isMenuTracking = false
      revealControls()
    }
    .defaultFocus($focus, .canvas)
    .onAppear { if window.sidebarVisibility == .detailOnly { focus = .canvas } }
    .onChange(of: playback.id) {
      scrubPosition = nil
      showsVolume = false
      revealControls()
    }
    .onChange(of: playback.isPlaying) { revealControls() }
    .task(id: playback.isPlaying && hasVideo && !isIdle) {
      guard playback.isPlaying && hasVideo && !isIdle else { return }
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

  private var canvas: some View {
    // Keep one focus target as a selection moves from loading to audio or video.
    ZStack {
      if playback.info == nil {
        ProgressView("Opening file…")
      } else if hasVideo {
        PictureView(playback: playback)
          .id(playback.id)
          .aspectRatio(playback.displaySize, contentMode: .fit)
          .accessibilityElement(children: .ignore)
          .accessibilityLabel("Video")
          .accessibilityIdentifier("videoPicture")
      } else {
        AudioDetails(title: window.title, cover: window.cover)
          .frame(maxWidth: 540).padding(.bottom, 60)
          .frame(maxWidth: .infinity, maxHeight: .infinity)
      }
    }
  }

  private func revealControls() {
    lastActivity = .now
    isIdle = false
  }
}

private struct AudioDetails: View {
  let title: String
  let cover: NSImage?

  var body: some View {
    VStack(spacing: 10) {
      Group {
        if let cover {
          Image(nsImage: cover).resizable().scaledToFit().frame(maxHeight: 140)
        } else {
          Image(systemName: "waveform").font(.largeTitle).foregroundStyle(.secondary)
        }
      }.accessibilityHidden(true)
      Text(title).font(.title3).multilineTextAlignment(.center).lineLimit(2)
    }
  }
}

#Preview("Audio without artwork", traits: .fixedLayout(width: 340, height: 200)) {
  AudioDetails(
    title: "Piano Concerto No. 3 in D Minor, Op. 30 — I. Allegro ma non tanto.m4a", cover: nil)
}

private struct TransportBar: View {
  let window: PlayerWindow
  @Bindable var playback: Playback
  @FocusState.Binding var focus: PlayerFocus?
  @Binding var scrubPosition: Double?
  @Binding var showsVolume: Bool

  var body: some View {
    let end = playback.duration.seconds
    let range = 0...max(0.001, end)
    let current = min(max(0, scrubPosition ?? playback.position.seconds), range.upperBound)
    return HStack(spacing: 10) {
      iconButton(
        playback.playPauseAction.title, systemImage: playback.playPauseAction.symbol
      ) {
        window.togglePlayPause()
      }
      .focused($focus, equals: .play)
      timeLabel("Elapsed time", seconds: current)
        .accessibilityIdentifier("elapsedTime")
      Slider(
        value: Binding(
          get: { current },
          set: { value in
            // A drag seeks on release. Keyboard adjustments arrive as individual values.
            if scrubPosition != nil { scrubPosition = value } else { window.seek(to: value) }
          }), in: range
      ) {
        Text("Playback position")
      } onEditingChanged: { editing in
        if editing {
          scrubPosition = current
        } else if let target = scrubPosition {
          scrubPosition = nil
          window.seek(to: target)
        }
      }
      .labelsHidden()
      .focused($focus, equals: .timeline)
      .accessibilityValue(spokenMediaTime(current))
      .accessibilityAdjustableAction { direction in
        switch direction {
        case .increment: window.skip(by: 5)
        case .decrement: window.skip(by: -5)
        @unknown default: break
        }
      }
      .accessibilityIdentifier("playbackPosition")
      timeLabel("Duration", seconds: end)
      if playback.info?.hasAudio == true {
        let speaker = playback.volume.isMuted ? "speaker.slash.fill" : "speaker.wave.3.fill"
        let level = Double(playback.volume.level)
        iconButton("Volume", systemImage: speaker, variableValue: level) {
          showsVolume.toggle()
        }.focused($focus, equals: .volume)
          .popover(isPresented: $showsVolume) {
            HStack {
              iconButton(
                playback.volume.isMuted ? "Unmute" : "Mute", systemImage: speaker,
                variableValue: level
              ) {
                playback.volume.isMuted.toggle()
              }
              Slider(value: $playback.volume.level, in: 0...1) { Text("Volume") }.labelsHidden()
            }.padding().frame(width: 190)
          }
      }
    }
    .labelStyle(.iconOnly).buttonStyle(.borderless).monospacedDigit()
  }

  private func timeLabel(_ label: LocalizedStringResource, seconds: Double) -> some View {
    Text(mediaTimeLabel(seconds))
      .fontWeight(.medium)
      .accessibilityLabel(Text(label)).accessibilityValue(spokenMediaTime(seconds))
  }

  private func iconButton(
    _ title: LocalizedStringResource, systemImage: String, variableValue: Double? = nil,
    action: @escaping () -> Void
  )
    -> some View
  {
    Button(action: action) {
      Label {
        Text(title)
      } icon: {
        Image(systemName: systemImage, variableValue: variableValue)
      }
      .frame(minWidth: 28, minHeight: 28)
      .contentShape(Rectangle())
    }
    .help(Text(title))
  }
}
