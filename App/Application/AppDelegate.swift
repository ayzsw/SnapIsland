import AppKit
import ServiceManagement
import SwiftUI
import UniformTypeIdentifiers

final class MenuAction: NSMenuItem {
  let body: () -> Void
  init(_ title: String, icon: String? = nil, action: @escaping () -> Void) {
    body = action
    super.init(title: title, action: #selector(execute), keyEquivalent: "")
    target = self
    if let icon { image = NSImage(systemSymbolName: icon, accessibilityDescription: nil) }
  }
  required init(coder: NSCoder) { fatalError("MenuAction is programmatic") }
  @objc func execute() { body() }
}
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate, NSWindowDelegate {
  let prefs = SettingsManager()
  lazy var model = Library(
    repo: ScreenshotRepository(
      root: FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("SnapIsland")), prefs: prefs)
  lazy var island = IslandWindowManager(model, prefs)
  let hotkeys = HotkeyManager()
  private var status: NSStatusItem?
  private var auxiliary: [String: NSWindow] = [:]
  @Published var conflicts = Set<Int>()
  func applicationDidFinishLaunching(_ notification: Notification) {
    model.app = self
    model.windows = island
    let main = NSMenu()
    let edit = NSMenu(title: "Edit")
    let parent = NSMenuItem()
    for (title, sel, key) in [
      ("Undo", "undo:", "z"), ("Cut", "cut:", "x"), ("Copy", "copy:", "c"),
      ("Paste", "paste:", "v"), ("Select All", "selectAll:", "a"),
    ] {
      edit.addItem(withTitle: L(title), action: Selector(sel), keyEquivalent: key)
    }
    parent.submenu = edit
    main.addItem(parent)
    NSApp.mainMenu = main
    hotkeys.perform = { [weak self] i in self?.shortcut(i) }
    prefs.changed = { [weak self] old in self?.changed(old) }
    applyTheme()
    installMenu()
    registerShortcuts()
    let center = NotificationCenter.default
    center.addObserver(
      self, selector: #selector(displaysChanged(_:)),
      name: NSApplication.didChangeScreenParametersNotification, object: nil)
    for name in [
      NSWorkspace.activeSpaceDidChangeNotification, NSWorkspace.didActivateApplicationNotification,
      NSWorkspace.didWakeNotification,
    ] {
      NSWorkspace.shared.notificationCenter.addObserver(
        self, selector: #selector(displaysChanged(_:)), name: name, object: nil)
    }
    Task {
      do {
        try await model.start()
        island.refreshEnvironment()
        if !prefs.value.welcomeDone { welcome() }
      } catch {
        alert(error.localizedDescription)
        NSApp.terminate(nil)
      }
    }
  }
  func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool
  {
    if !prefs.value.welcomeDone { welcome() } else { settings() }
    return false
  }
  @objc func displaysChanged(_ notification: Notification) {
    island.environmentChanged(notification)
  }
  func changed(_ old: Preferences) {
    let p = prefs.value
    if old.menuIcon != p.menuIcon || old.enabled != p.enabled || old.paused != p.paused {
      installMenu()
    }
    if old.shortcuts != p.shortcuts || old.paused != p.paused || old.welcomeDone != p.welcomeDone {
      registerShortcuts()
    }
    if old.theme != p.theme { applyTheme() }
    if old.welcomeDone != p.welcomeDone || old.clipboardEnabled != p.clipboardEnabled
      || old.clipboardPaused != p.clipboardPaused || old.paused != p.paused
      || old.exclusions != p.exclusions || old.deduplicate != p.deduplicate
    {
      model.configure()
    }
    if p.islandVisibility != old.islandVisibility { island.close(restoreFocus: false) }
    model.configureFolders()
    island.refreshEnvironment()
    if old.days != p.days || old.maxCount != p.maxCount || old.megabytes != p.megabytes
      || old.clipboardCount != p.clipboardCount
    {
      model.run { try await self.model.maintain() }
    }
  }
  func applyTheme() {
    NSApp.appearance =
      prefs.value.theme == "system"
      ? nil : NSAppearance(named: prefs.value.theme == "dark" ? .darkAqua : .aqua)
  }
  func installMenu() {
    if let status {
      NSStatusBar.system.removeStatusItem(status)
      self.status = nil
    }
    guard prefs.value.menuIcon else { return }
    let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    item.button?.image = NSImage(
      systemSymbolName: "viewfinder", accessibilityDescription: "SnapIsland")
    item.button?.image?.isTemplate = true
    let menu = NSMenu()
    menu.delegate = self
    item.menu = menu
    status = item
  }
  func menuNeedsUpdate(_ menu: NSMenu) {
    menu.removeAllItems()
    for (label, icon, act) in [
      ("Open SnapIsland", "viewfinder", { self.shortcut(0) }),
      ("Capture selection", "camera", { self.capture() }),
      ("Settings", "gearshape", { self.settings() }),
      (island.focusHidden ? "Show island" : "Hide for one hour", "moon", { self.island.snooze() }),
      (
        prefs.value.paused ? "Resume" : "Pause application", "pause.circle",
        { self.prefs.value.paused.toggle() }
      ),
      ("Quit SnapIsland", "power", { NSApp.terminate(nil) }),
    ] where label != "Open SnapIsland" || prefs.value.islandVisibility != .hotkey {
      menu.addItem(MenuAction(L(label), icon: icon, action: act))
    }
  }
  func registerShortcuts() {
    conflicts = Set(
      hotkeys.register(prefs.value.paused || !prefs.value.welcomeDone ? [] : prefs.value.shortcuts))
  }
  func shortcut(_ i: Int) {
    guard prefs.value.welcomeDone else {
      welcome()
      return
    }
    switch i {
    case 0: island.toggle()
    case 1: if let e = model.entries.first(where: { $0.kind.visual }) { model.copy([e]) }
    case 2: island.open(tab: .screenshots)
    case 3: island.open(tab: .clipboard)
    case 4: capture()
    default: break
    }
  }
  func host<V: View>(
    _ key: String, _ title: String, _ size: CGSize, _ view: V, floating: Bool = false,
    resizable: Bool = true
  ) {
    island.close(restoreFocus: false)
    if let existing = auxiliary[key] {
      NSApp.activate(ignoringOtherApps: true)
      existing.makeKeyAndOrderFront(nil)
      return
    }
    let mask: NSWindow.StyleMask =
      resizable ? [.titled, .closable, .miniaturizable, .resizable] : [.titled, .closable]
    let window = NSWindow(
      contentRect: CGRect(origin: .zero, size: size), styleMask: mask, backing: .buffered,
      defer: false)
    window.isReleasedWhenClosed = false
    window.title = title
    window.titlebarAppearsTransparent = true
    window.minSize = CGSize(width: min(480, size.width), height: min(330, size.height))
    window.contentView = NSHostingView(rootView: view)
    window.setContentSize(size)
    window.center()
    window.delegate = self
    if floating {
      window.level = .floating
      window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
    }
    auxiliary[key] = window
    NSApp.activate(ignoringOtherApps: true)
    window.makeKeyAndOrderFront(nil)
  }
  func windowWillClose(_ notification: Notification) {
    guard let w = notification.object as? NSWindow else { return }
    auxiliary = auxiliary.filter { $0.value !== w }
  }
  func settings() {
    host(
      "settings", L("Settings"), CGSize(width: 740, height: 530),
      SettingsView(model: model, prefs: prefs))
  }
  func welcome() {
    host(
      "welcome", "SnapIsland", CGSize(width: 600, height: 460),
      WelcomeView(model: model, prefs: prefs), resizable: false)
  }
  func finishWelcome() {
    prefs.value.welcomeDone = true
    auxiliary["welcome"]?.close()
    installMenu()
    island.refreshEnvironment()
  }
  func alert(_ message: String) {
    let a = NSAlert()
    a.messageText = "SnapIsland"
    a.informativeText = message
    NSApp.activate(ignoringOtherApps: true)
    a.runModal()
  }
  func showText(_ text: String) {
    host(
      UUID().uuidString, L("Recognized text"), CGSize(width: 520, height: 390),
      ScrollView {
        Text(verbatim: text).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
          .padding(22)
      })
  }
  func preview(_ e: Entry, floating: Bool = false) {
    guard e.kind.visual else {
      if e.text != nil {
        let paths = model.repo.paths
        model.run {
          if let text = try await Task.detached(operation: { try paths.text(for: e) }).value {
            self.showText(text)
          }
        }
      } else {
        NSWorkspace.shared.activateFileViewerSelecting(e.files)
      }
      return
    }
    let items = model.visible.filter(\.kind.visual)
    let key = (floating ? "float-" : "preview-") + e.id.uuidString
    host(
      key, L(floating ? "Floating preview" : "Preview"), CGSize(width: 720, height: 490),
      PreviewView(
        model: model, items: items.contains(e) ? items : [e], initial: e.id, floating: floating,
        opacity: { [weak self] a in self?.auxiliary[key]?.alphaValue = a },
        close: { [weak self] in self?.auxiliary[key]?.close() }), floating: floating)
  }
  func menu(for e: Entry) -> NSMenu {
    let menu = NSMenu()
    let commands = [
      ("Copy", "doc.on.doc"), ("Copy Text", "text.viewfinder"),
      ("Recognized text", "text.alignleft"),
      ("Preview", "eye"), ("Floating preview", "macwindow.on.rectangle"),
      ("Edit", "slider.horizontal.3"),
      (e.pinned == nil ? "Pin" : "Unpin", "pin"), ("Rename", "pencil"),
      ("Share", "square.and.arrow.up"),
      ("Export", "square.and.arrow.down"), ("Show in Finder", "folder"),
      ("Quick Paste", "clipboard"), ("Delete", "trash"),
    ]
    for (key, icon) in commands {
      if !e.kind.visual
        && ["Edit", "Floating preview", "Copy Text", "Recognized text"].contains(key)
      {
        continue
      }
      if key == "Show in Finder" && e.payload == nil && e.files.isEmpty { continue }
      if key == "Quick Paste" && !prefs.value.quickPaste { continue }
      menu.addItem(
        MenuAction(L(key == "Copy" && e.kind.visual ? "Copy Image" : key), icon: icon) {
          [weak self] in self?.perform(key, items: [e])
        })
    }
    return menu
  }
  func perform(_ action: String, items: [Entry]) {
    guard let first = items.first else { return }
    let paths = model.repo.paths
    let urls = items.filter(\.kind.visual).compactMap { $0.payload.map(paths.url) }
    switch action {
    case "Copy": model.copy(items)
    case "Quick Paste": model.copy(items, paste: true)
    case "Copy Text", "Recognized text": model.ocr(first, copy: action == "Copy Text")
    case "Pin", "Unpin": model.pin(items)
    case "Delete": model.remove(items)
    case "Preview", "Floating preview": preview(first, floating: action == "Floating preview")
    case "Edit":
      host(
        "edit-\(first.id)", L("Edit") + " — " + first.title, CGSize(width: 970, height: 650),
        EditorView(model: model, entry: first))
    case "Combine":
      guard urls.count == items.count else {
        alert(L("Select images for this action."))
        return
      }
      host(
        UUID().uuidString, L("Combine"), CGSize(width: 810, height: 560),
        CombinerView(model: model, items: items))
    case "Show in Finder":
      NSWorkspace.shared.activateFileViewerSelecting(
        first.payload.map { [paths.url($0)] } ?? first.files)
    case "Rename":
      let a = NSAlert()
      let field = NSTextField(string: first.title)
      field.frame.size = CGSize(width: 320, height: 24)
      a.messageText = L("Rename")
      a.accessoryView = field
      a.addButton(withTitle: L("Save"))
      a.addButton(withTitle: L("Cancel"))
      a.window.initialFirstResponder = field
      if a.runModal() == .alertFirstButtonReturn {
        let name = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        if !name.isEmpty {
          model.run {
            try await self.model.repo.update([first.id]) { $0.title = name }
            await self.model.refresh()
          }
        }
      }
    case "Share":
      let values: [Any] = items.flatMap { e -> [Any] in
        if let path = e.payload ?? e.fullTextPath { return [paths.url(path)] }
        return e.files.isEmpty ? [e.text ?? e.title] : e.files
      }
      if let view = island.panels.values.first(where: \.isKeyWindow)?.contentView
        ?? NSApp.keyWindow?.contentView
      {
        NSSharingServicePicker(items: values).show(
          relativeTo: view.bounds, of: view, preferredEdge: .minY)
      }
    case "Export":
      guard let dir = pickFolder() else { return }
      model.run {
        try await Task.detached { try ImageExportService.export(items, paths: paths, to: dir) }
          .value
        self.model.feedback(L("Exported"))
      }
    case "Create PDF", "Create ZIP":
      let pdf = action == "Create PDF"
      guard !pdf || urls.count == items.count else {
        alert(L("Select images for this action."))
        return
      }
      guard let out = saveURL(type: pdf ? .pdf : .zip, name: "SnapIsland") else { return }
      model.run {
        try await Task.detached {
          if pdf {
            try ImageExportService.pdf(urls, to: out)
          } else {
            try ImageExportService.zip(items, paths: paths, to: out)
          }
        }.value
        self.model.feedback(L("Exported"))
      }
    default: break
    }
  }
  func capture() {
    guard !prefs.value.paused else { return }
    island.close()
    let file = FileManager.default.temporaryDirectory.appendingPathComponent(
      "SnapIsland-\(UUID()).png")
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
    p.arguments = ["-i", "-x", file.path]
    p.terminationHandler = { [weak self] process in
      Task { @MainActor in
        if FileManager.default.fileExists(atPath: file.path) {
          self?.model.manual([file], ownCapture: true)
        } else if process.terminationStatus != 0 {
          self?.model.feedback(L("Capture cancelled or unavailable"))
        }
      }
    }
    do { try p.run() } catch { model.report(error.localizedDescription) }
  }
  func pasteToPrevious() {
    guard prefs.value.quickPaste else { return }
    guard PermissionsManager.accessibility(prompt: false) else {
      model.report(L("Copied. Allow Accessibility to use Quick Paste."))
      return
    }
    guard let prev = island.previous,
      prev.bundleIdentifier != Bundle.main.bundleIdentifier, prev.activate(options: [])
    else {
      model.feedback(L("Copied. Press Command–V in the destination app."))
      return
    }
    Task {
      try? await Task.sleep(for: .milliseconds(150))
      guard NSWorkspace.shared.frontmostApplication?.processIdentifier == prev.processIdentifier
      else { return }
      for down in [true, false] {
        let event = CGEvent(keyboardEventSource: nil, virtualKey: 9, keyDown: down)
        event?.flags = .maskCommand
        event?.postToPid(prev.processIdentifier)
      }
    }
  }
}
@MainActor func pickFolder() -> URL? {
  let p = NSOpenPanel()
  p.canChooseDirectories = true
  p.canChooseFiles = false
  p.canCreateDirectories = true
  return p.runModal() == .OK ? p.url : nil
}
@MainActor func saveURL(type: UTType, name: String) -> URL? {
  let p = NSSavePanel()
  p.allowedContentTypes = [type]
  p.nameFieldStringValue = name
  return p.runModal() == .OK ? p.url : nil
}
