import SwiftUI

@MainActor final class CardSurface: NSView, NSDraggingSource, NSPasteboardItemDataProvider {
  weak var library: Library?
  var entry: Entry?
  var origin = CGPoint.zero, long = false, began = false
  var press: DispatchWorkItem?
  static let idType = NSPasteboard.PasteboardType("app.snapisland.entry-id")
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
  override func mouseDown(with event: NSEvent) {
    origin = event.locationInWindow
    long = false
    began = false
    let timer = DispatchWorkItem { [weak self] in
      guard let self, !began, let entry else { return }
      long = true
      library?.click(entry, flags: [], long: true)
    }
    press = timer
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.45, execute: timer)
  }
  override func mouseUp(with event: NSEvent) {
    press?.cancel()
    if !long && !began, let entry { library?.click(entry, flags: event.modifierFlags) }
  }
  override func mouseDragged(with event: NSEvent) {
    guard !began, let m = library, let entry,
      hypot(event.locationInWindow.x - origin.x, event.locationInWindow.y - origin.y) > 4
    else { return }
    began = true
    press?.cancel()
    let batch = m.selected.contains(entry.id) ? m.selection : [entry]
    var drags: [NSDraggingItem] = []
    for e in batch {
      var items: [NSPasteboardItem] = []
      if e.kind.visual, let payload = e.payload {
        let item = ClipboardService.fileItem(m.repo.paths.url(payload))
        item.setDataProvider(self, forTypes: [.png])
        items = [item]
      } else if e.kind == .files {
        items = e.files.map(ClipboardService.fileItem)
      } else if let copies = try? ClipboardService.items([e], paths: m.repo.paths) {
        items = copies
      }
      for item in items {
        item.setString(e.id.uuidString, forType: Self.idType)
        let drag = NSDraggingItem(pasteboardWriter: item)
        let image =
          e.thumbnail.flatMap {
            ThumbnailService.cache.object(forKey: m.repo.paths.url($0) as NSURL)
          } ?? NSApp.applicationIconImage
        drag.setDraggingFrame(CGRect(x: 0, y: 0, width: 84, height: 56), contents: image)
        drags.append(drag)
      }
    }
    guard !drags.isEmpty else { return }
    m.windows?.dragging = true
    beginDraggingSession(with: drags, event: event, source: self)
      .animatesToStartingPositionsOnCancelOrFail = true
  }
  func pasteboard(
    _ pasteboard: NSPasteboard?, item: NSPasteboardItem,
    provideDataForType type: NSPasteboard.PasteboardType
  ) {
    guard type == .png, let file = item.string(forType: .fileURL).flatMap(URL.init(string:)) else {
      return
    }
    let data =
      file.pathExtension.lowercased() == "png"
      ? try? Data(contentsOf: file, options: .mappedIfSafe)
      : try? ThumbnailService.encode(ThumbnailService.decode(file))
    if let data { item.setData(data, forType: .png) }
  }
  func draggingSession(
    _ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext
  ) -> NSDragOperation { .copy }
  func draggingSession(
    _ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation
  ) { library?.windows?.dragging = false }
  override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
    library?.shelf == .pinned && sender.draggingPasteboard.types?.contains(Self.idType) == true
      ? .copy : []
  }
  override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
    guard
      let id = sender.draggingPasteboard.string(forType: Self.idType).flatMap(
        UUID.init(uuidString:)), let entry
    else { return false }
    library?.reorder(id, before: entry.id)
    return true
  }
  override func menu(for event: NSEvent) -> NSMenu? {
    guard let library, let entry else { return nil }
    library.focused = entry.id
    return library.app?.menu(for: entry)
  }
}
struct CardInteraction: NSViewRepresentable {
  var model: Library, entry: Entry
  func makeNSView(context: Context) -> CardSurface {
    let v = CardSurface()
    v.registerForDraggedTypes([CardSurface.idType])
    return v
  }
  func updateNSView(_ v: CardSurface, context: Context) {
    v.library = model
    v.entry = entry
    v.setAccessibilityElement(true)
    v.setAccessibilityRole(.button)
    v.setAccessibilityLabel(entry.title)
  }
}
