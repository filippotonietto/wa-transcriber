// WA Transcriber — main window (SwiftUI hosted in an NSWindow).

import AppKit
import ServiceManagement
import SwiftUI

enum Pane: String, CaseIterable, Identifiable {
    case transcripts = "Transcripts", statistics = "Statistics", settings = "Settings"
    var id: Self { self }
    var icon: String {
        switch self {
        case .transcripts: "text.bubble"
        case .statistics: "chart.bar"
        case .settings: "gearshape"
        }
    }
}

final class WindowModel: ObservableObject {
    @Published var pane: Pane? = .transcripts
    @Published var status = ""
}

struct MainView: View {
    @ObservedObject var model: WindowModel

    var body: some View {
        NavigationSplitView {
            List(Pane.allCases, selection: $model.pane) { p in
                Label(p.rawValue, systemImage: p.icon)
            }
            .navigationSplitViewColumnWidth(min: 170, ideal: 190)
            .safeAreaInset(edge: .bottom) {
                Text(model.status)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
            }
        } detail: {
            switch model.pane ?? .transcripts {
            case .transcripts: Text("Transcripts")
            case .statistics: Text("Statistics")
            case .settings: SettingsView()
            }
        }
        .frame(minWidth: 760, minHeight: 480)
    }
}

struct SettingsView: View {
    @AppStorage("paused") private var paused = false
    @AppStorage("includeMine") private var includeMine = false
    @AppStorage("notifications") private var notifications = true
    @AppStorage("language") private var language = ""
    @AppStorage("showMenuBarIcon") private var showMenuBarIcon = true
    @State private var launchAtLogin = SMAppService.mainApp.status == .enabled
    @State private var loginError: String?

    var body: some View {
        Form {
            Section("Transcription") {
                Toggle("Paused", isOn: $paused)
                Toggle("Include my own voice messages", isOn: $includeMine)
                Picker("Language", selection: $language) {
                    ForEach(K.languages, id: \.0) { Text($0.1).tag($0.0) }
                }
                LabeledContent("Model", value: K.model)
            }
            Section("Notifications") {
                Toggle("Show a notification for each transcript", isOn: $notifications)
                Button("Notification Settings…") {
                    NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension")!)
                }
            }
            Section {
                Toggle("Show menu bar icon", isOn: $showMenuBarIcon)
                Toggle("Launch at login", isOn: $launchAtLogin)
                    .onChange(of: launchAtLogin) { _, on in setLaunchAtLogin(on) }
                if let loginError {
                    Text(loginError).font(.caption).foregroundStyle(.red)
                }
            } header: {
                Text("App")
            } footer: {
                Text("With the menu bar icon hidden, open WA Transcriber again from Spotlight or Finder to show this window.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Data") {
                Button("Show Data Folder") { NSWorkspace.shared.activateFileViewerSelecting([K.appDir]) }
                Button("Full Disk Access Settings…") {
                    NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")!)
                }
            }
        }
        .formStyle(.grouped)
    }

    private func setLaunchAtLogin(_ on: Bool) {
        let enabled = SMAppService.mainApp.status == .enabled
        guard on != enabled else { return }
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            loginError = nil
        } catch {
            log("Launch at login: \(error)")
            loginError = "\(error.localizedDescription) Change it in System Settings › General › Login Items."
            launchAtLogin = enabled
        }
    }
}

/// While the window is open the app has a Dock icon and an app menu; when it closes the app is menu-bar only again.
final class MainWindowController: NSObject, NSWindowDelegate {
    let model = WindowModel()
    private var window: NSWindow?

    var isOpen: Bool { window?.isVisible ?? false }

    func show(_ pane: Pane? = nil) {
        if let pane { model.pane = pane }
        if window == nil {
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 960, height: 620),
                             styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                             backing: .buffered, defer: false)
            w.title = "WA Transcriber"
            w.isReleasedWhenClosed = false
            w.contentViewController = NSHostingController(rootView: MainView(model: model))
            w.setContentSize(NSSize(width: 960, height: 620))
            w.center()
            w.setFrameAutosaveName("MainWindow")
            w.delegate = self
            window = w
        }
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ n: Notification) {
        NSApp.setActivationPolicy(.accessory)
    }
}
