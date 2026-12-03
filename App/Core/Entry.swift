import CryptoKit
import Foundation
import SwiftData
import UniformTypeIdentifiers

enum ItemKind: String, Codable, CaseIterable {
  case screenshot, edited, image, text, richText, link, files
  var visual: Bool { [.screenshot, .edited, .image].contains(self) }
  var symbol: String {
    switch self {
    case .screenshot, .edited: return "viewfinder"
    case .image: return "photo"
    case .text: return "text.alignleft"
    case .richText: return "textformat"
    case .link: return "link"
    case .files: return "folder"
    }
  }
}
struct Entry: Codable, Identifiable, Equatable {
  var id = UUID()
  var title: String
  var kind: ItemKind
  var date = Date()
  var digest: String
  var bytes: Int
  var payload: String?
  var thumbnail: String?
  var text: String?
  var fullTextPath: String?
  var source: String?
  var files: [URL] = []
  var clipboard = false
  var pinned: Double?
  var deleted: Date?
  var recognized: String?
  func matches(_ query: String) -> Bool {
    let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !needle.isEmpty else { return true }
    return [
      title, kind.rawValue, L(kind.rawValue.capitalized), text, recognized, source,
      date.formatted(date: .numeric, time: .omitted),
      date.formatted(.iso8601.year().month().day()),
    ].compactMap { $0 }
      .contains { $0.localizedCaseInsensitiveContains(needle) }
  }
}
@Model final class StoredEntry {
  @Attribute(.unique) var key: UUID
  var encoded: Data
  init(_ entry: Entry) throws {
    key = entry.id
    encoded = try JSONEncoder().encode(entry)
  }
}
enum LibraryError: LocalizedError {
  case invalidImage, missingFile, tooLarge, noText, empty, invalidSelection
  var errorDescription: String? {
    let key: String
    switch self {
    case .invalidImage: key = "This image could not be decoded."
    case .missingFile: key = "The file is no longer available."
    case .tooLarge: key = "The image exceeds the processing limit."
    case .noText: key = "No readable text found."
    case .empty: key = "Nothing to copy."
    case .invalidSelection: key = "Select images for this action."
    }
    return L(key)
  }
}
func checksum(_ data: Data) -> String {
  SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
}
struct Limits {
  var days = 30
  var count = 1000
  var megabytes = 500
  var clipboardCount = 300
}

struct AssetPaths {
  let root: URL
  func url(_ relative: String) -> URL { root.appendingPathComponent(relative) }
  func text(for entry: Entry) throws -> String? {
    if let file = entry.fullTextPath { return try String(contentsOf: url(file), encoding: .utf8) }
    return entry.text
  }
  func create() throws {
    for name in ["Originals", "Thumbnails", "Edited", "Cache", "Metadata", "Clipboard"] {
      try FileManager.default.createDirectory(
        at: url(name), withIntermediateDirectories: true,
        attributes: [.posixPermissions: 0o700])
    }
  }
}
protocol ScreenshotAssistant {
  func analyze(image: URL, instruction: String) async throws -> String
}
