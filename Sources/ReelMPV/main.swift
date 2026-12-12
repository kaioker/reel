// Reel for Linux and Windows: Reel's shared code — your playlists and the .reel format, links to YouTube, X,
// Bilibili, streams and lists — with mpv (https://mpv.io) doing the playing, in a small borderless window that
// stays on top. Everything except the playing itself is the same code the Mac app runs, so the versions stay in
// step: a fix to how a link or a playlist is read lands in all of them.
//
// How it fits together: reel-mpv starts mpv with Reel's script (reel.lua, built into this program). The script
// gives mpv Reel's keys, a playlist panel, pasting and dropping; whenever it needs your playlists or a link read,
// it runs `reel-mpv --json …` (Backend.swift), which does that with ReelCore and answers in JSON.
//
//   reel-mpv                                                 carry on where you left off
//   reel-mpv [file | link | list.m3u | playlist.reel] ...    play these
//   reel-mpv --playlist "Dance Night"                        play one of your playlists
//   reel-mpv --list                                          your playlists
//   reel-mpv --print ...                                     what would play, without playing it
//   reel-mpv --check                                         which mpv and yt-dlp it uses
import Foundation
import ReelCore
#if os(Windows)
import WinSDK
#endif

let usage = """
    Reel — a small video player that stays on top (playing through mpv)

      reel-mpv                                            carry on where you left off
      reel-mpv [file | link | list | playlist.reel] ...   play these, in order
      reel-mpv --playlist NAME                            play one of your playlists
      reel-mpv --list                                     show your playlists
      reel-mpv --print ...                                show what would play, without playing
      reel-mpv --check                                    show which mpv and yt-dlp it uses
      reel-mpv --install                                  Linux: add Reel to your apps menu and "Open with"
      reel-mpv --uninstall                                Linux: take it out again

    While it plays: Space play/pause · ← → 10 s · ↑ ↓ or Ctrl+← → track · Ctrl+↑ ↓ playlist ·
    Tab playlist panel · Ctrl+V paste links or files · L loop · S shuffle · M mute · F full screen ·
    [ ] = speed · , . frame step · V subtitles. Drop files or links on the window to add them.

    """

func fail(_ message: String) -> Never {
    #if os(Windows)
    // Reel.exe (the windowed copy) has no console to print to: say it in a box instead
    if GetConsoleWindow() == nil {
        _ = "Reel couldn't start: \(message)".withCString(encodedAs: UTF16.self) { text in
            "Reel".withCString(encodedAs: UTF16.self) { MessageBoxW(nil, text, $0, UINT(MB_OK | MB_ICONERROR)) }
        }
        exit(1)
    }
    #endif
    FileHandle.standardError.write(Data("reel-mpv: \(message)\n".utf8))
    exit(1)
}

/// mpv itself: REEL_MPV if set, else the one in the download (mpv.exe on Windows; on Linux the AppImage carries
/// a portable mpv whose AppRun starts it), else the first `mpv` (`mpv.exe`) on PATH.
func findMPV() -> String? {
    if let chosen = ProcessInfo.processInfo.environment["REEL_MPV"], FileManager.default.isExecutableFile(atPath: chosen) { return chosen }
    return bundledProgram("mpv.exe", "AppRun", "mpv") ?? findExecutable("mpv")
}

/// The tracks named on the command line, read exactly as the Mac app reads a drop or a paste (a .reel file plays
/// its tracks without being added to your playlists, as on the Mac).
func tracks(for arguments: [String]) async -> [Track] {
    var all: [Track] = []
    for arg in arguments {
        let url = URL(fileURLWithPath: (arg as NSString).expandingTildeInPath)
        if !arg.contains("://"), url.pathExtension.lowercased() == "reel", let (_, list) = PlaylistFile.readNamed(url) {
            all += list
        } else {
            all += await Backend.tracks(forInput: arg)
        }
    }
    return all.filter(\.isPlayableInSequence)
}

// MARK: The session the script starts with

struct Session: Encodable {
    struct Info: Encodable { var id: String; var name: String }
    /// The playlist playing, or nil for things opened on their own (played through once, not added anywhere).
    var playlist: Info?
    var tracks: [Backend.TrackInfo]
    var start: Int
    var startTime: Double?
    var paused: Bool
    /// mpv's volume and shuffle as you left them.
    var volume: Double? = State.load().volume
    var shuffle: Bool? = State.load().shuffle
    var cutBars: Bool = State.load().cutBars ?? true
    var hoverKeys: Bool = State.load().hoverKeys ?? true
}

func session(for p: Playlist, start: Int, at time: Double? = nil, paused: Bool) -> Session {
    let state = State.load()
    let start = p.tracks.indices.contains(start) ? start : (p.tracks.firstIndex(where: \.isPlayableInSequence) ?? 0)
    return Session(playlist: .init(id: p.id.uuidString, name: p.name), tracks: p.tracks.map { Backend.TrackInfo($0, state: state) },
                   start: start, startTime: time, paused: paused)
}

/// No arguments: back where you left off (that track, that spot, paused, as the Mac app reopens), else the
/// playlist you used last, else your first one.
func resumeSession() -> Session {
    let state = State.load(), lib = Library.shared
    if let r = state.resume, let p = lib.playlist(r.playlist), !p.isUnsaved, let i = p.tracks.firstIndex(where: { $0.id == r.track }) {
        return session(for: p, start: i, at: r.time > 1 ? r.time : nil, paused: true)
    }
    let saved = Backend.savedPlaylists
    let p = state.lastPlaylist.flatMap { id in saved.first { $0.id == id } } ?? saved.first { !$0.tracks.isEmpty } ?? saved.first
    guard let p else { fail("couldn't read your playlists") }
    return session(for: p, start: p.tracks.firstIndex(where: \.isPlayableInSequence) ?? 0, paused: true)
}

/// The environment mpv runs in. On Linux the AppImage's mpv is itself a portable AppImage folder, started through
/// its own launcher, which reads APPDIR: point that at mpv's folder (Reel's AppImage sets it to Reel's), and keep
/// the launcher's extras away, because it would offer to download yt-dlp when none is on PATH and try to update
/// "the AppImage" (here, Reel's).
func mpvEnvironment(for mpv: String) -> [String: String] {
    var env = ProcessInfo.processInfo.environment
    #if os(Linux)
    if let dir = bundledFolder.map(nativePath), mpv.hasPrefix(dir + "/") {
        env["APPDIR"] = dir
        env["APPIMAGE"] = nil
        env["ARGV0"] = nil
        env["DISABLE_AUTO_UPDATES"] = "1"
        if let ytDlp { env["PATH"] = (ytDlp as NSString).deletingLastPathComponent + ":" + (env["PATH"] ?? "/usr/bin:/bin") }
    }
    #endif
    return env
}

/// On Linux, mpv's X11 clipboard only knows the clipboard if it watches it. And on a Wayland desktop a Wayland
/// window can't stay on top or choose where it opens (KDE and GNOME both refuse), which Reel's small floating
/// window needs: so when the desktop also runs X11 programs (XWayland, on nearly every one), mpv draws its
/// window through X11 and reads the clipboard there too. REEL_WAYLAND=1 keeps it a Wayland window.
func linuxWindowArguments() -> [String] {
    #if os(Linux)
    let env = ProcessInfo.processInfo.environment
    func has(_ k: String) -> Bool { !(env[k] ?? "").isEmpty }
    var args = ["--clipboard-monitor=yes"]
    if (has("WAYLAND_DISPLAY") || has("WAYLAND_SOCKET")) && has("DISPLAY") && env["REEL_WAYLAND"] != "1" {
        // the trailing comma lets mpv fall back to its usual choices if X11 doesn't work after all
        args += ["--gpu-context=x11vk,x11egl,", "--clipboard-xwayland=yes"]
    }
    return args
    #else
    return []
    #endif
}

/// Where a second Reel finds this one (Windows: also the pipe the hover hotkeys send keys through).
func hoverArguments() -> [String] {
    #if os(Windows)
    return ["--input-ipc-server=" + HoverKeys.pipePath]
    #elseif os(Linux)
    return OneReel.socketPath.map { ["--input-ipc-server=" + $0] } ?? []
    #else
    return []
    #endif
}

func mpvArguments(script: String) -> [String] {
    // mpv plays YouTube through yt-dlp: the same one ReelCore uses
    (ytDlp.map { ["--script-opts-append=ytdl_hook-ytdl_path=" + $0] } ?? []) + [
        "--ontop", "--no-border", "--title=Reel", "--force-window=immediate", "--idle=yes", "--keep-open=no",
        "--autofit=640x360", "--geometry=-24-72", "--snap-window", "--msg-level=all=warn",
        // drops are added to the playlist (Reel's script reads them), never replace it
        "--drag-and-drop=append",
        // a computer with no graphics driver (a virtual machine, a very old PC) only has a software renderer:
        // mpv refuses it by default and shows a black window, so use it — slow, but you see the video
        "--gpu-sw=yes",
        // transparent WebM keeps its transparency (not mpv's checkerboard), so where the system allows a
        // see-through window, what's behind shows through
        "--background=none",
    ] + linuxWindowArguments() + hoverArguments() + [
        // Reel's panel says where to paste and drop when there's nothing to play, instead of mpv's logo
        "--script-opts-append=osc-idlescreen=no",
        // mpv's own controls, set up like Reel's: they show while the pointer is over the lower half and fade
        // quickly; the title shows Reel's name for the track; the menu button and the title open Reel's playlist
        // (mpv's own playlist menu doesn't know about skipped tracks or your other playlists)
        "--script-opts-append=osc-deadzonesize=0.5", "--script-opts-append=osc-hidetimeout=800",
        "--script-opts-append=osc-fadeduration=150", "--script-opts-append=osc-title=${media-title}",
        "--script-opts-append=osc-menu_mbtn_left_command=script-message-to reel panel",
        "--script-opts-append=osc-title_mbtn_left_command=script-message-to reel panel",
        "--script-opts-append=osc-playlist_prev_mbtn_right_command=script-message-to reel panel",
        "--script-opts-append=osc-playlist_next_mbtn_right_command=script-message-to reel panel",
        "--script=" + script,
    ]
}

// MARK: Running

#if os(Windows)
// what reel-mpv prints is UTF-8: tell the console, or names with accents come out garbled
SetConsoleOutputCP(UINT(CP_UTF8))
#endif
var arguments = Array(CommandLine.arguments.dropFirst())
let ytDlp = ytDlpPath()
MediaResolver.otherYtDlp.withLock { $0 = ytDlp }

if arguments.first == "--json" {
    await Backend.run(Array(arguments.dropFirst()))
}

let printOnly = arguments.contains("--print")
arguments.removeAll { $0 == "--print" }

if arguments.contains("--help") || arguments.contains("-h") {
    print(usage, terminator: "")
    exit(0)
}

if arguments == ["--check"] {
    // Which mpv and yt-dlp this would use, and their versions (for a new machine, and for the build's own test)
    func firstLine(_ exe: String, _ args: [String], environment: [String: String]? = nil) -> String {
        let p = Process(), pipe = Pipe()
        p.executableURL = URL(fileURLWithPath: exe)
        p.arguments = args
        if let environment { p.environment = environment }
        p.standardOutput = pipe
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return "doesn't run: \(error.localizedDescription)" }
        let out = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return String(decoding: out, as: UTF8.self).split(whereSeparator: \.isNewline).first.map(String.init) ?? "(no version)"
    }
    let mpv = findMPV()
    print("mpv:    " + (mpv.map { "\($0)\n        \(firstLine($0, ["--no-config", "--version"], environment: mpvEnvironment(for: $0)))" } ?? "not found"))
    print("yt-dlp: " + (ytDlp.map { "\($0)\n        \(firstLine($0, ["--version"]))" } ?? "not found (YouTube won't play)"))
    exit(mpv == nil ? 1 : 0)
}

if arguments == ["--install"] || arguments == ["--uninstall"] {
    #if os(Linux)
    if arguments == ["--install"] { Installer.install() } else { Installer.uninstall() }
    #else
    print("Reel's installer does this on Windows (and the Mac app installs itself); --install is for Linux.")
    exit(1)
    #endif
}

if arguments == ["--list"] {
    let lists = Backend.savedPlaylists
    if lists.isEmpty { print("No playlists yet (\(Library.folder?.path ?? "no library folder")).") }
    for p in lists { print("\(p.name)  (\(p.tracks.count) track\(p.tracks.count == 1 ? "" : "s"))") }
    exit(0)
}

#if os(Windows)
if !printOnly && !arguments.contains("--playlist") { HoverKeys.handOff(arguments) }
#endif
#if os(Linux)
if !printOnly && !arguments.contains("--playlist") && TestEnv["REEL_MPV_EXTRA"] == nil { OneReel.handOff(arguments) }
#endif

Backend.settleLibrary()
var start: Session
if let i = arguments.firstIndex(of: "--playlist") {
    guard i + 1 < arguments.count else { fail("--playlist needs a name") }
    let name = arguments[i + 1]
    guard let list = Backend.savedPlaylists.first(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame })
    else { fail("no playlist called “\(name)” (see --list)") }
    start = session(for: list, start: list.tracks.firstIndex(where: \.isPlayableInSequence) ?? 0, paused: false)
} else if arguments.isEmpty {
    if printOnly { print(usage, terminator: ""); exit(1) }
    start = resumeSession()
} else {
    let chosen = await tracks(for: arguments)
    guard !chosen.isEmpty else { fail("nothing playable there") }
    let state = State.load()
    start = Session(playlist: nil, tracks: chosen.map { Backend.TrackInfo($0, state: state) }, start: 0, startTime: nil, paused: false)
}

if printOnly {
    for (n, t) in start.tracks.enumerated() {
        let location = t.resolve ? (await Backend.resolve(kind: TrackKind(rawValue: t.kind) ?? .remote, source: t.source).location) : t.location
        let extras = [t.level != 0 ? TrackLevel.label(t.level) : nil, t.loop ? "loops" : nil, t.skip ? "skipped" : nil].compactMap { $0 }
        print("\(n + 1). \(t.title)\(extras.isEmpty ? "" : "  [\(extras.joined(separator: ", "))]")\n   \(location ?? "(couldn't be reached)")")
    }
    exit(0)
}

guard let mpv = findMPV() else {
    fail("couldn't find mpv. The AppImage (Linux) and the zip (Windows) come with it; otherwise install it from https://mpv.io/installation/ (or set REEL_MPV to where it is).")
}
guard var me = Bundle.main.executablePath else { fail("couldn't tell where reel-mpv is") }
#if os(Windows)
// Reel.exe is the windowed copy of reel-mpv.exe. mpv runs the library calls through the console one, which it
// starts with a hidden console that the programs it runs in turn (PowerShell's file picker) share, so no console
// windows flash up.
let consoleCopy = URL(fileURLWithPath: me).deletingLastPathComponent().appendingPathComponent("reel-mpv.exe").path
if FileManager.default.isExecutableFile(atPath: consoleCopy) { me = consoleCopy }
#endif

// The script and the session, in files of their own for this run (removed when mpv closes).
let work = FileManager.default.temporaryDirectory.appendingPathComponent("reel-mpv-\(ProcessInfo.processInfo.processIdentifier)", isDirectory: true)
try? FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
let scriptFile = work.appendingPathComponent("reel.lua"), sessionFile = work.appendingPathComponent("session.json")
do {
    try Data(PackageResources.reel_lua).write(to: scriptFile)
    let enc = JSONEncoder()
    enc.outputFormatting = [.withoutEscapingSlashes]
    try enc.encode(start).write(to: sessionFile)
} catch { fail("couldn't prepare mpv: \(error.localizedDescription)") }

let player = Process()
player.executableURL = URL(fileURLWithPath: mpv)
// Test builds: REEL_MPV_EXTRA adds mpv options, one per line (the tests give mpv a control socket and logging).
player.arguments = mpvArguments(script: scriptFile.path) + (TestEnv["REEL_MPV_EXTRA"]?.split(separator: "\n").map(String.init) ?? [])
var environment = mpvEnvironment(for: mpv)
environment["REEL_MPV_EXE"] = me
environment["REEL_MPV_SESSION"] = sessionFile.path
player.environment = environment
do { try player.run() } catch { fail("couldn't start mpv: \(error.localizedDescription)") }
#if os(Windows)
HoverKeys.start(mpv: player.processIdentifier)
#endif
player.waitUntilExit()
// an update to finish now mpv has closed (Updater.swift): the new AppImage, or the Windows installer
if let data = try? Data(contentsOf: work.appendingPathComponent("after-quit.json")),
   let next = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let run = next["run"] as? String {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: run)
    p.arguments = next["arguments"] as? [String] ?? []
    p.environment = ProcessInfo.processInfo.environment.filter { !$0.key.hasPrefix("APPIMAGE") && $0.key != "APPDIR" && $0.key != "ARGV0" && $0.key != "OWD" }
    try? p.run()
}
try? FileManager.default.removeItem(at: work)
exit(player.terminationStatus)
