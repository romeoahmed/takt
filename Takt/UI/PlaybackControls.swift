// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import SwiftUI

extension Glass {
  static var videoControls: Glass { .regular.tint(.black.opacity(0.44)) }
}

struct PlaybackControls: View {
  let window: PlayerWindow
  let player: Playback
  @FocusState.Binding var focus: PlayerFocus?
  @Binding var showsVolume: Bool
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  private var video: Bool { player.info?.hasVideo == true }
  private var hasTracks: Bool { video || (player.info?.audioTracks.count ?? 0) > 1 }

  var body: some View {
    ViewThatFits(in: .vertical) {
      VStack(spacing: 10) {
        timeline(compact: false)
        ViewThatFits(in: .horizontal) {
          controls(.full)
          controls(.standard)
          controls(.narrow)
        }
      }
      .padding(.horizontal, 20).padding(.vertical, 12)

      HStack(spacing: 10) {
        play
        timeline(compact: true)
        if player.info?.hasAudio == true { volume }
        more(.compact)
      }
      .padding(.horizontal, 12).padding(.vertical, 8)
    }
    .frame(maxHeight: window.presentation.canvasSize.height < 235 ? 54 : 108)
    .fixedSize(horizontal: false, vertical: true)
    .font(.system(size: 17, weight: .medium))
    .tint(.primary)
    .buttonStyle(.borderless).labelStyle(.iconOnly).menuStyle(.borderlessButton)
    .menuIndicator(.hidden)
    .glassEffect(
      video ? .videoControls : .regular, in: .rect(cornerRadius: 28))
  }

  private enum LayoutSize { case full, standard, narrow, compact }

  private func controls(_ size: LayoutSize) -> some View {
    HStack(spacing: 12) {
      HStack(spacing: 14) {
        if player.info?.hasAudio == true { volume }
        if size != .narrow { speed }
        if size == .full, let info = player.info, !info.chapters.isEmpty {
          ChapterMenu(window: window, player: player, info: info)
            .accessibilityLabel("Chapters").help("Chapters")
        }
      }
      .fixedSize().frame(maxWidth: .infinity, alignment: .leading)

      HStack(spacing: size == .full ? 18 : 10) {
        let neighbors = size == .full && window.playlist.items.count > 1
        if neighbors { neighbor(-1) }
        control("Back 5 Seconds", "gobackward.5") { window.skip(by: -5) }
        play
        control("Forward 5 Seconds", "goforward.5") { window.skip(by: 5) }
        if neighbors { neighbor(1) }
      }.fixedSize().environment(\.layoutDirection, .leftToRight)

      HStack(spacing: 14) {
        if size != .narrow && hasTracks {
          let title: LocalizedStringResource = video ? "Audio and Subtitles" : "Audio Track"
          Menu {
            tracks
          } label: {
            Label(title, systemImage: video ? "captions.bubble" : "waveform")
          }.accessibilityLabel(Text(title)).accessibilityIdentifier("trackMenu").help(Text(title))
        }
        more(size)
        if video {
          control(
            window.presentation.isExpanded ? "Exit Full Screen" : "Enter Full Screen",
            window.presentation.isExpanded
              ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right"
          ) { window.presentation.toggleFullScreen() }
        }
      }
      .fixedSize().frame(maxWidth: .infinity, alignment: .trailing)
    }
  }

  private func timeline(compact: Bool) -> some View {
    PlaybackTimeline(
      window: window, player: player, focus: $focus, compact: compact
    )
    .id(player.id)
    .environment(\.layoutDirection, .leftToRight)
  }

  private var play: some View {
    control(player.playPauseTitle, player.playPauseSymbol) {
      window.togglePlayPause()
    }
    .font(.system(size: 26, weight: .semibold))
    .contentTransition(reduceMotion ? .identity : .symbolEffect(.replace))
    .focused($focus, equals: .play)
  }

  private func neighbor(_ offset: Int) -> some View {
    control(
      offset < 0 ? "Previous Item" : "Next Item",
      offset < 0 ? "backward.end.fill" : "forward.end.fill"
    ) {
      window.selectNeighbor(offset)
    }.disabled(window.neighbor(offset) == nil)
  }

  private var speed: some View {
    Menu {
      SpeedOptions(player: player)
    } label: {
      Text(verbatim: "\(player.speed.formatted())×").font(.body.weight(.semibold)).monospacedDigit()
    }.fixedSize().accessibilityLabel("Playback Speed").accessibilityValue(
      Text(verbatim: "\(player.speed.formatted())×")
    ).accessibilityIdentifier("speedMenu").help("Playback Speed")
  }

  @ViewBuilder private var tracks: some View {
    if let info = player.info {
      AudioMenu(player: player, info: info)
      if info.hasVideo {
        Section("Subtitles") { SubtitleOptions(window: window, player: player) }
      }
    }
  }

  private func more(_ size: LayoutSize) -> some View {
    Menu {
      if size == .compact || size == .narrow {
        SpeedMenu(player: player)
        tracks
      }
      if let info = player.info {
        if size != .full { ChapterMenu(window: window, player: player, info: info) }
        if info.hasAudio { DelayMenu(window: window, player: player, audio: true) }
        if info.hasVideo {
          ScaleMenu(window: window, player: player)
          QualityMenu(display: window.presentation)
          FloatCommand(window: window)
          if size == .compact {
            Button(window.presentation.isExpanded ? "Exit Full Screen" : "Enter Full Screen") {
              window.presentation.toggleFullScreen()
            }
          }
        }
      }
      LoopMenu(window: window, player: player)
      Button("Go to Time…") { window.showsTimeEntry = true }
      PlaybackInfoButton(player: player)
    } label: {
      Label("More", systemImage: "ellipsis")
    }.accessibilityLabel("More").accessibilityIdentifier("moreMenu").help("More")
  }

  private var volume: some View {
    @Bindable var player = player
    let symbol = player.volume.isMuted ? "speaker.slash.fill" : "speaker.wave.3.fill"
    let level = Double(player.volume.level)
    return control("Volume", symbol, value: level) { showsVolume.toggle() }
      .focused($focus, equals: .volume)
      .overlay { VolumeWheel(player: player) }
      .popover(isPresented: $showsVolume) {
        HStack {
          control(player.volume.isMuted ? "Unmute" : "Mute", symbol, value: level) {
            player.volume.isMuted.toggle()
          }
          Slider(value: $player.volume.level, in: 0...1) { Text("Volume") }.labelsHidden()
        }.padding().frame(width: 210)
      }
  }

  private func control(
    _ title: LocalizedStringResource, _ symbol: String, value: Double? = nil,
    action: @escaping () -> Void
  ) -> some View {
    Button(action: action) {
      Label {
        Text(title)
      } icon: {
        Image(systemName: symbol, variableValue: value)
      }
      .frame(minWidth: 28, minHeight: 30).contentShape(Rectangle())
    }.help(Text(title))
  }
}

private struct VolumeWheel: NSViewRepresentable {
  let player: Playback
  final class Wheel: NSView {
    weak var player: Playback?
    override func hitTest(_ point: NSPoint) -> NSView? {
      NSApp.currentEvent?.type == .scrollWheel ? super.hitTest(point) : nil
    }
    override func scrollWheel(with event: NSEvent) {
      guard let player, event.momentumPhase.isEmpty else { return }
      let delta = Float(event.scrollingDeltaY) * (event.hasPreciseScrollingDeltas ? 0.003 : 0.05)
      player.volume.level += delta
    }
  }
  func makeNSView(context: Context) -> Wheel { Wheel() }
  func updateNSView(_ view: Wheel, context: Context) { view.player = player }
}
