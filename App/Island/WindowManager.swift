import QuartzCore
import SwiftUI

final class IslandPanel: NSPanel {
  var handleKey: ((NSEvent) -> Bool)?
  var mayKey = false
  private var link: CADisplayLink?
  private var motion: (from: CGRect, to: CGRect, start: Double, duration: Double)?
  func move(to target: CGRect, animate: Bool, speed: Double) {
    if motion?.to == target || motion == nil && frame == target { return }
    stopAnimation()
    guard animate, frame != target else {
      setFrame(target, display: true)
      return
    }
    motion = (frame, target, CACurrentMediaTime(), 0.40 / speed)
    let display = displayLink(target: self, selector: #selector(step(_:)))
    link = display
    display.add(to: .main, forMode: .common)
  }
  @objc private func step(_ display: CADisplayLink) {
    guard let motion else { return }
    let t = min(1, max(0, (display.targetTimestamp - motion.start) / motion.duration))
    if t == 1 {
      setFrame(motion.to, display: true)
      stopAnimation()
      return
    }
    let progress = 1 - exp(-8 * t) * (cos(5 * t) + 1.6 * sin(5 * t))
    func mix(_ a: CGFloat, _ b: CGFloat) -> CGFloat { a + (b - a) * progress }
    let a = motion.from
    let b = motion.to
    setFrame(
      CGRect(
        x: mix(a.minX, b.minX), y: mix(a.minY, b.minY), width: mix(a.width, b.width),
        height: mix(a.height, b.height)), display: true)
  }
  private func stopAnimation() {
    link?.invalidate()
    link = nil
    motion = nil
  }
  override func orderOut(_ sender: Any?) {
    stopAnimation()
    super.orderOut(sender)
  }
  override var canBecomeKey: Bool { mayKey }
  override var canBecomeMain: Bool { false }
  override func sendEvent(_ event: NSEvent) {
    if event.type == .keyDown {
      let editing = firstResponder is NSTextView
      if !editing || event.keyCode == 53, handleKey?(event) == true { return }
      if editing && event.modifierFlags.contains(.command),
        let action = ["a": "selectAll:", "c": "copy:", "v": "paste:", "x": "cut:"][
          event.charactersIgnoringModifiers ?? ""],
        NSApp.sendAction(Selector(action), to: firstResponder, from: self)
      {
        return
      }
    }
    super.sendEvent(event)
  }
}
enum DisplayManager {
  static func id(_ screen: NSScreen) -> Int {
    (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.intValue ?? 0
  }
  static var active: NSScreen? {
    NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
  }
  static func frame(screen: NSScreen, expanded: Bool, prefs: Preferences, rows: Int) -> CGRect {
    let notch = screen.safeAreaInsets.top
    let notchWidth =
      screen.auxiliaryTopRightArea.flatMap { right in
        screen.auxiliaryTopLeftArea.map { right.minX - $0.maxX }
      } ?? 0
    return frame(
      bounds: screen.frame, available: screen.visibleFrame, notch: notch, notchWidth: notchWidth,
      expanded: expanded, prefs: prefs, rows: rows)
  }
  static func frame(
    bounds: CGRect, available: CGRect, notch: CGFloat, notchWidth: CGFloat,
    expanded: Bool, prefs: Preferences, rows: Int
  ) -> CGRect {
    let width = expanded ? min(576, available.width - 16) : max(prefs.width, notchWidth)
    let height =
      expanded
      ? min(
        420, available.height - 16, max(276, CGFloat(rows) * (prefs.thumbnailHeight + 39) + 174))
      : prefs.compact ? 27 : 32
    let y = min(available.maxY, bounds.maxY - notch) - (notch > 0 ? 0 : prefs.topOffset)
    return CGRect(x: bounds.midX - width / 2, y: y - height, width: width, height: height)
      .integral
  }
}
@MainActor final class IslandWindowManager {
  let library: Library, prefs: SettingsManager
  var panels: [Int: IslandPanel] = [:]
  var previous: NSRunningApplication?
  var dragging = false {
    didSet {
      if !dragging && dismissAfterDrag {
        dismissAfterDrag = false
        close(restoreFocus: false)
      }
    }
  }
  private var dismissAfterDrag = false
  private var desktopScreens = Set<Int>()
  private var openedOnDesktop = false
  private(set) var sessionID: UUID?
  private var settle: Task<Void, Never>?
  private var desktopCheck: Task<Void, Never>?
  private var desktopEvents: Any?
  private var switchingSpace = false
  var focusHidden = false
  private var global: Any?, local: Any?
  private var lastTarget: Int?
  private var followDisplay: Task<Void, Never>?
  private var focusWake: Task<Void, Never>?
  init(_ library: Library, _ prefs: SettingsManager) {
    self.library = library
    self.prefs = prefs
  }
  private var enabled: Bool {
    let p = prefs.value
    return p.welcomeDone && p.enabled && !p.paused && !focusHidden
  }
  func environmentChanged(_ notification: Notification) {
    let name = notification.name
    if name == NSWorkspace.activeSpaceDidChangeNotification {
      switchingSpace = true
      desktopScreens.removeAll()
      close(restoreFocus: false)
    } else if name == NSWorkspace.didActivateApplicationNotification,
      let next = notification.userInfo?[NSWorkspace.applicationUserInfoKey]
        as? NSRunningApplication,
      next.processIdentifier != previous?.processIdentifier,
      next.processIdentifier != ProcessInfo.processInfo.processIdentifier
    {
      desktopScreens.removeAll()
      close(restoreFocus: false)
    }
    refreshEnvironment()
    settle?.cancel()
    settle = Task {
      try? await Task.sleep(for: .milliseconds(360))
      guard !Task.isCancelled else { return }
      switchingSpace = false
      refreshEnvironment()
    }
  }
  func refreshEnvironment() {
    let front = NSWorkspace.shared.frontmostApplication
    let detectsDesktop = enabled && prefs.value.islandVisibility == .desktop
    desktopScreens =
      detectsDesktop && !switchingSpace
      ? DesktopVisibility.screens(front: front, displays: NSScreen.screens) : []
    let shouldCheck = detectsDesktop && !NSScreen.screens.isEmpty
    if shouldCheck && desktopCheck == nil {
      // Finder window changes and the Show Desktop keyboard gesture need not activate an app.
      desktopCheck = Task { [weak self] in
        while !Task.isCancelled {
          let finderActive =
            NSWorkspace.shared.frontmostApplication?.bundleIdentifier == "com.apple.finder"
          try? await Task.sleep(for: .seconds(finderActive ? 2 : 8))
          guard !Task.isCancelled, let self else { return }
          refreshEnvironment()
        }
      }
    } else if !shouldCheck {
      desktopCheck?.cancel()
      desktopCheck = nil
    }
    if shouldCheck && desktopEvents == nil {
      desktopEvents = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseUp, .endGesture]) {
        [weak self] event in
        guard let self,
          event.type == .endGesture
            || NSWorkspace.shared.frontmostApplication?.bundleIdentifier == "com.apple.finder"
        else { return }
        refreshEnvironment()
      }
    } else if !shouldCheck, let desktopEvents {
      NSEvent.removeMonitor(desktopEvents)
      self.desktopEvents = nil
    }
    if openedOnDesktop, let id = library.expanded, !desktopScreens.contains(id),
      front?.processIdentifier != ProcessInfo.processInfo.processIdentifier
    {
      close(restoreFocus: false)
    }
    sync()
  }

  func sync(animated: Bool = false) {
    let p = prefs.value
    let connected = NSScreen.screens
    if let open = library.expanded,
      !enabled || !connected.contains(where: { DisplayManager.id($0) == open })
    {
      endSession()
    }
    let screens =
      p.allDisplays
      ? connected
      : [
        connected.first(where: { DisplayManager.id($0) == library.expanded })
          ?? DisplayManager.active
      ].compactMap { $0 }
    let shouldFollow =
      enabled && p.islandVisibility != .hotkey && !p.allDisplays && connected.count > 1
    if shouldFollow && followDisplay == nil {
      followDisplay = Task { [weak self] in
        while !Task.isCancelled {
          try? await Task.sleep(for: .seconds(1))
          guard !Task.isCancelled, let self else { return }
          if library.expanded == nil, let id = DisplayManager.active.map(DisplayManager.id),
            lastTarget != id
          {
            sync()
          }
        }
      }
    } else if !shouldFollow {
      followDisplay?.cancel()
      followDisplay = nil
    }
    lastTarget = screens.first.map(DisplayManager.id)
    let ids = Set(screens.map(DisplayManager.id))
    for id in panels.keys.filter({ !ids.contains($0) }) {
      panels.removeValue(forKey: id)?.orderOut(nil)
    }
    for screen in screens {
      let id = DisplayManager.id(screen)
      let opened = library.expanded == id
      let state = IslandPresentation.resolve(
        mode: p.islandVisibility, desktop: desktopScreens.contains(id), expanded: opened,
        enabled: enabled)
      if state == .hidden {
        if let panel = panels[id], panel.isVisible { panel.orderOut(nil) }
        continue
      }
      let panel: IslandPanel
      if let existing = panels[id] {
        panel = existing
      } else {
        panel = IslandPanel(
          contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered,
          defer: false)
        panel.isReleasedWhenClosed = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.appearance = NSAppearance(named: .darkAqua)
        panel.hasShadow = false
        panel.level = .floating
        panel.becomesKeyOnlyIfNeeded = false
        panel.hidesOnDeactivate = false
        panel.isMovable = false
        panel.isFloatingPanel = true
        panel.animationBehavior = .none
        panel.handleKey = { [weak library] e in library?.key(e) ?? false }
        let view = NSHostingView(rootView: IslandView(model: library, prefs: prefs, screenID: id))
        view.sizingOptions = []
        panel.contentView = view
        panels[id] = panel
      }
      panel.collectionBehavior =
        p.hideFullscreen && !opened
        ? [.canJoinAllSpaces, .transient, .ignoresCycle, .fullScreenNone]
        : [
          .canJoinAllSpaces, .canJoinAllApplications, .transient, .ignoresCycle,
          .fullScreenAuxiliary,
        ]
      panel.mayKey = opened
      let rows = opened ? (library.visible.count + p.columns - 1) / max(1, p.columns) : 0
      let frame = DisplayManager.frame(screen: screen, expanded: opened, prefs: p, rows: rows)
      let wasVisible = panel.isVisible
      if !wasVisible {
        let start = DisplayManager.frame(screen: screen, expanded: false, prefs: p, rows: 0)
        panel.move(to: opened && animated ? start : frame, animate: false, speed: p.speed)
      }
      if !wasVisible { panel.orderFrontRegardless() }
      panel.move(
        to: frame, animate: animated && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
        speed: p.speed)

    }
  }
  func open(id: Int? = nil, tab: Shelf? = nil) {
    if let tab { library.switchTab(tab) }
    if focusHidden {
      focusWake?.cancel()
      focusHidden = false
      refreshEnvironment()
    }
    guard !prefs.value.paused, prefs.value.enabled,
      let id = id ?? DisplayManager.active.map(DisplayManager.id)
    else { return }
    guard prefs.value.welcomeDone else { return }
    if library.expanded == nil {
      previous = NSWorkspace.shared.frontmostApplication
      if prefs.value.islandVisibility == .desktop && !switchingSpace {
        desktopScreens = DesktopVisibility.screens(front: previous, displays: NSScreen.screens)
      }
      sessionID = UUID()
    }
    openedOnDesktop = desktopScreens.contains(id) && prefs.value.islandVisibility == .desktop
    library.expanded = id
    library.unread = 0
    sync(animated: true)
    panels[id]?.orderFrontRegardless()
    panels[id]?.makeKey()
    panels[id]?.makeFirstResponder(nil)
    stopClickMonitor()
    global = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) {
      [weak self] _ in
      Task { @MainActor in
        if self?.closesOutside == true { self?.close(restoreFocus: false) }
      }
    }
    local = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) {
      [weak self] event in
      if let self, let id = library.expanded, let window = event.window,
        window != panels[id], !(window is NSPanel), closesOutside, !dragging
      {
        close(restoreFocus: false)
      }
      return event
    }
  }
  private var closesOutside: Bool {
    prefs.value.closeOutside || (prefs.value.islandVisibility != .always && !openedOnDesktop)
  }
  private func endSession() {
    sessionID = nil
    openedOnDesktop = false
    library.expanded = nil
    library.resetSelection()
    library.search = ""
    stopClickMonitor()
    panels.values.filter(\.isKeyWindow).forEach { $0.resignKey() }
  }
  func close(restoreFocus: Bool = true) {
    guard let id = library.expanded else { return }
    if dragging {
      dismissAfterDrag = true
      return
    }
    let ownedFocus = panels[id]?.isKeyWindow == true
    endSession()
    sync(animated: true)
    if restoreFocus, ownedFocus, NSApp.isActive, let previous, !previous.isTerminated,
      previous.processIdentifier != ProcessInfo.processInfo.processIdentifier
    {
      previous.activate(options: [])
    }
  }
  func toggle(_ id: Int? = nil) { if library.expanded != nil { close() } else { open(id: id) } }
  func snooze() {
    focusWake?.cancel()
    focusHidden.toggle()
    close()
    refreshEnvironment()
    if focusHidden {
      focusWake = Task {
        try? await Task.sleep(for: .seconds(3600))
        if !Task.isCancelled {
          focusHidden = false
          refreshEnvironment()
        }
      }
    }
  }
  private func stopClickMonitor() {
    if let global {
      NSEvent.removeMonitor(global)
      self.global = nil
    }
    if let local {
      NSEvent.removeMonitor(local)
      self.local = nil
    }
  }
}
