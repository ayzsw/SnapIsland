import AppKit
import Carbon
import ServiceManagement

@MainActor final class HotkeyManager {
  var perform: ((Int) -> Void)?
  private var eventHandler: EventHandlerRef?
  private var keys: [EventHotKeyRef] = []
  let signature: OSType = 0x534E_4150
  init() {
    var type = EventTypeSpec(
      eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
    InstallEventHandler(
      GetApplicationEventTarget(),
      { _, event, context in
        guard let event, let context else { return OSStatus(eventNotHandledErr) }
        var id = EventHotKeyID()
        let err = GetEventParameter(
          event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil,
          MemoryLayout<EventHotKeyID>.size, nil, &id)
        guard err == noErr, id.signature == 0x534E_4150 else { return OSStatus(eventNotHandledErr) }
        let owner = Unmanaged<HotkeyManager>.fromOpaque(context).takeUnretainedValue()
        let index = Int(id.id)
        Task { @MainActor in owner.perform?(index) }
        return noErr
      }, 1, &type, Unmanaged.passUnretained(self).toOpaque(), &eventHandler)
  }
  func register(_ shortcuts: [Shortcut]) -> [Int] {
    keys.forEach { UnregisterEventHotKey($0) }
    keys.removeAll()
    var failed: [Int] = []
    for (i, k) in shortcuts.enumerated() {
      var key: EventHotKeyRef?
      if RegisterEventHotKey(
        k.code, k.modifiers, EventHotKeyID(signature: signature, id: UInt32(i)),
        GetApplicationEventTarget(), 0, &key) == noErr, let key
      {
        keys.append(key)
      } else {
        failed.append(i)
      }
    }
    return failed
  }
  static let labels = [
    "Toggle island", "Copy latest capture", "Open screenshots", "Open clipboard",
    "Capture selection",
  ]
  static let codes: [UInt32: String] = [
    0: "A", 1: "S", 2: "D", 3: "F", 4: "H", 5: "G", 6: "Z", 7: "X", 8: "C", 9: "V", 11: "B",
    12: "Q", 13: "W", 14: "E", 15: "R", 16: "Y", 17: "T", 18: "1", 19: "2", 20: "3", 21: "4",
    22: "6", 23: "5", 31: "O", 32: "U", 34: "I", 35: "P", 37: "L", 38: "J", 40: "K", 45: "N",
    46: "M", 49: "Space",
  ]
  static func label(_ key: Shortcut) -> String {
    (key.modifiers & UInt32(controlKey) != 0 ? "⌃" : "")
      + (key.modifiers & UInt32(optionKey) != 0 ? "⌥" : "")
      + (key.modifiers & UInt32(shiftKey) != 0 ? "⇧" : "")
      + (key.modifiers & UInt32(cmdKey) != 0 ? "⌘" : "")
      + (codes[key.code].map(L) ?? "#\(key.code)")
  }
}
enum PermissionsManager {
  static func setLogin(_ enabled: Bool) throws {
    if enabled {
      try SMAppService.mainApp.register()
    } else {
      try SMAppService.mainApp.unregister()
    }
  }
  static func accessibility(prompt: Bool) -> Bool {
    AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": prompt] as CFDictionary)
  }
}
