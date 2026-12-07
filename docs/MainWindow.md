# Main window

> Working document. Captured during design; updated as decisions land.

## Vision

WA Transcriber gets a main window that holds the transcript history, statistics and settings.
The menu bar item is reduced to what must stay visible at all times, and the user can hide it entirely.

## Decisions

### A. Structure

| ID | Decision |
|----|----------|
| A1 | The window is SwiftUI hosted in an `NSWindow` (`NSHostingController`); the menu bar item and the engine stay AppKit. |
| A2 | `src/main.swift` is split into `src/Core.swift` (constants, settings, SQLite, WhatsApp, Store, Worker, Engine, Notifier), `src/App.swift` (AppDelegate, menu bar, `main`) and `src/Window.swift` (SwiftUI views). `swiftc` compiles all three. |
| A3 | Work happens on `feat/main-window`, branched from `main` at `320b29c` (PR #1 merged). Commits follow Conventional Commits. |

### B. Window and menu bar behaviour

| ID | Decision |
|----|----------|
| B1 | While the window is open the app is `.regular` (Dock icon, Cmd-Tab, app menu with Settings… on Cmd-,); when it closes the app returns to `.accessory`. |
| B2 | A "Show menu bar icon" setting removes the status item. The window is reopened by launching the app again (`applicationShouldHandleReopen`). |
| B3 | The menu keeps: status line, error actions (Full Disk Access, restart, enable notifications), the latest transcript only (click to copy), Pause, Transcribe Last 24 Hours, Open WA Transcriber…, Quit. Everything else moves to the window. |

### C. Window contents

| ID | Decision |
|----|----------|
| C1 | Sidebar sections: Transcripts, Statistics, Settings. |
| C1a | Transcripts: searchable table, filter by chat and by date range, detail pane with the full text, copy, playback of the original audio, "Transcribe Audio File…" toolbar button. |
| C1d | Statistics: Swift Charts of minutes transcribed per day, per chat, and languages detected. |
| C1f | Settings: everything removed from the menu (include own messages, notifications, language, launch at login) plus "Show menu bar icon", model name and "Show Data Folder". |
| C2 | `history.html` and "Open History" are removed. |

### D. Data

| ID | Decision |
|----|----------|
| D1 | No engine queue snapshot. The window reads `Store` directly on the main thread (the connection is `SQLITE_OPEN_FULLMUTEX`) and reloads on each `.done` event. |

## Deep dives

### Audio playback

WhatsApp voice messages are Ogg Opus files.
`afinfo` reads them (`File type ID: Oggf`, `opus`, 48 kHz mono), so Core Audio parses the container; whether `AVAudioPlayer` plays them is to be verified in stage 4.

## Open questions

- E1. Behaviour at launch when the menu bar icon is hidden: with no icon and no window the running app is invisible.
  Recommendation: open the window at launch when the icon is hidden, except when launched as a login item.
  Detecting a login-item launch under `SMAppService` is unverified; if it cannot be detected, the window opens at every launch while the icon is hidden.

## Plan

Each stage is one commit. Smoke commands run against the real WhatsApp database and the real transcript store (2 transcripts as of `320b29c`; "Transcribe Last 24 Hours" adds more before stage 5).
UI smoke is checked by screenshot of the installed app.

### Stage 1 — refactor: split main.swift
- `src/main.swift` → `src/Core.swift`, `src/App.swift`
- `build.sh`

**Budget**: these files; pure move, ±0 lines of logic.
**Smoke**: `./build.sh --install`; `app.log` shows "App started" and "Engine started"; the menu opens and lists the latest transcripts.

### Stage 2 — feat(window): window shell and activation policy
- `src/Window.swift` (new): `NavigationSplitView` with three empty sections
- `src/App.swift`: window controller, policy switch on open and close, app main menu (App, Edit, Window), "Open WA Transcriber…", `applicationShouldHandleReopen`
- `build.sh`: `-framework SwiftUI`

**Budget**: about +150 lines.
**Smoke**: open from the menu: window and Dock icon appear; Cmd-Tab reaches it; closing removes the Dock icon; `open -a "WA Transcriber"` while running reopens the window.

### Stage 3 — feat(window): settings and slim menu
- `src/Window.swift`: Settings section
- `src/App.swift`: menu reduced to B3; status item visibility from the setting; E1 launch behaviour
- `src/Core.swift`: `showMenuBarIcon` setting

**Budget**: about +120 / −60 lines.
**Smoke**: each setting toggles the same `UserDefaults` key as before (`defaults read app.wa-transcriber`); hiding the icon removes it; relaunching shows the window; Cmd-, opens Settings.

### Stage 4 — feat(window): transcripts view
- `src/Window.swift`: table, search, chat and date filters, detail, copy, playback, "Transcribe Audio File…"
- `src/Core.swift`: `Store` query returning chat, sender, path and language; `writeHistoryHTML` and `K.historyHTML` removed
- `src/App.swift`: reload on `.done`; "Open History" removed

**Budget**: about +200 / −40 lines.
**Smoke**: the table row count equals `sqlite3 transcripts.sqlite "select count(*) from transcripts"`; a search filters rows; an Ogg Opus voice message plays; a new transcript appears without reopening the window.

### Stage 5 — feat(window): statistics
- `src/Window.swift`: Swift Charts per day, per chat, per language
- `build.sh`: `-framework Charts` if needed

**Budget**: about +100 lines.
**Smoke**: chart totals equal `sqlite3 transcripts.sqlite "select chat, sum(duration) from transcripts group by chat"`.

### Stage 6 — docs: README
- `README.md`

**Smoke**: none.

## Risk register

- With `.accessory` there is no main menu; text fields in the window get no Cmd-C or Cmd-V without an Edit menu (stage 2).
- `NSWindow.isReleasedWhenClosed` must be false, or reopening after close crashes (stage 2).
- `AVAudioPlayer` support for Ogg Opus is unverified; the fallback is `AVPlayer` (stage 4).
- Hidden icon plus launch at login leaves the app invisible until relaunched (E1).

## Not in scope

Activity or queue view, re-transcription, log viewer, export.
