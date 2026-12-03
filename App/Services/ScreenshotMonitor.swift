import AppKit
import CoreServices
import ImageIO
import UniformTypeIdentifiers

struct FileStamp: Hashable {
  let size: Int
  let modified: Date
  let device: dev_t
  let inode: ino_t
  init?(_ url: URL) {
    var file = stat()
    guard lstat(url.path, &file) == 0, file.st_mode & S_IFMT == S_IFREG else { return nil }
    size = Int(file.st_size)
    device = file.st_dev
    inode = file.st_ino
    modified = Date(
      timeIntervalSince1970: Double(file.st_mtimespec.tv_sec) + Double(file.st_mtimespec.tv_nsec)
        / 1_000_000_000)
  }
}
enum ScreenshotDetector {
  static func systemFolder() -> URL {
    if let path = CFPreferencesCopyAppValue(
      "location" as CFString, "com.apple.screencapture" as CFString) as? String
    {
      return URL(fileURLWithPath: NSString(string: path).expandingTildeInPath, isDirectory: true)
    }
    return FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask)[0]
  }
  static let supportedExtensions: Set<String> = [
    "png", "jpg", "jpeg", "tiff", "tif", "heic", "heif", "gif", "webp", "bmp", "jp2",
  ]
  static func isImage(_ url: URL) -> Bool {
    supportedExtensions.contains(url.pathExtension.lowercased())
      || UTType(filenameExtension: url.pathExtension)?.conforms(to: .image) == true
  }
  static func matches(_ url: URL) -> Bool {
    guard isImage(url) else { return false }
    if getxattr(url.path, "com.apple.metadata:kMDItemIsScreenCapture", nil, 0, 0, XATTR_NOFOLLOW)
      >= 0
    {
      return true
    }
    if let item = MDItemCreateWithURL(nil, url as CFURL),
      (MDItemCopyAttribute(item, "kMDItemIsScreenCapture" as CFString) as? NSNumber)?.boolValue
        == true
    {
      return true
    }
    let lower = url.deletingPathExtension().lastPathComponent.lowercased()
    let names = [
      "screenshot", "screen shot", "снимок экрана", "скриншот", "capture d’écran",
      "capture d’écran",
      "bildschirmfoto", "captura de pantalla", "captura de tela", "schermata", "schermafbeelding",
      "スクリーンショット", "截屏", "截圖", "屏幕快照", "스크린샷", "zrzut ekranu",
    ]
    return names.contains(where: lower.hasPrefix)
      && lower.range(of: #"\d{4}[-./年]\d{1,2}[-./月]\d{1,2}"#, options: .regularExpression) != nil
  }
}
// Directory dispatch sources sleep between changes. Only image entries in the chosen directory are inspected.
final class ScreenshotMonitor: @unchecked Sendable {
  typealias Handler = @Sendable (URL, FileStamp) -> Void
  private let queue = DispatchQueue(label: "SnapIsland.directory", qos: .utility)
  private var sources: [URL: DispatchSourceFileSystemObject] = [:]
  private var desired = Set<URL>()
  private var watchingSince: [URL: Date] = [:]
  private var prior: [URL: [URL: FileStamp]] = [:]
  private var pending: [URL: DispatchWorkItem] = [:]
  private var generation = 0
  var receive: Handler?
  var problem: (@Sendable (String) -> Void)?
  func configure(_ folders: [URL], ready: (@Sendable () -> Void)? = nil) {
    queue.async { [self] in
      generation += 1
      sources.values.forEach { $0.cancel() }
      sources.removeAll()
      pending.values.forEach { $0.cancel() }
      pending.removeAll()
      prior.removeAll()
      desired = Set(folders.map(\.standardizedFileURL))
      for folder in desired { attach(folder) }
      ready?()
    }
  }
  func reconnect() {
    queue.async { [self] in
      for url in desired where sources[url] == nil { attach(url) }
    }
  }
  private func snapshot(_ dir: URL) throws -> [URL: FileStamp] {
    let urls = try FileManager.default.contentsOfDirectory(
      at: dir,
      includingPropertiesForKeys: [], options: [.skipsHiddenFiles, .skipsSubdirectoryDescendants])
    return Dictionary(
      uniqueKeysWithValues: urls.filter(ScreenshotDetector.isImage).compactMap { url in
        FileStamp(url).map { (url, $0) }
      })
  }
  private func attach(_ folder: URL) {
    let fd = Darwin.open(folder.path, O_EVTONLY)
    guard fd >= 0 else {
      problem?(L("Cannot watch folder") + " · " + folder.lastPathComponent)
      return
    }
    let src = DispatchSource.makeFileSystemObjectSource(
      fileDescriptor: fd, eventMask: [.write, .rename, .delete], queue: queue)
    src.setCancelHandler { close(fd) }
    src.setEventHandler { [weak self] in
      guard let self, let current = sources[folder] else { return }
      if !current.data.intersection([.rename, .delete]).isEmpty {
        sources.removeValue(forKey: folder)?.cancel()
        prior.removeValue(forKey: folder)
      } else {
        schedule(folder)
      }
    }
    sources[folder] = src
    watchingSince[folder] = Date()
    do { prior[folder] = try snapshot(folder) } catch {
      problem?(error.localizedDescription)
      sources.removeValue(forKey: folder)?.cancel()
    }
    src.resume()
  }
  private func schedule(_ dir: URL) {
    pending[dir]?.cancel()
    let work = DispatchWorkItem { [weak self] in self?.scan(dir) }
    pending[dir] = work
    queue.asyncAfter(deadline: .now() + 0.16, execute: work)
  }
  private func scan(_ dir: URL) {
    do {
      let files = try snapshot(dir)
      let old = prior.updateValue(files, forKey: dir)
      guard let old else { return }
      let known = Set(old.values)
      for (url, stamp) in files.sorted(by: { $0.value.modified < $1.value.modified })
      where old[url] != stamp {
        // A rename of an old file must never trigger auto-copy or moving the source.
        guard let start = watchingSince[dir], stamp.modified >= start,
          !known.contains(stamp)
        else { continue }
        settle(url, stamp, generation, 0)
      }
    } catch { problem?(error.localizedDescription) }
  }
  private func settle(_ url: URL, _ before: FileStamp, _ token: Int, _ attempt: Int) {
    queue.asyncAfter(deadline: .now() + (attempt == 0 ? 0.3 : 0.65)) { [weak self] in
      guard let self, generation == token, let now = FileStamp(url) else { return }
      if before == now, now.size > 0, ScreenshotDetector.matches(url),
        let src = CGImageSourceCreateWithURL(url as CFURL, nil),
        CGImageSourceGetStatus(src) == .statusComplete
      {
        receive?(url, now)
      } else if attempt < 6 {
        settle(url, now, token, attempt + 1)
      }
    }
  }
  static func trashVerified(_ file: URL, originalStamp: FileStamp, stored: URL) throws {
    let coordinator = NSFileCoordinator()
    var error: NSError?
    var failure: Error?
    coordinator.coordinate(writingItemAt: file, options: .forDeleting, error: &error) { url in
      guard FileStamp(url) == originalStamp,
        FileManager.default.contentsEqual(atPath: url.path, andPath: stored.path)
      else { return }
      do { try FileManager.default.trashItem(at: url, resultingItemURL: nil) } catch {
        failure = error
      }
    }
    if let failure { throw failure }
    if let error { throw error }
  }
}
