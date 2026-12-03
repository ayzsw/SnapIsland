import SwiftUI

struct EditorView: View {
  @ObservedObject var model: Library
  let entry: Entry
  @State private var tool = MarkTool.arrow
  @State private var marks: [Mark] = []
  @State private var future: [Mark] = []
  @State private var points: [CGPoint] = []
  @State private var color = Color(red: 0.18, green: 0.52, blue: 1)
  @State private var weight = 4.0
  @State private var caption = ""
  @State private var preview: CGImage?
  @State private var revision = 0
  @State private var busy = false
  @State private var status = ""
  @State private var task: Task<Void, Never>?
  var file: URL { model.repo.paths.url(entry.payload ?? "") }
  var body: some View {
    VStack(spacing: 0) {
      HStack {
        Label(L("Image editor"), systemImage: "slider.horizontal.3").font(.headline)
        Spacer()
        Button {
          if let m = marks.popLast() {
            future.append(m)
            revision += 1
          }
        } label: {
          Image(systemName: "arrow.uturn.backward")
        }.disabled(marks.isEmpty).keyboardShortcut("z")
        Button {
          if let m = future.popLast() {
            marks.append(m)
            revision += 1
          }
        } label: {
          Image(systemName: "arrow.uturn.forward")
        }.disabled(future.isEmpty).keyboardShortcut("z", modifiers: [.shift, .command])
        Button(L("Reset")) {
          future = marks.reversed()
          marks = []
          revision += 1
        }.disabled(marks.isEmpty)
      }.padding(14)
      Divider()
      HStack(spacing: 0) {
        ScrollView {
          VStack(alignment: .leading, spacing: 3) {
            ForEach(MarkTool.allCases, id: \.self) { item in
              Button {
                if item == .rotate { add(.rotate, []) } else { tool = item }
              } label: {
                Label(L(item.rawValue.capitalized), systemImage: item.icon).frame(
                  maxWidth: .infinity, alignment: .leading
                )
                .padding(.vertical, 5).padding(.horizontal, 8)
                .background(
                  tool == item ? Color.accentColor.opacity(0.16) : .clear,
                  in: RoundedRectangle(cornerRadius: 6))
              }.buttonStyle(.plain)
            }
            Divider().padding(.vertical, 5)
            ColorPicker(L("Color"), selection: $color, supportsOpacity: false)
            Text(verbatim: L("Thickness")).font(.caption).foregroundStyle(.secondary)
            Slider(value: $weight, in: 1...16)
            if tool == .text { TextField(L("Text to place"), text: $caption) }
          }.padding(10)
        }.frame(width: 145)
        Divider()
        GeometryReader { g in
          ZStack {
            Color(white: 0.095)
            if let preview {
              let fit = min(
                (g.size.width - 32) / CGFloat(preview.width),
                (g.size.height - 32) / CGFloat(preview.height))
              let size = CGSize(
                width: max(1, CGFloat(preview.width) * fit),
                height: max(1, CGFloat(preview.height) * fit))
              Image(decorative: preview, scale: 1).resizable().frame(
                width: size.width, height: size.height
              )
              .overlay { live(size) }
              .contentShape(Rectangle()).gesture(
                DragGesture(minimumDistance: 0, coordinateSpace: .local)
                  .onChanged { event in
                    func normal(_ p: CGPoint) -> CGPoint {
                      CGPoint(
                        x: max(0, min(1, p.x / size.width)), y: max(0, min(1, p.y / size.height)))
                    }
                    if points.isEmpty { points = [normal(event.startLocation)] }
                    if tool == .draw {
                      points.append(normal(event.location))
                    } else {
                      points = [normal(event.startLocation), normal(event.location)]
                    }
                  }.onEnded { _ in
                    if tool == .text && caption.trimmingCharacters(in: .whitespaces).isEmpty {
                      status = L("Enter text before placing it.")
                    } else if !points.isEmpty {
                      add(tool, points)
                    }
                    points = []
                  })
            } else {
              ProgressView()
            }
          }.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
      }
      Divider()
      HStack {
        Text(verbatim: status.isEmpty ? entry.title : status).font(.caption).foregroundStyle(
          .secondary
        ).lineLimit(2)
        Spacer()
        Button(L("Copy")) { output("Copy") }
        Button(L("Export")) { output("Export") }
        Button(L("Save as new")) { output("Save") }.buttonStyle(.borderedProminent)
      }.disabled(busy || preview == nil).padding(12)
    }.onAppear { refresh() }.onChange(of: revision) { _, _ in refresh() }.onDisappear {
      task?.cancel()
    }
  }
  func live(_ size: CGSize) -> some View {
    Canvas { ctx, _ in
      let p = points.map { CGPoint(x: $0.x * size.width, y: $0.y * size.height) }
      guard let start = p.first, let end = p.last else { return }
      let box = CGRect(
        x: min(start.x, end.x), y: min(start.y, end.y), width: abs(start.x - end.x),
        height: abs(start.y - end.y))
      var shape = Path()
      if [.draw, .arrow].contains(tool) {
        shape.addLines(p)
      } else if tool == .circle {
        shape.addEllipse(in: box)
      } else if tool == .text {
        ctx.draw(Text(verbatim: caption).foregroundColor(color), at: start, anchor: .bottomLeading)
        return
      } else {
        shape.addRect(box)
      }
      if tool == .redact || tool == .highlight {
        ctx.fill(shape, with: .color(tool == .redact ? .black : color.opacity(0.35)))
      } else {
        ctx.stroke(shape, with: .color(tool == .crop ? .white : color), lineWidth: 2)
      }
    }.allowsHitTesting(false)
  }
  func add(_ tool: MarkTool, _ pts: [CGPoint]) {
    marks.append(
      Mark(tool: tool, points: pts, color: NSColor(color).cgColor, weight: weight, text: caption))
    future.removeAll()
    revision += 1
    status = ""
  }
  func refresh() {
    task?.cancel()
    let url = file
    let edits = marks
    task = Task {
      let worker = Task.detached(priority: .userInitiated) {
        try ImageEditingService.render(url, edits: edits, preview: true)
      }
      do {
        let img = try await withTaskCancellationHandler(
          operation: { try await worker.value }, onCancel: { worker.cancel() })
        if !Task.isCancelled { preview = img }
      } catch { if !Task.isCancelled { status = error.localizedDescription } }
    }
  }
  func output(_ action: String) {
    let dest =
      action == "Export" ? saveURL(type: .png, name: entry.title + " — " + L("Edited")) : nil
    if action == "Export" && dest == nil { return }
    let url = file
    let edits = marks
    busy = true
    Task {
      defer { busy = false }
      do {
        let data = try await Task.detached {
          try ThumbnailService.encode(ImageEditingService.render(url, edits: edits, preview: false))
        }.value
        if let dest {
          try await Task.detached { try data.write(to: dest, options: .atomic) }.value
          status = L("Exported")
        } else if action == "Copy" {
          let item = NSPasteboardItem()
          item.setData(data, forType: .png)
          try ClipboardService.write([item])
          status = L("Copied")
        } else {
          _ = try await model.repo.image(
            data: data, title: entry.title + " — " + L("Edited"), kind: .edited, deduplicate: false)
          try await model.maintain()
          status = L("Saved to library")
        }
      } catch { status = error.localizedDescription }
    }
  }
}
