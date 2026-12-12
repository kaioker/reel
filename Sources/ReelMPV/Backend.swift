import Foundation
import ReelCore

/// The commands Reel's mpv script runs while you watch (`reel-mpv --json <command> …`). Each one does a single
/// thing with ReelCore — reads a link, adds what you pasted or dropped, saves where you are, edits a playlist —
/// prints one JSON object and exits. That keeps the playlists, the .reel files and the link handling in the same
/// shared code as the Mac app, while the script in mpv only draws and reacts. (A short-lived command instead of a
/// connection to mpv: mpv runs programs the same way on Linux, Windows and macOS, so there's one path to test.)
enum Backend {
    /// A track as the script sees it.
    struct TrackInfo: Encodable {
        var id: String
        var title: String
        var subtitle: String
        var kind: String
        var source: String
        /// What mpv opens. For X and Bilibili this is the post's link, and `resolve` says to look up the video
        /// itself just before playing (those links only last a while), as the Mac app does.
        var location: String
        var resolve: Bool
        var level: Double
        var loop: Bool
        var skip: Bool
        /// The file is there (or it's a link): with `skip` off, it plays in turn.
        var available: Bool
        var playable: Bool
        var live: Bool
        var duration: Double?
        /// The part of the picture that isn't black bars, found the last time it played ([x, y, w, h] fractions).
        var crop: [Double]?
        /// Where to start a long video you stopped part-way through.
        var resume: Double?

        init(_ t: Track, state: State) {
            id = t.id.uuidString
            title = t.displayName
            subtitle = t.subtitle
            kind = t.kind.rawValue
            source = t.source
            switch t.kind {
            case .local: location = t.url.map(nativePath) ?? t.source
            case .remote, .youtube: location = t.url?.absoluteString ?? t.source
            case .twitter, .bilibili: location = t.url?.absoluteString ?? t.source
            }
            resolve = t.kind == .twitter || t.kind == .bilibili
            level = t.level
            loop = t.loop
            skip = t.isSkipped
            available = t.isAvailable
            playable = t.isPlayableInSequence
            live = t.isLive
            duration = t.duration
            crop = t.cropRect.map { [$0.minX, $0.minY, $0.width, $0.height].map(Double.init) }
            resume = t.isStream ? nil : state.position(for: t.source)
        }
    }

    struct PlaylistInfo: Encodable {
        var id: String
        var name: String
        var count: Int
    }

    static func playlistInfo(_ p: Playlist) -> PlaylistInfo { PlaylistInfo(id: p.id.uuidString, name: p.name, count: p.tracks.count) }

    /// Your saved playlists, in order (opened-but-unsaved ones exist only inside one run, so they never show here).
    static var savedPlaylists: [Playlist] { Library.shared.playlists.filter { !$0.isUnsaved } }

    /// A fresh library's first playlist is made up in memory each time it's loaded; reel-mpv runs once per
    /// command, so it's written down straight away, or each run would see a different "Playlist 1".
    static func settleLibrary() {
        if !Library.shared.existedAtLaunch { Library.shared.saveNow() }
    }

    // MARK: Output

    static func reply(_ value: some Encodable) -> Never {
        let enc = JSONEncoder()
        enc.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        if let data = try? enc.encode(value) { FileHandle.standardOutput.write(data) }
        FileHandle.standardOutput.write(Data("\n".utf8))
        exit(0)
    }

    static func refuse(_ message: String) -> Never {
        reply(["error": message])
    }

    struct OK: Encodable { var ok = true }

    // MARK: Commands

    static func run(_ args: [String]) async -> Never {
        guard let command = args.first else { refuse("no command") }
        settleLibrary()
        let rest = Array(args.dropFirst())
        switch command {
        case "playlists":
            struct Out: Encodable { var playlists: [PlaylistInfo]; var last: String? }
            reply(Out(playlists: savedPlaylists.map(playlistInfo), last: State.load().lastPlaylist?.uuidString))

        case "playlist":
            guard let id = rest.first.flatMap(UUID.init(uuidString:)), let p = Library.shared.playlist(id) else { refuse("no such playlist") }
            reply(contents(of: p))

        case "resolve":
            guard rest.count == 2, let kind = TrackKind(rawValue: rest[0]) else { refuse("resolve needs a kind and a source") }
            reply(await resolve(kind: kind, source: rest[1]))

        case "add":
            // add <playlist id, or "-" for tracks that aren't kept> <index, -1 for the end> <text>
            guard rest.count == 3 else { refuse("add needs a playlist, a position and what to add") }
            reply(await add(text: rest[2], to: UUID(uuidString: rest[0]), at: Int(rest[1]) ?? -1))

        case "record":
            guard let data = rest.first?.data(using: .utf8), let r = try? JSONDecoder().decode(Record.self, from: data) else {
                refuse("record needs a JSON description")
            }
            record(r)
            reply(OK())

        case "edit":
            guard let data = rest.first?.data(using: .utf8), let e = try? JSONDecoder().decode(Edit.self, from: data) else {
                refuse("edit needs a JSON description")
            }
            edit(e)

        case "clipboard":
            reply(["text": clipboardText() ?? ""])

        case "choose-files":
            reply(["text": chooseFiles()])

        case "update-check":
            await updateCheck(now: rest.first == "now")

        case "update-install":
            await updateInstall()

        case "open-page":
            guard let url = rest.first else { refuse("open-page needs a link") }
            openPage(url)

        default:
            refuse("unknown command \(command)")
        }
    }

    struct Contents: Encodable {
        var id: String
        var name: String
        var tracks: [TrackInfo]
    }

    static func contents(of p: Playlist) -> Contents {
        let state = State.load()
        return Contents(id: p.id.uuidString, name: p.name, tracks: p.tracks.map { TrackInfo($0, state: state) })
    }

    // MARK: Links

    struct Resolved: Encodable {
        var location: String?
        var headers: [String: String] = [:]
    }

    /// The video itself, for links that are only good for a while (looked up just before playing).
    static func resolve(kind: TrackKind, source: String) async -> Resolved {
        switch kind {
        case .twitter:
            return Resolved(location: await MediaResolver.xVideo(source)?.absoluteString)
        case .bilibili:
            guard let u = await MediaResolver.bilibiliStream(source) else { return Resolved(location: nil) }
            return Resolved(location: u.absoluteString,
                            headers: ["User-Agent": MediaResolver.browserUA, "Referer": "https://www.bilibili.com/"])
        case .local: return Resolved(location: URL(string: source).map(nativePath) ?? source)
        case .remote: return Resolved(location: source)
        case .youtube: return Resolved(location: "https://www.youtube.com/watch?v=\(source)")
        }
    }

    /// What you pasted or dropped, read the way the Mac app reads it: files and folders (any system's paths, one per
    /// line), links to videos, YouTube, X and Bilibili posts, streams and M3U / PLS lists.
    static func tracks(forInput text: String) async -> [Track] {
        var out: [Track] = [], links: [String] = []
        func flushLinks() async {
            if !links.isEmpty { out += await MediaResolver.tracks(forText: links.joined(separator: "\n")); links = [] }
        }
        for raw in text.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
            if line.isEmpty { continue }
            let path = (line as NSString).expandingTildeInPath
            if !line.contains("://"), FileManager.default.fileExists(atPath: path) {
                await flushLinks()
                out += MediaResolver.tracks(forFiles: [URL(fileURLWithPath: path)])
            } else {
                links.append(line)
            }
        }
        await flushLinks()
        return out
    }

    struct Added: Encodable {
        var tracks: [TrackInfo]
        var saved: Bool
    }

    static func add(text: String, to playlist: UUID?, at index: Int) async -> Added {
        let found = await tracks(forInput: text)
        let state = State.load()
        guard let id = playlist, let p = Library.shared.playlist(id), !p.isUnsaved, !found.isEmpty else {
            return Added(tracks: found.map { TrackInfo($0, state: state) }, saved: false)
        }
        snapshot(id, "Add")
        Library.shared.mutate(id) { p in
            let at = index < 0 ? p.tracks.count : min(index, p.tracks.count)
            p.tracks.insert(contentsOf: found, at: at)
        }
        Library.shared.saveNow()
        return Added(tracks: found.map { TrackInfo($0, state: state) }, saved: true)
    }

    // MARK: Writing back

    /// Where you are, sent while you watch and when you stop.
    struct Record: Decodable {
        var playlist: String?
        var track: String?
        var source: String?
        var time: Double?
        var duration: Double?
        var live: Bool?
    }

    static func record(_ r: Record) {
        var state = State.load()
        let pid = r.playlist.flatMap(UUID.init(uuidString:))
        let tid = r.track.flatMap(UUID.init(uuidString:))
        if let pid, let tid, Library.shared.playlist(pid)?.tracks.contains(where: { $0.id == tid }) == true {
            state.resume = State.Resume(playlist: pid, track: tid, time: r.time ?? 0)
            state.lastPlaylist = pid
            // What playing found out about the track: its length, or that it's a live stream.
            var changed = false
            Library.shared.mutateTrack(tid) { t in
                if let d = r.duration, d > 0, abs((t.duration ?? 0) - d) > 0.5 { t.duration = d; changed = true }
                if r.live == true, t.live != true { t.live = true; changed = true }
            }
            if changed { Library.shared.saveNow() }
        }
        if let source = r.source, let time = r.time, let duration = r.duration, r.live != true {
            state.remember(source: source, time: time, duration: duration)
        }
        state.save()
    }

    /// Changes made from the playlist panel in mpv.
    struct Edit: Decodable {
        var op: String
        var playlist: String?
        var track: String?
        var value: Bool?
        var level: Double?
        var to: Int?
        var name: String?
        var path: String?
        var tracks: [LooseTrack]?
        var volume: Double?
        var crop: [Double]?
        var hover: Bool?
    }

    static func edit(_ e: Edit) -> Never {
        let lib = Library.shared
        let pid = e.playlist.flatMap(UUID.init(uuidString:))
        let tid = e.track.flatMap(UUID.init(uuidString:))
        func done() -> Never { lib.saveNow(); reply(OK()) }
        switch e.op {
        case "loop":
            snapshot(pid, "Loop")
            guard let tid, let v = e.value else { refuse("loop needs a track and a value") }
            lib.mutateTrack(tid) { $0.loop = v }
            done()
        case "skip":
            snapshot(pid, "Skip")
            guard let tid, let v = e.value else { refuse("skip needs a track and a value") }
            lib.mutateTrack(tid) { $0.skip = v ? true : nil }
            done()
        case "level":
            snapshot(pid, "Track volume")
            guard let tid, let l = e.level else { refuse("level needs a track and a level") }
            lib.mutateTrack(tid) { let c = TrackLevel.clamp(l); $0.levelDB = c == 0 ? nil : c }
            done()
        case "rename-track":
            snapshot(pid, "Rename")
            guard let tid, let n = e.name else { refuse("rename-track needs a track and a name") }
            let name = n.trimmingCharacters(in: .whitespacesAndNewlines)
            lib.mutateTrack(tid) { $0.customName = name.isEmpty ? nil : name }
            done()
        case "remove":
            guard let pid, let tid else { refuse("remove needs a playlist and a track") }
            snapshot(pid, "Remove")
            lib.mutate(pid) { $0.tracks.removeAll { $0.id == tid } }
            done()
        case "move":
            guard let pid, let tid, let to = e.to else { refuse("move needs a playlist, a track and a position") }
            snapshot(pid, "Move")
            lib.mutate(pid) { p in
                guard let from = p.tracks.firstIndex(where: { $0.id == tid }) else { return }
                let t = p.tracks.remove(at: from)
                p.tracks.insert(t, at: max(0, min(to, p.tracks.count)))
            }
            done()
        case "new-playlist":
            let n = e.name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let p = lib.addPlaylist(named: n.isEmpty ? lib.nextPlaylistName() : n)
            lib.saveNow()
            reply(playlistInfo(p))
        case "rename-playlist":
            guard let pid, let n = e.name?.trimmingCharacters(in: .whitespacesAndNewlines), !n.isEmpty else {
                refuse("rename-playlist needs a playlist and a name")
            }
            snapshot(pid, "Rename playlist")
            lib.mutate(pid) { $0.name = n }
            done()
        case "delete-playlist":
            guard let pid else { refuse("delete-playlist needs a playlist") }
            snapshot(pid, "Delete playlist")
            lib.removePlaylist(pid)
            done()
        default:
            moreEdits(e)
        }
    }

    // MARK: Clipboard

    /// The clipboard's text, for mpv versions that can't read it themselves (mpv 0.40 and later can).
    static func clipboardText() -> String? {
        let candidates: [(String, [String])]
        #if os(Windows)
        candidates = [("powershell.exe", ["-NoProfile", "-NonInteractive", "-Command", "Get-Clipboard -Raw"])]
        #elseif os(macOS)
        candidates = [("pbpaste", [])]
        #else
        // KDE's clipboard keeper last: KDE systems often have none of the others
        let klipper = ["org.kde.klipper", "/klipper", "org.kde.klipper.klipper.getClipboardContents"]
        candidates = [("wl-paste", ["--no-newline"]), ("xclip", ["-selection", "clipboard", "-o"]), ("xsel", ["--clipboard", "--output"]),
                      ("qdbus6", klipper), ("qdbus", klipper)]
        #endif
        for (name, args) in candidates {
            guard let exe = findExecutable(name) else { continue }
            let r = Subprocess.run(exe, args, timeout: 5)
            if r.ok, let s = String(data: r.output, encoding: .utf8), !s.isEmpty { return s }
        }
        return nil
    }
}

/// A file's path the way its system writes it (C:\\Videos\\clip.mp4 on Windows, not /C:/Videos/clip.mp4).
func nativePath(_ url: URL) -> String {
    url.withUnsafeFileSystemRepresentation { $0.map { String(cString: $0) } } ?? url.path
}

/// Where the Linux and Windows downloads keep their own mpv and yt-dlp: a folder named "mpv" beside reel-mpv.
let bundledFolder: URL? = Bundle.main.executableURL.map {
    $0.resolvingSymlinksInPath().deletingLastPathComponent().appendingPathComponent("mpv", isDirectory: true)
}

/// The first of these that's in the bundled folder and can be run.
func bundledProgram(_ names: String...) -> String? {
    guard let dir = bundledFolder else { return nil }
    return names.lazy.map { nativePath(dir.appendingPathComponent($0)) }.first { FileManager.default.isExecutableFile(atPath: $0) }
}

/// yt-dlp: your own if it's installed (people who install it keep it up to date, and YouTube changes often),
/// else the copy in the download.
func ytDlpPath() -> String? {
    findExecutable("yt-dlp") ?? bundledProgram("yt-dlp.exe", "yt-dlp")
}

/// A program on PATH (with .exe on Windows), or nil.
func findExecutable(_ name: String) -> String? {
    let env = ProcessInfo.processInfo.environment
    #if os(Windows)
    let file = name.lowercased().hasSuffix(".exe") ? name : name + ".exe"
    let separator: Character = ";"
    #else
    let file = name
    let separator: Character = ":"
    #endif
    for dir in (env["PATH"] ?? env["Path"] ?? "").split(separator: separator) {
        let path = URL(fileURLWithPath: String(dir)).appendingPathComponent(file).path
        if FileManager.default.isExecutableFile(atPath: path) { return path }
    }
    return nil
}
