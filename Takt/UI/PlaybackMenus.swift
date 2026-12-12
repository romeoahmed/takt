// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import CoreMedia
import SwiftUI

struct SpeedOptions: View {
  @Bindable var player: Playback
  var body: some View {
    Picker("Speed", selection: $player.speed) {
      ForEach(Playback.speeds, id: \.self) { speed in
        Text(verbatim: "\(speed.formatted())×").tag(speed)
      }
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
            isOn: Binding(
              get: { player.currentChapterID == chapter.id },
              set: { _ in
                window.seek(to: chapter.start.seconds)
                window.notify(chapter.title, symbol: "list.number")
              })
          ) {
            Text(verbatim: "\(mediaTimeLabel(chapter.start.seconds)) · \(chapter.title)")
          }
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
        let title =
          amount < 0
          ? LocalizedStringResource(
            "Earlier by \(-amount) ms",
            comment: "Advance audio or subtitles by this many milliseconds")
          : LocalizedStringResource(
            "Later by \(amount) ms", comment: "Delay audio or subtitles by this many milliseconds")
        Button(title) {
          set(current + amount)
        }
      }
      Button(LocalizedStringResource("Reset", comment: "Reset the selected track’s delay to zero"))
      { set(0) }.disabled(current == 0)
    }
  }

  private func delayLabel(_ milliseconds: Int) -> String {
    let value = milliseconds.formatted(.number.sign(strategy: .always(includingZero: false)))
    return String(
      localized: "\(value) ms",
      comment: "Time in milliseconds for track delays and playback statistics")
  }

  private func set(_ milliseconds: Int) {
    if audio { player.setAudioDelay(milliseconds) } else { player.subtitleDelay = milliseconds }
    window.notify(
      audio
        ? String(
          localized: "Audio \(delayLabel(milliseconds))",
          comment: "Audio followed by the signed delay, including its unit")
        : String(
          localized: "Subtitles \(delayLabel(milliseconds))",
          comment: "Subtitles followed by the signed delay, including its unit"),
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
    time.map { player.timelineTime(for: $0) }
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
      window.notify(
        String(
          localized: "A · \(preciseTime(start.seconds))",
          comment: "Timecode at the start of an A–B loop"), symbol: "repeat")
    }
    Button("Set Loop End") {
      let end = markedTime ?? player.currentTime
      player.setLoopEnd(end)
      if player.loopEnd == end {
        window.notify(
          String(
            localized: "B · \(preciseTime(end.seconds))",
            comment: "Timecode at the end of an A–B loop"), symbol: "repeat")
      }
    }
    .disabled(!canSetEnd)
    Button("Clear Loop") {
      player.clearLoop()
      window.notify(String(localized: "Repeat Off"), symbol: "repeat")
    }.disabled(player.loopStart == nil)
  }
}

struct FloatCommand: View {
  let window: PlayerWindow
  var body: some View {
    @Bindable var presentation = window.presentation
    Toggle("Float on Top", isOn: $presentation.isFloating)
      .disabled(presentation.isExpanded)
  }
}

struct ScaleMenu: View {
  let window: PlayerWindow
  let player: Playback
  var body: some View {
    @Bindable var display = window.presentation
    Menu("Video Size") {
      Picker(
        LocalizedStringResource("Scale", comment: "How the video fits the window"),
        selection: $display.scale
      ) {
        ForEach(VideoScale.allCases, id: \.self) { scale in Text(scale.title).tag(scale) }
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

struct QualityMenu: View {
  @Bindable var display: WindowPresentation
  var body: some View {
    Menu("Video Quality") {
      Picker(
        LocalizedStringResource("Scaling Method", comment: "How the player resamples video pixels"),
        selection: $display.quality
      ) {
        ForEach(VideoQuality.allCases, id: \.self) { quality in Text(quality.title).tag(quality) }
      }.pickerStyle(.inline)
      Divider()
      Toggle(
        LocalizedStringResource(
          "Show Original", comment: "Temporarily use standard scaling for comparison"),
        isOn: $display.showsOriginal
      )
      .keyboardShortcut("b", modifiers: [.command, .option])
      .disabled(display.quality == .standard)
    }
  }
}

struct CopyFrameCommands: View {
  let window: PlayerWindow
  let player: Playback
  var body: some View {
    Button("Copy Current Frame") { window.copyFrame(withSubtitles: false) }.disabled(
      !player.canCopyFrame)
    if player.subtitleSelection != nil {
      Button("Copy Current Frame with Subtitles") { window.copyFrame(withSubtitles: true) }
        .disabled(!player.canCopyFrame)
    }
  }
}

struct DisplayCommands: View {
  let window: PlayerWindow
  let player: Playback
  var body: some View {
    if player.info?.hasVideo == true {
      ScaleMenu(window: window, player: player)
      QualityMenu(display: window.presentation)
      Button(
        window.presentation.isBorderless
          ? "Exit Borderless Full Screen" : "Enter Borderless Full Screen"
      ) {
        window.presentation.toggleBorderless()
      }.keyboardShortcut("f", modifiers: [.control, .option, .command])
        .disabled(window.presentation.isFullScreen)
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
      Button(player.playPauseTitle) { window.togglePlayPause() }
      SpeedMenu(player: player)
      Divider()
      AudioMenu(player: player, info: info)
      if info.hasVideo { Menu("Subtitles") { SubtitleOptions(window: window, player: player) } }
      ChapterMenu(window: window, player: player, info: info)
      Divider()
      if info.hasVideo {
        ScaleMenu(window: window, player: player)
        QualityMenu(display: window.presentation)
        CopyFrameCommands(window: window, player: player)
        Button(window.presentation.isExpanded ? "Exit Full Screen" : "Enter Full Screen") {
          window.presentation.toggleFullScreen()
        }
      }
      Divider()
      Button(window.presentation.showsInspector ? "Hide File Details" : "Show File Details") {
        window.presentation.showsInspector.toggle()
      }
      Button("Reveal in Finder") { window.reveal() }
    }
  }
}
