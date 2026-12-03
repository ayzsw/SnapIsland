import AppKit
import ImageIO
import XCTest

final class SnapIslandTests: XCTestCase {
  var root: URL!
  override func setUpWithError() throws {
    root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
  }
  override func tearDownWithError() throws { try FileManager.default.removeItem(at: root) }
  func bitmap(_ n: Int = 0) throws -> Data {
    let ctx = try Raster.context(width: 600, height: 300)
    ctx.setFillColor(CGColor(red: CGFloat(n) / 12, green: 0.4, blue: 0.6, alpha: 1))
    ctx.fill(CGRect(x: 0, y: 0, width: 600, height: 300))
    return try ThumbnailService.encode(XCTUnwrap(ctx.makeImage()))
  }
  func testDetectionAndLocalizedNames() throws {
    for name in [
      "Screenshot 2026-12-03 at 12.00.00.png", "Снимок экрана 2026-12-03 в 14.05.11.png",
      "截屏2026-12-03.png",
    ] {
      XCTAssertTrue(ScreenshotDetector.matches(root.appendingPathComponent(name)))
    }
    for name in ["portrait.png", "Screenshot idea.jpg", "Screenshot 2026-12-03.txt"] {
      XCTAssertFalse(ScreenshotDetector.matches(root.appendingPathComponent(name)))
    }
  }
  func testDuplicatesBurstAndRestart() async throws {
    let repo = ScreenshotRepository(root: root)
    _ = try await repo.open()
    for n in 0..<10 {
      let data = try bitmap(n)
      let result = try await repo.image(data: data, title: "Same name", kind: .screenshot)
      XCTAssertTrue(result.inserted)
      let duplicate = try await repo.image(data: data, title: "Renamed", kind: .screenshot)
      XCTAssertFalse(duplicate.inserted)
      let thumbnail = try ThumbnailService.decode(repo.paths.url(XCTUnwrap(result.entry.thumbnail)))
      XCTAssertEqual(thumbnail.width, 420)
      XCTAssertEqual(thumbnail.height, 210)
      let payload = try XCTUnwrap(result.entry.payload)
      XCTAssertEqual(try Data(contentsOf: repo.paths.url(payload)), data)
    }
    let restored = try await ScreenshotRepository(root: root).open()
    XCTAssertEqual(restored.count, 10)
    XCTAssertEqual(Set(restored.map(\.digest)).count, 10)
  }
  func testRetentionSoftDeleteUndoAndPins() async throws {
    let repo = ScreenshotRepository(root: root)
    _ = try await repo.open()
    let a = try await repo.image(data: bitmap(), title: "Pinned", kind: .screenshot).entry
    let b = try await repo.clip(
      kind: .text, text: "sample", files: [], rtf: nil, source: nil, deduplicate: true)
    let old = Date(timeIntervalSinceNow: -86401)
    try await repo.update([a.id, b.id]) { $0.date = old }
    try await repo.update([a.id]) { $0.pinned = 0 }
    try await repo.update([b.id]) { $0.deleted = Date() }
    let deleted = await repo.list()
    XCTAssertEqual(deleted.map(\.id), [a.id])
    try await repo.update([b.id]) { $0.deleted = nil }
    let count = await repo.list().count
    XCTAssertEqual(count, 2)
    try await repo.clean(Limits(days: 1, count: 1, megabytes: 1, clipboardCount: 1))
    let kept = await repo.list()
    XCTAssertEqual(kept.map(\.id), [a.id])
  }
  func testBadFilesystemAndInvalidImage() async throws {
    let bad = root.appendingPathComponent("file")
    try Data().write(to: bad)
    do {
      _ = try await ScreenshotRepository(root: bad).open()
      XCTFail("Expected filesystem failure")
    } catch {}
    let r = ScreenshotRepository(root: root)
    _ = try await r.open()
    do {
      _ = try await r.image(data: Data([0, 1, 2]), title: "broken", kind: .image)
      XCTFail("Expected decoding failure")
    } catch {}
    let list = await r.list()
    XCTAssertTrue(list.isEmpty)
  }
  @MainActor func testPersistentSettingsAndPrivacyDefaults() throws {
    let name = "app.snapisland.tests.\(UUID())"
    let d = try XCTUnwrap(UserDefaults(suiteName: name))
    defer { d.removePersistentDomain(forName: name) }
    let prefs = SettingsManager(d)
    XCTAssertFalse(prefs.value.clipboardEnabled)
    XCTAssertFalse(prefs.value.moveOriginals)
    prefs.value.autoCopy = .own
    prefs.value.columns = 4
    XCTAssertEqual(SettingsManager(d).value, prefs.value)
  }
  func testPasteboardLoopAndPrivacyMarkers() {
    XCTAssertTrue(ClipboardService.ignore([.png, ClipboardService.ownType]))
    XCTAssertTrue(ClipboardService.ignore([.string, .init("org.nspasteboard.ConcealedType")]))
    XCTAssertFalse(ClipboardService.ignore([.string]))
  }
  func testMontagePDFAndFlattenedRedaction() throws {
    let url = root.appendingPathComponent("input.png")
    let original = try bitmap()
    try original.write(to: url)
    var m = Montage()
    m.edge = 800
    m.spacing = 0
    let img = try ImageExportService.combine([url, url], options: m, preview: false)
    XCTAssertEqual(img.width, 800)
    XCTAssertEqual(img.height, 800)
    m.mode = .horizontal
    let h = try ImageExportService.combine([url, url], options: m, preview: false)
    XCTAssertEqual(h.width, 800)
    XCTAssertEqual(h.height, 200)
    let pdf = root.appendingPathComponent("pages.pdf")
    try ImageExportService.pdf([url, url], to: pdf)
    XCTAssertEqual(CGPDFDocument(pdf as CFURL)?.numberOfPages, 2)
    let mark = Mark(
      tool: .redact, points: [.zero, CGPoint(x: 1, y: 1)], color: CGColor(gray: 1, alpha: 0.1),
      weight: 4, text: "")
    let redacted = try ImageEditingService.render(url, edits: [mark], preview: false)
    let ctx = try Raster.context(width: 1, height: 1)
    ctx.draw(redacted, in: CGRect(x: 0, y: 0, width: 1, height: 1))
    let bytes = try XCTUnwrap(ctx.data).assumingMemoryBound(to: UInt8.self)
    XCTAssertEqual(Array(UnsafeBufferPointer(start: bytes, count: 4)), [0, 0, 0, 255])
    XCTAssertEqual(try Data(contentsOf: url), original)
  }
}
