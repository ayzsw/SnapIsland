import AppKit
import CoreML
import ImageIO
import UniformTypeIdentifiers
import Vision

enum ThumbnailService {
  static func decode(_ url: URL, max: Int? = nil) throws -> CGImage {
    guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else {
      throw LibraryError.invalidImage
    }
    return try decode(src, max: max)
  }
  static func decode(_ src: CGImageSource, max: Int?) throws -> CGImage {
    guard let info = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
      let w = info[kCGImagePropertyPixelWidth] as? Int,
      let h = info[kCGImagePropertyPixelHeight] as? Int,
      w > 0, h > 0
    else { throw LibraryError.invalidImage }
    if max == nil && Double(w) * Double(h) > 60_000_000 { throw LibraryError.tooLarge }
    let options: [CFString: Any] = [
      kCGImageSourceCreateThumbnailFromImageAlways: true,
      kCGImageSourceCreateThumbnailWithTransform: true,
      kCGImageSourceThumbnailMaxPixelSize: max ?? Swift.max(w, h),
      kCGImageSourceShouldCacheImmediately: true,
    ]
    guard let img = CGImageSourceCreateThumbnailAtIndex(src, 0, options as CFDictionary) else {
      throw LibraryError.invalidImage
    }
    return img
  }
  static func encode(_ image: CGImage, type: UTType = .png) throws -> Data {
    let data = NSMutableData()
    guard let dest = CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil)
    else { throw LibraryError.invalidImage }
    CGImageDestinationAddImage(dest, image, nil)
    guard CGImageDestinationFinalize(dest) else { throw LibraryError.invalidImage }
    return data as Data
  }
  static let cache: NSCache<NSURL, NSImage> = {
    let cache = NSCache<NSURL, NSImage>()
    cache.totalCostLimit = 16 * 1024 * 1024
    return cache
  }()
}
actor OCRService {
  private let recent = NSCache<NSURL, NSString>()
  func clearCache() { recent.removeAllObjects() }
  func recognize(_ url: URL) throws -> String {
    if let hit = recent.object(forKey: url as NSURL) { return hit as String }
    let image = try ThumbnailService.decode(url, max: 4600)
    let request = VNRecognizeTextRequest()
    request.recognitionLevel = .accurate
    request.usesLanguageCorrection = true
    let supported = try request.supportedRecognitionLanguages()
    let desired = ["en-US", "ru-RU", "zh-Hans", "zh-Hant"].filter(supported.contains)
    if !desired.isEmpty { request.recognitionLanguages = desired }
    request.automaticallyDetectsLanguage = true
    let handler = VNImageRequestHandler(cgImage: image)
    do { try handler.perform([request]) } catch {
      let devices = try request.supportedComputeStageDevices
      guard
        let cpu = devices[.main]?.first(where: {
          if case .cpu = $0 { return true }
          return false
        })
      else { throw error }
      request.setComputeDevice(cpu, for: .main)
      try VNImageRequestHandler(cgImage: image).perform([request])
    }
    let text = (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(
      separator: "\n")
    recent.countLimit = 12
    recent.setObject(text as NSString, forKey: url as NSURL)
    return text
  }
}
