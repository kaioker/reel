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
| Mac | `release.sh`, on the Mac | "ship it" | `Reel-Installer.pkg` (for people), `Reel.zip` plus its two signatures (updates and `install.sh`) |
| Linux | GitHub Actions (`.github/workflows/other-platforms.yml`) | when `release.sh` publishes the release | `Reel-linux-x86_64.AppImage`, `Reel-linux-aarch64.AppImage`, `reel-mpv-linux-x86_64.tar.gz`, `reel-mpv-linux-aarch64.tar.gz` |
| Windows | the same workflow | the same | `Reel-Setup-windows-x86_64.exe` (installer), `reel-mpv-windows-x86_64.zip` (portable) |
| Update signatures | `scripts/sign-other-platforms.sh`, on the Mac (release.sh runs it) | once the workflow has attached its files | `.sig` for the two AppImages and the installer |

The workflow checks out the release's own tag, so all three are built from the same commit. Before attaching
anything it tests each download: the bundled mpv decodes a picture with no screen or speakers, and
`reel-mpv --check` must find the download's own mpv and yt-dlp (the ARM AppImage runs under qemu for this). It
can also be started by hand from the Actions tab ("Run workflow"); then the files are kept as the run's
artifacts instead of being attached to a release.

**mpv and yt-dlp come with the download**, as FFmpeg comes inside Reel.app, in a folder named `mpv` next to
`reel-mpv`. reel-mpv uses mpv from there first (then PATH), and prefers a yt-dlp you installed yourself (you keep
it up to date, and YouTube changes often) over its own. Each bundled file is pinned by release and SHA-256 in the
workflow; `THIRD_PARTY_NOTICES.md` and `licenses/` (shipped in both downloads) cover their licenses.

- **Mac:** `scripts/build-mac-installer.sh` wraps the finished Reel.app in `Reel-Installer.pkg` (`packaging/mac`). It
  refuses Intel Macs and macOS before 13 with a reason, installs for everyone or for one person without an
  administrator, and gives the app to the person installing, so Reel can update itself. It isn't registered with
  Apple, so a downloaded copy needs "Open Anyway" once.
- **Linux:** `reel-mpv` itself is static (musl), one file that runs on any distribution. The **AppImage** adds a
  portable mpv (pkgforge-dev's "anylinux" build, which carries its own libraries, unpacked inside) and yt-dlp's
  standalone build. The plain `.tar.gz` is `reel-mpv` alone, for people who have mpv. `reel-mpv` can also be built
  on a Mac with `scripts/build-linux.sh` (one-time setup is described at the top of the script); the AppImages
  are only made by the workflow.
- **Windows:** `Reel.exe` (what you start: a windowed program, so no console window) and `reel-mpv.exe` (the same
  program as a console one, for terminals and for mpv's library calls), the Swift and Visual C++ runtime DLLs, and
  `mpv\` with shinchiro's `mpv.exe` (the build mpv's website links to, FFmpeg built in), `vulkan-1.dll` (mpv
  needs it, and PCs without graphics drivers lack it) and `yt-dlp.exe`. The **installer** (Inno Setup,
  `packaging/reel.iss`) puts these in `%LOCALAPPDATA%\Programs\Reel` for you alone, with no administrator
  password: a Start menu entry, Reel in "Open with" for videos and music, `.reel` playlists with their own icon,
  and an uninstaller. The workflow installs and uninstalls it to check it. The zip is the same files, portable.
- **Linux menus:** `reel-mpv --install` (from the AppImage) adds Reel to your apps menu and "Open with", for you
  alone under `~/.local/share`; `--uninstall` takes it out.
- **Updates:** a release's downloads know their version (the workflow writes it into `Version.swift`). Once a
  day Reel asks GitHub for the latest release; Ctrl+U installs it after checking its `.sig` against the same
  release key the Mac app uses (swift-crypto stands in for CryptoKit). The AppImage replaces itself; an installed
  Windows copy runs the new installer quietly once Reel closes; both then open where you were. The zip and
  `.tar.gz` are pointed at the release page. Builds of your own (and the workflow's non-release runs) don't update.
- The Windows job runs on `windows-2022` on purpose: newer Visual Studio headers need a newer Clang than Swift 6.4
  has, and swift-crypto's C++ then doesn't compile. Try `windows-latest` again when Swift moves.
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
  their own (`reel-mpv clip.mkv "https://x.com/…/status/…" list.m3u`). One Reel at a time: opening files while it's
  open sends them to it.
- **Reel's keys** (Ctrl where the Mac uses ⌘): Space · ← → exactly 10 s · ↑ ↓ or Ctrl+← → track · Ctrl+↑ ↓
  playlist · L loop · S shuffle · M mute · F full screen · [ ] = speed · , . frame step · V subtitles · K skip a
  track · Ctrl+Alt+↑ ↓ 0 track volume · Ctrl+Shift+B black bars · Ctrl+T on top · Ctrl+0 actual size · Ctrl+U update ·
  right-drag sideways to seek, up and down for volume · the wheel for volume.
- **The panel** (Tab, or the on-screen controls' playlist button): tracks with loops, levels and skipped ones
  marked; Enter, Shift+↑ ↓ move, Del remove, F2 rename, Ctrl+F search, Ctrl+Shift+S sort, Ctrl+Z undo (20 steps).
  **Your playlists** (Shift+Tab, or click the name): open, rename, delete, reorder, clear, Ctrl+N new, Ctrl+E export.
- **Adding:** Ctrl+V paste, drop, Ctrl+O the system's file picker, Ctrl+Shift+O type a link or path. Things opened
  on their own play once; Ctrl+S keeps them as a playlist.
- **Black bars** that are part of the picture are cut (mpv's `cropdetect` reports the lit area; a Lua port of
  ReelCore's `LetterboxTracker` rules decides), the window keeps its area, and each track remembers its crop.
- **Remembered:** where you are, long videos' places, loops, levels, crops, volume, shuffle and the bars setting.
- **Windows:** hover hotkeys — with the pointer over Reel while another app is active, Reel's playing keys work on
  Reel (Ctrl+H turns them off). **Linux:** Reel uses X11 through XWayland on Wayland desktops, which is what lets
  it stay on top and open in the corner.
- mpv provides the rest: nearly every format, subtitles, hardware decoding, Reel-style on-screen controls, media
  keys (`--media-controls`), see-through WebM where the system allows it.

What's been checked: `scripts/test-mpv.sh` on a Mac (mpv 0.42) covers the features above; the earlier build was
also used on a real Windows 10 PC with no graphics driver and on Nobara Linux (KDE Plasma, Wayland, software
rendering), which is where the Vulkan DLL, software rendering, XWayland and console fixes came from.

## Still different from the Mac app

- Reel's own HUD and gestures are mpv's on-screen controls, set up to act like them.
- Resizing that keeps the video's shape and Reel-style corner snapping.
- Hover hotkeys on Linux (Wayland doesn't allow them; Windows only).
- Format conversion (the Mac uses its hardware encoder).
- YouTube depends on yt-dlp, which breaks from time to time until it's updated; a JavaScript runtime (Deno) would
  give yt-dlp some formats it warns about.
- Windows downloads aren't code-signed, so SmartScreen warns the first time, much like macOS's "Open Anyway".

## Next, if wanted

**Fully native apps.** A GTK window on Linux and a native Windows app, each with mpv built in (libmpv). This is
the most polished result, but the screens have to be written for each platform.

Each step leaves ReelCore as the one shared core, so playlists, links and fixes stay in step with the Mac.
