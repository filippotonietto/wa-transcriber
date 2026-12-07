<img src="docs/icon.png" width="96" align="right" alt="">

# WA Transcriber

A native macOS menu bar app that **automatically** transcribes WhatsApp Desktop voice messages, **on-device** (Cohere Transcribe 2, 6-bit, on MLX, no cloud).

> Not affiliated with WhatsApp or Meta. It only reads local data on your Mac, read-only, and never sends anything over the network.

When a voice message arrives:
1. WhatsApp downloads it (media auto-download for audio must be on);
2. the app finds it in WhatsApp's local database, opened **read-only**;
3. it transcribes it in a few seconds and shows a `Sender · Group` notification with the text (click to copy);
4. it saves it to a searchable history.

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

## Build from source

Needs the Xcode command line tools (`xcode-select --install`).

```bash
git clone <this repository> wa-transcriber
cd wa-transcriber
./build.sh --install     # build, install to /Applications and launch
```

`./build.sh --release` also packages the app as a zip for a GitHub release.

## Permissions (one-time)

1. **Full Disk Access**, required to read WhatsApp's data: System Settings › Privacy & Security › Full Disk Access › click **+** and add *WA Transcriber*, make sure its switch is on, then choose *Restart WA Transcriber* from the menu. Until it's granted, the icon shows an exclamation mark and the menu offers *Grant Access to WhatsApp Data…*.
2. **Notifications**: allow them when macOS asks, or later in System Settings › Notifications › *WA Transcriber*. Without them the app falls back to AppleScript notifications, which show up as "Script Editor".

On first launch the app also adds itself to **Login Items**; turn that off with *Launch at Login* in the menu.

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
| Recent transcripts | The last 8; click one to copy its full text |
| Transcribe Last 24 Hours | Catches up on voice messages received before launch |
| Transcribe Audio File… | Any audio file (opus, m4a, mp3, wav…), multiple files at once too |
| Open History | HTML page with every transcript and a search box |
| Show Data Folder | Opens the folder with the transcript database, history page and logs |
| Paused / Notifications / Language | Settings (language is auto-detected by default) |
| Include My Own Voice Messages | By default only received messages are transcribed |
| Launch at Login | macOS Login Items (SMAppService) |

## How it works

```
src/main.swift          native app (AppKit): menu bar, WhatsApp DB reader, notifications, login item
worker/worker.py        Python worker (mlx-audio, Cohere Transcribe 2), launched by the app via `uv run`; JSON over stdin/stdout
scripts/make_icon.swift generates the app icon
build.sh                builds the bundle, signs it ad-hoc, and optionally installs or packages it
```

- The app reads `ChatStorage.sqlite`, the Core Data store in WhatsApp's app group container. Voice messages are rows of `ZWAMESSAGE` with `ZMESSAGETYPE = 3`; the audio file is referenced by `ZWAMEDIAITEM.ZMEDIALOCALPATH`. Sender names come from `ZWACHATSESSION.ZPARTNERNAME` for 1:1 chats and from `ZWAGROUPMEMBER` / `ZWAPROFILEPUSHNAME` for groups.
- The database is polled every 3 seconds with a query on new row IDs, which is very cheap. If a voice message arrives before its audio is downloaded, the app keeps retrying for 24 hours.
- WhatsApp itself is never modified. Its database format is internal and may change with an update.
- To test the worker by hand: `uv run worker/worker.py --file audio.opus`
