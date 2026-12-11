// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import SwiftUI

@main
struct TaktApp: App {
  @FocusedValue(\.openMovie) private var openMovie

  var body: some Scene {
    WindowGroup {
      ContentView()
    }
    .defaultSize(width: 800, height: 480)
    .commands {
      CommandGroup(after: .newItem) {
        Button("Open File…") { openMovie?.wrappedValue = true }
          .keyboardShortcut("o")
          .disabled(openMovie == nil)
      }
    }
  }
}
