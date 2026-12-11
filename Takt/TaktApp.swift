// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import SwiftUI

extension FocusedValues {
  @Entry var playerWindow: PlayerWindow?
}

@main
struct TaktApp: App {
  @State private var history = PlaybackHistory(defaults: historyDefaults)

  private static var historyDefaults: UserDefaults {
    #if DEBUG
      let suite = "io.github.romeoahmed.Takt.ui-tests"
      if let mode = UserDefaults.standard.string(forKey: "TaktTestHistory"),
        let defaults = UserDefaults(suiteName: suite)
      {
        if mode == "reset" {
          defaults.removePersistentDomain(forName: suite)
        }
        return defaults
      }
    #endif
    return .standard
  }

  var body: some Scene {
    WindowGroup(id: "player", for: UUID.self) { request in
      PlayerWindowView(history: history, openRequest: request)
    }
    .defaultSize(width: 800, height: 480)
    .commands {
      SidebarCommands()
      InspectorCommands()
      PlayerCommands()
    }
  }
}

private struct PlayerCommands: Commands {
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
    }
    CommandMenu("Playback") {
      Group {
        Button(window?.playback?.playPauseAction.title ?? "Play") { window?.togglePlayPause() }
        Divider()
        Button("Back 5 Seconds") { window?.skip(by: -5) }.keyboardShortcut(.leftArrow)
        Button("Forward 5 Seconds") { window?.skip(by: 5) }.keyboardShortcut(.rightArrow)
        Picker(
          "Speed",
          selection: Binding(
            get: { window?.playback?.speed ?? 1 }, set: { window?.playback?.speed = $0 })
        ) {
          ForEach(Playback.speeds, id: \.self) { speed in Text("\(speed.formatted())×").tag(speed) }
        }.pickerStyle(.menu)
        Button(window?.playback?.volume.isMuted == true ? "Unmute" : "Mute") {
          window?.playback?.volume.isMuted.toggle()
        }
        .disabled(window?.playback?.info?.hasAudio != true)
      }
      .disabled(window?.isReady != true)
      Divider()
      Button("Previous Item") { window?.selectNeighbor(-1) }
        .keyboardShortcut(.leftArrow, modifiers: [.command, .option]).disabled(
          window?.neighbor(-1) == nil)
      Button("Next Item") { window?.selectNeighbor(1) }
        .keyboardShortcut(.rightArrow, modifiers: [.command, .option]).disabled(
          window?.neighbor(1) == nil)
    }
  }
}
