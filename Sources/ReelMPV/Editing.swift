import Foundation
import ReelCore

/// The playlist panel's bigger changes — sorting, the playlists list, keeping or exporting tracks, choosing files —
/// and undo. Undo works like the Mac app's ⌘Z: before a change, the playlist is saved as a .reel snapshot (Reel's
/// own full format, ids included), and undo puts the latest one back. The last 20 changes are kept, beside the
/// state file, so undo also works after reopening.
extension Backend {
    /// A track the script describes itself: tracks opened on their own aren't in any playlist yet.
    struct LooseTrack: Decodable {
        var name: String
        var source: String
        var loop: Bool?
        var skip: Bool?
        var level: Double?
    }

    struct UndoStep: Codable {
        var playlist: UUID
        var label: String
        var file: String
        var when: Double
    }

    static var undoFolder: URL { State.url.deletingLastPathComponent().appendingPathComponent("undo", isDirectory: true) }

    /// Saves the playlist as it is now, so `undo` can put it back. Repeats of the same change to the same playlist
    /// within a few seconds (pressing louder five times) are one step.
    static func snapshot(_ id: UUID?, _ label: String) {
        guard let id, let p = Library.shared.playlist(id), !p.isUnsaved else { return }
        var state = State.load()
        if let last = state.undo.last, last.playlist == id, last.label == label, Date().timeIntervalSince1970 - last.when < 4 {
            state.undo[state.undo.count - 1].when = Date().timeIntervalSince1970
            state.save()
            return
        }
        guard let data = try? PlaylistFile(p, full: true).encoded() else { return }
        let name = UUID().uuidString + ".reel"
        try? FileManager.default.createDirectory(at: undoFolder, withIntermediateDirectories: true)
        guard (try? data.write(to: undoFolder.appendingPathComponent(name), options: .atomic)) != nil else { return }
        state.undo.append(UndoStep(playlist: id, label: label, file: name, when: Date().timeIntervalSince1970))
        while state.undo.count > 20 {
            try? FileManager.default.removeItem(at: undoFolder.appendingPathComponent(state.undo.removeFirst().file))
        }
        state.save()
    }

    /// Puts back the playlist from before the last change: { label, playlist: contents }.
    static func undo() -> Never {
        struct Out: Encodable { var label: String; var playlist: Contents }
        var state = State.load()
        while let step = state.undo.popLast() {
            let file = undoFolder.appendingPathComponent(step.file)
            defer { try? FileManager.default.removeItem(at: file) }
            guard let (saved, _) = PlaylistFile.readSaved(file) else { continue }
            let lib = Library.shared
            var id = step.playlist
            if lib.playlist(id) != nil {
                lib.mutate(id) { $0.name = saved.name; $0.tracks = saved.tracks }
            } else {
                id = lib.importPlaylist(named: saved.name, tracks: saved.tracks).id     // it was deleted: bring it back
            }
            lib.saveNow()
            state.save()
            guard let p = lib.playlist(id) else { break }
            reply(Out(label: step.label, playlist: contents(of: p)))
        }
        state.save()
        refuse("nothing to undo")
    }

    /// The edits that aren't single-track changes (see `edit`).
    static func moreEdits(_ e: Edit) -> Never {
        let lib = Library.shared
        let pid = e.playlist.flatMap(UUID.init(uuidString:))
        switch e.op {
        case "undo":
            undo()

        case "sort":
            // sort <playlist> <how>: title, title-reverse, shortest, longest — as the Mac's ⇅ menu
            guard let pid, let how = e.name else { refuse("sort needs a playlist and how") }
            snapshot(pid, "Sort")
            lib.mutate(pid) { p in
                func title(_ a: Track, _ b: Track) -> Bool {
                    a.displayName.compare(b.displayName, options: [.caseInsensitive, .numeric, .diacriticInsensitive]) == .orderedAscending
                }
                switch how {
                case "title-reverse": p.tracks.sort { title($1, $0) }
                case "shortest": p.tracks.sort { ($0.duration ?? .infinity) < ($1.duration ?? .infinity) }
                case "longest": p.tracks.sort { ($0.duration ?? -1) > ($1.duration ?? -1) }
                default: p.tracks.sort(by: title)
                }
            }
            lib.saveNow()
            guard let p = lib.playlist(pid) else { refuse("no such playlist") }
            reply(contents(of: p))

        case "move-playlist":
            guard let pid, let to = e.to, let from = lib.index(of: pid) else { refuse("move-playlist needs a playlist and a position") }
            // movePlaylists puts them before a row; `to` is where it should end up
            lib.movePlaylists([from], to: to > from ? to + 1 : to)
            lib.saveNow()
            reply(OK())

        case "clear-playlist":
            guard let pid else { refuse("clear-playlist needs a playlist") }
            snapshot(pid, "Clear")
            lib.mutate(pid) { $0.tracks = [] }
            lib.saveNow()
            reply(OK())

        case "keep":
            // keep <name> <tracks>: tracks opened on their own become a new playlist
            let name = e.name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let found = looseTracks(e.tracks ?? [], name: name)
            let p = lib.importPlaylist(named: name.isEmpty ? lib.nextPlaylistName() : name, tracks: found)
            lib.saveNow()
            reply(contents(of: p))

        case "export-path":
            // where an export of this name would go: your Documents folder, a name not already taken there
            reply(["path": suggestedExportPath(for: e.name ?? "Playlist")])

        case "export":
            // export <path> <playlist, or tracks opened on their own>: a .reel file to share (as the Mac's Export)
            guard let path = e.path, !path.isEmpty else { refuse("export needs a path") }
            var p: Playlist
            if let pid, let saved = lib.playlist(pid) { p = saved } else {
                p = Playlist(name: e.name ?? "Opened")
                p.tracks = looseTracks(e.tracks ?? [], name: p.name)
            }
            var url = URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
            if url.pathExtension.lowercased() != "reel" { url.appendPathExtension("reel") }
            do {
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try PlaylistFile(p).encoded().write(to: url, options: .atomic)
            } catch { refuse("couldn't save \(nativePath(url)): \(error.localizedDescription)") }
            reply(["path": nativePath(url)])

        case "crop":
            // the black bars found while a track played, kept with it for next time (none: forget them)
            guard let tid = e.track.flatMap(UUID.init(uuidString:)) else { refuse("crop needs a track") }
            lib.mutateTrack(tid) { t in
                t.cropRect = e.crop.flatMap { $0.count == 4 ? CGRect(x: $0[0], y: $0[1], width: $0[2], height: $0[3]) : nil }
            }
            lib.saveNow()
            reply(OK())

        case "settings":
            // what's remembered between runs that isn't a playlist's: volume, shuffle, cutting black bars
            var state = State.load()
            if let v = e.volume { state.volume = max(0, min(130, v)) }
            if let s = e.value { state.shuffle = s }
            if let b = e.name { state.cutBars = b == "on" }
            if let h = e.hover { state.hoverKeys = h }
            state.save()
            reply(OK())

        default:
            refuse("unknown edit \(e.op)")
        }
    }

    /// Tracks described by the script, read back exactly as a .reel file's are (so a saved name, loop, skip and
    /// level come through, and links are read the same way).
    static func looseTracks(_ list: [LooseTrack], name: String) -> [Track] {
        struct File: Encodable {
            struct Entry: Encodable { var name: String; var source: String; var loop: Bool; var skip: Bool; var level: Double? }
            var format = "reel-playlist", version = 2, name: String, tracks: [Entry]
        }
        let file = File(name: name, tracks: list.map { .init(name: $0.name, source: $0.source, loop: $0.loop ?? false,
                                                             skip: $0.skip ?? false, level: $0.level) })
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("reel-mpv-\(UUID().uuidString).reel")
        defer { try? FileManager.default.removeItem(at: tmp) }
        guard let data = try? JSONEncoder().encode(file), (try? data.write(to: tmp)) != nil,
              let (_, tracks) = PlaylistFile.readNamed(tmp) else { return [] }
        return tracks
    }

    static func suggestedExportPath(for name: String) -> String {
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser
        var folder = home.appendingPathComponent("Documents", isDirectory: true)
        #if os(Linux)
        // the desktop's own name for it (it's translated on some systems)
        if let exe = findExecutable("xdg-user-dir") {
            let r = Subprocess.run(exe, ["DOCUMENTS"], timeout: 5)
            if r.ok, let s = String(data: r.output, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty,
               s != home.path { folder = URL(fileURLWithPath: s, isDirectory: true) }
        }
        #endif
        if !fm.fileExists(atPath: folder.path) { folder = home }
        let safe = String(name.map { "/\\:*?\"<>|".contains($0) ? "-" : $0 }).trimmingCharacters(in: .whitespaces)
        let base = safe.isEmpty ? "Playlist" : safe
        var url = folder.appendingPathComponent(base + ".reel"), n = 2
        while fm.fileExists(atPath: url.path) { url = folder.appendingPathComponent("\(base) \(n).reel"); n += 1 }
        return nativePath(url)
    }

    // MARK: Choosing files

    /// The system's own file picker (several files at once): one path per line, or empty if you cancelled.
    static func chooseFiles() -> String {
        let title = "Add to Reel"
        var candidates: [(String, [String])] = []
        #if os(Windows)
        candidates = [("powershell.exe", ["-NoProfile", "-NonInteractive", "-STA", "-Command", """
            [Console]::OutputEncoding = [Text.Encoding]::UTF8
            Add-Type -AssemblyName System.Windows.Forms
            $d = New-Object System.Windows.Forms.OpenFileDialog
            $d.Multiselect = $true; $d.Title = '\(title)'
            if ($d.ShowDialog() -eq 'OK') { $d.FileNames -join "`n" }
            """])]
        #elseif os(macOS)
        candidates = [("osascript", ["-e", "set fs to choose file with prompt \"\(title)\" with multiple selections allowed",
                                     "-e", "set out to \"\"", "-e", "repeat with f in fs",
                                     "-e", "set out to out & POSIX path of f & linefeed", "-e", "end repeat", "-e", "return out"])]
        #else
        // KDE's picker on KDE, GNOME's elsewhere (whichever is installed)
        let kde = (ProcessInfo.processInfo.environment["XDG_CURRENT_DESKTOP"] ?? "").uppercased().contains("KDE")
        let kdialog = ("kdialog", ["--title", title, "--getopenfilename", NSHomeDirectory(), "--multiple", "--separate-output"])
        let zenity = ("zenity", ["--file-selection", "--multiple", "--separator=\n", "--title=\(title)"])
        candidates = kde ? [kdialog, zenity] : [zenity, kdialog]
        #endif
        for (name, args) in candidates {
            guard let exe = findExecutable(name) else { continue }
            let r = Subprocess.run(exe, args, timeout: 3600)
            return r.ok ? (String(data: r.output, encoding: .utf8) ?? "") : ""
        }
        return ""
    }
}
