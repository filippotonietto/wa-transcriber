// WA Transcriber — main window (SwiftUI hosted in an NSWindow).

import AppKit
import AVFoundation
import Charts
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
    @Published var transcripts: [Transcript] = []
    var store: Store?
    var engine: Engine?

    func reload() { transcripts = store?.recent() ?? [] }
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
            case .transcripts: TranscriptsView(model: model)
            case .statistics: StatisticsView(transcripts: model.transcripts)
            case .settings: SettingsView()
            }
        }
        .frame(minWidth: 760, minHeight: 480)
    }
}

enum Period: String, CaseIterable, Identifiable {
    case all = "All time", today = "Today", week = "Last 7 days", month = "Last 30 days"
    var id: Self { self }
    var since: Double? {
        let now = Date().timeIntervalSince1970
        switch self {
        case .all: return nil
        case .today: return Calendar.current.startOfDay(for: Date()).timeIntervalSince1970
        case .week: return now - 7 * 86400
        case .month: return now - 30 * 86400
        }
    }
}

private let dateFormat: DateFormatter = {
    let f = DateFormatter()
    f.dateStyle = .medium
    f.timeStyle = .short
    return f
}()

func formatDate(_ unix: Double) -> String { dateFormat.string(from: Date(timeIntervalSince1970: unix)) }

struct TranscriptsView: View {
    @ObservedObject var model: WindowModel
    @StateObject private var player = Player()
    @State private var search = ""
    @State private var chat = ""
    @State private var period = Period.all
    @State private var selection: Int64?
    @State private var copied: Int64?
    @State private var copyReset: Task<Void, Never>?

    private var chats: [String] { Set(model.transcripts.map(\.chat)).sorted() }

    private var rows: [Transcript] {
        let since = period.since
        return model.transcripts.filter { t in
            (chat.isEmpty || t.chat == chat) && (since.map { t.date >= $0 } ?? true)
                && (search.isEmpty || t.text.localizedCaseInsensitiveContains(search)
                    || t.label.localizedCaseInsensitiveContains(search))
        }
    }

    var body: some View {
        VSplitView {
            Table(rows, selection: $selection) {
                TableColumn("Date") { Text(formatDate($0.date)) }.width(min: 120, ideal: 150)
                TableColumn("From") { Text($0.label) }.width(min: 100, ideal: 180)
                TableColumn("Length") { Text(fmtDuration($0.duration)).monospacedDigit() }.width(min: 44, ideal: 50)
                TableColumn("Transcript") { Text($0.text).lineLimit(1) }
            }
            .frame(minHeight: 180)
            detail.frame(minHeight: 140)
        }
        .navigationTitle("Transcripts")
        .navigationSubtitle("\(rows.count) of \(model.transcripts.count)")
        .searchable(text: $search, prompt: "Search transcripts")
        .toolbar {
            Picker("Chat", selection: $chat) {
                Text("All chats").tag("")
                ForEach(chats, id: \.self) { Text($0).tag($0) }
            }
            Picker("Period", selection: $period) {
                ForEach(Period.allCases) { Text($0.rawValue).tag($0) }
            }
            Button { model.engine?.requestBackfill(hours: 24) } label: {
                Label("Transcribe Last 24 Hours", systemImage: "clock.arrow.circlepath")
            }
            .help("Transcribe Last 24 Hours")
            Button(action: pickFiles) { Label("Transcribe Audio File…", systemImage: "doc.badge.plus") }
                .help("Transcribe Audio File…")
        }
        .onDisappear { player.stop() }
        .onChange(of: selection) { player.stop() }
        .onChange(of: rows.map(\.pk)) { _, pks in
            if let s = selection, !pks.contains(s) { selection = nil }
        }
    }

    @ViewBuilder private var detail: some View {
        if let t = rows.first(where: { $0.pk == selection }) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(t.label).font(.headline)
                        Text([formatDate(t.date), fmtDuration(t.duration), t.language ?? ""]
                            .filter { !$0.isEmpty }.joined(separator: " · "))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button { withAnimation { player.toggle(t) } } label: {
                        Label(player.playing == t.pk ? "Stop" : "Play",
                              systemImage: player.playing == t.pk ? "stop.fill" : "play.fill")
                            .contentTransition(.symbolEffect(.replace))
                    }
                    .disabled(!FileManager.default.fileExists(atPath: t.path))
                    Button { copy(t) } label: {
                        Label(copied == t.pk ? "Copied" : "Copy", systemImage: copied == t.pk ? "checkmark" : "doc.on.doc")
                            .contentTransition(.symbolEffect(.replace))
                    }
                }
                if let failure = player.failure {
                    Text(failure).font(.caption).foregroundStyle(.red)
                }
                ScrollView {
                    Text(t.text).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding()
        } else {
            Text("Select a transcript").foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func copy(_ t: Transcript) {
        copyToPasteboard(t.text)
        withAnimation { copied = t.pk }
        copyReset?.cancel()
        copyReset = Task { @MainActor in
            try? await Task.sleep(for: .seconds(1.5))
            guard !Task.isCancelled else { return }
            withAnimation { copied = nil }
        }
    }

    private func pickFiles() {
        let p = NSOpenPanel()
        p.allowedContentTypes = [.audio]
        p.allowsMultipleSelection = true
        p.message = "Choose one or more audio files to transcribe"
        if p.runModal() == .OK { p.urls.forEach { model.engine?.enqueueFile($0) } }
    }
}

final class Player: NSObject, ObservableObject, AVAudioPlayerDelegate {
    @Published var playing: Int64?
    @Published var failure: String?
    private var player: AVAudioPlayer?

    func toggle(_ t: Transcript) {
        let was = playing
        stop()
        guard was != t.pk else { return }
        do {
            let p = try AVAudioPlayer(contentsOf: URL(fileURLWithPath: t.path))
            p.delegate = self
            guard p.play() else {
                log("Playback did not start (\(t.path))")
                failure = "This voice message could not be played."
                return
            }
            player = p
            playing = t.pk
        } catch {
            log("Playback failed (\(t.path)): \(error)")
            failure = "This voice message could not be played: \(error.localizedDescription)"
        }
    }

    func stop() {
        player?.stop()
        player = nil
        playing = nil
        failure = nil
    }

    func audioPlayerDidFinishPlaying(_ p: AVAudioPlayer, successfully flag: Bool) {
        DispatchQueue.main.async { self.stop() }
    }
}

struct StatisticsView: View {
    let transcripts: [Transcript]

    private struct Bin: Identifiable {
        let key: String
        let date: Date
        let minutes: Double
        let count: Int
        var id: String { key }
    }

    private func bins(_ key: (Transcript) -> String) -> [Bin] {
        Dictionary(grouping: transcripts, by: key).map { k, ts in
            Bin(key: k, date: Date(timeIntervalSince1970: ts[0].date), minutes: Double(ts.reduce(0) { $0 + $1.duration }) / 60,
                count: ts.count)
        }
    }

    private var perDay: [Bin] {
        let cutoff = Calendar.current.date(byAdding: .day, value: -30, to: Calendar.current.startOfDay(for: Date()))!
        return bins { formatDay($0.date) }.filter { $0.date >= cutoff }
            .map { Bin(key: $0.key, date: Calendar.current.startOfDay(for: $0.date), minutes: $0.minutes, count: $0.count) }
    }

    private var perChat: [Bin] { Array(bins(\.chat).sorted { $0.minutes > $1.minutes }.prefix(10)) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                HStack(spacing: 40) {
                    stat("Transcripts", "\(transcripts.count)")
                    stat("Minutes transcribed", String(format: "%.1f", Double(transcripts.reduce(0) { $0 + $1.duration }) / 60))
                    stat("Chats", "\(Set(transcripts.map(\.chat)).count)")
                }
                section("Minutes per day, last 30 days") {
                    let today = Calendar.current.startOfDay(for: Date())
                    Chart(perDay) { BarMark(x: .value("Day", $0.date, unit: .day), y: .value("Minutes", $0.minutes)) }
                        .chartXScale(domain: Calendar.current.date(byAdding: .day, value: -30, to: today)!
                            ... Calendar.current.date(byAdding: .day, value: 1, to: today)!)
                        .chartXAxis {
                            AxisMarks(values: .stride(by: .day, count: 5)) {
                                AxisGridLine()
                                AxisValueLabel(format: .dateTime.month(.abbreviated).day())
                            }
                        }
                        .frame(height: 180)
                }
                section("Minutes per chat, top 10") {
                    Chart(perChat) { BarMark(x: .value("Minutes", $0.minutes), y: .value("Chat", $0.key)) }
                        .frame(height: CGFloat(max(perChat.count, 1)) * 28 + 30)
                }
            }
            .padding(24)
        }
        .navigationTitle("Statistics")
    }

    private func stat(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value).font(.system(size: 28, weight: .semibold)).monospacedDigit()
            Text(title).font(.caption).foregroundStyle(.secondary)
        }
    }

    private func section(_ title: String, @ViewBuilder _ content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.headline)
            content()
        }
    }
}

private let dayFormat: DateFormatter = {
    let f = DateFormatter()
    f.dateFormat = "yyyy-MM-dd"
    return f
}()

func formatDay(_ unix: Double) -> String { dayFormat.string(from: Date(timeIntervalSince1970: unix)) }

struct SettingsView: View {
    @AppStorage("paused") private var paused = false
    @AppStorage("includeMine") private var includeMine = false
    @AppStorage("notifications") private var notifications = true
    @AppStorage("language") private var language = ""
    @AppStorage("showMenuBarIcon") private var showMenuBarIcon = true
    @State private var launchAtLogin = SMAppService.mainApp.status == .enabled
    @State private var loginError: String?
    @ObservedObject private var updater = Updater.shared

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
            Section {
                Toggle("Check for updates automatically", isOn: $updater.automaticallyChecks)
                Toggle("Download and install updates automatically", isOn: $updater.automaticallyDownloads)
                LabeledContent("Version", value: updater.version)
                Button("Check for Updates…") { updater.checkForUpdates() }
                    .disabled(!updater.canCheck)
            } header: {
                Text("Updates")
            } footer: {
                Text("Updates come from the project's GitHub releases and are verified with a signature before they are installed. Checking downloads a small file from GitHub; nothing about you or your transcripts is sent.")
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
        .navigationTitle("Settings")
        .onAppear(perform: refreshLaunchAtLogin)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            refreshLaunchAtLogin()
        }
    }

    private func refreshLaunchAtLogin() { launchAtLogin = SMAppService.mainApp.status == .enabled }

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
        model.reload()
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        if window?.isMiniaturized == true { window?.deminiaturize(nil) }
        window?.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ n: Notification) {
        NSApp.setActivationPolicy(.accessory)
    }
}
