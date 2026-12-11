import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking     // URLSession, outside Apple's systems
#endif
#if canImport(UniformTypeIdentifiers)
import UniformTypeIdentifiers
#endif

/// Turns pasted text, URLs and dropped files into Tracks.
package enum MediaResolver {

    // MARK: Entry points

    package static func tracks(forFiles urls: [URL]) -> [Track] {
        var out: [Track] = []
        for url in urls {
            var isDir: ObjCBool = false
            if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue {
                let files = (FileManager.default.enumerator(at: url, includingPropertiesForKeys: nil,
                                                           options: [.skipsHiddenFiles])?.allObjects as? [URL]) ?? []
                for f in files.sorted(by: { $0.path.localizedStandardCompare($1.path) == .orderedAscending })
                where isMedia(f) {
                    out.append(localTrack(f))
                }
            } else if url.isFileURL, isPlaylistList(url) {
                if let text = readText(url) { out += tracks(forList: text, base: url, hlsTitle: url.deletingPathExtension().lastPathComponent) }
            } else if url.isFileURL {
                out.append(localTrack(url))
            }
        }
        return out
    }

    /// Parses any text (one or more URLs, separated by whitespace/newlines) into tracks.
    package static func tracks(forText text: String) async -> [Track] {
        var out: [Track] = []
        for rawLine in text.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
            if line.isEmpty { continue }
            // A whole line that is a local path (spaces allowed) or file:// URL
            if let u = URL(string: line), u.isFileURL { out += tracks(forFiles: [u]); continue }
            if line.hasPrefix("/") || line.hasPrefix("~") {
                let path = (line as NSString).expandingTildeInPath
                if FileManager.default.fileExists(atPath: path) { out += tracks(forFiles: [URL(fileURLWithPath: path)]); continue }
            }
            // Otherwise: one or more web URLs separated by spaces
            for p in line.split(whereSeparator: { $0.isWhitespace }).map(String.init) {
                if let u = URL(string: p), u.isFileURL {
                    out += tracks(forFiles: [u])
                } else if let u = normalizedURL(p) {
                    out += await tracks(forURL: u)
                }
            }
        }
        return out
    }

    /// How many things `tracks(forText:)` would look up — no network, so it's quick enough to
    /// run while something is being dragged. 0 means nothing in the text is addable.
    package static func linkCount(in text: String) -> Int {
        var n = 0
        for rawLine in text.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
            if line.isEmpty { continue }
            if let u = URL(string: line), u.isFileURL { n += 1; continue }
            if line.hasPrefix("/") || line.hasPrefix("~"),
               FileManager.default.fileExists(atPath: (line as NSString).expandingTildeInPath) { n += 1; continue }
            for p in line.split(whereSeparator: { $0.isWhitespace }).map(String.init) {
                if URL(string: p)?.isFileURL == true || normalizedURL(p) != nil { n += 1 }
            }
        }
        return n
    }

    package static func tracks(forURL url: URL) async -> [Track] {
        if url.isFileURL { return tracks(forFiles: [url]) }
        if isBilibili(url) { return await bilibiliTracks(url) }
        if let x = parseX(url) { return await xTracks(id: x.id, handle: x.handle, media: x.media) }
        // t.co: X's short links (a post's own video link is one). Looked up once, then treated as what it leads to.
        if isXShortLink(url) {
            guard let target = await xShortLinkTarget(url), !isXShortLink(target) else { return [] }
            return await tracks(forURL: target)
        }
        if let yt = parseYouTube(url) {
            if let list = yt.list {
                let items = await youtubePlaylist(list: list, videoID: yt.video)
                if !items.isEmpty { return items }
            }
            if let vid = yt.video {
                let title = await youtubeTitle(vid) ?? "YouTube \(vid)"
                return [Track(kind: .youtube, source: vid, autoTitle: title)]
            }
            return []
        }
        if isStreamScheme(url) { return [streamTrack(url)] }
        // A link to an .m3u / .m3u8 / .pls: either an HLS stream (one track) or a list of streams / files
        // (an IPTV channel list, a radio station's .pls) — the text says which.
        if isPlaylistList(url), let data = await get(url, limit: 32 << 20), let text = decodeText(data) {
            let found = tracks(forList: text, base: url, hlsTitle: title(for: url))
            if !found.isEmpty { return found }
        }
        return [Track(kind: .remote, source: url.absoluteString, autoTitle: title(for: url))]
    }

    // MARK: Helpers

    package static func isMedia(_ url: URL) -> Bool {
        if ["webm", "mkv"].contains(url.pathExtension.lowercased()) { return true }
        #if canImport(UniformTypeIdentifiers)
        guard let t = UTType(filenameExtension: url.pathExtension.lowercased()) else { return false }
        return t.conforms(to: .audiovisualContent)
        #else
        return mediaExtensions.contains(url.pathExtension.lowercased())
        #endif
    }

    private static func localTrack(_ url: URL) -> Track {
        Track(kind: .local, source: url.absoluteString, autoTitle: url.deletingPathExtension().lastPathComponent)
    }

    /// Accepts http(s) URLs, plus bare links for the sites we know (youtube.com/…, b23.tv/…, x.com/…, www.…)
    /// so ordinary words in copied text never turn into bogus entries.
    package static func normalizedURL(_ s: String) -> URL? {
        var str = s.trimmingCharacters(in: CharacterSet(charactersIn: "<>\"'()[],;"))
        if !str.contains("://") {
            let lower = str.lowercased()
            let known = ["www.", "youtube.com/", "m.youtube.com/", "music.youtube.com/", "youtu.be/",
                         "bilibili.com/", "m.bilibili.com/", "b23.tv/",
                         "x.com/", "twitter.com/", "mobile.twitter.com/", "t.co/"]
            guard known.contains(where: { lower.hasPrefix($0) }) else { return nil }
            str = "https://" + str
        }
        guard let u = URL(string: str), let scheme = u.scheme?.lowercased() else { return nil }
        // Streams: cameras and multicast addresses often have no dots (rtsp://nvr/…, udp://@:1234)
        if streamSchemes.contains(scheme) { return u.host != nil || u.port != nil ? u : nil }
        guard ["http", "https"].contains(scheme), let host = u.host, host.contains(".") else { return nil }
        return u
    }

    /// Rebuilds a track from an exported source link (no network needed).
    package static func track(fromSource src: String, name: String) -> Track? {
        if src.hasPrefix("/") || src.hasPrefix("~") {
            let u = URL(fileURLWithPath: (src as NSString).expandingTildeInPath)
            return Track(kind: .local, source: u.absoluteString, autoTitle: name)
        }
        guard let u = URL(string: src) else { return nil }
        if u.isFileURL { return Track(kind: .local, source: u.absoluteString, autoTitle: name) }
        if let yt = parseYouTube(u), let v = yt.video { return Track(kind: .youtube, source: v, autoTitle: name) }
        if isBilibili(u), let m = u.path.firstMatch(of: #/(BV[0-9A-Za-z]{10})/#) {
            let page = URLComponents(url: u, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "p" }?.value ?? "1"
            return Track(kind: .bilibili, source: "\(m.1)|0|\(page)", autoTitle: name)   // part id looked up when played
        }
        if let x = parseX(u) {   // which file to play is looked up when it's played
            return Track(kind: .twitter, source: xSource(id: x.id, position: x.media ?? 0, handle: x.handle), autoTitle: name)
        }
        if isStreamScheme(u) { return streamTrack(u, name: name) }
        guard let scheme = u.scheme?.lowercased(), ["http", "https"].contains(scheme) else { return nil }
        return Track(kind: .remote, source: u.absoluteString, autoTitle: name)
    }

    #if !canImport(UniformTypeIdentifiers)
    /// Where the system can't say what a file is (Linux, Windows): video and audio by name.
    package static let mediaExtensions: Set<String> = ["mp4", "m4v", "mov", "mkv", "webm", "avi", "wmv", "flv", "mpg", "mpeg", "ts", "m2ts", "mts",
        "3gp", "ogv", "mp3", "m4a", "aac", "flac", "wav", "aiff", "aif", "ogg", "oga", "opus", "wma", "alac", "caf"]
    #endif
}
