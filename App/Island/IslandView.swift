import SwiftUI
import UniformTypeIdentifiers

let islandBlue = Color(red: 0.37, green: 0.63, blue: 1.0)
struct Thumbnail: View {
  var url: URL
  @State private var image: NSImage?
  var body: some View {
    Group {
      if let image {
        Image(nsImage: image).resizable().aspectRatio(contentMode: .fit)
      } else {
        Color.clear
      }
    }.task(id: url) {
      if let cached = ThumbnailService.cache.object(forKey: url as NSURL) {
        image = cached
        return
      }
      let result = await Task.detached(priority: .utility) { NSImage(contentsOf: url) }.value
      guard !Task.isCancelled, let result else { return }
      ThumbnailService.cache.setObject(
        result, forKey: url as NSURL, cost: Int(result.size.width * result.size.height * 4))
      image = result
    }
  }
}
struct LibraryCard: View {
  @ObservedObject var model: Library
  let e: Entry, height: CGFloat
  @State private var hover = false
  var body: some View {
    VStack(alignment: .leading, spacing: 5) {
      ZStack {
        RoundedRectangle(cornerRadius: 10).fill(Color(white: hover ? 0.16 : 0.105))
        if let name = e.thumbnail {
          Thumbnail(url: model.repo.paths.url(name)).padding(4)
        } else {
          VStack(alignment: .leading, spacing: 7) {
            Image(systemName: e.kind.symbol).foregroundStyle(islandBlue)
            Text(verbatim: e.text ?? e.title).lineLimit(3).frame(
              maxWidth: .infinity, alignment: .leading)
          }.font(.caption).padding(10)
        }
      }.frame(height: height).clipShape(RoundedRectangle(cornerRadius: 10))
        .overlay(alignment: .topTrailing) {
          if model.selected.contains(e.id) || model.copied == e.id {
            Image(systemName: "checkmark.circle.fill").symbolRenderingMode(.palette)
              .foregroundStyle(.white, Color.blue).padding(6).transition(.scale)
          } else if e.pinned != nil {
            Image(systemName: "pin.fill").font(.caption2).padding(6)
          }
        }
        .overlay(
          RoundedRectangle(cornerRadius: 10).strokeBorder(
            model.selected.contains(e.id) || model.focused == e.id
              ? islandBlue : .white.opacity(0.08), lineWidth: 1))
      Text(verbatim: e.title).font(.system(size: 10, weight: .medium)).lineLimit(1).foregroundStyle(
        .secondary)
    }.scaleEffect(hover ? 1.018 : 1)
      .overlay(CardInteraction(model: model, entry: e)).onHover { hover = $0 }
      .accessibilityLabel(Text(verbatim: e.title)).accessibilityAction { model.click(e, flags: []) }
      .help(
        [e.kind.rawValue, e.date.formatted(), e.source].compactMap { $0 }.joined(separator: " · "))
  }
}
struct IslandView: View {
  @ObservedObject var model: Library
  @ObservedObject var prefs: SettingsManager
  let screenID: Int
  @State private var hover = false
  @State private var targeted = false
  @Environment(\.accessibilityReduceMotion) private var reduce
  var open: Bool { model.expanded == screenID }
  var anim: Animation? {
    reduce ? nil : .spring(response: 0.32 / prefs.value.speed, dampingFraction: 0.86)
  }
  var body: some View {
    ZStack {
      RoundedRectangle(cornerRadius: open ? 24 : 16, style: .continuous).fill(.black)
      if open { expanded.transition(.opacity) } else { collapsed.transition(.opacity) }
    }.overlay(
      RoundedRectangle(cornerRadius: open ? 24 : 16).strokeBorder(
        targeted ? islandBlue : .white.opacity(hover ? 0.22 : 0.10), lineWidth: 1)
    )
    .clipShape(RoundedRectangle(cornerRadius: open ? 24 : 16))
    .foregroundStyle(.white).environment(\.colorScheme, .dark).preferredColorScheme(.dark)
    .onChange(of: model.entries.count) { _, _ in if open { model.windows?.sync(animated: true) } }
    .onHover { hover = $0 }.animation(anim, value: open).animation(anim, value: hover)
    .animation(anim, value: model.selected).animation(anim, value: model.recent).animation(
      anim, value: model.entries.first?.id
    )
    .onDrop(
      of: [UTType.fileURL],
      isTargeted: Binding(
        get: { targeted },
        set: { value in
          targeted = value
          if value && !open && !model.windowsDragging { model.windows?.open(id: screenID) }
        })
    ) { providers in
      if model.windowsDragging { return false }
      for provider in providers {
        provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
          let url =
            (item as? URL)
            ?? (item as? Data).flatMap { URL(dataRepresentation: $0, relativeTo: nil) }
          if let url { Task { @MainActor in model.manual([url]) } }
        }
      }
      return true
    }
  }
  var collapsed: some View {
    Button {
      model.windows?.open(id: screenID)
    } label: {
      HStack(spacing: 8) {
        if let id = model.recent, let name = model.entries.first(where: { $0.id == id })?.thumbnail
        {
          Thumbnail(url: model.repo.paths.url(name)).frame(width: 28, height: 20).clipShape(
            RoundedRectangle(cornerRadius: 3))
        } else {
          Image(systemName: "viewfinder").font(.system(size: 14, weight: .semibold))
            .foregroundStyle(islandBlue)
        }
        Text(verbatim: model.notice.isEmpty ? "SnapIsland" : model.notice).font(
          .system(size: 11, weight: .semibold)
        ).lineLimit(1)
        Spacer(minLength: 0)
        if prefs.value.counter && model.unread > 0 {
          Text(verbatim: "\(model.unread)").font(.caption2.monospacedDigit()).foregroundStyle(
            islandBlue)
        } else {
          Circle().fill(islandBlue).frame(width: 5, height: 5)
        }
      }.padding(.horizontal, 13).frame(maxWidth: .infinity, maxHeight: .infinity).contentShape(
        Capsule())
    }.buttonStyle(.plain).accessibilityLabel(Text(verbatim: L("Open SnapIsland")))
  }
  var expanded: some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack {
        Image(systemName: "viewfinder").foregroundStyle(islandBlue)
        Text("SnapIsland").font(.system(size: 17, weight: .semibold))
        Spacer()
        action("camera", "Capture") { model.app?.capture() }
        action("gearshape", "Settings") { model.app?.settings() }
        action("chevron.up", "Close") { model.windows?.close() }
      }
      HStack(spacing: 4) {
        ForEach(Shelf.allCases, id: \.self) { tab in
          Button {
            withAnimation(anim) { model.switchTab(tab) }
            model.windows?.sync(animated: true)
          } label: {
            Text(verbatim: L(tab.rawValue)).font(.system(size: 11, weight: .semibold))
              .padding(.horizontal, 10).padding(.vertical, 5)
              .background(Capsule().fill(model.shelf == tab ? Color(white: 0.18) : .clear))
          }.foregroundStyle(model.shelf == tab ? Color.white : Color.white.opacity(0.65))
            .buttonStyle(.plain)
        }
        Spacer()
        Button(L(model.selecting ? "Done" : "Select")) {
          if model.selecting { model.resetSelection() } else { model.selecting = true }
        }.font(.caption).buttonStyle(.plain).foregroundStyle(islandBlue)
      }
      HStack {
        Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
        TextField(L("Search history"), text: $model.search).textFieldStyle(.plain).font(
          .system(size: 12))
        if !model.search.isEmpty { action("xmark.circle.fill", "Clear") { model.search = "" } }
      }.padding(.horizontal, 10).frame(height: 29).background(
        .white.opacity(0.07), in: RoundedRectangle(cornerRadius: 8))
      let items = model.visible
      if items.isEmpty {
        VStack(spacing: 8) {
          Image(
            systemName: model.search.isEmpty
              ? model.shelf == .pinned
                ? "pin" : model.shelf == .clipboard ? "clipboard" : "rectangle.dashed.badge.record"
              : "magnifyingglass"
          ).font(.system(size: 26, weight: .light)).foregroundStyle(islandBlue)
          Text(
            verbatim: L(
              !model.search.isEmpty
                ? "No matches"
                : model.shelf == .screenshots
                  ? "Your captures appear here"
                  : model.shelf == .clipboard ? "Clipboard history is empty" : "No pinned items")
          ).font(.callout.weight(.medium))
          if model.shelf == .screenshots && model.search.isEmpty {
            Text(verbatim: "⌘ ⇧ 4").font(.caption.monospaced()).foregroundStyle(.secondary)
          }
          if model.shelf == .clipboard && !prefs.value.clipboardEnabled {
            Button(L("Enable Clipboard History")) { prefs.value.clipboardEnabled = true }
              .buttonStyle(.link)
          }
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
      } else {
        ScrollViewReader { proxy in
          ScrollView {
            LazyVGrid(
              columns: Array(
                repeating: GridItem(.flexible(), spacing: 9), count: prefs.value.columns),
              spacing: 10
            ) {
              ForEach(items) { e in
                LibraryCard(
                  model: model, e: e,
                  height: prefs.value.compact
                    ? prefs.value.thumbnailHeight * 0.75 : prefs.value.thumbnailHeight
                ).id(e.id).transition(.scale(scale: 0.94).combined(with: .opacity))
              }
            }.padding(2)
          }.onChange(of: model.focused) { _, id in if let id { proxy.scrollTo(id) } }
        }
      }
      Divider().opacity(0.6)
      HStack(spacing: 12) {
        if model.selecting {
          Text(verbatim: "\(model.selection.count) " + L("selected")).font(
            .caption.monospacedDigit()
          ).foregroundStyle(.secondary)
          Spacer()
          action("doc.on.doc", "Copy") { model.copy(model.selection) }.disabled(
            model.selection.isEmpty)
          action("pin", "Pin") { model.pin(model.selection) }.disabled(model.selection.isEmpty)
          action("trash", "Delete") { model.remove(model.selection) }.disabled(
            model.selection.isEmpty)
          Menu {
            ForEach(["Export", "Combine", "Share", "Create PDF", "Create ZIP"], id: \.self) {
              label in Button(L(label)) { model.app?.perform(label, items: model.selection) }
            }
          } label: {
            Image(systemName: "ellipsis.circle")
          }.menuStyle(.borderlessButton).fixedSize().disabled(model.selection.isEmpty)
        } else {
          Image(systemName: model.notice.isEmpty ? "tray.full" : "checkmark.circle")
            .foregroundStyle(islandBlue)
          Text(verbatim: model.notice.isEmpty ? "\(items.count) " + L("items") : model.notice).font(
            .caption
          ).lineLimit(1)
          Spacer()
          if !model.undoIDs.isEmpty {
            Button(L("Undo")) { model.undo() }.buttonStyle(.link)
          } else {
            Text(verbatim: L("Click to copy")).font(.caption2).foregroundStyle(.secondary)
          }
        }
      }.frame(height: 19)
    }.padding(.horizontal, 18).padding(.vertical, 14).opacity(prefs.value.opacity)
  }
  func action(_ icon: String, _ title: String, _ body: @escaping () -> Void) -> some View {
    Button(action: body) { Image(systemName: icon).frame(width: 20, height: 20) }.buttonStyle(
      .plain
    ).help(L(title)).accessibilityLabel(Text(verbatim: L(title)))
  }
}
extension Library { var windowsDragging: Bool { windows?.dragging == true } }
