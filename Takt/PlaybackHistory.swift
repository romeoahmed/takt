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
  private(set) var files: [UUID: File]
  var launchFile: UUID?

  init(defaults: UserDefaults = .standard) {
    self.defaults = defaults
    files =
      defaults.data(forKey: "history.files").flatMap {
        try? PropertyListDecoder().decode([UUID: File].self, from: $0)
      } ?? [:]
    launchFile = defaults.string(forKey: "history.lastOpened").flatMap(UUID.init(uuidString:))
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
    defaults.set(try PropertyListEncoder().encode(updated), forKey: "history.files")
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

  private var positions: [String: Double] {
    defaults.dictionary(forKey: "history.positions") as? [String: Double] ?? [:]
  }

  func didOpen(_ id: UUID) { defaults.set(id.uuidString, forKey: "history.lastOpened") }
  func position(for id: UUID) -> Double? { positions[id.uuidString] }
  func save(_ seconds: Double?, for id: UUID) {
    var positions = self.positions
    guard positions[id.uuidString] != seconds else { return }
    positions[id.uuidString] = seconds
    defaults.set(positions, forKey: "history.positions")
  }
}
