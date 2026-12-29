<div align="center">

<img src="docs/icon-256.png" width="128" height="128" alt="Reel icon">

# Reel

**A tiny, always-on-top video player for macOS.**<br>
Playlists, YouTube, transparent video and Liquid Glass, in a window that gets out of your way.

[![Latest release](https://img.shields.io/github/v/release/kaioker/reel?label=latest&color=8a4fd8)](https://github.com/kaioker/reel/releases/latest)
![macOS 13+](https://img.shields.io/badge/macOS-13%2B-555)
![Apple Silicon](https://img.shields.io/badge/Apple%20Silicon-arm64-555)
[![Downloads](https://img.shields.io/github/downloads/kaioker/reel/total?color=d9366b)](https://github.com/kaioker/reel/releases)

### [⬇&nbsp; Download Reel for Mac](https://github.com/kaioker/reel/releases/latest/download/Reel.zip)

**[kaioker.github.io/reel](https://kaioker.github.io/reel/)**

<sub>Free · ~10 MB · nothing else to install · updates itself</sub>

<br>

<img src="docs/screenshot-playlist.png" alt="Reel playing a video with its playlist open" width="900">

</div>

## Why Reel

Most players want to be the main window. Reel is built to sit in a corner while you do something else.

- **All video, no chrome.** The picture fills the whole window, title bar included. Controls appear only while the mouse moves.
- **Shrinks small, stays put.** Resize it far smaller than most players. It keeps the video's shape, and parked in a screen corner it stays there when the next video is a different shape.
- **No black bars.** When a video has black bars in its picture (a wide film stored in a 16:9 frame, a phone video with bars down the sides), Reel spots them as it plays, cuts them, and reshapes the window to what's left. It works for files, links and YouTube, and is remembered for each track. If something appears where the bars were (a subtitle, a scene in a taller shape) they come straight back. View → Cut Black Bars (⇧⌘B) turns it off.
- **Always on top** by default (⌘T to turn off), so it never slides behind your other apps.
- **Hotkeys while hovering.** Optionally, Reel's keys work with the mouse over it even while you're typing in another app. macOS takes that permission away whenever Reel is updated, so after an update Reel clears the old entry and asks once: switch Reel back on in Accessibility, and it works again straight away.
- **Picks up where you left off.** Reopen Reel and it's on the same track at the same spot, paused.

<div align="center">
<img src="docs/screenshot-player.png" alt="Reel as a small floating window" width="420">
</div>

## Plays almost anything

| Source | Notes |
|---|---|
| **Files** | Video and audio files, whole folders. Audio-only tracks show a waveform. |
| **Links** | Direct video and audio links |
| **Live streams** | HLS (`.m3u8`), DASH (`.mpd`), RTSP cameras, RTMP, UDP and RTP multicast, MPEG-TS and MJPEG over HTTP, internet radio. A red **LIVE** tag shows while one plays; pausing and playing again rejoins it live, and a dropped connection reconnects by itself. |
| **Channel and radio lists** | `.m3u` / `.m3u8` lists (IPTV channel lists, Winamp-style playlists) and `.pls` radio lists, as files or links: each entry becomes a track, named from the list |
| **YouTube** | Videos and whole playlists (Reel asks: play without saving, save as a new playlist, add the videos to the one you're viewing, or only this video) |
| **Bilibili** | Videos |
| **X (Twitter)** | Videos and GIFs in public posts: paste or drop the post's link (`x.com`, `twitter.com` or a `t.co` short link). A post with several videos adds them all; GIFs loop. |
| **WebM, including transparent** | See-through video floats over your desktop, with glass behind it only while the playlist or window buttons show |
| **Unusual formats** | Anything macOS can't decode plays through Reel's built-in FFmpeg decoder, using the Mac's video hardware where it can. No conversion and no extra installs. |

### Watching

- **Subtitles,** off until you pick some: `.srt`, `.vtt` and `.ass` files named like the video, subtitles inside MKV
  and MP4 files (including picture subtitles from Blu-ray and DVD rips) and YouTube's captions, all in
  Playback → Subtitles. Reel remembers your choice for each track. Drop a subtitle file on the video to use it.
- **Audio tracks:** switch language or commentary in files that have more than one.
- **Speed** from ¼× to 2× with pitch kept natural, and **frame-by-frame** stepping.
- **Long videos pick up where you stopped,** even after playing other things in between.
- **AirPlay** to a TV or speakers, from either right-click menu.

Drop something on the video to play it right away, or on the playlist to add it at that spot. Dragging over the
video opens the playlist so you can. ⌘V works the same way, going wherever the pointer is. Anything playing that isn't
in a playlist gets an **Add** button, so you can keep it. File → Open Location… (⇧⌘O) takes a typed or pasted link,
such as a camera's `rtsp://` address.

Reel can also be your **default video and music player** (Reel → Default Video Player / Default Music Player), so
double-clicking a file in Finder opens it in Reel.

## Playlists

<div align="center">
<img src="docs/screenshot-playlists.png" alt="All playlists, shown beside the video" width="620">
</div>

- A collapsible playlist slides out beside the video (⌘P, or the blue dot next to the window buttons). Opening it
  always shows what's playing.
- As many playlists as you like. Click the playlist's name, or swipe sideways with two fingers, to slide over to
  all of them. Picking one shows it without interrupting what's playing. ⌘↑ / ⌘↓ switch from the keyboard.
- Right-click a playlist to rename, export, show in Finder, clear or delete it. Drag to reorder.
- Each playlist is saved as a `.reel` file in `~/Library/Application Support/Reel/Playlists`, easy to back up or copy.
- **Shuffle**, per-track loop, play next, rename, and **skip**: struck-through tracks stay in the list, but playback
  passes over them. Playlists play through and round to the top; loop a track with L.
- **Track volume:** level a loud (or quiet) track against the rest of an album, from −24 to +12 dB on top of Reel's
  volume. Pick a level from the speaker icon in a track's right-click (for every selected track), or nudge the playing
  one with ⌥⌘↑ / ⌥⌘↓. The row shows it, it's kept in exported `.reel` files, and Reel's volume stays the one control
  for everything. Turned up past full volume, a track is amplified with a soft limit so peaks don't clip (HLS streams,
  AirPlay and YouTube stop at full volume).
- **Search** as you type, and **sort** by title or length (⌘Z undoes it).
- **Stop after this track**, from the Playback menu.
- **Share playlists as `.reel` files.** Export one and send it to a friend. Double-clicking it plays it straight away
  without adding it to their playlists; they click **Save** if they want to keep it. Dropping one on Reel asks
  whether to play it without saving, save it, or add its items to the playlist you're viewing.

## Controls

| Input | Action |
|---|---|
| Click the video | Play / pause, and brings Reel forward |
| Double-click | Full screen |
| Space | Play / pause |
| ← → | Back / forward 10 seconds |
| ↑ ↓ or ⌘← ⌘→ | Previous / next track |
| ⌘↑ ⌘↓ | Previous / next playlist |
| L · S · M · F | Loop track · shuffle · mute · full screen |
| [ · ] · = | Slower · faster · normal speed (¼× to 2×) |
| , · . | One frame back · forward |
| V | Subtitles on / off |
| ⌥⌘↑ ⌥⌘↓ | Playing track louder / quieter by 1 dB (its own level, on top of Reel's volume) |
| Right-drag ← → / ↑ ↓ | Seek / volume (or two-finger swipe; mouse wheel is volume) |
| Right-click | Quick menu. The video and a playlist track share the same track icons (play, loop, shuffle, skip, rename, Finder, AirPlay); then the video adds speed / audio / subtitles, on top, playlist, add, paste, full screen |
| Two-finger swipe ← → on the playlist | Slide between the playlist and all playlists |
| ⌘V | Paste links or files where the pointer is: into the playlist, or onto the video to play now |
| ⇧⌘O | Open Location: type or paste a link to a video or stream |
| ⌘F | Search the playlist |
| ⌘P · ⌘T · ⌘0 | Playlist · always on top · actual size |
| ⇧⌘B | Cut black bars in the picture, on / off |
| Headset, AirPods, ⏯ ⏭ ⏮ keys | Play / pause, next and previous track; Reel shows in Control Center's Now Playing |

The full list is in **Help → Reel Help** (⌘?).

## Install

1. [Download the installer](https://github.com/kaioker/reel/releases/latest/download/Reel-Installer.pkg) and open it.
2. macOS says it can't verify it, because Reel isn't registered with Apple. Click **Done** (not Move to Trash).
3. Go to **System Settings → Privacy & Security**, scroll down, and click **Open Anyway** next to
   Reel-Installer.pkg.
4. Follow the installer. **Install for me only** needs no administrator password. Reel then opens without a warning.

Or install from Terminal, where macOS doesn't ask at all:

```sh
curl -fsSL https://raw.githubusercontent.com/kaioker/reel/main/install.sh | zsh
```

Prefer to do it by hand? [Reel.zip](https://github.com/kaioker/reel/releases/latest/download/Reel.zip) has the app
by itself: drag it into **Applications**, then allow it in Privacy & Security the same way.

**Requirements:** a Mac with Apple Silicon (M1 or later) running macOS 13 Ventura or later.
Liquid Glass styling appears on macOS 26 Tahoe; earlier versions get a frosted look instead.

### Linux and Windows (early)

Reel's playlists, `.reel` files and link handling (YouTube, X, Bilibili, streams, M3U/PLS lists) live in one
shared library, `ReelCore`, that the Mac app is built on. `reel-mpv` uses the same library on Linux and Windows,
with [mpv](https://mpv.io) doing the playing in a small borderless window that stays on top, Reel's keys and a
playlist panel (Tab). It's early: it doesn't have everything the Mac app has, and it hasn't been tried much on
real Linux and Windows machines. [PLATFORMS.md](PLATFORMS.md) has what's shared, how each
version is built, what's still missing and the plan.

Every release includes it, built from the same code as the Mac app:

- **Linux:** [Intel/AMD](https://github.com/kaioker/reel/releases/latest/download/Reel-linux-x86_64.AppImage) ·
  [ARM](https://github.com/kaioker/reel/releases/latest/download/Reel-linux-aarch64.AppImage). One AppImage that
  runs on any distribution, with mpv and yt-dlp inside: make it executable (`chmod +x Reel-linux-*.AppImage`)
  and run it. (AppImages need FUSE, which most desktops have; without it, run it with `--appimage-extract-and-run`.)
  `--install` adds Reel to your apps menu.
  If you already have mpv, `reel-mpv-linux-*.tar.gz` on the release is reel-mpv alone.
- **Windows:** [installer, 64-bit](https://github.com/kaioker/reel/releases/latest/download/Reel-Setup-windows-x86_64.exe),
  with mpv and yt-dlp inside and no administrator password needed. SmartScreen warns the first time: click
  **More info**, then **Run anyway**. There's also a
  [zip](https://github.com/kaioker/reel/releases/latest/download/reel-mpv-windows-x86_64.zip) to run without installing.

Nothing else needs installing. If you have your own yt-dlp it uses that instead, so YouTube keeps working as
you update it; `reel-mpv --check` shows which mpv and yt-dlp it's using.

```sh
reel-mpv                                                 # carry on where you left off
reel-mpv "https://x.com/…/status/…" ~/Videos/clip.mkv   # play these
reel-mpv --playlist "Dance Night"                        # play one of your playlists
reel-mpv --list                                          # show your playlists
```

To build it yourself: `swift build -c release --product reel-mpv`. On a Mac, `scripts/build-linux.sh` builds
the Linux versions (see the script for the one-time setup).

### Updates

Reel checks for a new version each time it starts and offers to install it. It updates in place and comes
back on the same track and spot. You can also check any time with **Reel → Check for Updates…**

## Privacy

Reel has no accounts, ads, analytics or crash reporting, and sends nothing about you anywhere.

**What goes online.** Only what you ask for, plus the update check:
- the links you play, paste or drop (videos, streams, `.m3u` / `.pls` lists), fetched straight from those sites;
- YouTube videos play in YouTube's own embedded player, which works under YouTube's terms and cookies; Bilibili
  links ask Bilibili's servers for the video; links to posts on X ask X's public embed service where the
  post's video is (no account involved); YouTube playlists can use `yt-dlp` if you have it installed;
- when Reel starts, it asks GitHub for the newest release (nothing about you is sent), and an update you accept
  is downloaded from GitHub and checked against Reel's release key before it's installed.

**What stays on your Mac.**
- Playlists: `~/Library/Application Support/Reel/Playlists` (one `.reel` file each).
- Settings, where each long video was left, and your subtitle choice per video: Reel's preferences
  (`app.reel.player`).
- Copies Reel made of videos macOS couldn't play: `~/Library/Caches/Reel` (safe to delete).
- A log of installed updates: `~/Library/Logs/Reel/update.log`.

**Sharing playlists.** An exported `.reel` file lists each item's name and link. Files in your home folder are
written as `~/…`, so your account name isn't in it (they open for someone with the same folders). If any links
carry a password — a camera's address, a TV service's link — Reel asks before exporting, and can leave them out.

<details>
<summary><b>Build from source</b></summary>

<br>

Needs the Swift toolchain (Xcode or the Command Line Tools); nothing else to install. The first build downloads
the official FFmpeg and libvpx sources and builds them for macOS 13 and later (cached; rebuilt only when their
versions or options change).

```sh
./build.sh            # builds Reel.app here
./build.sh --install  # …and copies it to /Applications
./release.sh          # runs every test, then builds and publishes a new GitHub release
scripts/test.sh       # unit tests, then scenarios that drive the real app (add --tsan for Thread Sanitizer)
scripts/benchmark.sh  # CPU, memory and energy while playing each kind of video → BENCHMARKS.md
```

The scenarios play short clips that `scripts/make-test-media.sh` makes from FFmpeg's test generators (needs
Homebrew's `ffmpeg`); windows open on the display named by `REEL_SCREEN`, with the sound off. They run on a test
build (`REEL_TESTING=1`, in `.build/testing`): only test builds contain the scenarios and read the `REEL_…` test
switches, so the app `build.sh` and `release.sh` make ignores them.

Versions are numbered `vYY.WW.NN`: year, week of the year, then the build number that week. For example,
`v26.51.12` is the twelfth build in week 51 of 2026.

**Signed updates.** Each release's `Reel.zip` is signed with Reel's release key (Ed25519), and Reel installs an
update only if that signature checks out against the public key built into it (`Sources/Reel/Updater.swift`).
`install.sh` checks a second signature, P-256 (derived from the same key), with macOS's own `openssl`, since
that can't check Ed25519; neither replaces what's installed until the new copy has passed every check. The
private key lives in the login Keychain of each Mac that releases; `release.sh` won't publish without it.
`swift scripts/release-signing.swift export <file>` / `import <file>` move it to another Mac. Forks building their
own releases need their own key (`create`) and its public half in `Updater.swift`.

</details>

## Credits

Reel was designed and directed by kaioker and built by Claude, Anthropic's AI, working together in Claude Code:
the code, the build and release tooling, and the icon generator.

## License

Reel's code is MIT-licensed. The creature in Reel's icon and screenshots, and its likeness, belong to the
author and aren't covered by that license. See [LICENSE](LICENSE).

## Acknowledgements

Reel uses [FFmpeg](https://ffmpeg.org) (LGPL) and [libvpx](https://chromium.googlesource.com/webm/libvpx) (BSD)
for formats macOS can't play itself. Details, source links and license texts are in [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).
