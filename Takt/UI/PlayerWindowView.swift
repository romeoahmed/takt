// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import SwiftUI
import UniformTypeIdentifiers

struct PlayerWindowView: View {
  @Binding private var openRequest: UUID?
  @State private var window: PlayerWindow
  @SceneStorage("playlist") private var storedPlaylist: Data?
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
      PlaylistSidebar(window: window)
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
            if !window.needsRelocation && !presentation.showsInspector {
              Button("Show Details") { presentation.showsInspector = true }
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
      .toolbar(removing: hasVideo || window.playlist.current == nil ? .title : nil)
      .toolbar {
        if hasVideo {
          // The default toolbar glass loses text contrast over bright video.
          ToolbarItem(placement: .principal) {
            Text(window.title).font(.headline).lineLimit(1).truncationMode(.middle)
              .help(window.title)
              .frame(maxWidth: min(320, presentation.canvasSize.width / 3))
              .fixedSize(horizontal: true, vertical: false)
              .foregroundStyle(.white)
              .padding(.horizontal, 12).frame(height: 36)
              .glassEffect(.regular.tint(.black.opacity(0.72)), in: .capsule)
              .environment(\.colorScheme, .dark)
          }.sharedBackgroundVisibility(.hidden).visibilityPriority(.low)
        }
        if window.playlist.current != nil || presentation.showsInspector {
          ToolbarItem(placement: .primaryAction) {
            Toggle("File Details", systemImage: "info.circle", isOn: $presentation.showsInspector)
              .help(presentation.showsInspector ? "Hide File Details" : "Show File Details")
          }
        }
      }
      .inspector(isPresented: $presentation.showsInspector) {
        MediaInspector(window: window).inspectorColumnWidth(min: 245, ideal: 300, max: 440)
      }
    }
    .background(WindowHost(player: window))
    .windowToolbarFullScreenVisibility(.onHover)
    .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
    .toolbarVisibility(
      window.hidesWindowChrome || presentation.isBorderless ? .hidden : .automatic,
      for: .windowToolbar
    )
    .onChange(of: window.hidesWindowChrome) { presentation.hideChrome(window.hidesWindowChrome) }
    .onChange(
      of: window.error != nil || window.playback == nil
        || window.playback?.info?.hasVideo == false
    ) {
      _, unavailable in
      if unavailable && presentation.isBorderless { presentation.toggleBorderless() }
    }
    .onChange(of: presentation.isExpanded) { _, entering in
      if entering {
        previousLayout = (window.sidebarVisibility, presentation.showsInspector)
        window.sidebarVisibility = .detailOnly
        presentation.showsInspector = false
      } else if let previousLayout {
        window.sidebarVisibility = previousLayout.0
        presentation.showsInspector = previousLayout.1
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
    .onDisappear {
      presentation.restoreSystemUI()
      window.close()
    }
  }
}

private struct PlaylistSidebar: View {
  let window: PlayerWindow

  var body: some View {
    List(
      selection: Binding(
        get: { window.playlist.current },
        set: { id in
          if let id, id != window.playlist.current { window.select(id) }
        })
    ) {
      ForEach(window.playlist.items, id: \.self) { id in
        Text(window.history.files[id]?.name ?? String(localized: "Missing File"))
          .lineLimit(1).truncationMode(.middle)
          .tag(id)
          .contextMenu {
            Button("Play") { window.select(id) }
            FileCommands(window: window, id: id)
            Divider()
            Button("Remove from Playlist", role: .destructive) { window.remove(id) }
          }
      }
      .onMove(perform: window.move)
    }
    .onDeleteCommand { if let id = window.playlist.current { window.remove(id) } }
    .navigationTitle("Playlist")
    .toolbar(
      removing: window.playlist.items.isEmpty && window.sidebarVisibility == .detailOnly
        ? .sidebarToggle : nil
    )
    .toolbar {
      if window.sidebarVisibility != .detailOnly {
        Button("Add Files to Playlist…", systemImage: "plus") { window.showPanel(.append) }
          .help("Add Files to Playlist…")
      }
    }
    .navigationSplitViewColumnWidth(min: 140, ideal: 200, max: 300)
  }
}

struct FileCommands: View {
  let window: PlayerWindow
  let id: UUID
  @Environment(\.openWindow) private var openWindow

  var body: some View {
    Button("Open in New Window") { openWindow(value: id) }
    Button("Reveal in Finder") { window.reveal(id) }
    Button("Locate File…") { window.showPanel(.locate(id)) }
  }
}
