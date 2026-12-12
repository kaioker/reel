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
- **Linux and Windows** (`Sources/ReelMPV`): `reel-mpv`, which plays through [mpv](https://mpv.io) with Reel's own
  script running inside it. See "How reel-mpv drives mpv" below.

**Why this keeps the versions in step:** a fix to how a playlist is saved or a link is read is made once, in
ReelCore, and every version gets it in the next release. Only screens, playback and system integration are
written per platform.

**Rule of thumb for new code:** if it doesn't need a window, a player or a system service, it belongs in
ReelCore and must build with Foundation alone. Apple-only APIs there go behind `#if canImport(…)` with a fallback
(see `MediaResolver.isMedia` for UTType, and `MediaResolver.get` for streaming downloads).

## How reel-mpv drives mpv

`reel-mpv` starts mpv with **`reel.lua`**, a script built into the `reel-mpv` program (`Sources/ReelMPV/reel.lua`,
embedded with SwiftPM's `embedInCode`, so the download is still one file). The script does what has to happen while
you watch: Reel's keys, the playlist panel, pasting and dropping, and noticing track changes and where you are.
Whenever it needs your playlists or a link read, it runs **`reel-mpv --json <command>`** (`Backend.swift`), which
does that with ReelCore and answers with one line of JSON:

| Command | What it does |
| --- | --- |
| `playlists`, `playlist <id>` | Your saved playlists, and one playlist's tracks |
| `resolve <kind> <source>` | The video behind an X or Bilibili post, just before it plays (those links expire) |
| `add <playlist> <position> <text>` | Reads pasted or dropped text (files, folders, any link Reel reads) and adds it |
| `record <json>` | Where you are: the spot to reopen at, a long video's place, a track's length or that it's live |
| `edit <json>` | Loop, track volume, rename, move, remove; new, renamed or deleted playlists |
| `clipboard` | The clipboard's text, for mpv older than 0.40 |

So every change goes through the same code as the Mac app and lands in the same `.reel` files. What isn't part of a
playlist (where you left off, places in long videos) goes in a small `state.json`: `~/.config/reel/` on Linux,
`%APPDATA%\Reel\` on Windows.

**Why commands rather than mpv's socket (JSON IPC):** on Windows mpv's socket is a named pipe, and Foundation can't
read and write one at the same time without hand-written Win32 code. mpv runs a program the same way on Linux,
Windows and macOS, so there's one path, and it can be tested on a Mac. Each command takes a few milliseconds and runs
only when something happens (plus every 10 seconds while playing, to save the spot).

**Testing:** `scripts/test-mpv.sh` runs the commands, then mpv itself with the script, driven over a test-only control
socket: keys, the panel, paste, drop, switching playlists, reopening where you left off. It needs mpv and ffmpeg
from Homebrew and uses its own test playlists.

## How the versions are built

| | Built by | When | Files on the release |
| --- | --- | --- | --- |
| Mac | `release.sh`, on the Mac | "ship it" | `Reel.zip` plus its two signatures |
| Linux | GitHub Actions (`.github/workflows/other-platforms.yml`) | when `release.sh` publishes the release | `Reel-linux-x86_64.AppImage`, `Reel-linux-aarch64.AppImage`, `reel-mpv-linux-x86_64.tar.gz`, `reel-mpv-linux-aarch64.tar.gz` |
| Windows | the same workflow | the same | `reel-mpv-windows-x86_64.zip` |

The workflow checks out the release's own tag, so all three are built from the same commit. Before attaching
anything it tests each download: the bundled mpv plays a test picture with no screen or speakers, and
`reel-mpv --check` must find the download's own mpv and yt-dlp (the ARM AppImage runs under qemu for this). It
can also be started by hand from the Actions tab ("Run workflow"); then the files are kept as the run's
artifacts instead of being attached to a release.

**mpv and yt-dlp come with the download**, as FFmpeg comes inside Reel.app, in a folder named `mpv` next to
`reel-mpv`. reel-mpv uses mpv from there first (then PATH), and prefers a yt-dlp you installed yourself (you keep
it up to date, and YouTube changes often) over its own. Each bundled file is pinned by release and SHA-256 in the
workflow; `THIRD_PARTY_NOTICES.md` and `licenses/` (shipped in both downloads) cover their licenses.

- **Linux:** `reel-mpv` itself is static (musl), one file that runs on any distribution. The **AppImage** adds a
  portable mpv (pkgforge-dev's "anylinux" build, which carries its own libraries, unpacked inside) and yt-dlp's
  standalone build. The plain `.tar.gz` is `reel-mpv` alone, for people who have mpv. `reel-mpv` can also be built
  on a Mac with `scripts/build-linux.sh` (one-time setup is described at the top of the script); the AppImages
  are only made by the workflow.
- **Windows:** `reel-mpv.exe` plus the Swift and Visual C++ runtime DLLs it needs, and `mpv\` with shinchiro's
  `mpv.exe` (the build mpv's website links to, FFmpeg built in) and `yt-dlp.exe`. Keep the files together.
- Windows can't be built on a Mac (Swift can't target Windows from macOS reliably), so that stays on GitHub.
- The Mac updater only downloads `Reel.zip*`, so the extra files don't affect it.

### Upkeep

The Linux and Windows builds use the same Swift version as the Mac. When Apple's Swift moves to a new version,
update the version and the Linux SDK checksum (both listed on <https://www.swift.org/install/>):

- `SWIFT` and `LINUX_SDK_CHECKSUM`, plus the `swift:<version>-noble` container tag, in `.github/workflows/other-platforms.yml`
- the local toolchain and SDK used by `scripts/build-linux.sh`, which picks them up by version automatically

The workflow's actions are pinned to commit hashes. Update them deliberately, not automatically.

The bundled mpv, yt-dlp and AppImage runtime are pinned too (the `MPV_*`, `YTDLP_*` and `APPIMAGE_RUNTIME_*`
lines at the top of the workflow). yt-dlp is worth moving every release or two, because YouTube breaks old
versions; mpv when a new version comes out. Take the SHA-256 from the file's digest on its GitHub release page,
and update the versions in `THIRD_PARTY_NOTICES.md` to match.

## What `reel-mpv` does today

- **Starts where you left off:** with nothing on the command line it reopens the playlist, track and spot you were
  at, paused, as the Mac app does. `--playlist NAME` plays one of your playlists; files, links and lists play once on
  their own (`reel-mpv clip.mkv "https://x.com/…/status/…" list.m3u`). `--list` and `--print` are still there.
- **Reel's keys:** Space · ← → exactly 10 s · ↑ ↓ or Ctrl+← → previous / next track · Ctrl+↑ ↓ previous / next
  playlist · L loop · S shuffle · M mute · F full screen · [ ] = speed · , . frame step · V subtitles · the wheel
  for volume, Shift+wheel to seek. (Ctrl where the Mac uses ⌘; on a Mac mpv, ⌘ works too.)
- **A playlist panel** (Tab): the playlist's tracks with the playing one, loops, track volumes and skipped tracks
  marked; click or Enter to play, Shift+↑ ↓ to move, Del to remove, F2 to rename a track, Shift+F2 the playlist,
  Ctrl+N for a new playlist. Changes are saved as you make them.
- **Pasting and dropping** (Ctrl+V, or drop on the window): read by ReelCore, so X, Bilibili, YouTube playlists,
  streams and folders work as on the Mac, and added to the playlist (at the row under the pointer when the panel is
  open). Things opened on their own stay out of your playlists.
- **Saving as you go:** where you are, long videos' places, loops, track lengths and live streams, written back to
  the same `.reel` files the Mac app uses.
- **Per track:** its volume level, loop, and title; X and Bilibili looked up just before they play.
- mpv provides the rest: nearly every format, subtitles, hardware decoding, its on-screen controls, a small
  borderless window that stays on top and can be dragged.

What's been checked: everything above except renaming (F2, Shift+F2) and Ctrl+N, on a Mac with mpv 0.42, by
`scripts/test-mpv.sh` (24 checks). **It hasn't yet been used on a real Linux or Windows PC**, and the script is
written for mpv 0.37 and later (Ubuntu 24.04's version) but has only been run on 0.42.

## What's missing compared with the Mac app

**Playlists and the library**
- [ ] Deleting, reordering and searching playlists, sorting tracks, and undo
- [ ] Saving and exporting `.reel` files, and keeping tracks that were opened on their own as a playlist
- [ ] Marking tracks as skipped (they're shown struck through and passed over, but can't be changed yet)

**Controls**
- [ ] Reel's hover controls and gestures (mpv's own on-screen controls are used instead), and hover hotkeys
- [ ] Changing a track's volume (it's applied and shown, but there's no control for it yet) and the cut-black-bars toggle
- [ ] Shuffle and volume aren't remembered between runs

**Window and picture**
- [ ] Black-bar cutting (the logic is in ReelCore; it needs frames from mpv)
- [ ] See-through WebM
- [ ] Resizing that keeps the video's shape, and Reel-style corner snapping

**Fitting into the system**
- [ ] Media keys and Now Playing (MPRIS on Linux, the system media controls on Windows)
- [x] mpv and yt-dlp bundled: a Linux AppImage and the Windows zip need nothing else installed
- [ ] "Open with", file associations, menu entries and an installer on Windows (the AppImage has a menu entry
  and file types, but only once something like AppImageLauncher or Gear Lever adds it)
- [ ] A JavaScript runtime (Deno) for yt-dlp: YouTube still works without one, but yt-dlp warns that some
  formats may be missing and that it will be needed
- [ ] Automatic updates (the Mac's signature check uses Apple's CryptoKit; swift-crypto would replace it)
- [ ] Format conversion off the Mac (it uses the Mac's hardware encoder)

**Known rough edges**
- YouTube depends on yt-dlp, which breaks from time to time until it's updated. The Mac uses YouTube's own embedded player instead.
- Windows downloads aren't code-signed, so SmartScreen warns the first time, much like macOS's "Open Anyway".

## The plan

1. **Reel drives mpv while it plays** — *under way.* Done: the script inside mpv with Reel's keys, the playlist
   panel, paste and drop, and everything saved back through ReelCore (see "How reel-mpv drives mpv"). Next: trying
   it on real Linux and Windows machines, the remaining panel features above, and black-bar cutting (mpv's
   `cropdetect` filter can report the bars; ReelCore's `Letterbox` decides when to cut).
2. **Packaging** — *started.* Done: mpv and yt-dlp bundled (Linux AppImage, Windows zip). Next: an installer
   and file associations on Windows, and signed automatic updates using the same release key as the Mac.
3. **Fully native apps, if wanted.** A GTK window on Linux and a native Windows app, each with mpv built in
   (libmpv). This is the most polished result, but the screens have to be written for each platform.

Each step leaves ReelCore as the one shared core, so playlists, links and fixes stay in step with the Mac.
