# Reel on Linux and Windows

Reel started as a Mac app. It now has an early Linux and Windows version, `reel-mpv`, built from the same code. This
page covers how the versions share that code, how they're built, what the Linux and Windows version can and can't
do yet, and the plan for closing the gap.

## One core, a shell for each platform

Everything that isn't tied to a platform lives in one library, **ReelCore** (`Sources/ReelCore`). It's written
against Swift's standard library and Foundation only, so the same files build for macOS, Linux and Windows:

| ReelCore file | What it does |
| --- | --- |
| `Models.swift` | Tracks, playlists, the library on disk, the `.reel` format, settings |
| `MediaResolver.swift` and its `+YouTube`, `+X`, `+Bilibili`, `+Lists` extensions | Turning files, links and pasted text into tracks: YouTube, X, Bilibili, streams, M3U/PLS lists |
| `MediaResolver+Convert.swift` | Converting formats with ffmpeg (currently uses the Mac's hardware encoder) |
| `Letterbox.swift` | Finding black bars in frames and deciding when to cut them |
| `TrackLevel.swift` | Per-track volume math and labels |
| `Subprocess.swift`, `Locked.swift` | Running helper programs (ffmpeg, yt-dlp) safely, sharing state between threads |
| `TestEnv.swift` | Test and debug switches |

Each platform adds a thin shell on top:

- **Mac app** (`Sources/Reel`): AppKit windows, AVFoundation and WebKit playback, the in-app FFmpeg decoder,
  the playlist panel, gestures, hover hotkeys, Now Playing and the updater. It re-exports ReelCore, so app code
  uses it as if it were part of the app. Mac-only extensions of shared types live here too:
  `Letterbox+Frames.swift` (reading macOS video frames), `TrackLevel+Mac.swift` (macOS's audio tap),
  `ReelFileType.swift` (the `.reel` file type) and the hover-hotkeys setting.
- **Linux and Windows** (`Sources/ReelMPV`): `reel-mpv`, a command-line player that uses ReelCore to work out
  what to play and hands playback to [mpv](https://mpv.io).

**Why this keeps the versions in step:** a fix to how a playlist is saved or a link is read is made once, in
ReelCore, and every version gets it in the next release. Only screens, playback and system integration are
written per platform.

**Rule of thumb for new code:** if it doesn't need a window, a player or a system service, it belongs in
ReelCore and must build with Foundation alone. Apple-only APIs there go behind `#if canImport(…)` with a fallback
(see `MediaResolver.isMedia` for UTType, and `MediaResolver.get` for streaming downloads).

## How the versions are built

| | Built by | When | Files on the release |
| --- | --- | --- | --- |
| Mac | `release.sh`, on the Mac | "ship it" | `Reel.zip` plus its two signatures |
| Linux | GitHub Actions (`.github/workflows/other-platforms.yml`) | when `release.sh` publishes the release | `reel-mpv-linux-x86_64.tar.gz`, `reel-mpv-linux-aarch64.tar.gz` |
| Windows | the same workflow | the same | `reel-mpv-windows-x86_64.zip` |

The workflow checks out the release's own tag, so all three are built from the same commit. It runs each build
once (`--help`, `--list`) before attaching it, and can also be started by hand from the Actions tab ("Run
workflow"); then the files are kept as the run's artifacts instead of being attached to a release.

- **Linux** builds are static (musl), single files that run on any distribution with nothing else installed.
  They can also be built on a Mac with `scripts/build-linux.sh` (one-time setup is described at the top of the script).
- **Windows** builds are `reel-mpv.exe` plus the Swift and Visual C++ runtime DLLs it needs. Keep the files together.
- The Mac updater only downloads `Reel.zip*`, so the extra files don't affect it.

### Upkeep

The Linux and Windows builds use the same Swift version as the Mac. When Apple's Swift moves to a new version,
update the version and the Linux SDK checksum (both listed on <https://www.swift.org/install/>):

- `SWIFT` and `LINUX_SDK_CHECKSUM`, plus the `swift:<version>-noble` container tag, in `.github/workflows/other-platforms.yml`
- the local toolchain and SDK used by `scripts/build-linux.sh`, which picks them up by version automatically

The workflow's actions are pinned to commit hashes. Update them deliberately, not automatically.

## What `reel-mpv` does today

- Plays files, links and lists, in order: `reel-mpv clip.mkv "https://x.com/…/status/…" list.m3u`
- Plays one of your playlists by name (`--playlist NAME`), lists them (`--list`), or shows what would play (`--print`)
- Reads the same links the Mac app does: YouTube (through mpv and yt-dlp), X, Bilibili, streams, M3U/PLS
- Keeps each track's volume level and loop setting
- Opens a small borderless window that stays on top. mpv provides the rest: nearly every format, subtitles,
  hardware decoding, keyboard seeking and volume, dragging the window

What's been checked: it builds on GitHub for all three targets without errors, and on GitHub's Linux and Windows
machines it starts, reads the library and lists playlists. Resolving X, YouTube, files and playlists was checked
on a Mac. **It hasn't yet been used to play video on a real Linux or Windows PC.**

## What's missing compared with the Mac app

**Playlists and the library**
- [ ] A playlist panel: create, rename, reorder, search, sort and delete playlists and tracks
- [ ] Saving and exporting `.reel` files
- [ ] Writing back: resume positions, the last track played, track volume and loop changes

**Adding things**
- [ ] Pasting links
- [ ] Drag and drop that goes through Reel's link handling (mpv's own drop handling skips it, so dropped X or Bilibili links don't work)

**Controls**
- [ ] Reel's hover controls, gestures and hover hotkeys
- [ ] Reel's keyboard shortcuts (mpv's own keys work instead)
- [ ] The track volume menu and the cut-black-bars toggle

**Window and picture**
- [ ] Black-bar cutting (the logic is in ReelCore; it needs frames from mpv)
- [ ] See-through WebM
- [ ] Resizing that keeps the video's shape, and Reel-style corner snapping

**Fitting into the system**
- [ ] Media keys and Now Playing (MPRIS on Linux, the system media controls on Windows)
- [ ] "Open with", file associations, menu entries and an installer (AppImage or Flatpak on Linux, an installer on Windows)
- [ ] mpv bundled in the Windows download (today people have to install it themselves)
- [ ] Automatic updates (the Mac's signature check uses Apple's CryptoKit; swift-crypto would replace it)
- [ ] Format conversion off the Mac (it uses the Mac's hardware encoder)

**Known rough edges**
- YouTube depends on yt-dlp, which breaks from time to time until it's updated. The Mac uses YouTube's own embedded player instead.
- Windows downloads aren't code-signed, so SmartScreen warns the first time, much like macOS's "Open Anyway".

## The plan

1. **Reel drives mpv while it plays.** mpv can be controlled over a local connection (its JSON IPC). `reel-mpv`
   stays running beside it so ReelCore stays in charge: it saves positions and track changes, handles adds and
   pastes, and can feed frames to the black-bar tracker. A small mpv script draws Reel's controls and playlist
   panel inside the video window. One piece of code serves both Linux and Windows, and gets most of the way to
   feeling like Reel.
2. **Packaging.** mpv bundled on Windows, an AppImage or Flatpak on Linux, file associations, and signed
   automatic updates using the same release key as the Mac.
3. **Fully native apps, if wanted.** A GTK window on Linux and a native Windows app, each with mpv built in
   (libmpv). This is the most polished result, but the screens have to be written for each platform.

Each step leaves ReelCore as the one shared core, so playlists, links and fixes stay in step with the Mac.
