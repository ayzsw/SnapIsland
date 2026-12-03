import SwiftUI

struct CombinerView: View {
  @ObservedObject var model: Library
  @State var items: [Entry]
  @State private var mode = LayoutMode.vertical
  @State private var gap = 16.0
  @State private var radius = 12.0
  @State private var edge = 2400
  @State private var background = Color(white: 0.1)
  @State private var image: CGImage?
  @State private var status = ""
  @State private var busy = false
  var opts: Montage {
    Montage(
      mode: mode, spacing: gap, radius: radius, edge: edge, background: NSColor(background).cgColor)
  }
  var urls: [URL] { items.compactMap { $0.payload.map(model.repo.paths.url) } }
  var body: some View {
    HStack(spacing: 0) {
      VStack(alignment: .leading, spacing: 12) {
        Label(L("Combine"), systemImage: "square.stack.3d.up").font(.title2.weight(.semibold))
        Picker(L("Layout"), selection: $mode) {
          ForEach(LayoutMode.allCases.filter { $0 != .grid || items.count <= 4 }, id: \.self) { m in
            Text(verbatim: L(m == .grid ? "2 × 2" : m.rawValue.capitalized)).tag(m)
          }
        }
        ColorPicker(L("Background"), selection: $background)
        Text(verbatim: L("Spacing") + "  \(Int(gap))").font(.caption)
        Slider(value: $gap, in: 0...80)
        Text(verbatim: L("Corner radius") + "  \(Int(radius))").font(.caption)
        Slider(value: $radius, in: 0...100)
        Picker(L("Longest edge"), selection: $edge) {
          ForEach([1200, 2400, 3600, 4800, 6000], id: \.self) { Text(verbatim: "\($0) px") }
        }
        Divider()
        ScrollView {
          ForEach(Array(items.enumerated()), id: \.element.id) { i, e in
            HStack {
              Text(verbatim: "\(i+1)").foregroundStyle(.secondary)
              Text(verbatim: e.title).lineLimit(1)
              Spacer()
              Button {
                items.swapAt(i, i - 1)
              } label: {
                Image(systemName: "chevron.up")
              }.disabled(i == 0)
              Button {
                items.swapAt(i, i + 1)
              } label: {
                Image(systemName: "chevron.down")
              }.disabled(i + 1 == items.count)
            }.buttonStyle(.borderless).font(.caption).padding(.vertical, 3)
          }
        }
      }.frame(width: 220).padding(18)
      Divider()
      VStack {
        ZStack {
          Color(white: 0.09)
          if let image {
            Image(decorative: image, scale: 1).resizable().scaledToFit().padding(18)
          } else {
            ProgressView()
          }
        }
        HStack {
          Text(verbatim: status).font(.caption)
          Spacer()
          Button("PDF") { model.app?.perform("Create PDF", items: items) }
          Button(L("Copy")) { output(false) }
          Button(L("Export")) { output(true) }.buttonStyle(.borderedProminent)
        }.disabled(busy).padding(12)
      }
    }.task(id: "\(mode)-\(gap)-\(radius)-\(edge)-\(background)-\(items.map(\.id))") {
      do {
        try await Task.sleep(for: .milliseconds(130))
        let input = urls
        let options = opts
        let work = Task.detached {
          try ImageExportService.combine(input, options: options, preview: true)
        }
        let result = try await withTaskCancellationHandler(
          operation: { try await work.value }, onCancel: { work.cancel() })
        try Task.checkCancellation()
        image = result
      } catch { if !Task.isCancelled { status = error.localizedDescription } }
    }
  }
  func output(_ export: Bool) {
    let out = export ? saveURL(type: .png, name: "SnapIsland") : nil
    if export && out == nil { return }
    busy = true
    let input = urls
    let options = opts
    Task {
      defer { busy = false }
      do {
        let data = try await Task.detached {
          try ThumbnailService.encode(
            ImageExportService.combine(input, options: options, preview: false))
        }.value
        if let out {
          try await Task.detached { try data.write(to: out, options: .atomic) }.value
          status = L("Exported")
        } else {
          let i = NSPasteboardItem()
          i.setData(data, forType: .png)
          try ClipboardService.write([i])
          status = L("Copied")
        }
      } catch { status = error.localizedDescription }
    }
  }
}
struct PreviewView: View {
  @ObservedObject var model: Library
  let items: [Entry], initial: UUID, floating: Bool, opacity: (Double) -> Void, close: () -> Void
  @State private var index = 0
  @State private var zoom = 1.0
  @State private var alpha = 1.0
  @State private var image: CGImage?
  @State private var error = ""
  var body: some View {
    VStack(spacing: 0) {
      GeometryReader { geo in
        ScrollView([.horizontal, .vertical]) {
          if let image {
            let scale =
              min(geo.size.width / CGFloat(image.width), geo.size.height / CGFloat(image.height))
              * zoom
            Image(decorative: image, scale: 1).resizable().frame(
              width: CGFloat(image.width) * scale, height: CGFloat(image.height) * scale
            )
            .frame(minWidth: geo.size.width, minHeight: geo.size.height)
          } else {
            Text(verbatim: error).frame(width: geo.size.width, height: geo.size.height)
          }
        }.background(Color(white: 0.085))
      }
      HStack {
        Button {
          index -= 1
        } label: {
          Image(systemName: "chevron.left")
        }.keyboardShortcut(.leftArrow, modifiers: []).disabled(index == 0)
        Button {
          index += 1
        } label: {
          Image(systemName: "chevron.right")
        }.keyboardShortcut(.rightArrow, modifiers: []).disabled(index + 1 >= items.count)
        Text(verbatim: items[index].title).lineLimit(1).font(.caption)
        Spacer()
        Image(systemName: "magnifyingglass")
        Slider(value: $zoom, in: 0.25...5).frame(width: 80)
        if floating {
          Image(systemName: "circle.lefthalf.filled")
          Slider(value: $alpha, in: 0.2...1).frame(width: 65).onChange(of: alpha) { _, v in
            opacity(v)
          }
        }
        Button(L("Copy")) { model.copy([items[index]]) }
        Button(L("Close"), action: close).keyboardShortcut(.escape, modifiers: [])
      }.padding(10)
    }.onAppear { index = items.firstIndex(where: { $0.id == initial }) ?? 0 }.task(id: index) {
      image = nil
      zoom = 1
      error = ""
      guard let path = items[index].payload else { return }
      let url = model.repo.paths.url(path)
      do {
        let result = try await Task.detached { try ThumbnailService.decode(url) }.value
        if !Task.isCancelled { image = result }
      } catch { self.error = error.localizedDescription }
    }
  }
}
