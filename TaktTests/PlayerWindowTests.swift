// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AVFoundation
import CoreMedia
import Foundation
import NowPlaying
import Testing

@testable import Takt

@Suite(.serialized) @MainActor
final class PlayerWindowTests {
  private let suite = UUID().uuidString
  private let defaults: UserDefaults
  private let fixture: URL
  private let directory: URL
  private let window: PlayerWindow
  private var history: PlaybackHistory { window.history }

  init() throws {
    defaults = try #require(UserDefaults(suiteName: suite))
    fixture = try TestMedia.url("Orbit.mp4")
    directory = FileManager.default.temporaryDirectory.appending(path: suite)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    window = PlayerWindow(history: PlaybackHistory(defaults: defaults))
  }

  isolated deinit {
    window.close()
    defaults.removePersistentDomain(forName: suite)
    try? FileManager.default.removeItem(at: directory)
  }

  private func copy(_ name: String) throws -> URL {
    let url = directory.appending(path: name)
    try FileManager.default.copyItem(at: fixture, to: url)
    return url
  }

  private func wait(_ window: PlayerWindow, for condition: () -> Bool) async throws {
    let deadline = ContinuousClock.now + .seconds(5)
    while !condition() {
      if let message = window.failure { throw PlaybackError(message) }
      guard ContinuousClock.now < deadline else {
        let player = window.playback
        throw PlaybackError(
          "Timed out waiting for \(window.title) at \(player?.position.seconds ?? -1) s (rate \(player?.synchronizer.rate ?? -1), finished \(player?.isFinished == true))."
        )
      }
      try await Task.sleep(for: .milliseconds(10))
    }
  }

  @Test func playlistResumeAndRelocation() async throws {
    let first = try copy("First.mp4")
    let second = try copy("Second.mp4")

    window.accept([first, second], action: .open)
    try await wait(window) { window.playback?.picture != nil }
    let ids = window.playlist.items
    try #require(ids.count == 2)
    window.seek(to: 3.95)
    try await wait(window) { window.playlist.current == ids[1] && window.playback?.picture != nil }
    #expect(history.position(for: ids[0]) == nil)
    window.togglePlayPause()
    window.seek(to: 2)
    let scene = try JSONEncoder().encode(window.playlist)
    window.close()

    let restored = PlayerWindow(history: PlaybackHistory(defaults: defaults))
    defer { restored.close() }
    restored.restore(scene)
    try await wait(restored) { restored.playback?.picture?.time.seconds == 2 }
    #expect(restored.playlist.items == ids)
    #expect(restored.playback?.isPlaying == false)

    restored.close()
    try FileManager.default.removeItem(at: second)
    restored.select(ids[1])
    try await wait(restored) { restored.failure != nil }
    restored.accept([fixture], action: .locate)
    try await wait(restored) { restored.playback?.picture?.time.seconds == 2 }
    #expect(restored.playlist.current == ids[1])
    #expect(restored.title == fixture.lastPathComponent)
  }

  @Test func externalOpenTakesPrecedenceOverSceneRestoration() throws {
    let previous = try history.remember([copy("Previous.mp4")])
    let scene = try JSONEncoder().encode(Playlist(items: previous, current: previous.first))
    window.accept([fixture], action: .open)
    let player = try #require(window.playback)
    window.restore(scene)
    #expect(window.playback === player)
    #expect(window.title == fixture.lastPathComponent)
  }

  @Test func primarySessionFollowsPlayback() async throws {
    let other = PlayerWindow(history: history)
    defer { other.close() }
    window.accept([fixture, try copy("Next.mp4")], action: .open)
    try await wait(window) { window.session?.isApplicationPrimary == true }
    let firstSession = try #require(window.session)
    let nextID = try #require(window.neighbor(1))
    let scene = try JSONEncoder().encode(window.playlist)
    other.restore(scene)
    try await wait(other) {
      other.playback?.picture != nil && other.session?.isApplicationPrimary == false
        && firstSession.isApplicationPrimary
    }
    #expect(other.playback?.isPlaying == false)

    other.togglePlayPause()
    try await wait(other) {
      other.session?.isApplicationPrimary == true && !firstSession.isApplicationPrimary
    }
    window.seek(to: 3.95)
    try await wait(window) {
      window.playlist.current == nextID && (window.playback?.position.seconds ?? 0) > 0.25
    }
    #expect(window.session === firstSession)
    #expect(!firstSession.isApplicationPrimary && other.session?.isApplicationPrimary == true)
  }

  @Test func dropsSubtitlesIntoThePlayingWindow() async throws {
    let captions = try TestMedia.url("caption.srt")
    window.accept([captions, fixture], action: .open)
    try await wait(window) { window.playback?.subtitleTrack != nil }
    let player = try #require(window.playback)
    let playlist = window.playlist
    #expect(player.isPlaying && player.subtitleSelection == .external(captions))

    let damaged = directory.appending(path: "Broken.srt")
    try Data("Invalid subtitle file".utf8).write(to: damaged)
    window.accept([damaged], action: .open)
    try await wait(window) { player.subtitleError != nil }
    window.accept([captions], action: .open)
    try await wait(window) { player.subtitleTrack != nil }
    #expect(window.playback === player && window.playlist == playlist)
    #expect(player.subtitleError == nil && player.isPlaying)
  }

  @Test func editsPlaylistAndReleasesTheEmptySession() async throws {
    let second = try copy("Second.mp4")
    let third = try copy("Third.mp4")
    window.accept([fixture], action: .open)
    try await wait(window) { window.session != nil }
    weak let session = window.session
    let playing = try #require(window.playback)
    window.accept([second, fixture, third, second], action: .append)
    let ids = window.playlist.items
    try #require(ids.count == 3)
    #expect(
      ids.map { history.files[$0]?.name } == [fixture.lastPathComponent, "Second.mp4", "Third.mp4"])
    #expect(window.playback === playing && window.playlist.current == ids[0])
    window.move(from: [2], to: 0)
    #expect(window.playlist.items == [ids[2], ids[0], ids[1]])
    window.remove(ids[2])
    #expect(window.playback === playing)
    window.remove(ids[0])
    #expect(window.playlist.current == ids[1])
    try await wait(window) { window.playback?.picture != nil }
    window.remove(ids[1])
    #expect(window.playlist == Playlist())
    #expect(window.playback == nil)
    try await wait(window) { session == nil }
  }

  @Test func pausedWindowsShareTheLastExplicitSeek() async throws {
    window.accept([fixture], action: .open)
    try await wait(window) { window.playback?.picture != nil }
    let id = try #require(window.playlist.current)
    window.togglePlayPause()
    window.seek(to: 0)

    let other = PlayerWindow(history: history)
    defer { other.close() }
    other.restore(try JSONEncoder().encode(window.playlist))
    try await wait(other) { other.playback?.picture != nil }
    other.seek(to: 2)
    #expect(history.position(for: id) == 2)
    window.seek(to: 0)
    #expect(history.position(for: id) == nil)
    other.close()
    #expect(history.position(for: id) == nil)
  }

  @Test(arguments: [false, true])
  func reopenAtPlaybackBoundary(atEnd: Bool) async throws {
    window.accept([fixture, try copy("Next.mp4")], action: .open)
    try await wait(window) { window.playback?.picture != nil }
    let id = try #require(window.playlist.current)
    let player = try #require(window.playback)
    window.togglePlayPause()
    window.seek(to: 2)
    #expect(history.position(for: id) == 2)
    window.seek(to: atEnd ? player.duration.seconds : 0)
    if atEnd { try await wait(window) { player.isFinished } }
    #expect(window.playlist.current == id)
    #expect(history.position(for: id) == nil)
    window.select(id)
    try await wait(window) { window.playback?.picture != nil }
    #expect(window.playback?.isPlaying == true)
  }
}
