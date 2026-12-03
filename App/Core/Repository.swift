import Foundation
import ImageIO
import SwiftData
import UniformTypeIdentifiers

struct ImportResult {
  var entry: Entry
  var inserted: Bool
}

actor ScreenshotRepository {
  nonisolated let paths: AssetPaths
  private var context: ModelContext?
  private var records: [UUID: StoredEntry] = [:]
  private var entries: [UUID: Entry] = [:]
  init(root: URL) { paths = AssetPaths(root: root) }

  func open() throws -> [Entry] {
    if context == nil {
      try paths.create()
      let cfg = ModelConfiguration(
        url: paths.url("Metadata/Library.store"), cloudKitDatabase: .none)
      let container = try ModelContainer(for: StoredEntry.self, configurations: cfg)
      let ctx = ModelContext(container)
      ctx.autosaveEnabled = false
      let rows = try ctx.fetch(FetchDescriptor<StoredEntry>())
      for row in rows {
        let entry = try JSONDecoder().decode(Entry.self, from: row.encoded)
        records[entry.id] = row
        entries[entry.id] = entry
      }
      context = ctx
      try sweepOrphans()
    }
    return list()
  }
  func list() -> [Entry] {
    entries.values.filter { $0.deleted == nil }.sorted { $0.date > $1.date }
  }
  private func put(_ e: Entry) throws {
    guard let context else { throw LibraryError.missingFile }
    let row: StoredEntry
    if let existing = records[e.id] {
      row = existing
      row.encoded = try JSONEncoder().encode(e)
    } else {
      row = try StoredEntry(e)
      context.insert(row)
    }
    do { try context.save() } catch {
      context.rollback()
      throw error
    }
    records[e.id] = row
    entries[e.id] = e
  }
  private func match(_ digest: String) -> Entry? {
    entries.values.first { $0.digest == digest && $0.deleted == nil }
  }

  func image(
    data: Data, title: String, kind: ItemKind, clipboard: Bool = false, source: String? = nil,
    deduplicate: Bool = true
  ) throws -> ImportResult {
    guard data.count <= 256_000_000 else { throw LibraryError.tooLarge }
    let digest = checksum(data)
    if deduplicate, var old = match(digest) {
      if clipboard && !old.clipboard {
        old.clipboard = true
        try put(old)
      }
      if kind == .screenshot && old.kind == .image {
        old.kind = .screenshot
        try put(old)
      }
      return ImportResult(entry: old, inserted: false)
    }
    guard let src = CGImageSourceCreateWithData(data as CFData, nil),
      CGImageSourceGetStatus(src) == .statusComplete,
      let uti = CGImageSourceGetType(src),
      let ext = UTType(uti as String)?.preferredFilenameExtension
    else { throw LibraryError.invalidImage }
    let thumb = try ThumbnailService.encode(ThumbnailService.decode(src, max: 420))
    guard CGImageSourceGetStatusAtIndex(src, 0) == .statusComplete else {
      throw LibraryError.invalidImage
    }
    var e = Entry(
      title: title, kind: kind, digest: digest, bytes: data.count + thumb.count, source: source,
      clipboard: clipboard)
    let asset = "\(kind == .edited ? "Edited" : "Originals")/\(e.id).\(ext)"
    let miniature = "Thumbnails/\(e.id).png"
    e.payload = asset
    e.thumbnail = miniature
    do {
      try data.write(to: paths.url(asset), options: .atomic)
      try thumb.write(to: paths.url(miniature), options: .atomic)
      try put(e)
    } catch {
      for name in [asset, miniature] { try? FileManager.default.removeItem(at: paths.url(name)) }
      throw error
    }
    return ImportResult(entry: e, inserted: true)
  }
  func image(file: URL, kind: ItemKind, source: String? = nil) throws -> ImportResult {
    let size = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
    guard size <= 256_000_000 else { throw LibraryError.tooLarge }
    return try image(
      data: Data(contentsOf: file, options: .mappedIfSafe),
      title: file.deletingPathExtension().lastPathComponent,
      kind: kind, source: source)
  }
  func clip(
    kind: ItemKind, text: String?, files: [URL], rtf: Data?, source: String?, deduplicate: Bool
  ) throws -> Entry {
    let data = try rtf ?? (files.isEmpty ? Data((text ?? "").utf8) : JSONEncoder().encode(files))
    guard data.count <= 16_000_000 else { throw LibraryError.tooLarge }
    let digest = kind.rawValue + checksum(data)
    if deduplicate, let old = match(digest) { return old }
    let title =
      files.isEmpty
      ? String((text ?? "").prefix(90)) : files.map(\.lastPathComponent).joined(separator: ", ")
    var e = Entry(
      title: title, kind: kind, digest: digest, bytes: data.count, text: text, source: source,
      files: files, clipboard: true)
    do {
      if let text, text.utf8.count > 8192 {
        guard text.utf8.count <= 16_000_000 else { throw LibraryError.tooLarge }
        let path = "Clipboard/\(e.id).txt"
        try Data(text.utf8).write(to: paths.url(path), options: .atomic)
        e.fullTextPath = path
        e.text = String(text.prefix(1024))
        if rtf != nil { e.bytes += text.utf8.count }
      }
      if let rtf {
        let path = "Clipboard/\(e.id).rtf"
        try rtf.write(to: paths.url(path), options: .atomic)
        e.payload = path
      }
      try put(e)
    } catch {
      for path in [e.payload, e.fullTextPath].compactMap({ $0 }) {
        try? FileManager.default.removeItem(at: paths.url(path))
      }
      throw error
    }
    return e
  }
  func update(_ ids: Set<UUID>, _ change: @Sendable (inout Entry) -> Void) throws {
    guard let context else { throw LibraryError.missingFile }
    var changed: [UUID: Entry] = [:]
    do {
      for id in ids {
        guard var e = entries[id], let row = records[id] else { continue }
        change(&e)
        row.encoded = try JSONEncoder().encode(e)
        changed[id] = e
      }
      try context.save()
    } catch {
      context.rollback()
      throw error
    }
    entries.merge(changed) { _, new in new }
  }
  func eraseHistory() throws {
    guard let context else { throw LibraryError.missingFile }
    for row in records.values { context.delete(row) }
    do { try context.save() } catch {
      context.rollback()
      throw error
    }
    records.removeAll()
    entries.removeAll()
    try sweepOrphans()
    try clearCache()
  }
  func clean(_ limits: Limits, now: Date = Date()) throws {
    var count = 0
    var bytes = 0
    var clips = 0
    let sorted = entries.values.sorted { $0.date > $1.date }
    for e in sorted where e.pinned != nil && e.deleted == nil {
      count += 1
      bytes += e.bytes
      if e.clipboard { clips += 1 }
    }
    for e in sorted {
      if let deleted = e.deleted {
        if now.timeIntervalSince(deleted) >= 10 { try purge(e) }
        continue
      }
      guard e.pinned == nil else { continue }
      let expired = limits.days > 0 && now.timeIntervalSince(e.date) > Double(limits.days) * 86400
      if expired || count >= limits.count || bytes + e.bytes > limits.megabytes * 1_048_576
        || (e.clipboard && clips >= limits.clipboardCount)
      {
        try purge(e)
      } else {
        count += 1
        bytes += e.bytes
        if e.clipboard { clips += 1 }
      }
    }
  }
  private func purge(_ e: Entry) throws {
    guard let context, let row = records[e.id] else { return }
    context.delete(row)
    do { try context.save() } catch {
      context.rollback()
      throw error
    }
    records.removeValue(forKey: e.id)
    entries.removeValue(forKey: e.id)
    for name in [e.payload, e.thumbnail, e.fullTextPath].compactMap({ $0 })
    where FileManager.default.fileExists(atPath: paths.url(name).path) {
      try FileManager.default.removeItem(at: paths.url(name))
    }
  }
  func clearCache() throws {
    for url in try FileManager.default.contentsOfDirectory(
      at: paths.url("Cache"), includingPropertiesForKeys: nil)
    {
      try FileManager.default.removeItem(at: url)
    }
    ThumbnailService.cache.removeAllObjects()
  }
  func sweepOrphans() throws {
    let used = Set(
      entries.values.flatMap { [$0.payload, $0.thumbnail, $0.fullTextPath].compactMap { $0 } })
    for dir in ["Originals", "Edited", "Clipboard", "Thumbnails"] {
      for url in try FileManager.default.contentsOfDirectory(
        at: paths.url(dir), includingPropertiesForKeys: nil)
      where UUID(uuidString: url.deletingPathExtension().lastPathComponent) != nil
        && !used.contains(dir + "/" + url.lastPathComponent)
      {
        try FileManager.default.removeItem(at: url)
      }
    }
  }
  func usage() -> Int {
    let enumerator = FileManager.default.enumerator(
      at: paths.root, includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey])
    var bytes = 0
    while let url = enumerator?.nextObject() as? URL {
      if let v = try? url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]),
        v.isRegularFile == true
      {
        bytes += v.fileSize ?? 0
      }
    }
    return bytes
  }
}
