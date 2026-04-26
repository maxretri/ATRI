# ATRI

A minimal macOS music player built with SwiftUI. Local library, playlists, favorites, frequency shifting, and an ASCII visualizer — no accounts, no streaming, no internet.

![macOS 14+](https://img.shields.io/badge/macOS-14%2B-black) ![Swift 5.9+](https://img.shields.io/badge/Swift-5.9%2B-orange) ![License: MIT](https://img.shields.io/badge/License-MIT-blue)

---

## Download

**[⬇ ATRI-1.0.0.zip](https://github.com/maxretri/ATRI/releases/download/v1.0.0/ATRI-1.0.0.zip)** — macOS 14+, 303 KB

1. Unzip and drag **ATRI.app** to your Applications folder
2. First launch: **right-click → Open** (one-time Gatekeeper prompt, app is unsigned)

---

## Features

- **Local library** — point ATRI at any folder (mp3, flac, aac, wav, m4a, ogg)
- **Playlists** — create, delete, drag tracks in
- **Favorites** — heart any track; filter to favorites view
- **Frequency shifting** — shift playback to 432 Hz, 528 Hz, or any value 100–1000 Hz
- **ASCII visualizer** — real-time FFT in bars, sparse, or dense style
- **Sort** by name, artist, duration, or folder
- **Shuffle & repeat** — off / all / one
- **Remembers last folder** — reopens your library on launch
- **Keyboard shortcuts** — space, n/p, arrows, f, s, ⌘O, ⌘,

## Requirements

- macOS 14 Sonoma or later
- Xcode 15 or later (to build from source)

## Install

### Build from source

```bash
git clone https://github.com/maxtri/ATRI.git
cd ATRI
open ATRI.xcodeproj
```

Select your Mac as the run destination and press **⌘R**.

No dependencies, no package manager. Pure SwiftUI + AVFoundation.

## Usage

1. Launch ATRI
2. Press **Open** (or ⌘O) and pick a music folder
3. Double-click any track to play
4. Drag tracks onto a playlist in the sidebar to add them
5. Open **Settings** (⌘,) to change playback frequency or visualizer style

## Keyboard shortcuts

| Key | Action |
|-----|--------|
| Space | Play / Pause |
| N | Next track |
| P | Previous track |
| ← / → | Seek ±5 seconds |
| ↑ / ↓ | Volume ±5% |
| F | Toggle favorite |
| S | Toggle shuffle |
| ⌘O | Open folder |
| ⌘K | New playlist |
| ⌘, | Settings |

## License

MIT
