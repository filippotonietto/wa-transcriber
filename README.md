<img src="docs/icon.png" width="96" align="right" alt="">

# WA Transcriber

A native macOS app that lives in the menu bar and **automatically** transcribes WhatsApp Desktop voice messages, **on-device** (Cohere Transcribe 2, 6-bit, on MLX, no cloud).

> Not affiliated with WhatsApp or Meta. It only reads local data on your Mac, read-only, and your voice messages and transcripts never leave it. The only network traffic is the one-time model download and the update check.

When a voice message arrives:
1. WhatsApp downloads it (media auto-download for audio must be on);
2. the app finds it in WhatsApp's local database, opened **read-only**;
3. it transcribes it in a few seconds and shows a `Sender · Group` notification with the text (click to copy);
4. it saves it to a history you can search, filter and play back in the app window.

## Requirements

- macOS 14 or later on Apple Silicon
- [WhatsApp for Mac](https://www.whatsapp.com/download), with automatic download of audio enabled
- [Homebrew](https://brew.sh) with `uv` and `ffmpeg`:
  ```bash
  brew install uv ffmpeg
  ```
- A few GB of free disk space: the model (2 GB) is downloaded automatically the first time the app starts, so the first transcription takes a while.

## Install from a release

1. Download `WA-Transcriber-<version>.zip` from the [Releases](../../releases) page, unzip it and move **WA Transcriber** to **Applications**.
2. Open it. The app is not notarized by Apple, so macOS blocks it the first time: go to System Settings › Privacy & Security, scroll down and click **Open Anyway** next to the "WA Transcriber" message, then confirm.
3. Grant the permissions below.

From then on the app updates itself (see [Updates](#updates)).

## Updates

The app checks for updates once a day through [Sparkle](https://sparkle-project.org): it reads `appcast.xml` from this repository's latest GitHub release and offers the new version with its release notes. Every update is verified against the EdDSA public key built into the app before it is extracted, and Full Disk Access carries over (see the note under Permissions).

- If a check finds an update while the app is in the background, it shows a notification and the menu gets *Install Update…*.
- Settings › Updates turns the daily check on or off, can download and install updates without asking, and has *Check for Updates…* (also in the app menu).
- The check downloads one small file from GitHub; nothing about you or your transcripts is sent.

## Build from source

Needs Xcode: SwiftUI's macros are not part of the command line tools. `build.sh` finds Xcode on its own even when `xcode-select` points to the command line tools. The first build downloads Sparkle into `.cache/` and checks it against a pinned checksum.

```bash
git clone <this repository> wa-transcriber
cd wa-transcriber
./build.sh --install     # build, install to /Applications and launch
```

A local build takes its version from the latest `v*` tag; `VERSION=1.2.3 ./build.sh` overrides it.

## Releasing

Releases are automatic. Pull requests are squash-merged, so each commit on `main` carries its PR title, and on every push to `main` the Release workflow uses [`scripts/next-version.sh`](scripts/next-version.sh) to decide whether a release is due:

| PR title | Release |
|---|---|
| `feat!: …`, `fix!: …`, or `BREAKING CHANGE` in the description | major |
| `feat: …` | minor |
| `fix: …`, `perf: …` | patch |
| anything else (`docs:`, `chore:`, `ci:`, `refactor:`, …) | none |

The workflow builds the app with that version, signs the update with the `SPARKLE_PRIVATE_KEY` repository secret, and publishes a GitHub release with the zip, `appcast.xml` and notes listing the merged PRs. Installed apps pick it up at their next check. *Build* compiles every pull request.

The private key also lives in the maintainer's login Keychain (Sparkle account `wa-transcriber`). If it is lost, installed apps can no longer verify updates and have to be updated by hand once with a build carrying a new public key.

## Permissions (one-time)

1. **Full Disk Access**, required to read WhatsApp's data: System Settings › Privacy & Security › Full Disk Access › click **+** and add *WA Transcriber*, make sure its switch is on, then choose *Restart WA Transcriber* from the menu (*Full Disk Access Settings…* in the window's Settings opens the same pane). Until it's granted, the icon shows an exclamation mark and the menu offers *Grant Access to WhatsApp Data…*.
2. **Notifications**: allow them when macOS asks, or later in System Settings › Notifications › *WA Transcriber*. Without them the app falls back to AppleScript notifications, which show up as "Script Editor".

On first launch the app also adds itself to **Login Items**; turn that off with *Launch at login* in Settings.

> The app is signed ad-hoc with a designated requirement pinned to its bundle identifier, so Full Disk Access survives updates and rebuilds. If access is ever denied even though the switch is on, remove *WA Transcriber* from the list with **–** and add it again with **+**: toggling the switch alone keeps the old requirement.

## Menu bar icon

A monochrome symbol (SF Symbol `waveform`) that adapts to light and dark mode:
- **still waveform**: listening;
- **animated waveform**: transcribing;
- **slashed waveform**: paused;
- **waveform with !**: something's wrong (usually a missing permission).

## Menu

| Item | What it does |
|---|---|
| Status line | What the app is doing, plus fixes when a permission is missing |
| Latest transcript | Click it to copy its full text |
| Transcribe Last 24 Hours | Catches up on voice messages received before launch |
| Paused | Stops watching for new voice messages |
| Install Update… | Shown when a background check found an update |
| Open WA Transcriber… | Opens the main window |

## Window

While the window is open the app has a Dock icon and an app menu (Settings… is Cmd-,); closing it returns the app to the menu bar.

- **Transcripts**: every transcript in a table, with search, filters by chat and period, the full text, *Copy*, *Play* for the original audio, and toolbar buttons for *Transcribe Last 24 Hours* and *Transcribe Audio File…* (any audio file, several at once).
- **Statistics**: totals, minutes transcribed per day over the last 30 days, and minutes per chat.
- **Settings**: Paused, Include my own voice messages, Language (auto-detected by default), the model in use, Notifications, Show menu bar icon, Launch at login, Updates, Show Data Folder.

With *Show menu bar icon* off, the app keeps running without an icon; open *WA Transcriber* again from Spotlight or Finder to show the window, which also opens at every launch.

## How it works

```
src/Core.swift          WhatsApp DB reader, transcript store, worker process, engine, notifications
src/main.swift          menu bar app (AppKit), app menu, start-up
src/Window.swift        main window (SwiftUI): transcripts, statistics, settings
src/Updater.swift       auto-update (Sparkle)
worker/worker.py        Python worker (mlx-audio, Cohere Transcribe 2), launched by the app via `uv run`; JSON over stdin/stdout
scripts/make_icon.swift generates the app icon
scripts/next-version.sh next release version from the commit titles since the last tag
build.sh                builds the bundle with Sparkle, signs it ad-hoc, and optionally installs or packages it
.github/workflows/      Build (every pull request) and Release (every push to main)
```

- The app reads `ChatStorage.sqlite`, the Core Data store in WhatsApp's app group container. Voice messages are rows of `ZWAMESSAGE` with `ZMESSAGETYPE = 3`; the audio file is referenced by `ZWAMEDIAITEM.ZMEDIALOCALPATH`. Sender names come from `ZWACHATSESSION.ZPARTNERNAME` for 1:1 chats and from `ZWAGROUPMEMBER` / `ZWAPROFILEPUSHNAME` for groups.
- The database is polled every 3 seconds with a query on new row IDs, which is very cheap. If a voice message arrives before its audio is downloaded, the app keeps retrying for 24 hours.
- WhatsApp itself is never modified. Its database format is internal and may change with an update.
- To test the worker by hand: `uv run worker/worker.py --file audio.opus`
