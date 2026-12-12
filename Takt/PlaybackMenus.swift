// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import CoreMedia
import SwiftUI

struct SpeedOptions: View {
  @Bindable var player: Playback
  var body: some View {
    Picker("Speed", selection: $player.speed) {
      ForEach(Playback.speeds, id: \.self) { speed in Text("\(speed.formatted())×").tag(speed) }
    }.pickerStyle(.inline)
  }
}

struct SpeedMenu: View {
  let player: Playback
  var body: some View { Menu("Speed") { SpeedOptions(player: player) } }
}

struct ChapterMenu: View {
  let window: PlayerWindow
  let player: Playback
  let info: MediaInfo
  var body: some View {
    if !info.chapters.isEmpty {
      Menu("Chapters", systemImage: "list.number") {
        ForEach(info.chapters) { chapter in
          Toggle(
            "\(mediaTimeLabel(chapter.start.seconds)) · \(chapter.title)",
            isOn: Binding(
              get: { player.currentChapterID == chapter.id },
              set: { _ in
                window.seek(to: chapter.start.seconds)
                window.notify(chapter.title, symbol: "list.number")
              }))
        }
      }
    }
  }
}

struct AudioMenu: View {
  let player: Playback
  let info: MediaInfo
  var body: some View {
    if info.audioTracks.count > 1 {
      Picker(
        "Audio Track",
        selection: Binding(
          get: { info.audioTrack?.id }, set: { if let id = $0 { player.selectAudio(id) } })
      ) {
        ForEach(info.audioTracks) { track in Text(track.label).tag(Optional(track.id)) }
      }.pickerStyle(.menu)
    }
  }
}

struct SubtitleOptions: View {
  let window: PlayerWindow
  let player: Playback
  var body: some View {
    Picker(
      "Subtitle Track",
      selection: Binding(
        get: { player.subtitleSelection }, set: { player.selectSubtitle($0) })
    ) {
      Text("Off").tag(nil as SubtitleSelection?)
      ForEach(player.info?.subtitleTracks ?? []) { track in
        Text(track.label).tag(Optional(SubtitleSelection.embedded(track.id)))
      }
      if case .external(let url) = player.subtitleSelection {
        Text(url.lastPathComponent).tag(player.subtitleSelection)
      }
    }.pickerStyle(.inline)
    Button("Open Subtitle File…") { window.showPanel(.subtitle) }
    if player.subtitleSelection != nil { DelayMenu(window: window, player: player, audio: false) }
  }
}

struct DelayMenu: View {
  let window: PlayerWindow
  let player: Playback
  let audio: Bool
  var body: some View {
    let current = audio ? player.audioDelay : player.subtitleDelay
    let step = audio ? 50 : 100
    Menu(audio ? "Audio Delay" : "Subtitle Delay") {
      Text(delayLabel(current))
      ForEach([-step, -10, 10, step], id: \.self) { amount in
        Button(amount < 0 ? "Earlier by \(-amount) ms" : "Later by \(amount) ms") {
          set(current + amount)
        }
      }
      Button("Reset") { set(0) }.disabled(current == 0)
    }
  }

  private func delayLabel(_ milliseconds: Int) -> String {
    let value = milliseconds.formatted(.number.sign(strategy: .always(includingZero: false)))
    return "\(value) ms"
  }

  private func set(_ milliseconds: Int) {
    if audio { player.setAudioDelay(milliseconds) } else { player.subtitleDelay = milliseconds }
    window.notify(
      "\(audio ? "Audio" : "Subtitles") \(delayLabel(milliseconds))",
      symbol: audio ? "waveform" : "captions.bubble")
  }
}

struct LoopMenu: View {
  let window: PlayerWindow
  let player: Playback
  var body: some View {
    Menu("A–B Repeat") {
      LoopCommands(window: window, player: player, time: nil)
    }
  }
}

struct LoopCommands: View {
  let window: PlayerWindow
  let player: Playback
  let time: Double?
  private var markedTime: CMTime? {
    time.map { CMTime(seconds: $0, preferredTimescale: 1_000_000) }
  }
  private var canSetEnd: Bool {
    guard let markedTime else { return player.canSetLoopEnd }
    guard let start = player.loopStart else { return false }
    return markedTime > start
  }

  var body: some View {
    Button("Set Loop Start") {
      let start = markedTime ?? player.currentTime
      player.setLoopStart(start)
      window.notify("A · \(preciseTime(start.seconds))", symbol: "repeat")
    }
    Button("Set Loop End") {
      let end = markedTime ?? player.currentTime
      player.setLoopEnd(end)
      if player.loopEnd == end {
        window.notify("B · \(preciseTime(end.seconds))", symbol: "repeat")
      }
    }
    .disabled(!canSetEnd)
    Button("Clear Loop") {
      player.clearLoop()
      window.notify("Repeat Off", symbol: "repeat")
    }.disabled(player.loopStart == nil)
  }
}

struct FloatCommand: View {
  let window: PlayerWindow
  var body: some View {
    @Bindable var presentation = window.presentation
    Toggle("Float on Top", isOn: $presentation.floating)
      .disabled(presentation.isExpanded)
  }
}

struct ScaleMenu: View {
  let window: PlayerWindow
  let player: Playback
  var body: some View {
    @Bindable var display = window.presentation
    Menu("Video Size") {
      Picker("Scale", selection: $display.scale) {
        ForEach(VideoScale.allCases, id: \.self) { scale in Text(scale.rawValue).tag(scale) }
      }.pickerStyle(.inline)
      Button("Fit Window to Video") { display.fitWindow(to: player.displaySize) }
        .disabled(display.isExpanded)
      Divider()
      Button("Zoom In") { display.zoom = min(4, display.zoom * 1.25) }
        .keyboardShortcut("+").disabled(display.zoom >= 4)
      Button("Zoom Out") { display.zoom = max(0.25, display.zoom / 1.25) }
        .keyboardShortcut("-").disabled(display.zoom <= 0.25)
      Button("Reset Zoom") {
        display.zoom = 1
        display.pan = .zero
      }.keyboardShortcut("0").disabled(display.zoom == 1 && display.pan == .zero)
    }
  }
}

struct DisplayCommands: View {
  let window: PlayerWindow
  let player: Playback
  var body: some View {
    if player.info?.hasVideo == true {
      ScaleMenu(window: window, player: player)
      Button(
        window.presentation.borderless
          ? "Exit Borderless Full Screen" : "Enter Borderless Full Screen"
      ) {
        window.presentation.toggleBorderless()
      }.keyboardShortcut("f", modifiers: [.control, .option, .command])
        .disabled(window.presentation.fullScreen)
    }
  }
}

struct PlaybackInfoButton: View {
  let player: Playback

  var body: some View {
    Button(player.statistics == nil ? "Show Playback Info" : "Hide Playback Info") {
      player.statistics = player.statistics == nil ? PlaybackStatistics() : nil
    }
  }
}

struct PlaybackContextMenu: View {
  let window: PlayerWindow
  let player: Playback
  var body: some View {
    if let info = player.info {
      Button(player.playPauseAction.title) { window.togglePlayPause() }
      SpeedMenu(player: player)
      Divider()
      AudioMenu(player: player, info: info)
      if info.hasVideo { Menu("Subtitles") { SubtitleOptions(window: window, player: player) } }
      ChapterMenu(window: window, player: player, info: info)
      Divider()
      if info.hasVideo {
        ScaleMenu(window: window, player: player)
        Button(window.presentation.isExpanded ? "Exit Full Screen" : "Enter Full Screen") {
          window.presentation.toggleFullScreen()
        }
      }
      Divider()
      Button(window.presentation.inspector ? "Hide File Details" : "Show File Details") {
        window.presentation.inspector.toggle()
      }
      Button("Reveal in Finder") { window.reveal() }
    }
  }
}
