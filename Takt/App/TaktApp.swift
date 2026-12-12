// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import SwiftUI

extension FocusedValues {
  @Entry var playerWindow: PlayerWindow?
}

@main
struct TaktApp: App {
  @State private var history = makeHistory()

  private static func makeHistory() -> PlaybackHistory {
    #if DEBUG
      let suite = "io.github.romeoahmed.Takt.ui-tests"
      if let mode = UserDefaults.standard.string(forKey: "TaktTestHistory"),
        let defaults = UserDefaults(suiteName: suite)
      {
        let bookmarks = URL.applicationSupportDirectory.appending(path: suite + ".plist")
        if mode == "reset" {
          try? FileManager.default.removeItem(at: bookmarks)
          defaults.removePersistentDomain(forName: suite)
        }
        return PlaybackHistory(defaults: defaults, bookmarksURL: bookmarks)
      }
    #endif
    return PlaybackHistory()
  }

  var body: some Scene {
    WindowGroup(id: "player", for: UUID.self) { request in
      PlayerWindowView(history: history, openRequest: request)
    }
    .defaultSize(width: 800, height: 480)
    .commands {
      SidebarCommands()
      InspectorCommands()
      PlayerCommands(history: history)
    }
  }
}

private struct PlayerCommands: Commands {
  let history: PlaybackHistory
  @FocusedValue(\.playerWindow) private var window
  @Environment(\.openWindow) private var openWindow

  var body: some Commands {
    CommandGroup(after: .newItem) {
      Button("Open File…") {
        if let window {
          window.showPanel(.open)
        } else {
          openWindow(value: UUID())
        }
      }
      .keyboardShortcut("o")
      Button("Add Files to Playlist…") { window?.showPanel(.append) }
        .keyboardShortcut("o", modifiers: [.command, .shift])
        .disabled(window == nil)
      Menu("Open Recent") {
        ForEach(history.recent, id: \.self) { id in
          if let file = history.files[id] {
            Button(file.name) {
              if let window { window.openRecent(id) } else { openWindow(value: id) }
            }
          }
        }
        Divider()
        Button("Clear Recent") { history.clearRecent() }.disabled(history.recent.isEmpty)
      }
    }
    CommandGroup(after: .pasteboard) {
      if let window, let player = window.playback, player.info?.hasVideo == true {
        CopyFrameCommands(window: window, player: player)
      }
    }
    CommandGroup(after: .toolbar) {
      if let window, let player = window.playback {
        DisplayCommands(window: window, player: player)
        PlaybackInfoButton(player: player).keyboardShortcut("i", modifiers: [.command, .shift])
      }
    }
    CommandGroup(after: .windowArrangement) {
      if let window { FloatCommand(window: window) }
    }
    CommandGroup(after: .importExport) {
      Button("Reveal in Finder") { window?.reveal() }.disabled(window?.currentFile == nil)
    }
    CommandMenu("Playback") {
      if let window, let player = window.playback, let info = player.info {
        Button(player.playPauseTitle) { window.togglePlayPause() }
        SpeedMenu(player: player)
        Divider()
        Button("Back 5 Seconds") { window.skip(by: -5) }.keyboardShortcut(.leftArrow)
        Button("Forward 5 Seconds") { window.skip(by: 5) }.keyboardShortcut(.rightArrow)
        Button("Go to Time…") { window.showsTimeEntry = true }.keyboardShortcut("j")
        if info.hasVideo {
          Button("Previous Frame") { window.step(.previous) }
          Button("Next Frame") { window.step(.next) }
        }
        LoopMenu(window: window, player: player)
        ChapterMenu(window: window, player: player, info: info)
        Divider()
        Button("Previous Item") { window.selectNeighbor(-1) }
          .keyboardShortcut(.leftArrow, modifiers: [.command, .option]).disabled(
            window.neighbor(-1) == nil)
        Button("Next Item") { window.selectNeighbor(1) }
          .keyboardShortcut(.rightArrow, modifiers: [.command, .option]).disabled(
            window.neighbor(1) == nil)
      } else {
        Button("Play") {}.disabled(true)
      }
    }
    CommandMenu("Audio") {
      if let window, let player = window.playback, let info = player.info, info.hasAudio {
        AudioMenu(player: player, info: info)
        Button(player.volume.isMuted ? "Unmute" : "Mute") { player.volume.isMuted.toggle() }
        DelayMenu(window: window, player: player, audio: true)
      } else {
        Button("Mute") {}.disabled(true)
      }
    }
    CommandMenu("Subtitles") {
      if let window, let player = window.playback, player.info?.hasVideo == true {
        SubtitleOptions(window: window, player: player)
      } else {
        Button("Open Subtitle File…") {}.disabled(true)
      }
    }
  }
}
