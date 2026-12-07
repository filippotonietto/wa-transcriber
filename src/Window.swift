// WA Transcriber — main window (SwiftUI hosted in an NSWindow).

import AppKit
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
}

struct MainView: View {
    @ObservedObject var model: WindowModel

    var body: some View {
        NavigationSplitView {
            List(Pane.allCases, selection: $model.pane) { p in
                Label(p.rawValue, systemImage: p.icon)
            }
            .navigationSplitViewColumnWidth(min: 170, ideal: 190)
        } detail: {
            switch model.pane ?? .transcripts {
            case .transcripts: Text("Transcripts")
            case .statistics: Text("Statistics")
            case .settings: Text("Settings")
            }
        }
        .frame(minWidth: 760, minHeight: 480)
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
