// Drives every interactive element of WA Transcriber through the Accessibility API and checks
// that each one has its visible effect and that the app never crashes.
//
//   swift scripts/ui-test.swift [--only menu,panes,transcripts,settings,mainmenu] ["/path/to/WA Transcriber.app"]
//
// The terminal running it needs Accessibility permission. The app's settings and the clipboard
// are saved first and restored at the end, also on Ctrl-C; the app is relaunched afterwards.
// "Transcribe Last 24 Hours" runs for real and may transcribe messages the app missed.
// Not exercised, because they leave the app or change the system: Launch at login,
// Notification Settings…, Full Disk Access Settings…, Show Data Folder, Grant Access…, Restart, Quit,
// Check for Updates… (contacts GitHub).

import AppKit

let bundleID = "app.wa-transcriber"
let args = Array(CommandLine.arguments.dropFirst())
let only = args.firstIndex(of: "--only").map { Set(args[$0 + 1].split(separator: ",").map(String.init)) }
let appPath = args.first { $0.hasSuffix(".app") } ?? "/Applications/WA Transcriber.app"
func run(_ section: String) -> Bool { only?.contains(section) ?? true }
var failures = 0

func check(_ name: String, _ ok: Bool, _ detail: String = "") {
    print((ok ? "PASS  " : "FAIL  ") + name + (detail.isEmpty ? "" : "  (\(detail))"))
    if !ok { failures += 1 }
}

func sh(_ cmd: String) -> String {
    let p = Process(), out = Pipe()
    p.executableURL = URL(fileURLWithPath: "/bin/zsh")
    p.arguments = ["-c", cmd]
    p.standardOutput = out
    p.standardError = out
    try? p.run()
    p.waitUntilExit()
    return String(data: out.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
}

func wait(_ seconds: Double = 0.4) { RunLoop.current.run(until: Date().addingTimeInterval(seconds)) }

func waitFor(_ timeout: Double = 3, _ cond: () -> Bool) -> Bool {
    let end = Date().addingTimeInterval(timeout)
    while Date() < end { if cond() { return true }; wait(0.1) }
    return cond()
}

func running() -> NSRunningApplication? {
    NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first { !$0.isTerminated }
}

func crashReports() -> Set<String> {
    let dir = NSHomeDirectory() + "/Library/Logs/DiagnosticReports"
    let files = (try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? []
    return Set(files.filter { $0.hasPrefix("WA Transcriber") })
}

// MARK: - Accessibility helpers

func attr(_ e: AXUIElement, _ a: String) -> AnyObject? {
    var v: AnyObject?
    AXUIElementCopyAttributeValue(e, a as CFString, &v)
    return v
}
func role(_ e: AXUIElement) -> String { attr(e, kAXRoleAttribute) as? String ?? "" }
func title(_ e: AXUIElement) -> String {
    for a in [kAXTitleAttribute, kAXDescriptionAttribute] { if let s = attr(e, a) as? String, !s.isEmpty { return s } }
    if let label = attr(e, kAXTitleUIElementAttribute), CFGetTypeID(label) == AXUIElementGetTypeID() {
        return attr(label as! AXUIElement, kAXValueAttribute) as? String ?? ""
    }
    return ""
}
func children(_ e: AXUIElement) -> [AXUIElement] { attr(e, kAXChildrenAttribute) as? [AXUIElement] ?? [] }
func all(_ e: AXUIElement, depth: Int = 0, _ pred: (AXUIElement) -> Bool) -> [AXUIElement] {
    if depth > 25 { return [] }
    return (pred(e) ? [e] : []) + children(e).flatMap { all($0, depth: depth + 1, pred) }
}
func press(_ e: AXUIElement) { AXUIElementPerformAction(e, kAXPressAction as CFString) }
func boolValue(_ e: AXUIElement) -> Bool { (attr(e, kAXValueAttribute) as? NSNumber)?.boolValue ?? false }

func appElement() -> AXUIElement? {
    guard let r = running() else { return nil }
    let a = AXUIElementCreateApplication(r.processIdentifier)
    AXUIElementSetMessagingTimeout(a, 2)
    return a
}
// AXWindows is empty for this app (the window is created while it is an accessory app); the focused window is not.
func window() -> AXUIElement? { appElement().flatMap { attr($0, kAXFocusedWindowAttribute) as! AXUIElement? } }
func windowTitle() -> String { window().map { attr($0, kAXTitleAttribute) as? String ?? "" } ?? "" }
func button(_ name: String) -> AXUIElement? {
    window().flatMap { w in all(w) { role($0) == kAXButtonRole && title($0) == name }.first }
}
func outlines() -> [AXUIElement] { window().map { w in all(w) { role($0) == kAXOutlineRole } } ?? [] }
func rows(_ o: AXUIElement) -> [AXUIElement] { attr(o, kAXRowsAttribute) as? [AXUIElement] ?? [] }
func select(_ o: AXUIElement, _ row: AXUIElement) {
    AXUIElementSetAttributeValue(o, kAXSelectedRowsAttribute as CFString, [row] as CFArray)
}
func statusItems() -> [AXUIElement] {
    guard let a = appElement(), let bar = attr(a, "AXExtrasMenuBar") else { return [] }
    return children(bar as! AXUIElement)
}
func openMenu(of e: AXUIElement) -> [AXUIElement] {
    wait(0.5)
    press(e)
    var items: [AXUIElement] = []
    _ = waitFor(2) {
        items = children(e).filter { role($0) == kAXMenuRole }.flatMap(children)
        return !items.isEmpty
    }
    return items
}
func closeMenu(of e: AXUIElement) {
    for m in children(e) where role(m) == kAXMenuRole { AXUIElementPerformAction(m, kAXCancelAction as CFString) }
    wait(0.3)
}
func pref(_ key: String) -> Any? {
    CFPreferencesAppSynchronize(bundleID as CFString)
    return CFPreferencesCopyAppValue(key as CFString, bundleID as CFString)
}
func center(_ e: AXUIElement) -> CGPoint {
    var p = CGPoint.zero, s = CGSize.zero
    if let v = attr(e, kAXPositionAttribute) { AXValueGetValue(v as! AXValue, .cgPoint, &p) }
    if let v = attr(e, kAXSizeAttribute) { AXValueGetValue(v as! AXValue, .cgSize, &s) }
    return CGPoint(x: p.x + s.width / 2, y: p.y + s.height / 2)
}
// Real mouse and keyboard events: some SwiftUI bindings ignore values set through the Accessibility API.
func click(_ e: AXUIElement) {
    running()?.activate()
    wait(0.3)
    for t in [CGEventType.leftMouseDown, .leftMouseUp] {
        CGEvent(mouseEventSource: nil, mouseType: t, mouseCursorPosition: center(e), mouseButton: .left)?.post(tap: .cghidEventTap)
        wait(0.05)
    }
}
func type(_ text: String) {
    guard let pid = running()?.processIdentifier else { return }
    for ch in text.utf16 {
        for down in [true, false] {
            let e = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: down)
            var c = ch
            e?.keyboardSetUnicodeString(stringLength: 1, unicodeString: &c)
            e?.postToPid(pid)
            wait(0.03)
        }
    }
}
func alive(_ step: String) { check("still running after " + step, running() != nil) }

// MARK: - Setup

guard AXIsProcessTrusted() else {
    print("FAIL  this terminal has no Accessibility permission (System Settings > Privacy & Security > Accessibility)")
    exit(2)
}
let settingKeys = ["paused", "includeMine", "notifications", "language", "showMenuBarIcon",
                   "SUEnableAutomaticChecks", "SUAutomaticallyUpdate"]
running()?.terminate()
_ = waitFor(5) { running() == nil }
CFPreferencesAppSynchronize(bundleID as CFString)
let savedSettings = settingKeys.map { CFPreferencesCopyAppValue($0 as CFString, bundleID as CFString) }
let clipboard = NSPasteboard.general.string(forType: .string)
let crashesBefore = crashReports()

var restored = false
func restore() {
    if restored { return }
    restored = true
    running()?.terminate()
    _ = waitFor(5) { running() == nil }
    for (key, value) in zip(settingKeys, savedSettings) {
        CFPreferencesSetAppValue(key as CFString, value, bundleID as CFString)
    }
    CFPreferencesAppSynchronize(bundleID as CFString)
    NSPasteboard.general.clearContents()
    if let clipboard { NSPasteboard.general.setString(clipboard, forType: .string) }
    _ = sh("open '\(appPath)'")
}
atexit { restore() }
// Signal sources fire on the main queue, which the waits in this script keep draining.
let signalSources = [SIGINT, SIGTERM, SIGHUP].map { sig in
    signal(sig, SIG_IGN)
    let s = DispatchSource.makeSignalSource(signal: sig, queue: .main)
    s.setEventHandler { print("\nInterrupted: restoring settings"); restore(); exit(130) }
    s.resume()
    return s
}

_ = sh("open '\(appPath)'")
check("app launches", waitFor(10) { running() != nil })
wait(1.5)
func showPane(_ index: Int, _ name: String) {
    if window() == nil { _ = sh("open '\(appPath)'"); _ = waitFor(5) { window() != nil } }
    if let sidebar = outlines().first, rows(sidebar).count > index { select(sidebar, rows(sidebar)[index]) }
    _ = waitFor(2) { windowTitle().hasPrefix(name) }
}

// MARK: - Menu bar extra
if run("menu") {

check("menu bar extra exists", waitFor(3) { statusItems().count == 1 })
if let item = statusItems().first {
    var pos = CGPoint.zero
    if let v = attr(item, kAXPositionAttribute) { AXValueGetValue(v as! AXValue, .cgPoint, &pos) }
    if let screen = NSScreen.main, let left = screen.auxiliaryTopLeftArea, pos.x < left.maxX {
        print("NOTE  menu bar extra sits at x = \(Int(pos.x)) pt, left of the notch: hidden behind app menus")
    }
    let titles = openMenu(of: item).map(title)
    for expected in ["Transcribe Last 24 Hours", "Paused", "Open WA Transcriber…", "Quit WA Transcriber"] {
        check("menu has \"\(expected)\"", titles.contains(expected), titles.joined(separator: " | "))
    }
    closeMenu(of: item)

    let pausedBefore = pref("paused") as? Bool ?? false
    // While paused, the disabled status line at the top of the menu is also titled "Paused".
    func pausedItem() -> AXUIElement? { openMenu(of: item).last { title($0) == "Paused" && attr($0, kAXEnabledAttribute) as? Bool == true } }
    if let p = pausedItem() { press(p) }
    check("menu Paused toggles the setting", waitFor(2) { (pref("paused") as? Bool ?? false) != pausedBefore })
    if let p = pausedItem() { press(p) }
    check("menu Paused toggles back", waitFor(2) { (pref("paused") as? Bool ?? false) == pausedBefore })
    alive("menu Paused")

    NSPasteboard.general.clearContents()
    if let latest = openMenu(of: item).first(where: { attr($0, kAXEnabledAttribute) as? Bool == true && title($0).isEmpty == false
        && !["Transcribe Last 24 Hours", "Paused", "Open WA Transcriber…", "Quit WA Transcriber",
             "Grant Access to WhatsApp Data…", "Restart WA Transcriber", "Enable Native Notifications…"].contains(title($0)) }) {
        press(latest)
        check("menu latest transcript copies text", waitFor(2) { !(NSPasteboard.general.string(forType: .string) ?? "").isEmpty })
    } else {
        closeMenu(of: item)
        print("SKIP  menu latest transcript (no transcripts)")
    }

    if let b = openMenu(of: item).first(where: { title($0) == "Transcribe Last 24 Hours" }) { press(b) }
    wait(1)
    alive("menu Transcribe Last 24 Hours")

    if let o = openMenu(of: item).first(where: { title($0) == "Open WA Transcriber…" }) { press(o) }
    check("menu Open shows the window", waitFor(3) { window() != nil })
}

}

// MARK: - Window: sidebar panes
if run("panes") {

if window() == nil { _ = sh("open '\(appPath)'") }
check("window opens on reopen", waitFor(5) { window() != nil })
let panes = ["Transcripts", "Statistics", "Settings"]
if let sidebar = outlines().first {
    for (i, name) in panes.enumerated() {
        let r = rows(sidebar)
        guard i < r.count else { check("sidebar row \(name)", false); continue }
        select(sidebar, r[i])
        check("sidebar \(name) sets window title", waitFor(2) { windowTitle().hasPrefix(name) }, "title: \(windowTitle())")
    }
    select(sidebar, rows(sidebar)[0])
    _ = waitFor(2) { windowTitle().hasPrefix("Transcripts") }
}
if let w = window() {
    AXUIElementSetAttributeValue(w, kAXMinimizedAttribute as CFString, kCFBooleanTrue)
    check("window minimizes", waitFor(2) { attr(w, kAXMinimizedAttribute) as? Bool == true })
    _ = sh("open '\(appPath)'")
    check("reopening restores a minimized window", waitFor(3) { attr(w, kAXMinimizedAttribute) as? Bool == false })
}

}

// MARK: - Window: transcripts
if run("transcripts") {
showPane(0, "Transcripts")

func table() -> AXUIElement? { outlines().dropFirst().first }
let total = table().map { rows($0).count } ?? 0
check("transcripts table has rows", total > 0, "\(total) rows")

if let w = window(), let field = all(w, { attr($0, kAXSubroleAttribute) as? String == "AXSearchField" }).first {
    click(field)
    type("zzqqxxnomatch")
    check("search with no match empties the table", waitFor(2) { table().map { rows($0).count } == 0 })
    if let clear = children(field).first(where: { attr($0, kAXDescriptionAttribute) as? String == "cancel" }) { click(clear) }
    else { check("search field has a clear button", false) }
    check("clearing search restores the table", waitFor(4) { table().map { rows($0).count } == total },
          "rows \(table().map { rows($0).count } ?? -1), field \"\(attr(field, kAXValueAttribute) as? String ?? "nil")\"")
} else { check("search field exists", false) }

if let w = window() {
    for popup in all(w, { role($0) == kAXPopUpButtonRole }) {
        let name = title(popup)
        let original = attr(popup, kAXValueAttribute) as? String ?? ""
        let items = openMenu(of: popup)
        guard items.count > 1 else { closeMenu(of: popup); check("toolbar picker \(name) has options", false); continue }
        press(items[1])
        check("toolbar picker \(name) changes value", waitFor(2) { (attr(popup, kAXValueAttribute) as? String ?? "") != original })
        if let back = openMenu(of: popup).first(where: { title($0) == original }) { press(back) }
        check("toolbar picker \(name) restores value", waitFor(2) { (attr(popup, kAXValueAttribute) as? String ?? "") == original })
        alive("toolbar picker \(name)")
    }
}

if let b = button("Transcribe Last 24 Hours") { press(b); wait(1); alive("toolbar Transcribe Last 24 Hours") }
else { check("toolbar Transcribe Last 24 Hours exists", false) }

if let b = button("Transcribe Audio File…") {
    // runModal blocks the app, so the press returns only after the messaging timeout.
    press(b)
    func panelCancel() -> AXUIElement? { window().flatMap { w in all(w) { role($0) == kAXButtonRole && title($0) == "Cancel" }.first } }
    check("toolbar Transcribe Audio File… opens a file panel", waitFor(6) { panelCancel() != nil }, "focused window: \(windowTitle())")
    for _ in 0..<3 where panelCancel() != nil { if let c = panelCancel() { press(c) }; wait(1) }
    check("file panel closes on Cancel", waitFor(3) { windowTitle().hasPrefix("Transcripts") }, "focused window: \(windowTitle())")
    alive("file panel cancel")
} else { check("toolbar Transcribe Audio File… exists", false) }

if let t = table(), let first = rows(t).first {
    select(t, first)
    check("selecting a row shows the detail", waitFor(2) { button("Copy") != nil })
    NSPasteboard.general.clearContents()
    if let copy = button("Copy") { press(copy) }
    check("Copy changes to Copied", waitFor(1) { button("Copied") != nil })
    check("Copy puts text on the clipboard", !(NSPasteboard.general.string(forType: .string) ?? "").isEmpty)
    check("Copied returns to Copy", waitFor(3) { button("Copy") != nil })
    if let play = button("Play"), attr(play, kAXEnabledAttribute) as? Bool == true {
        press(play)
        check("Play changes to Stop", waitFor(2) { button("Stop") != nil })
        if let stop = button("Stop") { press(stop) }
        check("Stop changes to Play", waitFor(2) { button("Play") != nil })
    } else { print("SKIP  Play (audio file missing)") }
    alive("detail buttons")

    var playStarted = false
    if let play = button("Play"), attr(play, kAXEnabledAttribute) as? Bool == true {
        press(play)
        playStarted = waitFor(2) { button("Stop") != nil }
    }
    if let w = window(), let field = all(w, { attr($0, kAXSubroleAttribute) as? String == "AXSearchField" }).first {
        click(field)
        type("zzqqxxnomatch")
        check("search hiding the selected row clears the detail",
              waitFor(2) { button("Copy") == nil && button("Play") == nil && button("Stop") == nil })
        if let clear = children(field).first(where: { attr($0, kAXDescriptionAttribute) as? String == "cancel" }) { click(clear) }
        _ = waitFor(4) { table().map { rows($0).count } == total }
        if playStarted, let t = table(), let first = rows(t).first {
            select(t, first)
            check("hiding the selected row stops playback", waitFor(2) { button("Play") != nil && button("Stop") == nil })
        }
    }
}

}

// MARK: - Window: settings
if run("settings") {

showPane(2, "Settings")
if let w = window() {
    let toggles = all(w) { role($0) == kAXCheckBoxRole }
    check("settings has toggles", !toggles.isEmpty, "\(toggles.count)")
    for t in toggles {
        let name = title(t)
        if name.isEmpty { check("toggle has an accessible label", false); continue }
        if name == "Launch at login" { print("SKIP  Launch at login (changes system login items)"); continue }
        let before = boolValue(t)
        let extras = statusItems().count
        press(t)
        check("toggle \"\(name)\" flips", waitFor(2) { running() != nil && boolValue(t) != before })
        alive("toggle \"\(name)\" on/off")
        if name == "Show menu bar icon" {
            check("menu bar icon follows the toggle", waitFor(2) { statusItems().count != extras }, "\(extras) -> \(statusItems().count)")
        }
        press(t)
        check("toggle \"\(name)\" flips back", waitFor(2) { running() != nil && boolValue(t) == before })
        alive("toggle \"\(name)\" back")
        if name == "Show menu bar icon" {
            check("menu bar icon restored", waitFor(2) { statusItems().count == extras })
        }
    }
    for popup in all(w, { role($0) == kAXPopUpButtonRole }) {
        let name = title(popup)
        let original = attr(popup, kAXValueAttribute) as? String ?? ""
        let items = openMenu(of: popup)
        guard items.count > 1 else { closeMenu(of: popup); continue }
        press(items[1])
        check("settings picker \(name) changes value", waitFor(2) { (attr(popup, kAXValueAttribute) as? String ?? "") != original })
        if let back = openMenu(of: popup).first(where: { title($0) == original }) { press(back) }
        check("settings picker \(name) restores value", waitFor(2) { (attr(popup, kAXValueAttribute) as? String ?? "") == original })
        alive("settings picker \(name)")
    }
}

}

// MARK: - Main menu
if run("mainmenu") {

if let a = appElement(), let bar = attr(a, kAXMenuBarAttribute) {
    let menus = children(bar as! AXUIElement).map(title)
    for expected in ["WA Transcriber", "Edit", "Window"] { check("main menu has \(expected)", menus.contains(expected), menus.joined(separator: " | ")) }
}

}

// MARK: - Teardown

check("no new crash reports", crashReports().subtracting(crashesBefore).isEmpty,
      crashReports().subtracting(crashesBefore).joined(separator: ", "))
restore()
print(failures == 0 ? "\nAll checks passed." : "\n\(failures) check(s) failed.")
exit(failures == 0 ? 0 : 1)
