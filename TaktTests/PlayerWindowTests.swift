// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AVFoundation
import AppKit
import CoreMedia
import Foundation
import NowPlaying
import Testing

@testable import Takt

// Every autoplaying window can claim the process-wide Now Playing session.
@Suite(.serialized) @MainActor
final class PlayerWindowTests {
  private let suite = UUID().uuidString
  private let defaults: UserDefaults
  private let fixture: URL
  private let directory: URL
  private let bookmarks: URL
  private let window: PlayerWindow
  private var history: PlaybackHistory { window.history }

  init() throws {
    defaults = try #require(UserDefaults(suiteName: suite))
    fixture = try TestMedia.url("Orbit.mp4")
    directory = FileManager.default.temporaryDirectory.appending(path: suite)
    bookmarks = directory.appending(path: "Bookmarks.plist")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    window = PlayerWindow(history: PlaybackHistory(defaults: defaults, bookmarksURL: bookmarks))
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

  private func wait(
    _ window: PlayerWindow, sourceLocation: SourceLocation = #_sourceLocation,
    for condition: () -> Bool
  ) async throws {
    try await waitForPlayback(
      window.playback, error: window.error, sourceLocation: sourceLocation, until: condition)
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

    let restored = PlayerWindow(
      history: PlaybackHistory(defaults: defaults, bookmarksURL: bookmarks))
    defer { restored.close() }
    restored.restore(scene)
    try await wait(restored) { restored.playback?.picture?.time.seconds == 2 }
    #expect(restored.playlist.items == ids)
    #expect(restored.playback?.isPlaying == false)

    restored.close()
    try FileManager.default.removeItem(at: second)
    restored.select(ids[1])
    try await wait(restored) { restored.error != nil }
    #expect(restored.needsRelocation)
    restored.accept([fixture], action: .locate(ids[1]))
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

  @Test func publishesEmbeddedArtworkAndMusicTags() async throws {
    // Use an existing movie frame as a non-square cover without an extra fixture.
    let asset = AVURLAsset(url: fixture)
    let frame = try await AVAssetImageGenerator(asset: asset).image(at: .zero).image
    let jpeg = try #require(
      NSBitmapImageRep(cgImage: frame).representation(using: .jpeg, properties: [:]))
    let export = try #require(
      AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetAppleM4A))
    func tag(_ identifier: AVMetadataIdentifier, _ value: NSCopying & NSObjectProtocol)
      -> AVMetadataItem
    {
      let item = AVMutableMetadataItem()
      item.identifier = identifier
      item.value = value
      return item
    }
    export.metadata = [
      tag(.iTunesMetadataSongName, "Orbit" as NSString),
      tag(.iTunesMetadataArtist, "Takt" as NSString),
      tag(.iTunesMetadataAlbum, "Signals" as NSString),
      tag(.iTunesMetadataCoverArt, jpeg as NSData),
    ]
    let url = directory.appending(path: "Audio.m4a")
    try await export.export(to: url, as: .m4a)
    window.accept([url], action: .open)
    try await wait(window) { window.session != nil }
    let info = try #require(window.playback?.info)
    #expect(info.hasAudio && !info.hasVideo)
    let cover = try #require(info.artwork)
    #expect(cover.width == 1024)
    #expect(
      abs(Double(cover.width) / Double(cover.height) - Double(frame.width) / Double(frame.height))
        < 0.01)
    let music = try #require(window.content as? MusicContent)
    #expect(music.songTitle == "Orbit" && music.artistName == "Takt")
    #expect(music.albumName == "Signals" && music.artwork != nil)
    window.accept([fixture], action: .open)
    try await wait(window) { window.playback?.picture != nil }
    #expect(window.content?.artwork == nil)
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
      window.playlist.current == nextID && (window.playback?.position.seconds ?? 0) > 0
    }
    #expect(window.session === firstSession)
    #expect(!firstSession.isApplicationPrimary && other.session?.isApplicationPrimary == true)
  }

  @Test func stepsInOrderAndDiscardsPendingStepsOnSeek() async throws {
    window.accept([try TestMedia.url("Sparse.webm")], action: .open)
    try await wait(window) { window.playback?.picture != nil }
    let player = try #require(window.playback)
    window.step(.next)
    window.step(.next)
    try await wait(window) { player.picture?.time.seconds == 2 }
    #expect(!player.isPlaying)
    window.step(.previous)
    window.step(.previous)
    window.seek(to: 1.5)
    try await wait(window) { !player.isSeeking }
    #expect(player.position.seconds == 1.5 && player.picture?.time.seconds == 1)
  }

  @Test func dropsSubtitlesIntoThePlayingWindow() async throws {
    let captions = try TestMedia.url("caption.srt")
    window.accept([captions, fixture], action: .open)
    try await wait(window) { window.playback?.subtitleTrack != nil }
    let player = try #require(window.playback)
    let playlist = window.playlist
    #expect(player.isPlaying && player.subtitleSelection == .external(captions))

    player.subtitleDelay = 100
    let original = try #require(player.subtitleTrack)
    let damaged = directory.appending(path: "Broken.srt")
    try Data("Invalid subtitle file".utf8).write(to: damaged)
    window.accept([damaged], action: .open)
    try await wait(window) { player.subtitleError != nil }
    #expect(player.subtitleTrack === original && player.subtitleSelection == .external(captions))
    #expect(player.subtitleDelay == 100)
    window.accept([captions], action: .open)
    try await wait(window) { player.subtitleTrack != nil && player.subtitleTrack !== original }
    #expect(window.playback === player && window.playlist == playlist)
    #expect(player.subtitleError == nil && player.isPlaying && player.subtitleDelay == 0)
  }

  @Test func clearingRecentKeepsBookmarksAndResumePositions() throws {
    let ids = try history.remember([fixture, copy("Other.mp4")])
    for id in [ids[0], ids[1], ids[0]] { history.didOpen(id) }
    #expect(history.recent == ids)
    history.save(2, for: ids[0])
    history.removeRecent(ids[0])
    let remaining = PlaybackHistory(defaults: defaults, bookmarksURL: bookmarks)
    #expect(remaining.recent == [ids[1]] && remaining.launchFile == ids[1])
    history.clearRecent()
    let reopened = PlaybackHistory(defaults: defaults, bookmarksURL: bookmarks)
    #expect(reopened.recent.isEmpty && reopened.launchFile == nil)
    #expect(reopened.position(for: ids[0]) == 2)
    #expect(try reopened.resolve(ids[0]).lastPathComponent == fixture.lastPathComponent)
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
