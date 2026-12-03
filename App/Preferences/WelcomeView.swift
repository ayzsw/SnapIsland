import SwiftUI

struct IslandIllustration: View {
  @State private var expanded = false
  @Environment(\.accessibilityReduceMotion) private var reduced
  var body: some View {
    ZStack {
      Canvas { context, size in
        for x in stride(from: 8.0, to: size.width, by: 14) {
          for y in stride(from: 8.0, to: size.height, by: 14) {
            context.fill(
              Path(ellipseIn: CGRect(x: x, y: y, width: 1.2, height: 1.2)),
              with: .color(.white.opacity(0.10)))
          }
        }
      }
      RoundedRectangle(cornerRadius: 35).fill(islandBlue.opacity(0.15)).frame(
        width: 155, height: 58
      ).blur(radius: 28)
      VStack(spacing: 13) {
        HStack(spacing: 10) {
          Image(systemName: "viewfinder").foregroundStyle(islandBlue)
          Text("SnapIsland").font(.system(size: 14, weight: .semibold))
          Spacer()
          Circle().fill(islandBlue).frame(width: 6, height: 6)
        }
        if expanded {
          HStack(spacing: 8) {
            ForEach(["viewfinder", "clipboard", "pin"], id: \.self) { s in
              Image(systemName: s).font(.system(size: 17, weight: .light)).frame(
                maxWidth: .infinity
              ).frame(height: 36).background(
                .white.opacity(0.09), in: RoundedRectangle(cornerRadius: 7))
            }
          }
        }
      }.foregroundStyle(.white).padding(.horizontal, 16).frame(
        width: expanded ? 222 : 157, height: expanded ? 104 : 38
      )
      .background(.black, in: RoundedRectangle(cornerRadius: expanded ? 22 : 19)).overlay(
        RoundedRectangle(cornerRadius: expanded ? 22 : 19).stroke(.white.opacity(0.16))
      )
      .shadow(color: .black.opacity(0.5), radius: 12, y: 6)
    }.background(Color(red: 0.055, green: 0.065, blue: 0.085)).clipShape(
      RoundedRectangle(cornerRadius: 17)
    )
    .contentShape(Rectangle()).onTapGesture {
      withAnimation(reduced ? nil : .spring(response: 0.34, dampingFraction: 0.84)) {
        expanded.toggle()
      }
    }
  }
}
struct WelcomeView: View {
  @ObservedObject var model: Library
  @ObservedObject var prefs: SettingsManager
  @State private var step = 0
  let titles = [
    "Welcome to SnapIsland", "Meet your island", "Screenshot folders", "Auto Copy",
    "Clipboard history", "Ready when you are",
  ]
  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      HStack {
        Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 26, height: 26)
        Text("SnapIsland").font(.headline)
        Spacer()
        HStack(spacing: 4) {
          ForEach(titles.indices, id: \.self) { i in
            Capsule().fill(i <= step ? islandBlue : .secondary.opacity(0.23)).frame(
              width: i == step ? 17 : 6, height: 4)
          }
        }
      }
      if step <= 1 {
        IslandIllustration().frame(height: 148)
      } else {
        Image(
          systemName: ["", "", "folder", "doc.on.doc", "clipboard", "checkmark.viewfinder"][step]
        ).font(.system(size: 30, weight: .light)).foregroundStyle(islandBlue).frame(height: 54)
      }
      Text(verbatim: L(titles[step])).font(.system(size: 30, weight: .semibold))
      Group {
        switch step {
        case 0:
          Text(verbatim: L("Capture with your usual shortcuts. Your images are one click away."))
        case 1:
          Text(
            verbatim: L(
              "Click the capsule above to try it. On your desktop, click a thumbnail to copy, or drag it into another app."
            ))
        case 2: ScrollView { VStack(alignment: .leading, spacing: 9) { FoldersView(prefs: prefs) } }
        case 3: AutoCopyPicker(prefs: prefs)
        case 4:
          VStack(alignment: .leading, spacing: 10) {
            Toggle(L("Enable Clipboard History"), isOn: $prefs.value.clipboardEnabled)
            Text(
              verbatim: L(
                "Save copied text, links, files and images locally. You can pause tracking at any time."
              )
            ).font(.callout).foregroundStyle(.secondary)
          }
        default:
          VStack(alignment: .leading, spacing: 10) {
            LoginToggle()
            Text(
              verbatim: L("Open the island with") + "  "
                + HotkeyManager.label(prefs.value.shortcuts[0])
            ).foregroundStyle(.secondary)
          }
        }
      }
      Spacer()
      HStack {
        if step > 0 { Button(L("Back")) { step -= 1 }.buttonStyle(.plain) }
        Spacer()
        Button(L(step == titles.count - 1 ? "Get Started" : "Continue")) {
          if step == titles.count - 1 { model.app?.finishWelcome() } else { step += 1 }
        }.keyboardShortcut(.defaultAction).controlSize(.large).buttonStyle(.borderedProminent)
      }
    }.padding(26)
  }
}
