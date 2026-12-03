import SwiftUI

enum AutoCopy: String, Codable, CaseIterable {
  case off, every, own
  func allowsNewCapture(createdInApp: Bool) -> Bool {
    self == .every || (self == .own && createdInApp)
  }
}
enum Language: String, Codable, CaseIterable { case system, en, ru }
enum IslandVisibility: String, Codable, CaseIterable {
  case always = "Always Visible"
  case desktop = "Desktop + Hotkey"
  case hotkey = "Hotkey Only"
}

struct Preferences: Codable, Equatable {
  // Optional on disk so the synthesized decoder also accepts the 1.0 preferences blob.
  private var visibilityMode: IslandVisibility?
  var islandVisibility: IslandVisibility {
    get { visibilityMode ?? .desktop }
    set { visibilityMode = newValue }
  }
  var language = Language.system
  var theme = "system"
  var enabled = true
  var allDisplays = false
  var menuIcon = true
  var paused = false
  var clipboardEnabled = false
  var clipboardPaused = false
  var deduplicate = true
  var exclusions = [
    "com.1password.1password", "com.agilebits.onepassword7", "com.bitwarden.desktop",
    "com.apple.Passwords",
  ]
  var autoCopy = AutoCopy.off
  var closeAfterCopy = true
  var closeOutside = true
  var animations = true
  var counter = true
  var moveOriginals = false
  var folders: [String] = []
  var useSystemFolder = true
  var days = 30
  var maxCount = 1000
  var megabytes = 500
  var clipboardCount = 300
  var columns = 3
  var compact = false
  var width = 160.0
  var topOffset = 4.0
  var speed = 1.0
  var opacity = 0.96
  var thumbnailHeight = 84.0
  var welcomeDone = false
  var quickPaste = false
  var hideFullscreen = true
  var shortcuts = Shortcut.defaults
  var limits: Limits {
    Limits(days: days, count: maxCount, megabytes: megabytes, clipboardCount: clipboardCount)
  }
}
@MainActor final class SettingsManager: ObservableObject {
  @Published var value: Preferences {
    didSet {
      if let encoded = try? JSONEncoder().encode(value) {
        defaults.set(encoded, forKey: "preferences.v1")
      }
      defaults.set(value.language.rawValue, forKey: "interfaceLanguage")
      changed?(oldValue)
    }
  }
  let defaults: UserDefaults
  var changed: ((Preferences) -> Void)?
  init(_ defaults: UserDefaults = .standard) {
    self.defaults = defaults
    value =
      defaults.data(forKey: "preferences.v1").flatMap {
        try? JSONDecoder().decode(Preferences.self, from: $0)
      } ?? Preferences()
  }
}
func L(_ key: String) -> String {
  let language = UserDefaults.standard.string(forKey: "interfaceLanguage") ?? "system"
  let code = language == "system" ? (Bundle.main.preferredLocalizations.first ?? "en") : language
  let bundle =
    Bundle.main.path(forResource: code, ofType: "lproj").flatMap(Bundle.init(path:)) ?? Bundle.main
  return bundle.localizedString(forKey: key, value: key, table: "Localizable")
}
struct Shortcut: Codable, Equatable {
  var code: UInt32
  var modifiers: UInt32
  static let defaults = [49, 8, 1, 9, 4].map { Shortcut(code: UInt32($0), modifiers: 6400) }  // ⌃⌥⌘
}
