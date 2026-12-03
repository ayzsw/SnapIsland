import AppKit
import CoreImage
import CoreText
import UniformTypeIdentifiers

enum MarkTool: String, CaseIterable {
  case crop, rotate, draw, arrow, rectangle, circle, highlight, text, blur, pixelate, redact
  var icon: String {
    [
      "crop": "crop", "rotate": "rotate.right", "draw": "pencil.tip", "arrow": "arrow.up.right",
      "rectangle": "rectangle", "circle": "circle", "highlight": "highlighter",
      "text": "textformat",
      "blur": "drop", "pixelate": "square.grid.3x3", "redact": "rectangle.fill",
    ][rawValue] ?? "pencil"
  }
}
struct Mark {
  var tool: MarkTool
  var points: [CGPoint]  // Unit coordinates, origin at top left.
  var color: CGColor
  var weight: CGFloat
  var text: String
}
enum Raster {
  static func context(width: Int, height: Int) throws -> CGContext {
    guard width > 0, height > 0, Double(width) * Double(height) <= 60_000_000 else {
      throw LibraryError.tooLarge
    }
    guard
      let ctx = CGContext(
        data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    else { throw LibraryError.tooLarge }
    ctx.interpolationQuality = .high
    return ctx
  }
}
enum ImageEditingService {
  static let ci = CIContext(options: [.cacheIntermediates: false])
  static func render(_ url: URL, edits: [Mark], preview: Bool) throws -> CGImage {
    var image = try ThumbnailService.decode(url, max: preview ? 1600 : nil)
    for edit in edits {
      try Task.checkCancellation()
      image = try autoreleasepool { try apply(edit, to: image) }
    }
    return image
  }
  static func apply(_ mark: Mark, to image: CGImage) throws -> CGImage {
    let w = CGFloat(image.width)
    let h = CGFloat(image.height)
    let points = mark.points.map { CGPoint(x: $0.x * w, y: (1 - $0.y) * h) }
    let first = points.first ?? .zero
    let last = points.last ?? first
    let box = CGRect(
      x: min(first.x, last.x), y: min(first.y, last.y), width: abs(last.x - first.x),
      height: abs(last.y - first.y)
    ).integral
    let bounds = CGRect(x: 0, y: 0, width: w, height: h)
    let clipped = box.intersection(bounds)
    if mark.tool == .crop {
      guard !clipped.isNull, clipped.width > 1, clipped.height > 1,
        let crop = image.cropping(
          to: CGRect(
            x: clipped.minX, y: h - clipped.maxY, width: clipped.width, height: clipped.height))
      else { return image }
      return crop
    }
    let rotate = mark.tool == .rotate
    let ctx = try Raster.context(
      width: rotate ? image.height : image.width, height: rotate ? image.width : image.height)
    if rotate {
      ctx.translateBy(x: 0, y: w)
      ctx.rotate(by: -.pi / 2)
    }
    ctx.draw(image, in: bounds)
    let line = max(1, mark.weight * min(w, h) / 450)
    ctx.setLineWidth(line)
    ctx.setLineCap(.round)
    ctx.setLineJoin(.round)
    ctx.setStrokeColor(mark.color)
    ctx.setFillColor(mark.color)
    switch mark.tool {
    case .draw:
      ctx.beginPath()
      ctx.addLines(between: points)
      ctx.strokePath()
    case .arrow:
      let angle = atan2(last.y - first.y, last.x - first.x)
      let len = min(hypot(last.y - first.y, last.x - first.x) * 0.45, line * 5)
      ctx.move(to: first)
      ctx.addLine(to: last)
      for a in [angle + .pi * 0.80, angle - .pi * 0.80] {
        ctx.move(to: last)
        ctx.addLine(to: CGPoint(x: last.x + cos(a) * len, y: last.y + sin(a) * len))
      }
      ctx.strokePath()
    case .rectangle: ctx.stroke(box)
    case .circle: ctx.strokeEllipse(in: box)
    case .highlight:
      ctx.setAlpha(0.35)
      ctx.fill(box)
    case .redact:
      ctx.setFillColor(CGColor(gray: 0, alpha: 1))
      ctx.fill(box)
    case .text:
      let font = CTFontCreateWithName("HelveticaNeue-Medium" as CFString, max(10, line * 5), nil)
      let text = NSAttributedString(
        string: mark.text,
        attributes: [.font: font, .foregroundColor: NSColor(cgColor: mark.color) ?? .white])
      ctx.textPosition = first
      CTLineDraw(CTLineCreateWithAttributedString(text), ctx)
    case .blur, .pixelate:
      let input = CIImage(cgImage: image)
      let name = mark.tool == .blur ? "CIGaussianBlur" : "CIPixellate"
      let key = mark.tool == .blur ? kCIInputRadiusKey : kCIInputScaleKey
      let result = input.clampedToExtent().applyingFilter(name, parameters: [key: max(5, line * 3)])
      if !clipped.isNull, !clipped.isEmpty {
        guard let patch = ci.createCGImage(result, from: clipped) else {
          throw LibraryError.invalidImage
        }
        ctx.draw(patch, in: clipped)
      }
    case .crop, .rotate: break
    }
    guard let result = ctx.makeImage() else { throw LibraryError.invalidImage }
    return result
  }
}
enum LayoutMode: String, CaseIterable { case vertical, horizontal, grid, automatic }
struct Montage {
  var mode = LayoutMode.vertical
  var spacing: CGFloat = 16
  var radius: CGFloat = 12
  var edge = 2400
  var background = CGColor(gray: 0.10, alpha: 1)
}
enum ImageExportService {
  static func combine(_ urls: [URL], options: Montage, preview: Bool) throws -> CGImage {
    guard !urls.isEmpty, options.mode != .grid || urls.count <= 4 else {
      throw LibraryError.invalidSelection
    }
    let n = urls.count
    let cols: Int
    switch options.mode {
    case .vertical: cols = 1
    case .horizontal: cols = n
    case .grid: cols = 2
    case .automatic: cols = Int(ceil(sqrt(Double(n))))
    }
    let rows = Int(ceil(Double(n) / Double(cols)))
    let ratios = try urls.map { url -> CGFloat in
      let small = try ThumbnailService.decode(url, max: 64)
      return CGFloat(small.width) / CGFloat(small.height)
    }
    let cell: CGFloat = 800
    let gap = options.spacing
    var rects: [CGRect] = []
    var width: CGFloat = 0
    var height: CGFloat = 0
    for (i, ratio) in ratios.enumerated() {
      let rect: CGRect
      switch options.mode {
      case .vertical: rect = CGRect(x: gap, y: height + gap, width: cell, height: cell / ratio)
      case .horizontal: rect = CGRect(x: width + gap, y: gap, width: cell * ratio, height: cell)
      default:
        let tileH = cell * 0.72
        let fit = min(cell / ratio, tileH)
        rect = CGRect(
          x: gap + CGFloat(i % cols) * (cell + gap) + (cell - fit * ratio) / 2,
          y: gap + CGFloat(i / cols) * (tileH + gap) + (tileH - fit) / 2, width: fit * ratio,
          height: fit)
      }
      width = max(width, rect.maxX)
      height = max(height, rect.maxY)
      rects.append(rect)
    }
    if [.grid, .automatic].contains(options.mode) {
      width = CGFloat(cols) * (cell + gap)
      height = CGFloat(rows) * (cell * 0.72 + gap)
    }
    width += gap
    height += gap
    let scale = CGFloat(preview ? min(options.edge, 1100) : options.edge) / max(width, height)
    let ctx = try Raster.context(
      width: max(1, Int((width * scale).rounded())), height: max(1, Int((height * scale).rounded()))
    )
    ctx.scaleBy(x: scale, y: scale)
    ctx.setFillColor(options.background)
    ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
    for (i, url) in urls.enumerated() {
      try Task.checkCancellation()
      try autoreleasepool {
        var r = rects[i]
        r.origin.y = height - r.maxY
        let img = try ThumbnailService.decode(
          url, max: max(1, Int(ceil(max(r.width, r.height) * scale))))
        ctx.saveGState()
        ctx.addPath(
          CGPath(
            roundedRect: r, cornerWidth: options.radius, cornerHeight: options.radius,
            transform: nil))
        ctx.clip()
        ctx.draw(img, in: r)
        ctx.restoreGState()
      }
    }
    guard let img = ctx.makeImage() else { throw LibraryError.invalidImage }
    return img
  }
  static func pdf(_ urls: [URL], to out: URL) throws {
    guard !urls.isEmpty, let buffer = CFDataCreateMutable(nil, 0),
      let consumer = CGDataConsumer(data: buffer),
      let ctx = CGContext(consumer: consumer, mediaBox: nil, nil)
    else { throw LibraryError.invalidSelection }
    for url in urls {
      try autoreleasepool {
        let image = try ThumbnailService.decode(url)
        var box = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        let data = Data(bytes: &box, count: MemoryLayout<CGRect>.size)
        ctx.beginPDFPage([kCGPDFContextMediaBox: data] as CFDictionary)
        ctx.draw(image, in: box)
        ctx.endPDFPage()
      }
    }
    ctx.closePDF()
    try (buffer as Data).write(to: out, options: .atomic)
  }
  static func export(_ entries: [Entry], paths: AssetPaths, to dir: URL) throws {
    for e in entries {
      let safe = e.title.components(
        separatedBy: CharacterSet(charactersIn: "/:\0").union(.controlCharacters)
      ).joined(separator: "-")
      let base = String(safe.prefix(70)).trimmingCharacters(in: CharacterSet(charactersIn: ". "))
      let ext = e.payload.map { URL(fileURLWithPath: $0).pathExtension } ?? "txt"
      let name = base.isEmpty ? "Item" : base
      var destination = dir.appendingPathComponent(name).appendingPathExtension(ext)
      var i = 1
      while FileManager.default.fileExists(atPath: destination.path) {
        i += 1
        destination = dir.appendingPathComponent("\(name) \(i)").appendingPathExtension(ext)
      }
      if let payload = e.payload ?? e.fullTextPath {
        try FileManager.default.copyItem(at: paths.url(payload), to: destination)
      } else {
        try Data((e.text ?? e.files.map(\.path).joined(separator: "\n")).utf8).write(
          to: destination, options: .withoutOverwriting)
      }
    }
  }
  static func zip(_ entries: [Entry], paths: AssetPaths, to out: URL) throws {
    let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let files = temp.appendingPathComponent("SnapIsland")
    try FileManager.default.createDirectory(at: files, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: temp) }
    try export(entries, paths: paths, to: files)
    let archive = temp.appendingPathComponent("Export.zip")
    let tool = Process()
    tool.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
    tool.arguments = ["-c", "-k", "--keepParent", files.path, archive.path]
    try tool.run()
    tool.waitUntilExit()
    guard tool.terminationStatus == 0 else { throw CocoaError(.fileWriteUnknown) }
    try Data(contentsOf: archive, options: .mappedIfSafe).write(to: out, options: .atomic)
  }
}
