// WA Transcriber — native macOS menu bar app.
//
// Reads the local WhatsApp Desktop database (read-only), finds new voice
// messages and hands them to a Python worker (Cohere Transcribe on MLX, fully on-device)
// for transcription. Shows a notification with the text and keeps a history.

import AppKit
import ServiceManagement

// MARK: - App

enum UIState { case idle, busy(Int), paused, error(String) }

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var statusItem: NSStatusItem!
    private var store: Store!
    private var engine: Engine!
    private let notifier = Notifier()
    private let mainWindow = MainWindowController()
    private var state: UIState = .idle
    private var statusText = "Starting…"
    private var animTimer: Timer?
    private var animFrame = 0

    func applicationDidFinishLaunching(_ n: Notification) {
        // Single instance: quit if another copy is already running.
        let others = NSRunningApplication.runningApplications(withBundleIdentifier: Bundle.main.bundleIdentifier ?? "")
            .filter { $0 != NSRunningApplication.current }
        if !others.isEmpty {
            NSApp.terminate(nil)
            return
        }
        Settings.register()
        NSApp.mainMenu = makeMainMenu()
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem.button?.toolTip = "WA Transcriber"
        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu

        do {
            store = try Store()
        } catch {
            log("Transcript store unavailable: \(error)")
            setState(.error("Transcript store unavailable"))
            return
        }
        notifier.setup()
        setupLoginItemOnFirstRun()

        engine = Engine(store: store)
        engine.onEvent = { [weak self] in self?.handle($0) }
        engine.start()
        setState(Settings.paused ? .paused : .idle)
        log("App started")
    }

    func applicationWillTerminate(_ n: Notification) { engine?.shutdown() }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        mainWindow.show()
        return false
    }

    /// Only visible while the main window is open (the app is .accessory otherwise).
    private func makeMainMenu() -> NSMenu {
        let main = NSMenu()
        func submenu(_ title: String, _ items: [NSMenuItem]) -> NSMenu {
            let m = NSMenu(title: title)
            items.forEach { m.addItem($0) }
            let host = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            host.submenu = m
            main.addItem(host)
            return m
        }
        func item(_ title: String, _ sel: Selector?, _ key: String, _ mods: NSEvent.ModifierFlags = .command,
                  target: AnyObject? = nil) -> NSMenuItem {
            let i = NSMenuItem(title: title, action: sel, keyEquivalent: key)
            i.keyEquivalentModifierMask = mods
            i.target = target
            return i
        }
        _ = submenu("WA Transcriber", [
            item("About WA Transcriber", #selector(NSApplication.orderFrontStandardAboutPanel(_:)), ""),
            .separator(),
            item("Settings…", #selector(openSettings), ",", target: self),
            .separator(),
            item("Hide WA Transcriber", #selector(NSApplication.hide(_:)), "h"),
            item("Hide Others", #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option]),
            item("Show All", #selector(NSApplication.unhideAllApplications(_:)), ""),
            .separator(),
            item("Quit WA Transcriber", #selector(NSApplication.terminate(_:)), "q"),
        ])
        _ = submenu("Edit", [
            item("Undo", Selector(("undo:")), "z"),
            item("Redo", Selector(("redo:")), "z", [.command, .shift]),
            .separator(),
            item("Cut", #selector(NSText.cut(_:)), "x"),
            item("Copy", #selector(NSText.copy(_:)), "c"),
            item("Paste", #selector(NSText.paste(_:)), "v"),
            item("Select All", #selector(NSText.selectAll(_:)), "a"),
        ])
        NSApp.windowsMenu = submenu("Window", [
            item("Minimize", #selector(NSWindow.performMiniaturize(_:)), "m"),
            item("Zoom", #selector(NSWindow.performZoom(_:)), ""),
            item("Close", #selector(NSWindow.performClose(_:)), "w"),
        ])
        return main
    }

    @objc private func openWindow() { mainWindow.show() }
    @objc private func openSettings() { mainWindow.show(.settings) }

    // -- state and icon --

    private func setState(_ s: UIState) {
        state = s
        switch s {
        case .idle: statusText = "Listening for new voice messages"
        case .busy(let n): statusText = n > 1 ? "Transcribing… (\(n) queued)" : "Transcribing…"
        case .paused: statusText = "Paused"
        case .error(let m): statusText = "⚠︎ " + m
        }
        updateIcon()
    }

    private func symbol(_ name: String, variable: Double? = nil) -> NSImage? {
        let img: NSImage?
        if let v = variable {
            img = NSImage(systemSymbolName: name, variableValue: v, accessibilityDescription: "WA Transcriber")
        } else {
            img = NSImage(systemSymbolName: name, accessibilityDescription: "WA Transcriber")
        }
        let cfg = NSImage.SymbolConfiguration(pointSize: 15, weight: .medium)
        let out = img?.withSymbolConfiguration(cfg)
        out?.isTemplate = true
        return out
    }

    private func updateIcon() {
        animTimer?.invalidate()
        animTimer = nil
        switch state {
        case .idle: statusItem.button?.image = symbol("waveform")
        case .paused: statusItem.button?.image = symbol("waveform.slash")
        case .error: statusItem.button?.image = symbol("waveform.badge.exclamationmark")
        case .busy:
            // the waveform "fills up" while transcribing
            let frames = [0.15, 0.4, 0.65, 0.9, 0.65, 0.4]
            animTimer = Timer.scheduledTimer(withTimeInterval: 0.18, repeats: true) { [weak self] _ in
                guard let self else { return }
                self.animFrame = (self.animFrame + 1) % frames.count
                self.statusItem.button?.image = self.symbol("waveform", variable: frames[self.animFrame])
            }
            animTimer?.fire()
        }
    }

    private func handle(_ e: EngineEvent) {
        switch e {
        case .busy(let n): setState(.busy(n))
        case .idle: setState(Settings.paused ? .paused : .idle)
        case .status(let s): statusText = s
        case .error(let m): setState(.error(m))
        case .recovered: setState(Settings.paused ? .paused : .idle)
        case .done(let vn, let text):
            if Settings.notifications {
                let d = fmtDuration(vn.duration)
                notifier.show(title: vn.label, subtitle: "WhatsApp voice message" + (d.isEmpty ? "" : " · \(d)"), body: text)
            }
        }
    }

    // -- menu (rebuilt every time it opens) --

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let status = NSMenuItem(title: statusText, action: nil, keyEquivalent: "")
        status.isEnabled = false
        menu.addItem(status)
        if case .error = state {
            menu.addItem(action("Grant Access to WhatsApp Data…", #selector(grantDiskAccess)))
            menu.addItem(action("Restart WA Transcriber", #selector(relaunch)))
        }
        if Settings.notifications && !notifier.authorized {
            menu.addItem(action("Enable Native Notifications…", #selector(openNotificationSettings)))
        }
        menu.addItem(.separator())

        menu.addItem(NSMenuItem.sectionHeader(title: "Recent transcripts · click to copy"))
        let recent = store?.recent(K.recentInMenu) ?? []
        if recent.isEmpty {
            let none = NSMenuItem(title: "No transcripts yet", action: nil, keyEquivalent: "")
            none.isEnabled = false
            menu.addItem(none)
        }
        let tf = DateFormatter()
        tf.timeStyle = .short
        for t in recent {
            var preview = t.text.replacingOccurrences(of: "\n", with: " ")
            if preview.count > 70 { preview = String(preview.prefix(70)) + "…" }
            let item = NSMenuItem(title: "", action: #selector(copyTranscript(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = t.text
            item.toolTip = t.text
            let title = NSMutableAttributedString(string: "\(t.label)  ",
                                                  attributes: [.font: NSFont.menuFont(ofSize: 0)])
            title.append(NSAttributedString(string: tf.string(from: Date(timeIntervalSince1970: t.date)) + "\n",
                                            attributes: [.font: NSFont.menuFont(ofSize: 11), .foregroundColor: NSColor.secondaryLabelColor]))
            title.append(NSAttributedString(string: preview,
                                            attributes: [.font: NSFont.menuFont(ofSize: 12), .foregroundColor: NSColor.secondaryLabelColor]))
            item.attributedTitle = title
            menu.addItem(item)
        }

        menu.addItem(.separator())
        menu.addItem(action("Transcribe Last 24 Hours", #selector(backfill)))
        menu.addItem(action("Transcribe Audio File…", #selector(pickFile)))
        menu.addItem(action("Open History", #selector(openHistory)))
        menu.addItem(action("Show Data Folder", #selector(showDataFolder)))
        menu.addItem(.separator())
        menu.addItem(toggle("Paused", Settings.paused, #selector(togglePause)))
        menu.addItem(toggle("Include My Own Voice Messages", Settings.includeMine, #selector(toggleMine)))
        menu.addItem(toggle("Notifications", Settings.notifications, #selector(toggleNotifications)))

        let langItem = NSMenuItem(title: "Language", action: nil, keyEquivalent: "")
        let langMenu = NSMenu()
        for (code, name) in [("", "Automatic"), ("it", "Italiano"), ("en", "English"), ("es", "Español"),
                             ("fr", "Français"), ("de", "Deutsch")] {
            let i = toggle(name, Settings.language == code, #selector(setLanguage(_:)))
            i.representedObject = code
            langMenu.addItem(i)
        }
        langItem.submenu = langMenu
        menu.addItem(langItem)
        menu.addItem(toggle("Launch at Login", SMAppService.mainApp.status == .enabled, #selector(toggleLogin)))
        menu.addItem(.separator())
        menu.addItem(action("Open WA Transcriber…", #selector(openWindow)))
        menu.addItem(action("Quit WA Transcriber", #selector(quit), key: "q"))
    }

    private func action(_ title: String, _ sel: Selector, key: String = "") -> NSMenuItem {
        let i = NSMenuItem(title: title, action: sel, keyEquivalent: key)
        i.target = self
        return i
    }

    private func toggle(_ title: String, _ on: Bool, _ sel: Selector) -> NSMenuItem {
        let i = action(title, sel)
        i.state = on ? .on : .off
        return i
    }

    // -- actions --

    @objc private func copyTranscript(_ sender: NSMenuItem) {
        if let s = sender.representedObject as? String { copyToPasteboard(s) }
    }

    @objc private func backfill() {
        statusText = "Looking for voice messages from the last 24 hours…"
        engine?.requestBackfill(hours: 24)
    }

    @objc private func pickFile() {
        NSApp.activate(ignoringOtherApps: true)
        let p = NSOpenPanel()
        p.allowedContentTypes = [.audio]
        p.allowsMultipleSelection = true
        p.message = "Choose one or more audio files to transcribe"
        if p.runModal() == .OK { p.urls.forEach { engine?.enqueueFile($0) } }
    }

    @objc private func openHistory() {
        NSWorkspace.shared.open(writeHistoryHTML(store?.recent() ?? []))
    }

    @objc private func showDataFolder() {
        NSWorkspace.shared.activateFileViewerSelecting([K.appDir])
    }

    @objc private func togglePause() {
        Settings.paused.toggle()
        if case .busy = state { return }
        setState(Settings.paused ? .paused : .idle)
    }

    @objc private func toggleMine() { Settings.includeMine.toggle() }
    @objc private func toggleNotifications() { Settings.notifications.toggle() }
    @objc private func setLanguage(_ sender: NSMenuItem) { Settings.language = sender.representedObject as? String ?? "" }

    @objc private func toggleLogin() {
        do {
            if SMAppService.mainApp.status == .enabled {
                try SMAppService.mainApp.unregister()
            } else {
                try SMAppService.mainApp.register()
            }
        } catch {
            log("Launch at login: \(error)")
            let a = NSAlert()
            a.messageText = "Couldn't change Launch at Login"
            a.informativeText = "\(error.localizedDescription)\n\nYou can change it in System Settings › General › Login Items."
            NSApp.activate(ignoringOtherApps: true)
            a.runModal()
        }
    }

    private func setupLoginItemOnFirstRun() {
        let key = "loginItemConfigured"
        guard !UserDefaults.standard.bool(forKey: key) else { return }
        do {
            try SMAppService.mainApp.register()
            log("Launch at login enabled")
        } catch {
            log("Launch at login not enabled: \(error)")
        }
        UserDefaults.standard.set(true, forKey: key)
    }

    @objc private func quit() { NSApp.terminate(nil) }

    @objc private func grantDiskAccess() {
        NSApp.activate(ignoringOtherApps: true)
        let a = NSAlert()
        a.messageText = "Allow WA Transcriber to read WhatsApp data"
        a.informativeText = """
            System Settings › Privacy & Security › Full Disk Access will open.

            1. Turn on the switch next to "WA Transcriber" (if it isn't listed, click + and choose Applications › WA Transcriber).
            2. Come back and choose "Restart WA Transcriber" from the menu.

            The app only reads WhatsApp's database and audio files, read-only, and never sends anything over the network.
            """
        a.addButton(withTitle: "Open System Settings")
        a.addButton(withTitle: "Cancel")
        if a.runModal() == .alertFirstButtonReturn {
            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")!)
        }
    }

    @objc private func openNotificationSettings() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension")!)
    }

    @objc private func relaunch() {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", "sleep 1; /usr/bin/open \"$0\"", Bundle.main.bundlePath]
        try? p.run()
        NSApp.terminate(nil)
    }
}

// MARK: - main

signal(SIGPIPE, SIG_IGN)
let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
