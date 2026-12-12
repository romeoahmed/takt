// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import CoreMedia
import SwiftUI
import UniformTypeIdentifiers

struct PlayerWindowView: View {
  @Binding private var openRequest: UUID?
  @State private var window: PlayerWindow
  @SceneStorage("playlist") private var storedPlaylist: Data?
  @Environment(\.openWindow) private var openWindow
  @State private var previousLayout: (NavigationSplitViewVisibility, Bool)?
  @State private var isDropTargeted = false

  init(history: PlaybackHistory, openRequest: Binding<UUID?>) {
    _openRequest = openRequest
    _window = State(initialValue: PlayerWindow(history: history))
  }

  var body: some View {
    @Bindable var window = window
    @Bindable var presentation = window.presentation
    let hasVideo = window.playback?.info?.hasVideo == true
    NavigationSplitView(columnVisibility: $window.sidebarVisibility) {
      List(
        selection: Binding(
          get: { window.playlist.current },
          set: { id in
            if let id, id != window.playlist.current { window.select(id) }
          })
      ) {
        ForEach(window.playlist.items, id: \.self) { id in
          Text(window.history.files[id]?.name ?? "Missing File")
            .lineLimit(1)
            .tag(id)
            .contextMenu {
              Button("Play") { window.select(id) }
              Button("Open in New Window") { openWindow(value: id) }
              Button("Reveal in Finder") { window.reveal(id) }
              Button("Locate File…") { window.showPanel(.locate(id)) }
              Divider()
              Button("Remove from Playlist", role: .destructive) { window.remove(id) }
            }
        }
        .onMove(perform: window.move)
      }
      .onDeleteCommand { if let id = window.playlist.current { window.remove(id) } }
      .navigationTitle("Playlist")
      .toolbar {
        if window.sidebarVisibility != .detailOnly {
          Button("Add Files…", systemImage: "plus") { window.showPanel(.append) }
        }
      }
      .navigationSplitViewColumnWidth(min: 140, ideal: 200, max: 300)
    } detail: {
      Group {
        if let error = window.error {
          ContentUnavailableView {
            Label("Couldn’t Open File", systemImage: "exclamationmark.triangle")
          } description: {
            Text(error.localizedDescription).textSelection(.enabled)
          } actions: {
            if window.needsRelocation, let id = window.playlist.current {
              Button(window.needsPermission ? "Choose File Again…" : "Locate File…") {
                window.showPanel(.locate(id))
              }
            }
            Button("Open Another File…") { window.showPanel(.open) }
            if !window.needsRelocation && !presentation.inspector {
              Button("Show Details") { presentation.inspector = true }
            }
          }
        } else if let playback = window.playback {
          PlayerView(window: window, playback: playback)
        } else {
          WelcomeView(window: window)
        }
      }
      .frame(
        minWidth: WindowPresentation.minimumCanvas.width, maxWidth: .infinity,
        minHeight: WindowPresentation.minimumCanvas.height, maxHeight: .infinity
      )
      .contentShape(Rectangle())
      .navigationTitle(window.title)
      .toolbar(removing: hasVideo ? .title : nil)
      .toolbar {
        if hasVideo {
          // The transparent toolbar can sit over a white frame. Keep the window's
          // semantic title and give its visible label a stable contrast surface.
          ToolbarItem(placement: .navigation) {
            Text(window.title).font(.headline).lineLimit(1).truncationMode(.middle)
              .foregroundStyle(.white).help(window.title)
              .frame(maxWidth: min(320, presentation.canvasSize.width / 3))
              .fixedSize(horizontal: true, vertical: false)
              .padding(.horizontal, 12).padding(.vertical, 8)
              .glassEffect(.regular.tint(.black.opacity(0.72)), in: .capsule)
              .environment(\.colorScheme, .dark)
          }.sharedBackgroundVisibility(.hidden).visibilityPriority(.low)
        }
        ToolbarSpacer(.flexible)
        ToolbarItem(placement: .primaryAction) {
          Button("File Details", systemImage: "info.circle") { presentation.inspector.toggle() }
            .help("Show or hide file details")
        }
      }
      .inspector(isPresented: $presentation.inspector) {
        MediaInspector(window: window).inspectorColumnWidth(min: 245, ideal: 300, max: 440)
      }
    }
    .background(WindowHost(presentation: presentation))
    .windowToolbarFullScreenVisibility(.onHover)
    .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
    .toolbarVisibility(
      window.hidesWindowChrome || presentation.borderless ? .hidden : .automatic,
      for: .windowToolbar
    )
    .onChange(of: window.hidesWindowChrome) { presentation.hideChrome(window.hidesWindowChrome) }
    .onChange(
      of: window.error != nil || window.playback == nil
        || window.playback?.info?.hasVideo == false
    ) {
      _, unavailable in
      if unavailable && presentation.borderless { presentation.toggleBorderless() }
    }
    .onChange(of: presentation.isExpanded) { _, entering in
      if entering {
        previousLayout = (window.sidebarVisibility, presentation.inspector)
        window.sidebarVisibility = .detailOnly
        presentation.inspector = false
      } else if let previousLayout {
        window.sidebarVisibility = previousLayout.0
        presentation.inspector = previousLayout.1
        self.previousLayout = nil
      }
      presentation.updateLevel()
      presentation.hideChrome(window.hidesWindowChrome)
    }
    .sheet(isPresented: $window.showsTimeEntry) { TimeEntry(window: window) }
    .focusedSceneValue(\.playerWindow, window)
    .onOpenURL { url in window.accept([url], action: .open) }
    .overlay {
      if isDropTargeted {
        RoundedRectangle(cornerRadius: 12).strokeBorder(.tint, lineWidth: 3).allowsHitTesting(false)
      }
    }
    .dropDestination(for: URL.self, isEnabled: true) { files, _ in
      window.accept(files, action: .open)
    }
    .accessibilityElement(children: .contain)
    .accessibilityLabel("Media player")
    .accessibilityDropPoint(.center, description: "Open files in this window")
    .onDropSessionUpdated { isDropTargeted = $0.phase == .active || $0.phase == .entering }
    .fileImporter(
      isPresented: $window.showingFilePanel,
      allowedContentTypes: window.fileAction == .subtitle
        ? SubtitleSelection.fileExtensions.compactMap { UTType(filenameExtension: $0) }
        : [.movie, .audio],
      allowsMultipleSelection: window.fileAction == .open || window.fileAction == .append
    ) { result in
      switch result {
      case .success(let urls): window.accept(urls, action: window.fileAction)
      case .failure(let error): window.reportSelectionError(error)
      }
    }
    .fileDialogDefaultDirectory(window.currentFile?.url.deletingLastPathComponent())
    .alert(
      "Couldn’t Open File",
      isPresented: Binding(
        get: { window.selectionError != nil }, set: { if !$0 { window.selectionError = nil } })
    ) {
      Button("OK") {}
    } message: {
      Text(window.selectionError ?? "")
    }
    .alert(
      "Couldn’t Load Subtitles",
      isPresented: Binding(
        get: { window.playback?.subtitleError != nil },
        set: { if !$0 { window.playback?.subtitleError = nil } })
    ) {
      Button("Choose Another Subtitle File…") { window.showPanel(.subtitle) }
      Button("Cancel", role: .cancel) {}
    } message: {
      Text(window.playback?.subtitleError ?? "")
    }
    .onAppear {
      if let id = openRequest, window.history.files[id] != nil {
        openRequest = nil
        window.openRecent(id)
      } else if openRequest != nil {
        openRequest = nil
        window.showPanel(.open)
      } else {
        window.restore(storedPlaylist)
      }
    }
    .onChange(of: window.playlist) { _, list in storedPlaylist = try? JSONEncoder().encode(list) }
    .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) {
      _ in window.savePlayingPosition()
    }
    .onDisappear {
      presentation.restoreSystemUI()
      window.close()
    }
  }
}

private struct WelcomeView: View {
  @State private var hovered: UUID?
  let window: PlayerWindow
  var body: some View {
    ViewThatFits(in: .vertical) {
      VStack(spacing: 16) {
        Image(systemName: "play.rectangle").font(.system(size: 48, weight: .light))
          .foregroundStyle(.secondary).accessibilityHidden(true)
        VStack(spacing: 4) {
          Text("Takt").font(.largeTitle.bold())
          Text("Every frame in time.").foregroundStyle(.secondary)
        }
        actions
        if !window.history.recent.isEmpty {
          VStack(alignment: .leading, spacing: 8) {
            HStack {
              Text("Recent").font(.headline)
              Spacer()
              Button("Clear Recent") { window.history.clearRecent() }.buttonStyle(.link)
            }
            ForEach(window.history.recent.prefix(4), id: \.self) { id in
              if let file = window.history.files[id] {
                Button {
                  window.openRecent(id)
                } label: {
                  HStack {
                    Text(file.name).lineLimit(1).truncationMode(.middle).help(file.name)
                    Spacer()
                    if let seconds = window.history.position(for: id) {
                      Text(mediaTimeLabel(seconds)).monospacedDigit().foregroundStyle(.secondary)
                    }
                  }.padding(.horizontal, 6).padding(.vertical, 3).contentShape(Rectangle())
                }.buttonStyle(.plain)
                  .background(
                    .primary.opacity(hovered == id ? 0.08 : 0), in: .rect(cornerRadius: 6)
                  )
                  .onHover { inside in hovered = inside ? id : nil }
                  .contextMenu {
                    Button("Reveal in Finder") { window.reveal(id) }
                    Button("Locate File…") { window.showPanel(.locate(id)) }
                    Button("Remove from Recent") { window.history.removeRecent(id) }
                  }
              }
            }
          }.frame(maxWidth: 320).padding(.top, 10)
        }
      }.padding()
      actions
    }
  }
  private var actions: some View {
    VStack(spacing: 10) {
      Button("Open File…") { window.showPanel(.open) }.controlSize(.large).buttonStyle(
        .glassProminent)
      Text("Drop audio or video files here").foregroundStyle(.secondary)
    }
  }
}
