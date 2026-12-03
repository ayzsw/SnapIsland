import ServiceManagement
import SwiftUI
import UniformTypeIdentifiers

enum Shelf: String, CaseIterable {
  case screenshots = "Screenshots"
  case clipboard = "Clipboard"
  case pinned = "Pinned"
}
@MainActor final class Library: ObservableObject {
  let repo: ScreenshotRepository
  let prefs: SettingsManager
  let watcher = ScreenshotMonitor(), pasteboard = ClipboardMonitor(), vision = OCRService()
  @Published var entries: [Entry] = []
  @Published var shelf = Shelf.screenshots
  @Published var search = "" { didSet { if oldValue != search { findFullText() } } }
  @Published private var textMatches = Set<UUID>()
  private var searchTask: Task<Void, Never>?
  @Published var selected = Set<UUID>()
  @Published var selecting = false
  @Published var focused: UUID?
  @Published var unread = 0
  @Published var notice = ""
  @Published var recent: UUID?
  @Published var copied: UUID?
  @Published var undoIDs = Set<UUID>()
  @Published var expanded: Int?
  @Published var storageBytes = 0
  @Published var problem = ""
  weak var windows: IslandWindowManager?
  weak var app: AppDelegate?
  private var feedbackTask: Task<Void, Never>?
  private var housekeeping: Task<Void, Never>?
  private var undoTask: Task<Void, Never>?
  private var indexing: Task<Void, Never>?
  private var failedOCR = Set<UUID>()
  private var folders: [URL] = []
  private var started = false
  private var fileQueue: [(URL, FileStamp, Int)] = []
  private var processingFiles = false
  init(repo: ScreenshotRepository, prefs: SettingsManager) {
    self.repo = repo
    self.prefs = prefs
  }
  var visible: [Entry] {
    let filtered = entries.filter { e in
      let inTab =
        shelf == .pinned ? e.pinned != nil : shelf == .clipboard ? e.clipboard : e.kind.visual
      return inTab && (e.matches(search) || textMatches.contains(e.id))
    }
    return shelf == .pinned ? filtered.sorted { ($0.pinned ?? 0) < ($1.pinned ?? 0) } : filtered
  }
  var selection: [Entry] { visible.filter { selected.contains($0.id) } }
  private func findFullText() {
    searchTask?.cancel()
    textMatches.removeAll()
    let needle = search.trimmingCharacters(in: .whitespacesAndNewlines)
    let large = entries.filter { $0.fullTextPath != nil }
    guard !needle.isEmpty, !large.isEmpty else { return }
    let paths = repo.paths
    searchTask = Task {
      try? await Task.sleep(for: .milliseconds(180))
      guard !Task.isCancelled else { return }
      let job = Task.detached(priority: .utility) {
        var found = Set<UUID>()
        for e in large {
          if Task.isCancelled { break }
          if (try? paths.text(for: e))?.localizedCaseInsensitiveContains(needle) == true {
            found.insert(e.id)
          }
        }
        return found
      }
      let found = await withTaskCancellationHandler(
        operation: { await job.value }, onCancel: { job.cancel() })
      if !Task.isCancelled { textMatches = found }
    }
  }
  func eraseHistory() {
    undoTask?.cancel()
    undoIDs.removeAll()
    failedOCR.removeAll()
    run { [self] in
      try await repo.eraseHistory()
      await vision.clearCache()
      resetSelection()
      await refresh()
      search = ""
      feedback(L("Deleted"))
    }
  }
  func run(_ operation: @escaping @MainActor () async throws -> Void) {
    Task {
      do { try await operation() } catch is CancellationError {} catch {
        report(error.localizedDescription)
      }
    }
  }
  func report(_ message: String) {
    problem = message
    feedback(message)
  }
  func feedback(_ text: String, image: UUID? = nil, copy: UUID? = nil) {
    feedbackTask?.cancel()
    notice = text
    recent = image
    copied = copy
    feedbackTask = Task {
      try? await Task.sleep(for: .seconds(2.4))
      guard !Task.isCancelled else { return }
      notice = ""
      recent = nil
      copied = nil
    }
  }
  func start() async throws {
    entries = try await repo.open()
    try await repo.clean(prefs.value.limits)
    await refresh()
    started = true
    watcher.receive = { [weak self] url, stamp in
      Task { @MainActor in self?.detected(url, stamp: stamp) }
    }
    watcher.problem = { [weak self] message in Task { @MainActor in self?.report(message) } }
    configure()
    housekeeping = Task {
      var cycles = 0
      while !Task.isCancelled {
        try? await Task.sleep(for: .seconds(30))
        guard !Task.isCancelled else { return }
        configureFolders()
        watcher.reconnect()
        cycles += 1
        if cycles % 60 == 0 { run { try await self.maintain() } }
      }
    }
  }
  func configureFolders() {
    let p = prefs.value
    let wanted =
      p.welcomeDone && !p.paused
      ? ((p.useSystemFolder ? [ScreenshotDetector.systemFolder()] : [])
        + p.folders.map { URL(fileURLWithPath: $0) }) : []
    if wanted != folders {
      folders = wanted
      watcher.configure(wanted)
    }
  }
  func configure() {
    guard started else { return }
    configureFolders()
    pasteboard.stop()
    let p = prefs.value
    if p.welcomeDone && !p.paused && !p.clipboardPaused && p.clipboardEnabled {
      pasteboard.start(excluded: p.exclusions, active: { [weak self] in self?.expanded != nil }) {
        [weak self] snapshot in
        guard let self else { return }
        do {
          switch snapshot {
          case .image(let data, let source):
            let result = try await repo.image(
              data: data, title: L("Clipboard image"), kind: .image, clipboard: true,
              source: source, deduplicate: p.deduplicate)
            if result.inserted { announce(result.entry) }
          case .item(let kind, let text, let files, let rtf, let source):
            _ = try await repo.clip(
              kind: kind, text: text, files: files, rtf: rtf, source: source,
              deduplicate: p.deduplicate)
          }
          try await maintain()
        } catch { report(error.localizedDescription) }
      }
    }
    if p.paused { indexing?.cancel() } else { indexNext() }
  }
  func detected(_ url: URL, stamp: FileStamp) {
    guard !prefs.value.paused,
      folders.contains(where: {
        $0.standardizedFileURL.path == url.deletingLastPathComponent().standardizedFileURL.path
      })
    else { return }
    fileQueue.append((url, stamp, NSPasteboard.general.changeCount))
    guard !processingFiles else { return }
    processingFiles = true
    Task {
      defer { processingFiles = false }
      var previousBoardWrite: (initial: Int, final: Int)?
      while !fileQueue.isEmpty {
        let (file, stamp, expected) = fileQueue.removeFirst()
        guard !prefs.value.paused,
          folders.contains(where: {
            $0.standardizedFileURL.path == file.deletingLastPathComponent().standardizedFileURL.path
          }),
          FileStamp(file) == stamp
        else { continue }
        do {
          let result = try await repo.image(
            file: file, kind: .screenshot,
            source: file.deletingLastPathComponent().lastPathComponent)
          guard result.inserted else {
            await refresh()
            continue
          }
          announce(result.entry)
          if prefs.value.autoCopy.allowsNewCapture(createdInApp: false) && !prefs.value.paused {
            let count =
              previousBoardWrite?.initial == expected
              ? previousBoardWrite?.final ?? expected : expected
            if NSPasteboard.general.changeCount == count,
              try await copyNow([result.entry], expected: count)
            {
              previousBoardWrite = (expected, NSPasteboard.general.changeCount)
            }
          }
          if prefs.value.moveOriginals, let payload = result.entry.payload {
            let stored = repo.paths.url(payload)
            try await Task.detached(priority: .utility) {
              try ScreenshotMonitor.trashVerified(file, originalStamp: stamp, stored: stored)
            }.value
          }
          try await maintain()
        } catch { report(error.localizedDescription) }
      }
    }
  }
  func manual(_ urls: [URL], ownCapture: Bool = false) {
    let count = NSPasteboard.general.changeCount
    run { [self] in
      for url in urls {
        if ScreenshotDetector.isImage(url) {
          let result = try await repo.image(file: url, kind: .screenshot)
          if result.inserted { announce(result.entry) }
          if ownCapture && prefs.value.autoCopy.allowsNewCapture(createdInApp: true) {
            try await copyNow([result.entry], expected: count)
          }
        } else {
          _ = try await repo.clip(
            kind: .files, text: nil, files: [url], rtf: nil, source: nil, deduplicate: true)
        }
        if ownCapture { try? FileManager.default.removeItem(at: url) }
      }
      try await maintain()
    }
  }
  func announce(_ entry: Entry) {
    if expanded == nil { unread += 1 }
    if prefs.value.animations { feedback(L("New capture"), image: entry.id) }
  }
  func refresh() async {
    entries = await repo.list()
    selected.formIntersection(Set(entries.map(\.id)))
    if let focused, !entries.contains(where: { $0.id == focused }) { self.focused = nil }
    indexNext()
  }
  func maintain() async throws {
    try await repo.clean(prefs.value.limits)
    await refresh()
  }
  func indexNext() {
    guard prefs.value.welcomeDone, !prefs.value.paused, indexing == nil else { return }
    guard
      let e = entries.first(where: {
        $0.kind.visual && $0.recognized == nil && !failedOCR.contains($0.id)
      }), let file = e.payload
    else { return }
    indexing = Task(priority: .background) {
      do {
        try await Task.sleep(for: .milliseconds(550))
        let text = try await vision.recognize(repo.paths.url(file))
        try await repo.update([e.id]) { $0.recognized = text }
        if let i = entries.firstIndex(where: { $0.id == e.id }) { entries[i].recognized = text }
      } catch is CancellationError {} catch { failedOCR.insert(e.id) }
      indexing = nil
      indexNext()
    }
  }
  func switchTab(_ tab: Shelf) {
    shelf = tab
    search = ""
    resetSelection()
  }
  func resetSelection() {
    selected.removeAll()
    selecting = false
    focused = nil
  }
  func click(_ e: Entry, flags: NSEvent.ModifierFlags, long: Bool = false) {
    if flags.contains(.shift), let anchor = focused,
      let a = visible.firstIndex(where: { $0.id == anchor }),
      let b = visible.firstIndex(where: { $0.id == e.id })
    {
      selecting = true
      selected.formUnion(visible[min(a, b)...max(a, b)].map(\.id))
      return
    }
    focused = e.id
    if long || flags.contains(.command) || flags.contains(.shift) || selecting {
      selecting = true
      if selected.contains(e.id) { selected.remove(e.id) } else { selected.insert(e.id) }
    } else {
      copy([e])
    }
  }
  func copy(_ items: [Entry], paste: Bool = false) {
    let session = windows?.sessionID
    run { [self] in
      try await copyNow(items)
      feedback(L("Copied"), copy: items.first?.id)
      if paste {
        windows?.close()
        app?.pasteToPrevious()
      } else if prefs.value.closeAfterCopy {
        try await Task.sleep(for: .milliseconds(280))
        if let session, windows?.sessionID == session, copied == items.first?.id {
          windows?.close()
        }
      }
    }
  }
  @discardableResult func copyNow(_ entries: [Entry], expected: Int? = nil) async throws -> Bool {
    let paths = repo.paths
    let items = try await Task.detached(priority: .userInitiated) {
      try ClipboardService.representations(entries, paths: paths)
    }.value
    guard
      ClipboardService.permitsWrite(expected: expected, current: NSPasteboard.general.changeCount)
    else { return false }
    try ClipboardService.write(items.map { $0.item() })
    return true
  }
  func pin(_ items: [Entry]) {
    let on = items.contains { $0.pinned == nil }
    let end = (entries.compactMap(\.pinned).max() ?? 0) + 1
    let ranks = Dictionary(
      uniqueKeysWithValues: items.enumerated().map { ($0.element.id, end + Double($0.offset)) })
    run { [self] in
      try await repo.update(Set(ranks.keys)) { entry in entry.pinned = on ? ranks[entry.id] : nil }
      await refresh()
    }
  }
  func reorder(_ from: UUID, before to: UUID) {
    var order = entries.filter { $0.pinned != nil }.sorted { ($0.pinned ?? 0) < ($1.pinned ?? 0) }
      .map(\.id)
    guard from != to, order.contains(from), order.contains(to) else { return }
    order.removeAll { $0 == from }
    order.insert(from, at: order.firstIndex(of: to) ?? 0)
    let ranks = Dictionary(
      uniqueKeysWithValues: order.enumerated().map { ($0.element, Double($0.offset)) })
    run { [self] in
      try await repo.update(Set(ranks.keys)) { entry in entry.pinned = ranks[entry.id] }
      await refresh()
    }
  }
  func remove(_ items: [Entry]) {
    let ids = Set(items.map(\.id))
    guard !ids.isEmpty else { return }
    run { [self] in
      try await repo.update(ids) { $0.deleted = Date() }
      undoIDs = ids
      resetSelection()
      await refresh()
      feedback(L("Deleted"))
      undoTask?.cancel()
      undoTask = Task {
        try? await Task.sleep(for: .seconds(10))
        guard !Task.isCancelled else { return }
        undoIDs.removeAll()
        run { try await self.maintain() }
      }
    }
  }
  func undo() {
    let ids = undoIDs
    undoTask?.cancel()
    undoIDs.removeAll()
    run { [self] in
      try await repo.update(ids) { $0.deleted = nil }
      await refresh()
      feedback(L("Restored"))
    }
  }
  func ocr(_ e: Entry, copy: Bool) {
    guard let path = e.payload else { return }
    run { [self] in
      let text: String
      if let known = e.recognized {
        text = known
      } else {
        text = try await vision.recognize(repo.paths.url(path))
        try await repo.update([e.id]) { $0.recognized = text }
        await refresh()
      }
      guard !text.isEmpty else { throw LibraryError.noText }
      if copy {
        let item = NSPasteboardItem()
        item.setString(text, forType: .string)
        try ClipboardService.write([item])
        feedback(L("Copied"))
      } else {
        app?.showText(text)
      }
    }
  }
  func key(_ event: NSEvent) -> Bool {
    let items = visible
    let current = focused.flatMap { id in items.firstIndex(where: { $0.id == id }) } ?? 0
    let target = selection.isEmpty ? Array(items.dropFirst(current).prefix(1)) : selection
    switch (
      event.keyCode,
      event.modifierFlags.intersection(.deviceIndependentFlagsMask).contains(.command)
    ) {
    case (53, _): windows?.close()
    case (0, true):
      selecting = true
      selected = Set(items.map(\.id))
    case (8, true), (36, _): copy(target)
    case (49, false): if let e = target.first { app?.preview(e) }
    case (51, _), (117, _): remove(target)
    case (123...126, false):
      guard !items.isEmpty else { return true }
      let step =
        [123: -1, 124: 1, 125: prefs.value.columns, 126: -prefs.value.columns][Int(event.keyCode)]
        ?? 1
      focused = items[max(0, min(items.count - 1, current + step))].id
    default: return false
    }
    return true
  }
}
