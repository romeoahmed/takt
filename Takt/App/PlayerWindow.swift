// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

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
  enum SelectionReason { case open, selection, restoration, advance }
  enum FileAction: Equatable {
    case open, append
    case locate(UUID)
    case subtitle
  }

  nonisolated let id = UUID().uuidString
  let history: PlaybackHistory
  let presentation = WindowPresentation()
  private(set) var playlist = Playlist()
  private(set) var playback: Playback?
  private var bookmarkError: (any Error)?
  private var opening: Task<Void, Never>?
  private(set) var session: MediaSession<PlayerWindow>?
  var fileAction = FileAction.open
  var showingFilePanel = false
  var selectionError: String?
  var sidebarVisibility = NavigationSplitViewVisibility.detailOnly

  var shouldFitOnOpen = false
  var showsTimeEntry = false
  var hidesWindowChrome = false
  var notice: Notice?
  @ObservationIgnored private var copying: Task<Void, Never>?
  @ObservationIgnored private var stepTask: Task<Void, Never>?
  @ObservationIgnored private var pendingSteps: [FrameStep] = []
  private var lastSkip = ContinuousClock.now
  private var accumulatedSkip = 0.0

  init(history: PlaybackHistory) { self.history = history }

  var currentFile: PlaybackHistory.File? { playlist.current.flatMap { history.files[$0] } }
  var title: String { currentFile?.name ?? "Takt" }
  var error: (any Error)? { bookmarkError ?? playback?.error }

  var needsPermission: Bool {
    (error as? CocoaError)?.code == .fileReadNoPermission
      || (error as? FFmpegError)?.status == -EACCES
  }
  var needsRelocation: Bool {
    if bookmarkError != nil || needsPermission { return true }
    if let code = (error as? CocoaError)?.code {
      return code == .fileNoSuchFile || code == .fileReadNoSuchFile
    }
    return (error as? FFmpegError)?.status == -ENOENT
  }

  struct Notice: Identifiable {
    let id = UUID()
    let text: String
    let symbol: String
    let level: Float?
  }

  func notify(_ text: String, symbol: String, level: Float? = nil) {
    notice = Notice(text: text, symbol: symbol, level: level)
  }

  func copyFrame(withSubtitles: Bool) {
    guard let frame = playback?.submittedFrame else { return }
    copying?.cancel()
    copying = Task { [weak self] in
      do {
        let data = try await frame.png(includingSubtitles: withSubtitles)
        try Task.checkCancellation()
        let board = NSPasteboard.general
        board.clearContents()
        guard board.setData(data, forType: .png) else {
          throw PlaybackError.frameCopy("Could not write the image to the clipboard.")
        }
        self?.notify(String(localized: "Frame Copied"), symbol: "doc.on.doc")
      } catch {
        if !Task.isCancelled {
          self?.notify(error.localizedDescription, symbol: "exclamationmark.triangle")
        }
      }
    }
  }

  func reveal(_ id: UUID? = nil) {
    guard let id = id ?? playlist.current else { return }
    do {
      let url = try history.resolve(id)
      let scoped = url.startAccessingSecurityScopedResource()
      defer { if scoped { url.stopAccessingSecurityScopedResource() } }
      NSWorkspace.shared.activateFileViewerSelecting([url])
    } catch { reportSelectionError(error) }
  }

  func openRecent(_ id: UUID) {
    playlist.items = [id]
    select(id, reason: .open)
  }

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
          select(ids[0], reason: .open, subtitle: subtitle)
        }
      case .append:
        let ids = try history.remember(urls)
        let included = Set(playlist.items)
        playlist.items.append(contentsOf: ids.filter { !included.contains($0) })
        if playlist.items.count > 1 { sidebarVisibility = .all }
        if playlist.current == nil { select(ids[0], reason: .open) }
      case .locate(let id):
        try history.relocate(id, to: first)
        if id == playlist.current { select(id, reason: .restoration) }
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
    shouldFitOnOpen = reason == .open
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
        history.didOpen(id)
        if session == nil { session = MediaSession(self) }
        // Automatic advance keeps media keys with the window the user last started.
        if player.isPlaying && reason != .advance { await session?.claimPrimary() }
      }
    } catch {
      session = nil
      bookmarkError = error
    }
  }

  func savePlayingPosition() {
    // Pausing and seeking already saved this window. Another window may have moved on.
    if playback?.isPlaying == true { saveResumePosition() }
  }

  private func saveResumePosition() {
    guard let player = playback, player.info != nil, let id = playlist.current else { return }
    let time = player.currentTime
    let position = !player.isFinished && time > .zero && time < player.duration ? time.seconds : nil
    history.save(position, for: id)
  }

  func close() {
    stopPlayback()
    // Unregister the session and release its reference to this window.
    session = nil
  }

  private func stopPlayback() {
    copying?.cancel()
    presentation.showsOriginal = false
    cancelSteps()
    notice = nil
    accumulatedSkip = 0
    presentation.scale = .fit
    savePlayingPosition()
    opening?.cancel()
    opening = nil
    playback?.close()
    playback = nil
  }

  func togglePlayPause() {
    guard let player = playback, player.info != nil else { return }
    cancelSteps()
    player.togglePlayPause()
    if player.isPlaying {
      Task { [weak session] in await session?.claimPrimary() }
    } else {
      saveResumePosition()
    }
  }

  func seek(to seconds: Double) {
    guard let playback, playback.info != nil, seconds.isFinite else { return }
    cancelSteps()
    playback.seek(to: playback.timelineTime(for: seconds))
    saveResumePosition()
  }

  func scrub(to seconds: Double) {
    if stepTask != nil { cancelSteps() }
    playback?.scrub(to: seconds)
  }

  func step(_ direction: FrameStep) {
    guard let playback, let info = playback.info, info.hasVideo else { return }
    if playback.isPlaying { togglePlayPause() }
    pendingSteps.append(direction)
    guard stepTask == nil else { return }

    // Repeated keystrokes share one worker so a seek can cancel the whole sequence.
    stepTask = Task {
      defer { if !Task.isCancelled { stepTask = nil } }
      do {
        while !Task.isCancelled, !pendingSteps.isEmpty {
          let step = pendingSteps.removeFirst()
          let target: CMTime?
          if step == .next, !playback.isSeeking, let queued = playback.nextFrameTime {
            target = queued
          } else {
            let time =
              playback.isSeeking ? playback.position : playback.picture?.time ?? playback.position
            target = try await playback.preview.adjacentTime(in: info, to: time, direction: step)
          }
          try Task.checkCancellation()
          guard let target else { continue }
          playback.seek(to: target)
          saveResumePosition()
          notify(
            preciseTime(target.seconds), symbol: step == .next ? "forward.frame" : "backward.frame")
        }
      } catch {
        if !Task.isCancelled {
          pendingSteps.removeAll()
          notify(error.localizedDescription, symbol: "exclamationmark.triangle")
        }
      }
    }
  }

  private func cancelSteps() {
    stepTask?.cancel()
    stepTask = nil
    pendingSteps.removeAll()
  }

  func skip(by seconds: Double) {
    guard let playback else { return }
    if ContinuousClock.now - lastSkip > .seconds(0.8) || accumulatedSkip.sign != seconds.sign {
      accumulatedSkip = 0
    }
    lastSkip = .now
    let origin = playback.currentTime.seconds
    let target = min(playback.duration.seconds, max(0, origin + seconds))
    guard target != origin else { return }
    accumulatedSkip += target - origin
    seek(to: target)
    notify(
      String(
        localized: "\(signedSeconds(accumulatedSkip)) · \(mediaTimeLabel(target))",
        comment: "Cumulative skip and new playback position"),
      symbol: seconds < 0 ? "gobackward" : "goforward")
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
    let id = file.uuidString
    let duration = MediaDuration.finite(playback.duration.seconds)
    let artwork = info.artwork.map { image in
      Artwork(id: id) { _ in try ArtworkRepresentation(cgImage: image) }
    }
    if !info.hasVideo, let song = info.title, let artist = info.artist, let album = info.album {
      return MusicContent(
        id: id, songTitle: song, artistName: artist, albumName: album, type: .audio,
        duration: duration, artwork: artwork)
    }
    return GenericContent(
      id: id, title: info.title ?? title, subtitle: info.hasVideo ? nil : info.byline,
      type: info.hasVideo ? .video : .audio, duration: duration, artwork: artwork)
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
