// Reel for Linux and Windows (first version): Reel's shared code — your playlists and the .reel format, links to
// YouTube, X, Bilibili, streams and lists — with mpv (https://mpv.io) doing the playing, in a small borderless window
// that stays on top. Everything except the playing itself is the same code the Mac app runs, so the versions
// stay in step: a fix to how a link or a playlist is read lands in all of them.
//
//   reel-mpv [file | link | list.m3u | playlist.reel] ...    play these
//   reel-mpv --playlist "Dance Night"                        play one of your playlists
//   reel-mpv --list                                          your playlists
//   reel-mpv --print ...                                     what would play, without playing it
import Foundation
import ReelCore

let usage = """
    Reel — a small video player that stays on top (playing through mpv)

      reel-mpv [file | link | list | playlist.reel] ...   play these, in order
      reel-mpv --playlist NAME                            play one of your playlists
      reel-mpv --list                                     show your playlists
      reel-mpv --print ...                                show what would play, without playing

    """

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("reel-mpv: \(message)\n".utf8))
    exit(1)
}

/// mpv itself: REEL_MPV if set, else the first `mpv` (`mpv.exe`) on PATH.
func findMPV() -> String? {
    let env = ProcessInfo.processInfo.environment
    if let chosen = env["REEL_MPV"], FileManager.default.isExecutableFile(atPath: chosen) { return chosen }
    #if os(Windows)
    let (name, separator) = ("mpv.exe", ";" as Character)
    #else
    let (name, separator) = ("mpv", ":" as Character)
    #endif
    for dir in (env["PATH"] ?? env["Path"] ?? "").split(separator: separator) {
        let path = URL(fileURLWithPath: String(dir)).appendingPathComponent(name).path
        if FileManager.default.isExecutableFile(atPath: path) { return path }
    }
    return nil
}

/// What mpv is handed for a track, and anything that has to go with it. Links that only last a while (X, Bilibili)
/// are looked up now, the same way the Mac app does just before playing them; YouTube goes to mpv as the watch
/// link, which mpv plays with yt-dlp.
struct Entry {
    var location: String
    var title: String
    var headers: [String: String] = [:]
    var level: Double = 0
    var loop = false
}

func entry(for track: Track) async -> Entry? {
    var e = Entry(location: "", title: track.displayName, level: track.level, loop: track.loop)
    switch track.kind {
    case .local:
        guard let url = track.url, FileManager.default.fileExists(atPath: url.path) else { return nil }
        e.location = url.path
    case .remote, .youtube:
        guard let url = track.url else { return nil }
        e.location = url.absoluteString
    case .twitter:
        guard let url = await MediaResolver.xVideo(track.source) else { return nil }
        e.location = url.absoluteString
    case .bilibili:
        guard let url = await MediaResolver.bilibiliStream(track.source) else { return nil }
        e.location = url.absoluteString
        e.headers = ["User-Agent": MediaResolver.browserUA, "Referer": "https://www.bilibili.com/"]
    }
    return e
}

/// The tracks named on the command line, read exactly as the Mac app reads a drop or a paste.
func tracks(for arguments: [String]) async -> [Track] {
    var files: [URL] = [], all: [Track] = []
    func flushFiles() { if !files.isEmpty { all += MediaResolver.tracks(forFiles: files); files = [] } }
    for arg in arguments {
        if arg.contains("://") || arg.hasPrefix("www.") {
            flushFiles()
            all += await MediaResolver.tracks(forText: arg)
        } else {
            files.append(URL(fileURLWithPath: arg))
        }
    }
    flushFiles()
    return all.filter(\.isPlayableInSequence)
}

func mpvArguments(for entries: [Entry]) -> [String] {
    var args = [
        "--ontop", "--no-border", "--title=Reel", "--force-window=immediate", "--keep-open=no",
        "--autofit=640x360", "--geometry=-24-72", "--snap-window", "--idle=no", "--msg-level=all=warn",
    ]
    for e in entries {
        // Per-track settings go in a --{ … --} group, so they apply to that track alone.
        var own: [String] = []
        if !e.headers.isEmpty {
            own.append("--http-header-fields=" + e.headers.map { "\($0.key): \($0.value)" }.sorted().joined(separator: ","))
        }
        if e.level != 0 { own.append("--af=lavfi=[volume=\(TrackLevel.clamp(e.level))dB]") }
        if e.loop { own.append("--loop-file=inf") }
        own.append("--force-media-title=\(e.title)")
        args += ["--{"] + own + [e.location, "--}"]
    }
    return args
}

// MARK: Running

var arguments = Array(CommandLine.arguments.dropFirst())
let printOnly = arguments.contains("--print")
arguments.removeAll { $0 == "--print" }

if arguments.isEmpty || arguments.contains("--help") || arguments.contains("-h") {
    print(usage, terminator: "")
    exit(arguments.isEmpty ? 1 : 0)
}

if arguments == ["--list"] {
    let lists = Library.shared.playlists.filter { !$0.isUnsaved }
    if lists.isEmpty { print("No playlists yet (\(Library.folder?.path ?? "no library folder")).") }
    for p in lists { print("\(p.name)  (\(p.tracks.count) track\(p.tracks.count == 1 ? "" : "s"))") }
    exit(0)
}

var chosen: [Track]
if let i = arguments.firstIndex(of: "--playlist") {
    guard i + 1 < arguments.count else { fail("--playlist needs a name") }
    let name = arguments[i + 1]
    guard let list = Library.shared.playlists.first(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame })
    else { fail("no playlist called “\(name)” (see --list)") }
    chosen = list.tracks.filter(\.isPlayableInSequence)
} else {
    chosen = await tracks(for: arguments)
}
guard !chosen.isEmpty else { fail("nothing playable there") }

var entries: [Entry] = []
for t in chosen {
    if let e = await entry(for: t) { entries.append(e) }
    else { FileHandle.standardError.write(Data("reel-mpv: skipping “\(t.displayName)” (couldn't be reached)\n".utf8)) }
}
guard !entries.isEmpty else { fail("none of it could be reached") }

if printOnly {
    for (n, e) in entries.enumerated() {
        let extras = [e.level != 0 ? TrackLevel.label(e.level) : nil, e.loop ? "loops" : nil].compactMap { $0 }
        print("\(n + 1). \(e.title)\(extras.isEmpty ? "" : "  [\(extras.joined(separator: ", "))]")\n   \(e.location)")
    }
    exit(0)
}

guard let mpv = findMPV() else {
    fail("mpv isn't installed. Get it from https://mpv.io/installation/ (or set REEL_MPV to where it is).")
}
let player = Process()
player.executableURL = URL(fileURLWithPath: mpv)
player.arguments = mpvArguments(for: entries)
do { try player.run() } catch { fail("couldn't start mpv: \(error.localizedDescription)") }
player.waitUntilExit()
exit(player.terminationStatus)
