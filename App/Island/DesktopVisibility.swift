import AppKit

enum IslandPresentation: Equatable {
  case hidden, desktopCollapsed, desktopExpanded, applicationExpanded, applicationCollapsed

  static func resolve(mode: IslandVisibility, desktop: Bool, expanded: Bool, enabled: Bool) -> Self
  {
    guard enabled else { return .hidden }
    if expanded { return desktop && mode != .hotkey ? .desktopExpanded : .applicationExpanded }
    if desktop && mode != .hotkey { return .desktopCollapsed }
    return mode == .always ? .applicationCollapsed : .hidden
  }
}

struct WindowFootprint {
  let owner: pid_t
  let bounds: CGRect
}

// Quartz describes every display in the same top-left coordinate system as CGDisplayBounds.
enum DesktopVisibility {
  static func isDesktop(
    display: CGRect, otherDisplays: [CGRect] = [], frontPID: pid_t, finder: Bool,
    windows: [WindowFootprint]
  )
    -> Bool
  {
    var hasDisplacedWindow = false
    for window in windows {
      let overlap = window.bounds.intersection(display)
      guard !overlap.isNull, !overlap.isEmpty else { continue }
      // Show Desktop can leave slivers of normal-sized windows just inside a display edge.
      let displaced =
        (overlap.width <= 24 && window.bounds.width > overlap.width + 64)
        || (overlap.height <= 24 && window.bounds.height > overlap.height + 64)
      if displaced && window.owner == frontPID {
        // A window which straddles two monitors is not evidence of Show Desktop.
        let onNeighbor = otherDisplays.contains {
          let visible = window.bounds.intersection($0)
          return !visible.isNull && visible.width > 24 && visible.height > 24
        }
        if !onNeighbor { hasDisplacedWindow = true }
      }
      if !displaced && (window.owner == frontPID || !finder) { return false }
    }
    return finder || hasDisplacedWindow
  }

  @MainActor static func screens(front: NSRunningApplication?, displays: [NSScreen]) -> Set<Int> {
    guard let front, front.activationPolicy == .regular,
      let rows = CGWindowListCopyWindowInfo(
        [.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
        as? [[String: Any]]
    else { return [] }
    let windows = rows.compactMap { row -> WindowFootprint? in
      guard let owner = row[kCGWindowOwnerPID as String] as? Int32,
        owner != ProcessInfo.processInfo.processIdentifier,
        let layer = row[kCGWindowLayer as String] as? Int,
        layer == Int(CGWindowLevelForKey(.normalWindow)),
        (row[kCGWindowAlpha as String] as? Double ?? 1) > 0,
        let values = row[kCGWindowBounds as String] as? [String: Any],
        let bounds = CGRect(dictionaryRepresentation: values as CFDictionary)
      else { return nil }
      return WindowFootprint(owner: owner, bounds: bounds)
    }
    let frames = Dictionary(
      uniqueKeysWithValues: displays.map {
        let id = DisplayManager.id($0)
        return (id, CGDisplayBounds(CGDirectDisplayID(id)))
      })
    return Set(
      frames.compactMap { id, frame in
        let others = frames.filter { $0.key != id }.map(\.value)
        return isDesktop(
          display: frame, otherDisplays: others, frontPID: front.processIdentifier,
          finder: front.bundleIdentifier == "com.apple.finder", windows: windows) ? id : nil
      })
  }
}
