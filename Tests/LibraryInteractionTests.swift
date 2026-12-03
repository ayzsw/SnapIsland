import SwiftUI
import XCTest

@MainActor final class LibraryInteractionTests: XCTestCase {
  func testSelectionTabsAndRecognizedTextSearch() throws {
    let defaults = try XCTUnwrap(UserDefaults(suiteName: "SnapIslandTests.\(UUID())"))
    let model = Library(
      repo: ScreenshotRepository(root: FileManager.default.temporaryDirectory),
      prefs: SettingsManager(defaults))
    let captures = (0..<6).map {
      Entry(title: "Capture \($0)", kind: .screenshot, digest: "\($0)", bytes: 100)
    }
    model.entries = captures
    model.click(captures[1], flags: .command)
    model.click(captures[4], flags: .shift)
    XCTAssertEqual(model.selection.map(\.id), Array(captures[1...4]).map(\.id))
    model.click(captures[3], flags: [])
    XCTAssertFalse(model.selected.contains(captures[3].id))
    model.resetSelection()
    model.click(captures[3], flags: [], long: true)
    XCTAssertTrue(model.selecting)
    XCTAssertEqual(model.selected, [captures[3].id])
    model.entries[2].recognized = "Текст внутри изображения"
    model.search = "внутри"
    XCTAssertEqual(model.visible.map(\.id), [captures[2].id])
    model.entries[2].pinned = 1
    model.entries[4].pinned = 0
    model.entries[4].clipboard = true
    model.switchTab(.pinned)
    XCTAssertEqual(model.visible.map(\.id), [captures[4].id, captures[2].id])
    model.switchTab(.clipboard)
    XCTAssertEqual(model.visible.map(\.id), [captures[4].id])
  }
  func testDisplayPlacementOnOffsetScreensAndNotch() {
    let prefs = Preferences()
    for bounds in [
      CGRect(x: 0, y: 0, width: 1440, height: 900),
      CGRect(x: -1920, y: 120, width: 1920, height: 1080),
    ] {
      for notch: CGFloat in [0, 34] {
        let available = CGRect(
          x: bounds.minX, y: bounds.minY + 46, width: bounds.width,
          height: bounds.height - 46 - max(24, notch))
        let mini = DisplayManager.frame(
          bounds: bounds, available: available, notch: notch, notchWidth: notch > 0 ? 178 : 0,
          expanded: false, prefs: prefs, rows: 0)
        let large = DisplayManager.frame(
          bounds: bounds, available: available, notch: notch, notchWidth: 0, expanded: true,
          prefs: prefs, rows: 1000)
        XCTAssertEqual(mini.midX, bounds.midX)
        XCTAssertEqual(large.midX, mini.midX)
        XCTAssertEqual(large.maxY, mini.maxY)
        XCTAssertLessThanOrEqual(large.height, 420)
        XCTAssertTrue(available.contains(large))
        XCTAssertTrue(available.contains(mini))
        if notch > 0 { XCTAssertEqual(mini.maxY, bounds.maxY - notch) }
      }
    }
  }
  func testRealIslandRendersAtBothSizes() throws {
    let settings = SettingsManager(try XCTUnwrap(UserDefaults(suiteName: "Snapshots.\(UUID())")))
    let model = Library(
      repo: ScreenshotRepository(root: FileManager.default.temporaryDirectory), prefs: settings)
    let export = ProcessInfo.processInfo.environment["SNAPISLAND_TEST_RENDER_DIR"].map {
      URL(fileURLWithPath: $0)
    }
    for expanded in [false, true] {
      model.expanded = expanded ? 1 : nil
      let width: CGFloat = expanded ? 576 : 160
      let height: CGFloat = expanded ? 300 : 32
      let renderer = ImageRenderer(
        content: IslandView(model: model, prefs: settings, screenID: 1).frame(
          width: width, height: height))
      renderer.scale = 2
      let image = try XCTUnwrap(renderer.cgImage)
      XCTAssertEqual(image.width, Int(width * 2))
      XCTAssertEqual(image.height, Int(height * 2))
      if let export {
        try ThumbnailService.encode(image).write(
          to: export.appendingPathComponent(expanded ? "expanded.png" : "collapsed.png"))
      }
    }
  }
  func testLargeTextRoundTripAndEraseIncludesPins() async throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let repo = ScreenshotRepository(root: dir)
    _ = try await repo.open()
    let long = String(repeating: "some text. ", count: 1500) + "searchable suffix"
    let e = try await repo.clip(
      kind: .text, text: long, files: [], rtf: nil, source: nil, deduplicate: true)
    XCTAssertLessThan(e.text?.count ?? Int.max, 2000)
    XCTAssertEqual(try repo.paths.text(for: e), long)
    let rep = try XCTUnwrap(ClipboardService.representations([e], paths: repo.paths).first)
    XCTAssertEqual(rep.values[NSPasteboard.PasteboardType.string.rawValue], Data(long.utf8))
    try await repo.update([e.id]) { $0.pinned = 0 }
    try await repo.eraseHistory()
    let rows = try await ScreenshotRepository(root: dir).open()
    XCTAssertTrue(rows.isEmpty)
    XCTAssertFalse(
      FileManager.default.fileExists(atPath: repo.paths.url(try XCTUnwrap(e.fullTextPath)).path))
  }
}

extension LibraryInteractionTests {
  func testVisibilityModeTransitions() {
    for mode in IslandVisibility.allCases {
      for desktop in [true, false] {
        func state(_ open: Bool) -> IslandPresentation {
          .resolve(mode: mode, desktop: desktop, expanded: open, enabled: true)
        }
        let resting: IslandPresentation =
          mode == .hotkey
          ? .hidden
          : desktop ? .desktopCollapsed : mode == .always ? .applicationCollapsed : .hidden
        XCTAssertEqual(state(false), resting)
        XCTAssertEqual(
          state(true), desktop && mode != .hotkey ? .desktopExpanded : .applicationExpanded)
        XCTAssertEqual(state(false), resting)
        XCTAssertEqual(
          IslandPresentation.resolve(mode: mode, desktop: desktop, expanded: true, enabled: false),
          .hidden)
      }
    }
  }
  func testFinderWindowsShowDesktopAndSeparateDisplays() {
    let main = CGRect(x: 0, y: 0, width: 1440, height: 900)
    let external = CGRect(x: -1920, y: 0, width: 1920, height: 1080)
    let browser = WindowFootprint(owner: 2, bounds: main.insetBy(dx: 50, dy: 50))
    let finder = WindowFootprint(owner: 1, bounds: external.insetBy(dx: 30, dy: 30))
    XCTAssertTrue(
      DesktopVisibility.isDesktop(
        display: main, frontPID: 1, finder: true, windows: [browser, finder]))
    XCTAssertFalse(
      DesktopVisibility.isDesktop(
        display: external, frontPID: 1, finder: true, windows: [browser, finder]))
    XCTAssertFalse(
      DesktopVisibility.isDesktop(display: main, frontPID: 2, finder: false, windows: [browser]))
    XCTAssertFalse(
      DesktopVisibility.isDesktop(display: main, frontPID: 2, finder: false, windows: []))
    let seam = WindowFootprint(owner: 2, bounds: CGRect(x: -790, y: 40, width: 800, height: 400))
    XCTAssertFalse(
      DesktopVisibility.isDesktop(
        display: main, otherDisplays: [external], frontPID: 2, finder: false, windows: [seam]))
    let displaced = WindowFootprint(
      owner: 2, bounds: CGRect(x: 1434, y: 125, width: 800, height: 400))
    XCTAssertTrue(
      DesktopVisibility.isDesktop(display: main, frontPID: 2, finder: false, windows: [displaced]))
    XCTAssertFalse(
      DesktopVisibility.isDesktop(
        display: main, frontPID: 2, finder: false, windows: [displaced, browser]))
  }
  func testLegacyPreferencesUpgradeAndPersistence() throws {
    let suite = "SnapIslandUpgrade.\(UUID())"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    var legacy = Preferences()
    legacy.folders = ["/tmp/user-selected"]
    legacy.autoCopy = .own
    legacy.closeOutside = false
    legacy.shortcuts[0] = Shortcut(code: 13, modifiers: 4352)
    legacy.welcomeDone = true
    let oldBlob = try JSONEncoder().encode(legacy)
    let fields = try XCTUnwrap(JSONSerialization.jsonObject(with: oldBlob) as? [String: Any])
    XCTAssertNil(fields["visibilityMode"])
    defaults.set(oldBlob, forKey: "preferences.v1")
    let loaded = SettingsManager(defaults)
    XCTAssertEqual(loaded.value, legacy)
    XCTAssertEqual(loaded.value.islandVisibility, .desktop)
    loaded.value.islandVisibility = .hotkey
    legacy.islandVisibility = .hotkey
    XCTAssertEqual(SettingsManager(defaults).value, legacy)
  }
  func testHiddenIslandRemainsHiddenDuringBurst() async throws {
    let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: temp) }
    let folder = temp.appendingPathComponent("captures")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let suite = "SnapIslandBurst.\(UUID())"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let prefs = SettingsManager(defaults)
    prefs.value.islandVisibility = .hotkey
    prefs.value.useSystemFolder = false
    prefs.value.folders = [folder.path]
    prefs.value.welcomeDone = true
    let model = Library(
      repo: ScreenshotRepository(root: temp.appendingPathComponent("history")), prefs: prefs)
    let manager = IslandWindowManager(model, prefs)
    model.windows = manager
    _ = try await model.repo.open()
    model.configureFolders()
    defer { model.watcher.configure([]) }
    manager.sync()
    for n in 0..<10 {
      let c = try Raster.context(width: 120, height: 60)
      c.setFillColor(CGColor(gray: CGFloat(n) / 10, alpha: 1))
      c.fill(CGRect(x: 0, y: 0, width: 120, height: 60))
      let file = folder.appendingPathComponent("Screenshot 2026-12-03 \(n).png")
      try ThumbnailService.encode(XCTUnwrap(c.makeImage())).write(to: file)
      model.detected(file, stamp: try XCTUnwrap(FileStamp(file)))
    }
    let end = ContinuousClock.now.advanced(by: .seconds(8))
    while model.entries.count < 10 && ContinuousClock.now < end {
      try await Task.sleep(for: .milliseconds(35))
      XCTAssertNil(manager.sessionID)
      XCTAssertNil(model.expanded)
      XCTAssertFalse(manager.panels.values.contains(where: \.isVisible))
    }
    XCTAssertEqual(model.entries.count, 10)
    XCTAssertEqual(model.unread, 10)
  }
  func testPanelHotkeyRoundTripInWindowSession() throws {
    guard let screen = NSScreen.main else {
      throw XCTSkip("Requires a WindowServer display for NSPanel ordering.")
    }
    _ = NSApplication.shared
    let suite = "SnapIslandPanel.\(UUID())"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let prefs = SettingsManager(defaults)
    prefs.value.welcomeDone = true
    prefs.value.islandVisibility = .hotkey
    let model = Library(
      repo: ScreenshotRepository(root: FileManager.default.temporaryDirectory), prefs: prefs)
    let manager = IslandWindowManager(model, prefs)
    model.windows = manager
    let id = DisplayManager.id(screen)
    manager.toggle(id)
    XCTAssertEqual(model.expanded, id)
    XCTAssertTrue(manager.panels[id]?.isVisible == true)
    manager.toggle(id)
    XCTAssertNil(model.expanded)
    XCTAssertFalse(manager.panels[id]?.isVisible == true)
  }
}
