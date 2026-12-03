import AppKit
import CoreText
import Vision
import XCTest

final class WorkflowTests: XCTestCase {
  var root: URL!
  override func setUpWithError() throws {
    root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
  }
  override func tearDownWithError() throws { try FileManager.default.removeItem(at: root) }
  func sample(_ shade: Int) throws -> Data {
    let c = try Raster.context(width: 600, height: 250)
    c.setFillColor(CGColor(gray: CGFloat(shade) / 15, alpha: 1))
    c.fill(CGRect(x: 0, y: 0, width: 600, height: 250))
    return try ThumbnailService.encode(XCTUnwrap(c.makeImage()))
  }
  func testLiveDirectoryBurstSwitchAndPartialWrite() async throws {
    let first = root.appendingPathComponent("First")
    let next = root.appendingPathComponent("Next")
    for dir in [first, next] {
      try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }
    let prior = first.appendingPathComponent("Screenshot 2026-01-01 old.png")
    try sample(0).write(to: prior)
    let monitor = ScreenshotMonitor()
    let burst = expectation(description: "Ten distinct completed files")
    burst.expectedFulfillmentCount = 10
    let switched = expectation(description: "Finished partial in second folder")
    let ready = expectation(description: "Baseline ready")
    let ready2 = expectation(description: "Second baseline ready")
    let unexpected = expectation(
      description: "No imports of baseline, unrelated PNG or previous folder")
    unexpected.isInverted = true
    monitor.receive = { url, _ in
      if url.lastPathComponent.hasSuffix("partial.png") {
        switched.fulfill()
      } else if url.lastPathComponent.contains("burst") {
        burst.fulfill()
      } else {
        unexpected.fulfill()
      }
    }
    monitor.configure([first]) { ready.fulfill() }
    await fulfillment(of: [ready], timeout: 3)
    try FileManager.default.moveItem(
      at: prior, to: first.appendingPathComponent("Screenshot 2026-01-01 renamed.png"))
    try sample(0).write(to: first.appendingPathComponent("wallpaper.png"))
    for n in 0..<10 {
      try sample(n).write(
        to: first.appendingPathComponent("Screenshot 2026-01-01 burst-\(n).png"), options: .atomic)
    }
    await fulfillment(of: [burst], timeout: 8)
    monitor.configure([next]) { ready2.fulfill() }
    await fulfillment(of: [ready2], timeout: 3)
    try sample(0).write(to: first.appendingPathComponent("Screenshot 2026-01-01 stopped.png"))
    let url = next.appendingPathComponent("Screenshot 2026-01-01 partial.png")
    let full = try sample(2)
    try Data(full.prefix(8)).write(to: url)
    try await Task.sleep(for: .milliseconds(520))
    let f = try FileHandle(forWritingTo: url)
    try f.seekToEnd()
    try f.write(contentsOf: full.dropFirst(8))
    try f.close()
    await fulfillment(of: [switched], timeout: 6)
    await fulfillment(of: [unexpected], timeout: 0.3)
    let done = expectation(description: "Monitor stopped")
    monitor.configure([]) { done.fulfill() }
    await fulfillment(of: [done], timeout: 2)
  }
  func testCopyUsesOriginalBytesAndMultipleRepresentations() async throws {
    let repo = ScreenshotRepository(root: root)
    _ = try await repo.open()
    var entries: [Entry] = []
    var originals: [Data] = []
    for n in 0...1 {
      let data = try sample(n)
      originals.append(data)
      entries.append(try await repo.image(data: data, title: "Capture", kind: .screenshot).entry)
    }
    let prepared = try ClipboardService.representations(entries, paths: repo.paths)
    XCTAssertEqual(prepared.count, 2)
    for i in entries.indices {
      XCTAssertEqual(prepared[i].values["public.png"], originals[i])
      XCTAssertNotNil(prepared[i].values["public.file-url"])
    }
  }
  func testRichTextFilesLinksAndDeduplication() async throws {
    let repo = ScreenshotRepository(root: root)
    _ = try await repo.open()
    let rtf = Data(#"{\rtf1\ansi Hello}"#.utf8)
    let rich = try await repo.clip(
      kind: .richText, text: "Hello", files: [], rtf: rtf, source: "fixture.app", deduplicate: true)
    let files = [root.appendingPathComponent("one"), root.appendingPathComponent("two")]
    let file = try await repo.clip(
      kind: .files, text: nil, files: files, rtf: nil, source: nil, deduplicate: true)
    let url = "https://example.com"
    let a = try await repo.clip(
      kind: .link, text: url, files: [], rtf: nil, source: nil, deduplicate: true)
    let b = try await repo.clip(
      kind: .link, text: url, files: [], rtf: nil, source: nil, deduplicate: true)
    XCTAssertEqual(a.id, b.id)
    XCTAssertEqual(rich.source, "fixture.app")
    let reps = try ClipboardService.representations([rich, file, a], paths: repo.paths)
    XCTAssertEqual(reps.count, 4)
    XCTAssertEqual(reps[0].values["public.rtf"], rtf)
    XCTAssertEqual(reps[3].values["public.url"], Data(url.utf8))
  }
  func testDeletionAndStorageOverflow() async throws {
    let repo = ScreenshotRepository(root: root)
    _ = try await repo.open()
    let e = try await repo.clip(
      kind: .text, text: String(repeating: "x", count: 1_100_000), files: [], rtf: nil, source: nil,
      deduplicate: true)
    try await repo.clean(Limits(days: 0, count: 100, megabytes: 1, clipboardCount: 100))
    let current = await repo.list()
    XCTAssertFalse(current.contains(e))
    let visual = try await repo.image(data: sample(2), title: "Delete", kind: .screenshot).entry
    try await repo.update([visual.id]) { $0.deleted = Date(timeIntervalSinceNow: -12) }
    try await repo.clean(Limits())
    XCTAssertFalse(
      FileManager.default.fileExists(atPath: repo.paths.url(try XCTUnwrap(visual.payload)).path))
  }
  func testThousandEntryRestoreAndSearch() async throws {
    let repo = ScreenshotRepository(root: root)
    _ = try await repo.open()
    for n in 0..<1000 {
      _ = try await repo.clip(
        kind: .text, text: "Note #\(n).", files: [], rtf: nil, source: nil, deduplicate: true)
    }
    let start = ContinuousClock.now
    let restored = try await ScreenshotRepository(root: root).open()
    let found = restored.filter { $0.matches("note #998.") }
    print("1000 metadata rows: restore + search \(start.duration(to:.now))")
    XCTAssertEqual(restored.count, 1000)
    XCTAssertEqual(found.count, 1)
  }
  func testVisionOnPrintedEnglish() async throws {
    let c = try Raster.context(width: 1000, height: 220)
    c.setFillColor(CGColor(gray: 1, alpha: 1))
    c.fill(CGRect(x: 0, y: 0, width: 1000, height: 220))
    let title = NSAttributedString(
      string: "SnapIsland capture",
      attributes: [
        .font: CTFontCreateWithName("Helvetica" as CFString, 70, nil),
        .foregroundColor: NSColor.black,
      ])
    c.textPosition = CGPoint(x: 36, y: 90)
    CTLineDraw(CTLineCreateWithAttributedString(title), c)
    let url = root.appendingPathComponent("ocr.png")
    try ThumbnailService.encode(XCTUnwrap(c.makeImage())).write(to: url)
    do {
      let result = try await OCRService().recognize(url)
      XCTAssertTrue(result.localizedCaseInsensitiveContains("capture"), result)
    } catch let error as NSError
      where error.domain == NSOSStatusErrorDomain && error.code == -6662
      && CGSessionCopyCurrentDictionary() == nil
    {
      throw XCTSkip(
        "Vision cannot allocate its video pixel buffer in this session without WindowServer: "
          + error.localizedDescription)
    }
  }
  func testAutoCopyModesAndClipboardRaces() {
    XCTAssertFalse(AutoCopy.off.allowsNewCapture(createdInApp: true))
    XCTAssertTrue(AutoCopy.every.allowsNewCapture(createdInApp: false))
    XCTAssertFalse(AutoCopy.own.allowsNewCapture(createdInApp: false))
    XCTAssertTrue(AutoCopy.own.allowsNewCapture(createdInApp: true))
    XCTAssertFalse(ClipboardService.permitsWrite(expected: 5, current: 6))
    XCTAssertTrue(ClipboardService.permitsWrite(expected: 5, current: 5))
    XCTAssertTrue(ClipboardService.permitsWrite(expected: nil, current: 6))
  }
  func testRotationCropGridAndZIP() async throws {
    let url = root.appendingPathComponent("shot.png")
    try sample(5).write(to: url)
    let crop = Mark(
      tool: .crop, points: [.zero, CGPoint(x: 0.5, y: 1)], color: CGColor(gray: 0, alpha: 1),
      weight: 2, text: "")
    var rotate = crop
    rotate.tool = .rotate
    let result = try ImageEditingService.render(url, edits: [crop, rotate], preview: false)
    XCTAssertEqual(result.width, 250)
    XCTAssertEqual(result.height, 300)
    var montage = Montage()
    montage.mode = .grid
    XCTAssertThrowsError(
      try ImageExportService.combine(
        Array(repeating: url, count: 5), options: montage, preview: true))
    let repo = ScreenshotRepository(root: root)
    _ = try await repo.open()
    let e = try await repo.image(file: url, kind: .screenshot).entry
    let out = root.appendingPathComponent("export.zip")
    try ImageExportService.zip([e, e], paths: repo.paths, to: out)
    let archive = try Data(contentsOf: out)
    XCTAssertEqual(archive.prefix(4), Data([0x50, 0x4b, 0x03, 0x04]))
    XCTAssertNotNil(archive.range(of: Data("shot 2.png".utf8)))
  }
}
