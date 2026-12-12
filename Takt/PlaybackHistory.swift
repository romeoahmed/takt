// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import OSLog
import Observation

@Observable @MainActor
final class PlaybackHistory {
  struct File: Codable {
    let path: String
    let bookmark: Data

    init(_ url: URL) throws {
      // Create the bookmark while the panel or the resolved URL still grants access.
      let scoped = url.startAccessingSecurityScopedResource()
      defer { if scoped { url.stopAccessingSecurityScopedResource() } }
      guard url.isFileURL,
        try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true
      else { throw PlaybackError("Choose a local media file.") }
      path = url.standardizedFileURL.path
      bookmark = try url.bookmarkData(options: [
        .withSecurityScope, .securityScopeAllowOnlyReadAccess,
      ])
    }

    var url: URL { URL(filePath: path) }
    var name: String { url.lastPathComponent }
  }

  private let defaults: UserDefaults
  private let bookmarksURL: URL
  private var positions: [String: Double]
  private(set) var files: [UUID: File]
  private(set) var recent: [UUID] {
    didSet { defaults.set(recent.map(\.uuidString), forKey: "history.recent") }
  }
  var launchFile: UUID?

  init(
    defaults: UserDefaults = .standard,
    bookmarksURL: URL = URL.applicationSupportDirectory.appending(path: "Bookmarks.plist")
  ) {
    self.defaults = defaults
    self.bookmarksURL = bookmarksURL
    let data = try? Data(contentsOf: bookmarksURL)
    let files =
      data.flatMap { try? PropertyListDecoder().decode([UUID: File].self, from: $0) } ?? [:]
    self.files = files
    positions = defaults.dictionary(forKey: "history.positions") as? [String: Double] ?? [:]
    let saved = defaults.stringArray(forKey: "history.recent") ?? []
    recent = saved.compactMap(UUID.init(uuidString:)).filter { files[$0] != nil }
    launchFile = recent.first
  }

  func remember(_ urls: [URL]) throws -> [UUID] {
    var updated = files
    var idsByPath: [String: UUID] = [:]
    for (id, file) in files { idsByPath[file.path] = id }
    var seen: Set<String> = []
    let ids = try urls.compactMap { url -> UUID? in
      let path = url.standardizedFileURL.path
      guard seen.insert(path).inserted else { return nil }
      let file = try File(url)
      let id = idsByPath[path] ?? UUID()
      updated[id] = file
      return id
    }
    try store(updated)
    return ids
  }

  func relocate(_ id: UUID, to url: URL) throws {
    var updated = files
    updated[id] = try File(url)
    try store(updated)
  }

  private func store(_ updated: [UUID: File]) throws {
    // Bookmarks can grow with every playlist. Position updates never rewrite this archive.
    try FileManager.default.createDirectory(
      at: bookmarksURL.deletingLastPathComponent(), withIntermediateDirectories: true)
    try PropertyListEncoder().encode(updated).write(to: bookmarksURL, options: .atomic)
    files = updated
  }

  func resolve(_ id: UUID) throws -> URL {
    guard let file = files[id] else { throw CocoaError(.fileNoSuchFile) }
    var stale = false
    let url = try URL(
      resolvingBookmarkData: file.bookmark, options: [.withSecurityScope, .withoutUI],
      relativeTo: nil, bookmarkDataIsStale: &stale)
    if stale || url.standardizedFileURL.path != file.path {
      do { try relocate(id, to: url) } catch {
        Logger(subsystem: Bundle.main.bundleIdentifier ?? "Takt", category: "Bookmarks")
          .warning("Could not renew a resolved bookmark: \(error.localizedDescription)")
      }
    }
    return url
  }

  func didOpen(_ id: UUID) {
    recent = [id] + recent.lazy.filter { $0 != id }.prefix(9)
  }

  func removeRecent(_ id: UUID) {
    recent.removeAll { $0 == id }
    if launchFile == id { launchFile = recent.first }
  }

  func clearRecent() {
    recent = []
    launchFile = nil
  }

  func position(for id: UUID) -> Double? { positions[id.uuidString] }
  func save(_ seconds: Double?, for id: UUID) {
    guard positions[id.uuidString] != seconds else { return }
    positions[id.uuidString] = seconds
    defaults.set(positions, forKey: "history.positions")
  }
}
