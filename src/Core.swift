// WA Transcriber — core: WhatsApp reader, transcript store, Python worker, engine, notifications.

import AppKit
import SQLite3
import UserNotifications

// MARK: - Constants

enum K {
    static let home = FileManager.default.homeDirectoryForCurrentUser
    static let waGroup = home.appendingPathComponent("Library/Group Containers/group.net.whatsapp.WhatsApp.shared")
    static let waDB = waGroup.appendingPathComponent("ChatStorage.sqlite").path
    static let waMediaRoot = waGroup.appendingPathComponent("Message")  // ZMEDIALOCALPATH is relative to this

    static let appDir = home.appendingPathComponent("Library/Application Support/WA Transcriber")
    static let stateDB = appDir.appendingPathComponent("transcripts.sqlite").path
    static let logFile = appDir.appendingPathComponent("app.log")
    static let workerLog = appDir.appendingPathComponent("worker.log")

    static let coreDataEpoch = 978_307_200.0  // 2001-01-01 as a Unix timestamp
    static let audioMessageType = 3
    static let pollSeconds = 3.0
    static let pendingTTL = 24.0 * 3600  // how long to wait for a voice message to be downloaded
    static let jobTimeout = 120.0  // ~100x real time when measured, so only a hung worker reaches this
    static let maxAttempts = 3
    static let model = "mlx-community/cohere-transcribe-2.0-6bit"
    static let languages = [("", "Automatic"), ("it", "Italiano"), ("en", "English"), ("es", "Español"),
                            ("fr", "Français"), ("de", "Deutsch")]
}

let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

private let logQueue = DispatchQueue(label: "wa-transcriber.log")

/// Writes go through a serial queue so lines from different threads never interleave.
func log(_ msg: String) {
    logQueue.sync { writeLog(msg) }
}

private func writeLog(_ msg: String) {
    let f = DateFormatter()
    f.dateFormat = "yyyy-MM-dd HH:mm:ss"
    let line = "\(f.string(from: Date())) \(msg)\n"
    try? FileManager.default.createDirectory(at: K.appDir, withIntermediateDirectories: true)
    if let h = try? FileHandle(forWritingTo: K.logFile) {
        h.seekToEndOfFile()
        h.write(line.data(using: .utf8)!)
        try? h.close()
    } else {
        try? line.write(to: K.logFile, atomically: true, encoding: .utf8)
    }
}

func fmtDuration(_ s: Int) -> String { s > 0 ? String(format: "%d:%02d", s / 60, s % 60) : "" }

// MARK: - Settings

enum Settings {
    static let d = UserDefaults.standard
    static func register() {
        d.register(defaults: ["paused": false, "includeMine": false, "notifications": true, "language": "",
                              "showMenuBarIcon": true])
    }
    static var paused: Bool { get { d.bool(forKey: "paused") } set { d.set(newValue, forKey: "paused") } }
    static var includeMine: Bool { get { d.bool(forKey: "includeMine") } set { d.set(newValue, forKey: "includeMine") } }
    static var notifications: Bool { get { d.bool(forKey: "notifications") } set { d.set(newValue, forKey: "notifications") } }
    static var showMenuBarIcon: Bool { d.bool(forKey: "showMenuBarIcon") }
    /// "" = automatic language detection
    static var language: String { get { d.string(forKey: "language") ?? "" } set { d.set(newValue, forKey: "language") } }
}

// MARK: - Minimal SQLite wrapper

struct DBError: Error, CustomStringConvertible {
    let description: String
    init(_ s: String) { description = s }
}

final class SQLiteDB {
    private var h: OpaquePointer?

    init(path: String, readOnly: Bool) throws {
        let flags = (readOnly ? SQLITE_OPEN_READONLY : (SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE)) | SQLITE_OPEN_FULLMUTEX
        let rc = sqlite3_open_v2(path, &h, flags, nil)
        guard rc == SQLITE_OK else {
            let msg = h.map { String(cString: sqlite3_errmsg($0)) } ?? "code \(rc)"
            sqlite3_close(h)
            throw DBError("could not open \(path): \(msg)")
        }
        sqlite3_busy_timeout(h, 2000)
    }

    deinit { sqlite3_close(h) }

    @discardableResult
    func query(_ sql: String, _ args: [Any?] = []) throws -> [[Any?]] {
        var st: OpaquePointer?
        guard sqlite3_prepare_v2(h, sql, -1, &st, nil) == SQLITE_OK else {
            throw DBError(String(cString: sqlite3_errmsg(h)))
        }
        defer { sqlite3_finalize(st) }
        for (i, a) in args.enumerated() {
            let idx = Int32(i + 1)
            switch a {
            case .none: sqlite3_bind_null(st, idx)
            case .some(let v as Int): sqlite3_bind_int64(st, idx, Int64(v))
            case .some(let v as Int64): sqlite3_bind_int64(st, idx, v)
            case .some(let v as Double): sqlite3_bind_double(st, idx, v)
            case .some(let v as String): sqlite3_bind_text(st, idx, v, -1, SQLITE_TRANSIENT)
            default: sqlite3_bind_null(st, idx)
            }
        }
        var rows: [[Any?]] = []
        while true {
            let rc = sqlite3_step(st)
            if rc == SQLITE_DONE { break }
            guard rc == SQLITE_ROW else { throw DBError(String(cString: sqlite3_errmsg(h))) }
            var row: [Any?] = []
            for c in 0..<sqlite3_column_count(st) {
                switch sqlite3_column_type(st, c) {
                case SQLITE_INTEGER: row.append(sqlite3_column_int64(st, c))
                case SQLITE_FLOAT: row.append(sqlite3_column_double(st, c))
                case SQLITE_TEXT: row.append(String(cString: sqlite3_column_text(st, c)))
                default: row.append(nil)
                }
            }
            rows.append(row)
        }
        return rows
    }
}

func asInt(_ v: Any?) -> Int64 { (v as? Int64) ?? Int64((v as? Double) ?? 0) }
func asDouble(_ v: Any?) -> Double { (v as? Double) ?? Double((v as? Int64) ?? 0) }
func asString(_ v: Any?) -> String? { (v as? String).flatMap { $0.isEmpty ? nil : $0 } }

// MARK: - WhatsApp (read-only)

struct VoiceNote {
    let pk: Int64
    let date: Double  // Unix
    let fromMe: Bool
    let path: URL?  // nil until WhatsApp has downloaded the audio
    let duration: Int
    let chat: String
    let sender: String
    let isGroup: Bool

    var label: String {
        if isGroup { return "\(sender) · \(chat)" }
        return fromMe ? "Me → \(chat)" : sender
    }
}

enum WhatsApp {
    static let voiceSQL = """
        SELECT m.Z_PK, m.ZMESSAGEDATE, m.ZISFROMME, i.ZMEDIALOCALPATH, i.ZMOVIEDURATION,
               s.ZPARTNERNAME, s.ZCONTACTJID, gm.ZCONTACTNAME, gm.ZFIRSTNAME, pn.ZPUSHNAME
        FROM ZWAMESSAGE m
        JOIN ZWAMEDIAITEM i ON i.Z_PK = m.ZMEDIAITEM
        LEFT JOIN ZWACHATSESSION s ON s.Z_PK = m.ZCHATSESSION
        LEFT JOIN ZWAGROUPMEMBER gm ON gm.Z_PK = m.ZGROUPMEMBER
        LEFT JOIN ZWAPROFILEPUSHNAME pn ON pn.ZJID = gm.ZMEMBERJID
        WHERE m.ZMESSAGETYPE = \(K.audioMessageType) AND %@
        ORDER BY m.Z_PK
        """

    /// Short-lived connections: never hold WhatsApp's database open.
    static func open() throws -> SQLiteDB { try SQLiteDB(path: K.waDB, readOnly: true) }

    static func maxMessagePK() throws -> Int64 {
        asInt(try open().query("SELECT COALESCE(MAX(Z_PK), 0) FROM ZWAMESSAGE").first?.first ?? nil)
    }

    static func notes(where clause: String, _ args: [Any?]) throws -> [VoiceNote] {
        let rows = try open().query(String(format: voiceSQL, clause), args)
        return rows.map { r in
            let fromMe = asInt(r[2]) != 0
            let isGroup = asString(r[6])?.hasSuffix("@g.us") ?? false
            let chat = asString(r[5]) ?? "Chat"
            let sender = fromMe ? "Me" : (isGroup ? (asString(r[7]) ?? asString(r[8]) ?? asString(r[9]) ?? "Someone") : chat)
            return VoiceNote(pk: asInt(r[0]), date: asDouble(r[1]) + K.coreDataEpoch, fromMe: fromMe,
                             path: asString(r[3]).map { K.waMediaRoot.appendingPathComponent($0) }, duration: Int(asInt(r[4])),
                             chat: chat, sender: sender, isGroup: isGroup)
        }
    }

    static func notes(afterPK pk: Int64) throws -> [VoiceNote] { try notes(where: "m.Z_PK > ?", [pk]) }

    static func notes(pks: [Int64]) throws -> [VoiceNote] {
        guard !pks.isEmpty else { return [] }
        return try notes(where: "m.Z_PK IN (\(pks.map { _ in "?" }.joined(separator: ",")))", pks)
    }

    static func notes(since unix: Double) throws -> [VoiceNote] {
        try notes(where: "m.ZMESSAGEDATE >= ?", [unix - K.coreDataEpoch])
    }
}

// MARK: - Transcript store

struct Transcript: Identifiable, Hashable {
    let pk: Int64
    let date: Double
    let chat: String
    let label: String
    let duration: Int
    let path: String
    let text: String
    let language: String?
    var id: Int64 { pk }
}

final class Store {
    private let db: SQLiteDB

    init() throws {
        try FileManager.default.createDirectory(at: K.appDir, withIntermediateDirectories: true)
        db = try SQLiteDB(path: K.stateDB, readOnly: false)
        try db.query("""
            CREATE TABLE IF NOT EXISTS transcripts (
                msg_pk INTEGER PRIMARY KEY, date REAL, chat TEXT, sender TEXT, label TEXT,
                duration INTEGER, path TEXT, text TEXT, language TEXT, created_at REAL)
            """)
        try db.query("CREATE TABLE IF NOT EXISTS kv (k TEXT PRIMARY KEY, v TEXT)")
        try db.query("CREATE INDEX IF NOT EXISTS transcripts_date ON transcripts(date)")
    }

    @discardableResult
    private func run(_ sql: String, _ args: [Any?] = []) -> [[Any?]]? {
        do { return try db.query(sql, args) } catch {
            log("Transcript store error: \(error)")
            return nil
        }
    }

    func get(_ k: String) -> String? { asString(run("SELECT v FROM kv WHERE k=?", [k])?.first?.first ?? nil) }
    func set(_ k: String, _ v: String) { run("INSERT OR REPLACE INTO kv VALUES (?, ?)", [k, v]) }
    /// Matched on date and duration: a WhatsApp database rebuild renumbers message IDs and clears media paths, the date stays.
    func has(_ vn: VoiceNote) -> Bool {
        !(run("SELECT 1 FROM transcripts WHERE date=? AND duration=?", [vn.date, vn.duration]) ?? []).isEmpty
    }

    func add(_ vn: VoiceNote, text: String, language: String?) {
        // A transcript of another message that held this ID before WhatsApp renumbered moves to a negative ID instead of being replaced.
        run("UPDATE transcripts SET msg_pk = -msg_pk WHERE msg_pk=? AND msg_pk>0 AND NOT (date=? AND duration=?)",
            [vn.pk, vn.date, vn.duration])
        run("INSERT OR REPLACE INTO transcripts VALUES (?,?,?,?,?,?,?,?,?,?)",
                          [vn.pk, vn.date, vn.chat, vn.sender, vn.label, vn.duration, vn.path?.path ?? "", text,
                           language, Date().timeIntervalSince1970])
    }

    func recent(_ n: Int? = nil) -> [Transcript] {
        let limit = n.map { " LIMIT \($0)" } ?? ""
        let rows = run("SELECT msg_pk, date, chat, label, duration, path, text, language FROM transcripts ORDER BY date DESC"
                       + limit) ?? []
        return rows.map { Transcript(pk: asInt($0[0]), date: asDouble($0[1]), chat: asString($0[2]) ?? "",
                                     label: asString($0[3]) ?? "", duration: Int(asInt($0[4])), path: asString($0[5]) ?? "",
                                     text: asString($0[6]) ?? "", language: asString($0[7])) }
    }
}

// MARK: - Python worker (Cohere Transcribe on MLX)

final class Worker {
    private var proc: Process?
    private var stdin: FileHandle?
    private var buffer = Data()
    private let queue: DispatchQueue
    var onMessage: (([String: Any]) -> Void)?
    var onExit: (() -> Void)?

    init(queue: DispatchQueue) { self.queue = queue }

    static func findUV() -> String? {
        let candidates = ["/opt/homebrew/bin/uv", "/usr/local/bin/uv",
                          K.home.appendingPathComponent(".local/bin/uv").path,
                          K.home.appendingPathComponent(".cargo/bin/uv").path]
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    var isRunning: Bool { proc?.isRunning ?? false }

    func ensureRunning() throws {
        if let p = proc, p.isRunning { return }
        guard let uv = Worker.findUV() else { throw DBError("uv not found (install it with: brew install uv)") }
        guard let script = Bundle.main.url(forResource: "worker", withExtension: "py") else {
            throw DBError("worker.py is missing from the app bundle")
        }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: uv)
        p.arguments = ["run", "--quiet", "--script", script.path]
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = "/opt/homebrew/bin:/usr/local/bin:\(K.home.path)/.local/bin:" + (env["PATH"] ?? "/usr/bin:/bin")
        env["PYTHONUNBUFFERED"] = "1"
        env["WA_MODEL"] = K.model
        p.environment = env

        let inPipe = Pipe(), outPipe = Pipe()
        p.standardInput = inPipe
        p.standardOutput = outPipe
        if !FileManager.default.fileExists(atPath: K.workerLog.path) {
            FileManager.default.createFile(atPath: K.workerLog.path, contents: nil)
        }
        if let errH = try? FileHandle(forWritingTo: K.workerLog) {
            errH.seekToEndOfFile()
            p.standardError = errH
        }
        outPipe.fileHandleForReading.readabilityHandler = { [weak self] h in
            let data = h.availableData
            guard let self, !data.isEmpty else { return }
            self.queue.async { self.consume(data) }
        }
        p.terminationHandler = { [weak self] p in
            guard let self else { return }
            self.queue.async {
                log("Worker exited (status \(p.terminationStatus))")
                guard self.proc === p else { return }  // an idle-stopped worker exiting after its replacement started
                self.proc = nil
                self.stdin = nil
                self.onExit?()
            }
        }
        try p.run()
        proc = p
        stdin = inPipe.fileHandleForWriting
        log("Worker started (pid \(p.processIdentifier))")
    }

    func send(_ job: [String: Any]) throws {
        try ensureRunning()
        var data = try JSONSerialization.data(withJSONObject: job)
        data.append(0x0A)
        try stdin?.write(contentsOf: data)
    }

    private func consume(_ data: Data) {
        buffer.append(data)
        while let nl = buffer.firstIndex(of: 0x0A) {
            let line = buffer[buffer.startIndex..<nl]
            buffer.removeSubrange(buffer.startIndex...nl)
            if let obj = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any] {
                onMessage?(obj)
            }
        }
    }

    func stop() { proc?.terminate() }

    /// Closing stdin ends the worker's read loop, so it exits once it has answered every request it received.
    func stopWhenIdle() {
        try? stdin?.close()
        proc = nil
        stdin = nil
        buffer.removeAll()
    }
}

// MARK: - Engine

enum EngineEvent {
    case busy(Int)
    case idle
    case status(String)
    case error(String)
    case recovered
    case done(VoiceNote, String)
}

final class Engine {
    let q = DispatchQueue(label: "wa-transcriber.engine")
    let store: Store
    private lazy var worker: Worker = {
        let w = Worker(queue: q)
        w.onMessage = { [weak self] in self?.handleWorker($0) }
        w.onExit = { [weak self] in self?.workerExited() }
        return w
    }()
    var onEvent: ((EngineEvent) -> Void)?

    private var watermark: Int64?
    private var pending: [Int64: Double] = [:]
    private var queued = Set<Int64>()
    private var jobs: [VoiceNote] = []
    private var inFlight: VoiceNote?
    private var backfillSince: Double?
    private var timer: DispatchSourceTimer?
    private var inError = false
    private var inFlightSince = Date()
    private var attempts: [Int64: Int] = [:]
    private var savedPending = ""
    private var savedQueued = ""

    init(store: Store) { self.store = store }

    private func emit(_ e: EngineEvent) { DispatchQueue.main.async { self.onEvent?(e) } }

    func start() {
        q.async { [self] in
            let t = DispatchSource.makeTimerSource(queue: self.q)
            t.schedule(deadline: .now(), repeating: K.pollSeconds)
            t.setEventHandler { [weak self] in self?.tick() }
            t.resume()
            self.timer = t
            // The first tick stops this worker again; starting it reads Python, MLX and the model into the page cache.
            do { try self.worker.ensureRunning() } catch { log("Could not start worker: \(error)") }
        }
    }

    func requestBackfill(hours: Double) { q.async { self.backfillSince = Date().timeIntervalSince1970 - hours * 3600; self.tick() } }

    func enqueueFile(_ url: URL) {
        q.async {
            let pk = -Int64(Date().timeIntervalSince1970 * 1000)
            self.jobs.append(VoiceNote(pk: pk, date: Date().timeIntervalSince1970, fromMe: false, path: url,
                                       duration: 0, chat: "File", sender: url.lastPathComponent, isGroup: false))
            self.pump()
        }
    }

    func shutdown() { worker.stop() }

    // -- main loop --

    private func tick() {
        if !Settings.paused || backfillSince != nil {
            do {
                try poll()
                if inError { inError = false; emit(.recovered) }
            } catch {
                if !inError {
                    log("Cannot access WhatsApp data: \(error)")
                    emit(.error("Can't read WhatsApp data"))
                }
                inError = true
            }
        }
        pump()
        if let vn = inFlight, Date().timeIntervalSince(inFlightSince) > K.jobTimeout {
            log("Worker timed out on msg \(vn.pk), terminating it")
            worker.stop()
        }
        // A restart costs ~0.4 s and the loaded worker holds ~2.3 GB, so it is stopped as soon as the queue is empty.
        if inFlight == nil, jobs.isEmpty, worker.isRunning {
            log("Stopping idle worker")
            worker.stopWhenIdle()
        }
        saveOutstanding()
    }

    /// Persists voice messages past the watermark that are not transcribed yet, so a restart does not lose them.
    private func saveOutstanding() {
        let p = pending.keys.sorted().map { "\($0):\(pending[$0]!)" }.joined(separator: ",")
        let q = queued.filter { $0 > 0 }.sorted().map(String.init).joined(separator: ",")
        if p != savedPending { store.set("pending", p); savedPending = p }
        if q != savedQueued { store.set("queued", q); savedQueued = q }
    }

    private func loadOutstanding() {
        let now = Date().timeIntervalSince1970
        for item in (store.get("pending") ?? "").split(separator: ",") {
            let kv = item.split(separator: ":")
            if kv.count == 2, let pk = Int64(kv[0]), let t = Double(kv[1]) { pending[pk] = t }
        }
        for item in (store.get("queued") ?? "").split(separator: ",") {
            if let pk = Int64(item) { pending[pk] = pending[pk] ?? now }
        }
        if !pending.isEmpty { log("Restored \(pending.count) outstanding voice messages") }
    }

    private func wanted(_ vn: VoiceNote) -> Bool {
        !queued.contains(vn.pk) && !store.has(vn) && (Settings.includeMine || !vn.fromMe)
    }

    private func consider(_ vn: VoiceNote) {
        guard wanted(vn) else { pending[vn.pk] = nil; return }
        let size = (try? vn.path?.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        if size > 0 {
            pending[vn.pk] = nil
            queued.insert(vn.pk)
            jobs.append(vn)
        } else if pending[vn.pk] == nil {
            pending[vn.pk] = Date().timeIntervalSince1970  // message arrived, audio not downloaded yet
        }
    }

    private func poll() throws {
        if watermark == nil {
            if let s = store.get("watermark_pk"), let v = Int64(s) {
                watermark = v
            } else {
                watermark = try WhatsApp.maxMessagePK()  // first run: only voice messages from now on
                store.set("watermark_pk", String(watermark!))
            }
            log("Engine started (watermark \(watermark!))")
            loadOutstanding()
        }
        if !Settings.paused {
            let maxPK = try WhatsApp.maxMessagePK()
            if maxPK < watermark! {
                log("WhatsApp message IDs restarted (highest \(maxPK), watermark \(watermark!)), resetting the watermark")
                watermark = maxPK
                store.set("watermark_pk", String(maxPK))
                pending.removeAll()
                let floor = Date().timeIntervalSince1970 - K.pendingTTL
                store.set("min_date", String(floor))
                backfillSince = floor
            }
            let minDate = Double(store.get("min_date") ?? "") ?? 0
            var wm = watermark!
            for vn in try WhatsApp.notes(afterPK: wm) {
                if vn.date >= minDate { consider(vn) }  // a rebuilt database can re-add old messages above the watermark
                wm = max(wm, vn.pk)
            }
            wm = max(wm, maxPK)
            if wm != watermark { watermark = wm; store.set("watermark_pk", String(wm)) }

            let now = Date().timeIntervalSince1970
            pending = pending.filter { now - $0.value < K.pendingTTL }
            if !pending.isEmpty { try WhatsApp.notes(pks: Array(pending.keys)).forEach(consider) }
        }
        if let since = backfillSince {
            backfillSince = nil
            let notes = try WhatsApp.notes(since: since).filter(wanted)
            emit(.status(notes.isEmpty ? "No new voice messages in the last 24 hours" : "Catching up on \(notes.count) voice messages…"))
            notes.forEach(consider)
        }
    }

    private func pump() {
        guard inFlight == nil, !jobs.isEmpty else { return }
        let vn = jobs.removeFirst()
        inFlight = vn
        inFlightSince = Date()
        emit(.busy(jobs.count + 1))
        let lang: Any = Settings.language.isEmpty ? NSNull() : Settings.language
        do {
            try worker.send(["id": vn.pk, "path": vn.path?.path ?? "", "language": lang])
        } catch {
            log("Could not send job to worker: \(error)")
            finish(vn, text: nil, error: "\(error)")
        }
    }

    private func handleWorker(_ msg: [String: Any]) {
        if msg["ready"] != nil { return }
        guard let vn = inFlight, let id = (msg["id"] as? NSNumber)?.int64Value, id == vn.pk else { return }
        finish(vn, text: msg["text"] as? String, error: msg["error"] as? String, language: msg["language"] as? String)
    }

    private func workerExited() {
        if let vn = inFlight { finish(vn, text: nil, error: "the worker exited") }
    }

    private func finish(_ vn: VoiceNote, text: String?, error: String?, language: String? = nil) {
        inFlight = nil
        queued.remove(vn.pk)
        if let error {
            let n = (attempts[vn.pk] ?? 0) + 1
            if n < K.maxAttempts {
                attempts[vn.pk] = n
                log("Transcription failed (\(vn.path?.lastPathComponent ?? "")), retrying (\(n)/\(K.maxAttempts - 1)): \(error)")
                queued.insert(vn.pk)
                jobs.append(vn)
            } else {
                attempts[vn.pk] = nil
                log("Transcription failed (\(vn.path?.lastPathComponent ?? "")): \(error)")
                emit(.status("Transcription failed: \(error.prefix(60))"))
            }
        } else {
            attempts[vn.pk] = nil
            let t = (text ?? "").isEmpty ? "(no speech detected)" : text!
            store.add(vn, text: t, language: language)
            log("Transcribed msg \(vn.pk) (\(vn.duration)s)")
            emit(.done(vn, t))
        }
        if jobs.isEmpty { emit(.idle) }
        pump()
    }
}

// MARK: - Notifications

final class Notifier: NSObject, UNUserNotificationCenterDelegate {
    private let center = UNUserNotificationCenter.current()

    func setup() {
        center.delegate = self
        let copy = UNNotificationAction(identifier: "COPY", title: "Copy text", options: [])
        center.setNotificationCategories([UNNotificationCategory(identifier: "VOICE", actions: [copy],
                                                                 intentIdentifiers: [], options: [])])
        center.requestAuthorization(options: [.alert, .sound]) { ok, err in
            log("Notification permission: \(ok)\(err.map { " (\($0))" } ?? "")")
        }
        refreshAuthorization()
    }

    /// true if macOS allows native notifications; otherwise we fall back to osascript.
    private(set) var authorized = false

    func refreshAuthorization() {
        center.getNotificationSettings { s in
            let ok = s.authorizationStatus == .authorized || s.authorizationStatus == .provisional
            DispatchQueue.main.async { self.authorized = ok }
        }
    }

    /// Called when an update notification is clicked.
    var onUpdateClick: (() -> Void)?

    /// `update`: the notification announces an app update; clicking it calls onUpdateClick
    /// instead of copying the body.
    func show(title: String, subtitle: String, body: String, update: Bool = false) {
        center.getNotificationSettings { s in
            let ok = s.authorizationStatus == .authorized || s.authorizationStatus == .provisional
            DispatchQueue.main.async {
                self.authorized = ok
                self.post(title: title, subtitle: subtitle, body: body, update: update)
            }
        }
    }

    private func post(title: String, subtitle: String, body: String, update: Bool) {
        guard authorized else {
            // Fallback: AppleScript notification (shows up as "Script Editor")
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
            p.arguments = ["-e", "on run argv", "-e",
                           "display notification (item 3 of argv) with title (item 1 of argv) subtitle (item 2 of argv)",
                           "-e", "end run", title, subtitle, String(body.prefix(400))]
            try? p.run()
            return
        }
        let c = UNMutableNotificationContent()
        c.title = title
        c.subtitle = subtitle
        c.body = body
        if update {
            c.userInfo = ["update": true]
        } else {
            c.categoryIdentifier = "VOICE"
            c.userInfo = ["text": body]
        }
        center.add(UNNotificationRequest(identifier: UUID().uuidString, content: c, trigger: nil))
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .list])
    }

    // Clicking the notification or "Copy text" copies the transcript; clicking an update notification shows the update
    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                withCompletionHandler completionHandler: @escaping () -> Void) {
        let info = response.notification.request.content.userInfo
        if let text = info["text"] as? String {
            DispatchQueue.main.async { copyToPasteboard(text) }
        } else if info["update"] as? Bool == true {
            DispatchQueue.main.async { self.onUpdateClick?() }
        }
        completionHandler()
    }
}

func copyToPasteboard(_ s: String) {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(s, forType: .string)
}
