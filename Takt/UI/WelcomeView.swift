// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import SwiftUI
import UniformTypeIdentifiers

struct WelcomeView: View {
  let window: PlayerWindow

  var body: some View {
    GeometryReader { proxy in
      let size = proxy.size
      let hasRecent = !window.history.recent.isEmpty
      let wide = window.history.recent.count > 1 && size.width >= 640
      let layout =
        wide ? AnyLayout(HStackLayout(spacing: 28)) : AnyLayout(VStackLayout(spacing: 24))
      ScrollView {
        layout {
          WelcomeActions(compact: size.height < 320) { window.showPanel(.open) }
            .frame(maxWidth: hasRecent ? 276 : 364)
          if hasRecent {
            if wide { Divider().frame(height: 218) }
            recentFiles.frame(maxWidth: 352)
          }
        }
        .padding(20)
        .frame(maxWidth: .infinity, minHeight: size.height)
      }
      .scrollBounceBehavior(.basedOnSize)
    }
  }

  private var recentFiles: some View {
    let history = window.history
    return VStack(alignment: .leading, spacing: 3) {
      HStack {
        Text("Recent", comment: "Heading above recently played files").font(
          .title3.weight(.semibold)
        ).accessibilityAddTraits(.isHeader)
        Spacer()
        Button("Clear Recent") { history.clearRecent() }.buttonStyle(.link)
      }.padding(.horizontal, 10).padding(.bottom, 6)
      ForEach(history.recent.prefix(4), id: \.self) { id in
        if let file = history.files[id] {
          RecentFileButton(url: file.url, position: history.position(for: id)) {
            window.openRecent(id)
          }
          .contextMenu {
            FileCommands(window: window, id: id)
            Divider()
            Button("Remove from Recent") { history.removeRecent(id) }
          }
        }
      }
    }
  }
}

private struct WelcomeActions: View {
  let compact: Bool
  let open: () -> Void

  var body: some View {
    VStack(spacing: compact ? 12 : 20) {
      if !compact {
        Image(.daybreak).resizable().scaledToFit()
          .accessibilityHidden(true)
      }
      VStack(spacing: 4) {
        Text(verbatim: "Takt")
          .font(.system(size: compact ? 26 : 36, weight: .bold, design: .rounded))
          .accessibilityAddTraits(.isHeader)
        if !compact {
          Text(
            "Every frame in time.", comment: "Takt’s tagline. It refers to precise playback timing."
          ).font(.title3).foregroundStyle(.secondary)
        }
      }
      VStack(spacing: 12) {
        Button(action: open) {
          HStack(spacing: 16) {
            Label("Open File…", systemImage: "folder")
            Text(verbatim: "⌘O").accessibilityHidden(true)
          }.padding(.horizontal, 8)
        }
        .controlSize(.large).buttonStyle(.glassProminent)
        Text("Drop audio or video files here").foregroundStyle(.secondary)
      }
    }
    .multilineTextAlignment(.center)
  }
}

private struct RecentFileButton: View {
  let url: URL
  let position: Double?
  let open: () -> Void
  @State private var hovered = false

  var body: some View {
    let audio = UTType(filenameExtension: url.pathExtension)?.conforms(to: .audio) == true
    Button(action: open) {
      HStack(spacing: 12) {
        Image(systemName: audio ? "music.note" : "film")
          .font(.title2).frame(width: 24).foregroundStyle(.secondary).accessibilityHidden(true)
        VStack(alignment: .leading, spacing: 2) {
          Text(url.lastPathComponent).fontWeight(.medium)
          Text(url.deletingLastPathComponent().lastPathComponent)
            .font(.callout).foregroundStyle(.secondary)
        }.frame(maxWidth: .infinity, alignment: .leading)
        if let position {
          mediaTimeText(position).monospacedDigit().foregroundStyle(.secondary)
            .accessibilityLabel(spokenMediaTime(position)).fixedSize()
        }
      }
      .lineLimit(1).truncationMode(.middle).padding(.horizontal, 10).padding(.vertical, 8)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .background(.primary.opacity(hovered ? 0.08 : 0), in: .rect(cornerRadius: 10))
    .onHover { hovered = $0 }
    .help(url.path)
  }
}

#Preview("Welcome") {
  WelcomeActions(compact: false) {}
    .frame(width: 364)
    .frame(width: 800, height: 428)
    .background(.background)
}
