// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AVFoundation
import AppKit
import CoreMedia
import NowPlaying
import OSLog
import SwiftUI

struct Playlist: Codable, Equatable {
  var items: [UUID] = []
  var current: UUID?
}

@Observable @MainActor
final class PlayerWindow: nonisolated Identifiable, MediaSessionRepresentable {
  enum SelectionReason { case selection, restoration, advance }
  enum FileAction { case open, append, locate, subtitle }

  nonisolated let id = UUID().uuidString
  let history: PlaybackHistory
  private(set) var playlist = Playlist()
  private(set) var playback: Playback?
  private var bookmarkError: String?
  private(set) var cover: NSImage?
  private var opening: Task<Void, Never>?
  private(set) var session: MediaSession<PlayerWindow>?
  var fileAction = FileAction.open
  var showingFilePanel = false
  var selectionError: String?
  var sidebarVisibility = NavigationSplitViewVisibility.detailOnly

  init(history: PlaybackHistory) { self.history = history }

  var currentFile: PlaybackHistory.File? { playlist.current.flatMap { history.files[$0] } }
  var title: String { currentFile?.name ?? "Takt" }
  var failure: String? { bookmarkError ?? playback?.failure }
  var isReady: Bool { playback?.info != nil }

  func showPanel(_ action: FileAction) {
    fileAction = action
    showingFilePanel = true
  }

  func accept(_ urls: [URL], action: FileAction) {
    guard let first = urls.first else { return }
    do {
      switch action {
      case .open:
        var media: [URL] = []
        var subtitle: URL?
        for url in urls {
          if SubtitleSelection.fileExtensions.contains(url.pathExtension.lowercased()) {
            if subtitle == nil { subtitle = url }
          } else {
            media.append(url)
          }
        }
        if media.isEmpty {
          try attachSubtitle(first)
        } else {
          let ids = try history.remember(media)
          playlist.items = ids
          if ids.count > 1 { sidebarVisibility = .all }
          select(ids[0], subtitle: subtitle)
        }
      case .append:
        let ids = try history.remember(urls)
        let included = Set(playlist.items)
        playlist.items.append(contentsOf: ids.filter { !included.contains($0) })
        if playlist.items.count > 1 { sidebarVisibility = .all }
        if playlist.current == nil { select(ids[0]) }
      case .locate:
        guard let current = playlist.current else { return }
        try history.relocate(current, to: first)
        select(current, reason: .restoration)
      case .subtitle:
        try attachSubtitle(first)
      }
    } catch { reportSelectionError(error) }
  }

  private func attachSubtitle(_ url: URL) throws {
    guard let playback, playback.info?.hasVideo == true else {
      throw PlaybackError("Open a video before adding subtitles.")
    }
    playback.selectSubtitle(.external(url))
  }

  func reportSelectionError(_ error: Error) {
    if (error as? CocoaError)?.code == .userCancelled { return }
    selectionError = error.localizedDescription
  }

  func restore(_ data: Data?) {
    defer { history.launchFile = nil }
    // A Finder open can select a file before SwiftUI restores this window.
    guard playback == nil, bookmarkError == nil else { return }
    if let data, let saved = try? JSONDecoder().decode(Playlist.self, from: data) {
      playlist = saved
      if saved.items.count > 1 { sidebarVisibility = .all }
      if let id = saved.current { select(id, reason: .restoration) }
    } else if let id = history.launchFile {
      playlist.items = [id]
      select(id, reason: .restoration)
    }
  }

  func select(_ id: UUID, reason: SelectionReason = .selection, subtitle: URL? = nil) {
    let previous = playback
    stopPlayback()
    bookmarkError = nil
    playlist.current = id
    do {
      let url = try history.resolve(id)
      let resume = reason == .advance ? nil : history.position(for: id)
      let player = Playback()
      if let previous {
        player.volume = previous.volume
        player.speed = previous.speed
      }
      playback = player
      player.onFinish = { [weak self] wasPlaying in
        guard let self else { return }
        saveResumePosition()
        if wasPlaying, let next = neighbor(1) { select(next, reason: .advance) }
      }
      opening = Task {
        await player.open(
          url, from: resume ?? 0, autoplay: reason != .restoration && resume == nil)
        guard !Task.isCancelled else { return }
        guard let info = player.info else {
          session = nil
          return
        }
        if let subtitle, info.hasVideo { player.selectSubtitle(.external(subtitle)) }
        cover = info.artwork.flatMap(NSImage.init(data:))
        history.didOpen(id)
        if session == nil { session = MediaSession(self) }
        // Automatic advance keeps media keys with the window the user last started.
        if player.isPlaying && reason != .advance { await session?.claimPrimary() }
      }
    } catch {
      session = nil
      bookmarkError = error.localizedDescription
    }
  }

  func savePlayingPosition() {
    // Pausing and seeking already saved this window. Another window may have moved on.
    if playback?.isPlaying == true { saveResumePosition() }
  }

  private func saveResumePosition() {
    guard isReady, let player = playback, let id = playlist.current else { return }
    let time = player.synchronizer.currentTime()
    let position = !player.isFinished && time > .zero && time < player.duration ? time.seconds : nil
    history.save(position, for: id)
  }

  func close() {
    stopPlayback()
    // Unregister the session and release its reference to this window.
    session = nil
  }

  private func stopPlayback() {
    savePlayingPosition()
    opening?.cancel()
    opening = nil
    playback?.close()
    playback = nil
    cover = nil
  }

  func togglePlayPause() {
    guard isReady, let player = playback else { return }
    player.togglePlayPause()
    if player.isPlaying {
      Task { [weak session] in await session?.claimPrimary() }
    } else {
      saveResumePosition()
    }
  }

  func seek(to seconds: Double) {
    guard isReady, let playback else { return }
    playback.seek(to: CMTime(seconds: seconds, preferredTimescale: 1_000_000))
    saveResumePosition()
  }

  func skip(by seconds: Double) {
    guard let playback else { return }
    seek(to: playback.synchronizer.currentTime().seconds + seconds)
  }

  func neighbor(_ offset: Int) -> UUID? {
    guard let current = playlist.current, let index = playlist.items.firstIndex(of: current),
      playlist.items.indices.contains(index + offset)
    else { return nil }
    return playlist.items[index + offset]
  }

  func selectNeighbor(_ offset: Int) {
    if let id = neighbor(offset) { select(id) }
  }

  func remove(_ id: UUID) {
    guard let index = playlist.items.firstIndex(of: id) else { return }
    playlist.items.remove(at: index)
    guard playlist.current == id else { return }
    if playlist.items.isEmpty {
      close()
      playlist.current = nil
      bookmarkError = nil
    } else {
      select(playlist.items[min(index, playlist.items.count - 1)])
    }
  }

  func move(from offsets: IndexSet, to destination: Int) {
    playlist.items.move(fromOffsets: offsets, toOffset: destination)
  }

  var content: (any MediaContentRepresentable)? {
    guard let playback, let info = playback.info, let file = playlist.current else { return nil }
    let artwork = info.artwork.map { data in
      Artwork(id: file.uuidString) { _ in try ArtworkRepresentation(data: data) }
    }
    return GenericContent(
      id: file.uuidString, title: title, subtitle: nil,
      type: info.hasVideo ? .video : .audio,
      duration: .finite(playback.duration.seconds), artwork: artwork)
  }

  var playbackSnapshot: MediaPlaybackSnapshot? { playback?.snapshot }

  var commands: [MediaCommand] {
    [
      .play { [weak self] in if self?.playback?.isPlaying == false { self?.togglePlayPause() } },
      .pause { [weak self] in if self?.playback?.isPlaying == true { self?.togglePlayPause() } },
      .togglePlayPause { [weak self] in self?.togglePlayPause() },
      .seekToPosition { [weak self] in self?.seek(to: $0) },
      .skipForward(preferredIntervals: [5]) { [weak self] in self?.skip(by: $0) },
      .skipBackward(preferredIntervals: [5]) { [weak self] in self?.skip(by: -$0) },
      .next { [weak self] in self?.selectNeighbor(1) }.enabled(neighbor(1) != nil),
      .previous { [weak self] in self?.selectNeighbor(-1) }.enabled(neighbor(-1) != nil),
      .changePlaybackRate(supported: Playback.speeds) { [weak self] in self?.playback?.speed = $0 },
    ]
  }
}

extension MediaSession where Representable == PlayerWindow {
  fileprivate func claimPrimary() async {
    do { try await requestToBecomeApplicationPrimary() } catch {
      Logger(subsystem: Bundle.main.bundleIdentifier ?? "Takt", category: "Now Playing").error(
        "Now Playing could not make the session primary: \(error.localizedDescription)")
    }
  }
}
