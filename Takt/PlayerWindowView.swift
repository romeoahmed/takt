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
  @State private var showingInspector = false
  @State private var isDropTargeted = false

  init(history: PlaybackHistory, openRequest: Binding<UUID?>) {
    _openRequest = openRequest
    _window = State(initialValue: PlayerWindow(history: history))
  }

  var body: some View {
    @Bindable var window = window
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
            .contextMenu { Button("Remove from Playlist") { window.remove(id) } }
        }
        .onMove(perform: window.move)
      }
      .onDeleteCommand { if let id = window.playlist.current { window.remove(id) } }
      .navigationTitle("Playlist")
      .toolbar {
        Button("Add Files…", systemImage: "plus") { window.showPanel(.append) }
      }
      .navigationSplitViewColumnWidth(min: 140, ideal: 200, max: 300)
    } detail: {
      Group {
        if let error = window.failure {
          ContentUnavailableView {
            Label("Couldn’t Open File", systemImage: "exclamationmark.triangle")
          } description: {
            Text(error)
          } actions: {
            if window.playlist.current != nil {
              Button("Locate File…") { window.showPanel(.locate) }
            }
            openButton
          }
        } else if let playback = window.playback {
          PlayerView(window: window, playback: playback)
        } else {
          openButton
        }
      }
      .frame(minWidth: 340, maxWidth: .infinity, minHeight: 200, maxHeight: .infinity)
      .contentShape(Rectangle())
      .navigationTitle(window.title)
      .toolbar {
        Button("File Details", systemImage: "sidebar.trailing") { showingInspector.toggle() }
          .help("Show or hide file details")
      }
      .inspector(isPresented: $showingInspector) {
        fileDetails.inspectorColumnWidth(min: 200, ideal: 240, max: 320)
      }
    }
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
      Button("OK") {}
    } message: {
      Text(window.playback?.subtitleError ?? "")
    }
    .onAppear {
      if openRequest != nil {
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
    .onDisappear { window.close() }
  }

  @ViewBuilder private var fileDetails: some View {
    if let playback = window.playback, let info = playback.info {
      Form {
        LabeledContent("File", value: window.title)
        LabeledContent("Duration", value: mediaTimeLabel(playback.duration.seconds))
          .accessibilityValue(spokenMediaTime(playback.duration.seconds))
        if let codec = info.videoTrack?.codec {
          LabeledContent("Video", value: codec)
          if let range = playback.dynamicRange { LabeledContent("Dynamic Range", value: range) }
          LabeledContent("Subtitles", value: playback.subtitleLabel)
          LabeledContent(
            "Display Size",
            value:
              "\(Int(playback.displaySize.width.rounded())) × \(Int(playback.displaySize.height.rounded()))"
          )
        }
        if let audio = info.audioTrack {
          LabeledContent("Audio", value: audio.codec)
        }
      }.formStyle(.grouped)
    } else {
      Text("No file details available.").foregroundStyle(.secondary)
    }
  }

  private var openButton: some View {
    Button("Open File…") { window.showPanel(.open) }.controlSize(.large)
  }
}
