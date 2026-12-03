import ServiceManagement
import SwiftUI

enum PreferencePage: String, CaseIterable {
  case general = "General"
  case appearance = "Appearance"
  case screenshots = "Screenshots"
  case clipboard = "Clipboard"
  case storage = "Storage"
  case shortcuts = "Shortcuts"
  case privacy = "Privacy"
  case about = "About"
  var icon: String {
    switch self {
    case .general: return "switch.2"
    case .appearance: return "circle.lefthalf.filled"
    case .screenshots: return "viewfinder"
    case .clipboard: return "clipboard"
    case .storage: return "externaldrive"
    case .shortcuts: return "keyboard"
    case .privacy: return "hand.raised"
    case .about: return "info.circle"
    }
  }
}
struct LoginToggle: View {
  @State var enabled = SMAppService.mainApp.status == .enabled
  @State private var error = ""
  var body: some View {
    Toggle(
      L("Launch at login"),
      isOn: Binding(
        get: { enabled },
        set: { on in
          do {
            try PermissionsManager.setLogin(on)
            enabled = SMAppService.mainApp.status == .enabled
            error =
              SMAppService.mainApp.status == .requiresApproval
              ? L("Allow SnapIsland in System Settings → Login Items.") : ""
          } catch { self.error = error.localizedDescription }
        }))
    if !error.isEmpty { Text(verbatim: error).font(.caption).foregroundStyle(.secondary) }
  }
}
struct FoldersView: View {
  @ObservedObject var prefs: SettingsManager
  var body: some View {
    Toggle(L("Follow system screenshot folder"), isOn: $prefs.value.useSystemFolder)
    if prefs.value.useSystemFolder {
      Text(verbatim: ScreenshotDetector.systemFolder().path).font(.caption).foregroundStyle(
        .secondary
      ).textSelection(.enabled)
    }
    ForEach(prefs.value.folders, id: \.self) { path in
      HStack {
        Text(verbatim: path).lineLimit(1).truncationMode(.middle)
        Spacer()
        Button {
          prefs.value.folders.removeAll { $0 == path }
        } label: {
          Image(systemName: "minus.circle")
        }.buttonStyle(.borderless)
      }
    }
    Button(L("Add folder…")) {
      if let url = pickFolder(), !prefs.value.folders.contains(url.path) {
        prefs.value.folders.append(url.path)
      }
    }
  }
}
struct AutoCopyPicker: View {
  @ObservedObject var prefs: SettingsManager
  var body: some View {
    Picker(L("Auto Copy"), selection: $prefs.value.autoCopy) {
      Text(verbatim: L("Off")).tag(AutoCopy.off)
      Text(verbatim: L("Every new screenshot")).tag(AutoCopy.every)
      Text(verbatim: L("SnapIsland captures only")).tag(AutoCopy.own)
    }
  }
}
struct SettingsView: View {
  @ObservedObject var model: Library
  @ObservedObject var prefs: SettingsManager
  @State private var page: PreferencePage = .general
  @State private var appID = ""
  @State private var confirmation = ""
  var body: some View {
    HStack(spacing: 0) {
      VStack(alignment: .leading, spacing: 4) {
        HStack {
          Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 30, height: 30)
          Text("SnapIsland").font(.headline)
        }.padding(.bottom, 15)
        ForEach(PreferencePage.allCases, id: \.self) { section in
          Button {
            page = section
          } label: {
            Label(L(section.rawValue), systemImage: section.icon).frame(
              maxWidth: .infinity, alignment: .leading
            )
            .padding(.vertical, 7).padding(.horizontal, 10)
            .background(
              page == section ? Color.accentColor.opacity(0.15) : .clear,
              in: RoundedRectangle(cornerRadius: 7))
          }.buttonStyle(.plain)
        }
        Spacer()
      }.padding(14).frame(width: 174).background(.thinMaterial)
      Divider()
      VStack(alignment: .leading, spacing: 0) {
        Text(verbatim: L(page.rawValue)).font(.system(size: 25, weight: .semibold)).padding(
          .horizontal, 24
        ).padding(.top, 16)
        Form { content }.formStyle(.grouped)
      }.frame(maxWidth: .infinity)
    }.task(id: "\(page)-\(model.entries.count)") {
      if page == .storage {
        try? await Task.sleep(for: .milliseconds(160))
        if !Task.isCancelled { model.storageBytes = await model.repo.usage() }
      }
    }
    .alert(
      L("Clear history?"),
      isPresented: Binding(get: { !confirmation.isEmpty }, set: { if !$0 { confirmation = "" } })
    ) {
      Button(L("Cancel"), role: .cancel) {}
      Button(L("Clear"), role: .destructive) {
        if page == .privacy {
          model.eraseHistory()
        } else {
          model.remove(
            model.entries.filter { $0.pinned == nil && (page != .clipboard || $0.clipboard) })
        }
        confirmation = ""
      }
    } message: {
      Text(
        verbatim: L(
          page == .privacy
            ? "This permanently removes all library items, including pins, from SnapIsland."
            : "Pinned items are kept. This clears the selected local history."))
    }
  }
  @ViewBuilder var content: some View {
    switch page {
    case .general:
      Section {
        LoginToggle()
        Toggle(L("Show menu bar icon"), isOn: $prefs.value.menuIcon)
        Toggle(L("Enable island"), isOn: $prefs.value.enabled)
        Toggle(L("Show on all displays"), isOn: $prefs.value.allDisplays)
        Toggle(L("Hide in full screen"), isOn: $prefs.value.hideFullscreen)
        Toggle(L("Close on outside click"), isOn: $prefs.value.closeOutside)
        Toggle(L("Pause application"), isOn: $prefs.value.paused)
      }
      Picker(L("Language"), selection: $prefs.value.language) {
        Text(verbatim: L("System")).tag(Language.system)
        Text("English").tag(Language.en)
        Text("Русский").tag(Language.ru)
      }
      if !model.problem.isEmpty {
        Section(L("Last issue")) { Text(verbatim: model.problem).textSelection(.enabled) }
      }
    case .appearance:
      Picker(L("Island Visibility"), selection: $prefs.value.islandVisibility) {
        ForEach(IslandVisibility.allCases, id: \.self) { mode in
          Text(verbatim: L(mode.rawValue)).tag(mode)
        }
      }
      Picker(L("Theme"), selection: $prefs.value.theme) {
        ForEach(["system", "light", "dark"], id: \.self) {
          Text(verbatim: L($0.capitalized)).tag($0)
        }
      }
      Toggle(L("Compact mode"), isOn: $prefs.value.compact)
      Slider(value: $prefs.value.width, in: 140...210) { Text(verbatim: L("Island width")) }
      Slider(value: $prefs.value.topOffset, in: 0...40) { Text(verbatim: L("Top offset")) }
      Slider(value: $prefs.value.opacity, in: 0.68...1) { Text(verbatim: L("Content opacity")) }
      Slider(value: $prefs.value.speed, in: 0.6...1.6) { Text(verbatim: L("Animation speed")) }
      Slider(value: $prefs.value.thumbnailHeight, in: 55...120) {
        Text(verbatim: L("Thumbnail size"))
      }
      Stepper(L("Columns") + " · \(prefs.value.columns)", value: $prefs.value.columns, in: 2...5)
    case .screenshots:
      Section {
        AutoCopyPicker(prefs: prefs)
        Toggle(L("Close after copying"), isOn: $prefs.value.closeAfterCopy)
        Toggle(L("Animate new captures"), isOn: $prefs.value.animations)
        Toggle(L("Show unread count"), isOn: $prefs.value.counter)
      }
      Section(L("Screenshot folders")) { FoldersView(prefs: prefs) }
      Section {
        Toggle(L("Move screenshots to internal storage"), isOn: $prefs.value.moveOriginals)
        Text(
          verbatim: L(
            "After a verified import, the watched file goes to the Trash. The library keeps its own copy."
          )
        ).font(.caption).foregroundStyle(.secondary)
      }
    case .clipboard:
      Toggle(L("Enable Clipboard History"), isOn: $prefs.value.clipboardEnabled)
      Toggle(L("Pause clipboard tracking"), isOn: $prefs.value.clipboardPaused)
      Toggle(L("Ignore duplicates"), isOn: $prefs.value.deduplicate)
      Stepper(
        L("History limit") + " · \(prefs.value.clipboardCount)", value: $prefs.value.clipboardCount,
        in: 25...5000, step: 25)
      Section(L("Excluded applications")) {
        ForEach(prefs.value.exclusions, id: \.self) { id in
          HStack {
            Text(verbatim: id).font(.caption)
            Spacer()
            Button {
              prefs.value.exclusions.removeAll { $0 == id }
            } label: {
              Image(systemName: "minus.circle")
            }.buttonStyle(.borderless)
          }
        }
        HStack {
          TextField(L("Application bundle ID"), text: $appID)
          Button(L("Add")) {
            let id = appID.trimmingCharacters(in: .whitespacesAndNewlines)
            if !id.isEmpty && !prefs.value.exclusions.contains(id) {
              prefs.value.exclusions.append(id)
            }
            appID = ""
          }.disabled(appID.isEmpty)
        }
      }
      Button(L("Clear clipboard history"), role: .destructive) { confirmation = "clipboard" }
    case .storage:
      LabeledContent(
        L("Storage used"),
        value: ByteCountFormatter.string(
          fromByteCount: Int64(model.storageBytes), countStyle: .file))
      Picker(L("Keep history"), selection: $prefs.value.days) {
        ForEach([1, 7, 30, 90, 0], id: \.self) { d in
          Text(verbatim: d == 0 ? L("Forever") : d == 1 ? L("24 hours") : "\(d) " + L("days")).tag(
            d)
        }
      }
      Stepper(
        L("Maximum items") + " · \(prefs.value.maxCount)", value: $prefs.value.maxCount,
        in: 50...10000, step: 50)
      Stepper(
        L("Storage limit") + " · \(prefs.value.megabytes) MB", value: $prefs.value.megabytes,
        in: 50...10000, step: 50)
      Button(L("Clean up now")) { model.run { try await model.maintain() } }
      Button(L("Remove duplicates")) {
        var seen = Set<String>()
        let sorted = model.entries.sorted {
          ($0.pinned != nil ? 1 : 0) > ($1.pinned != nil ? 1 : 0)
        }
        let duplicates = sorted.filter { e in
          let new = seen.insert(e.digest).inserted
          return !new && e.pinned == nil
        }
        model.remove(duplicates)
      }
      Button(L("Clear cache")) {
        model.run {
          try await model.repo.clearCache()
          model.storageBytes = await model.repo.usage()
        }
      }
      Button(L("Clear history"), role: .destructive) { confirmation = "all" }
    case .shortcuts:
      ForEach(HotkeyManager.labels.indices, id: \.self) { i in
        LabeledContent(L(HotkeyManager.labels[i])) {
          ShortcutPicker(key: $prefs.value.shortcuts[i])
        }
        if model.app?.conflicts.contains(i) == true {
          Text(verbatim: L("Shortcut unavailable. Choose another combination.")).font(.caption)
            .foregroundStyle(.orange)
        }
      }
      Button(L("Restore defaults")) { prefs.value.shortcuts = Shortcut.defaults }
    case .privacy:
      Section(L("Local storage")) {
        Text(
          verbatim: L(
            "Screenshots, clipboard history and recognized text stay on this Mac. Private and transient pasteboard markers are respected. Unmarked secrets may still be saved."
          ))
        Button(L("Erase all local history…"), role: .destructive) { confirmation = "erase" }
        Button(L("Open storage folder")) { NSWorkspace.shared.open(model.repo.paths.root) }
      }
      Section(L("Permissions")) {
        Text(
          verbatim: L(
            "Folder access is used to import captures. Screen Recording is needed only for Capture selection. Basic copying requires neither Accessibility nor keyboard monitoring."
          ))
        Toggle(
          L("Quick Paste"),
          isOn: Binding(
            get: { prefs.value.quickPaste },
            set: { enabled in
              prefs.value.quickPaste = enabled
              if enabled { _ = PermissionsManager.accessibility(prompt: true) }
            }))
        Text(verbatim: L("Quick Paste uses Accessibility to send Command–V to the previous app."))
          .font(.caption)
      }
    case .about:
      VStack(alignment: .leading, spacing: 12) {
        Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 92, height: 92)
        Text("SnapIsland").font(.largeTitle.bold())
        Text(
          verbatim: L("Version") + " "
            + (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
              ?? "1.0")
        ).foregroundStyle(.secondary)
        Text(verbatim: L("A local workspace for screenshots and clipboard history."))
      }.padding(.vertical)
    }
  }
}
struct ShortcutPicker: View {
  @Binding var key: Shortcut
  var body: some View {
    HStack {
      Picker("", selection: $key.modifiers) {
        ForEach([(2304, "⌥⌘"), (4352, "⌃⌘"), (2560, "⇧⌥"), (6400, "⌃⌥⌘"), (2816, "⇧⌥⌘")], id: \.0) {
          pair in Text(verbatim: pair.1).tag(UInt32(pair.0))
        }
      }.labelsHidden().fixedSize()
      Picker("", selection: $key.code) {
        ForEach(
          HotkeyManager.codes.keys.sorted(by: {
            (HotkeyManager.codes[$0] ?? "") < (HotkeyManager.codes[$1] ?? "")
          }), id: \.self
        ) { k in Text(verbatim: L(HotkeyManager.codes[k] ?? "")).tag(k) }
      }.labelsHidden().fixedSize()
    }
  }
}
