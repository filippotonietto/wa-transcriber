// Auto-update through Sparkle. The feed is the appcast.xml attached to the latest GitHub
// release (SUFeedURL in Info.plist); every update is verified against SUPublicEDKey before
// it is extracted or installed.

import AppKit
import Sparkle

final class Updater: NSObject, ObservableObject, SPUStandardUserDriverDelegate {
    static let shared = Updater()

    /// Mirrors SPUUpdater's settings, which Sparkle stores in UserDefaults
    /// (SUEnableAutomaticChecks, SUAutomaticallyUpdate).
    @Published var automaticallyChecks = true {
        didSet { if updater.automaticallyChecksForUpdates != automaticallyChecks { updater.automaticallyChecksForUpdates = automaticallyChecks } }
    }
    @Published var automaticallyDownloads = false {
        didSet { if updater.automaticallyDownloadsUpdates != automaticallyDownloads { updater.automaticallyDownloadsUpdates = automaticallyDownloads } }
    }
    @Published private(set) var canCheck = false
    /// Set when a scheduled check finds an update while the app is in the background: instead of
    /// a window popping up over other apps, the app posts a notification and the menu offers the update.
    @Published private(set) var pendingVersion: String?
    var onUpdateFound: ((String) -> Void)?

    let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"

    private var controller: SPUStandardUpdaterController!
    private var observations: [NSKeyValueObservation] = []
    private var updater: SPUUpdater { controller.updater }

    private override init() {
        super.init()
        controller = SPUStandardUpdaterController(startingUpdater: false, updaterDelegate: nil, userDriverDelegate: self)
    }

    func start() {
        controller.startUpdater()
        let onMain = { (block: @escaping () -> Void) in DispatchQueue.main.async(execute: block) }
        observations = [
            updater.observe(\.canCheckForUpdates, options: [.initial, .new]) { [weak self] u, _ in
                onMain { self?.canCheck = u.canCheckForUpdates }
            },
            updater.observe(\.automaticallyChecksForUpdates, options: [.initial, .new]) { [weak self] u, _ in
                onMain { if self?.automaticallyChecks != u.automaticallyChecksForUpdates { self?.automaticallyChecks = u.automaticallyChecksForUpdates } }
            },
            updater.observe(\.automaticallyDownloadsUpdates, options: [.initial, .new]) { [weak self] u, _ in
                onMain { if self?.automaticallyDownloads != u.automaticallyDownloadsUpdates { self?.automaticallyDownloads = u.automaticallyDownloadsUpdates } }
            },
        ]
    }

    @objc func checkForUpdates() {
        NSApp.activate(ignoringOtherApps: true)
        updater.checkForUpdates()
    }

    // MARK: SPUStandardUserDriverDelegate

    var supportsGentleScheduledUpdateReminders: Bool { true }

    func standardUserDriverShouldHandleShowingScheduledUpdate(_ update: SUAppcastItem, andInImmediateFocus immediateFocus: Bool) -> Bool {
        immediateFocus
    }

    func standardUserDriverWillHandleShowingUpdate(_ handleShowingUpdate: Bool, forUpdate update: SUAppcastItem, state: SPUUserUpdateState) {
        guard !handleShowingUpdate, !state.userInitiated else { return }
        let v = update.displayVersionString
        log("Update available: \(v)")
        pendingVersion = v
        onUpdateFound?(v)
    }

    func standardUserDriverDidReceiveUserAttention(forUpdate update: SUAppcastItem) { pendingVersion = nil }

    func standardUserDriverWillFinishUpdateSession() { pendingVersion = nil }
}
