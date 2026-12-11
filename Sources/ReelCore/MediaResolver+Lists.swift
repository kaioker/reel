import Foundation

/// Streams (rtsp://, udp:// …) and lists of them (.m3u / .m3u8 / .pls), and FFmpeg's protocol whitelist.
extension MediaResolver {
    // MARK: Streams and stream lists

    /// Network protocols played by Reel's own decoder (http/https streams go to macOS's player first).
    package static let streamSchemes: Set<String> = ["rtsp", "rtsps", "rtmp", "rtmps", "rtmpt", "rtmpts", "udp", "rtp"]
    package static func isStreamScheme(_ url: URL) -> Bool { streamSchemes.contains(url.scheme?.lowercased() ?? "") }

    /// The protocols FFmpeg may use for this source (its "protocol_whitelist"), so nothing a remote playlist
    /// says can make it reach somewhere else — above all, a network source never gets `file` (an HLS or DASH
    /// playlist naming file:///… segments would otherwise read files on this Mac).
    package static func ffmpegProtocols(for source: String) -> String {
        let scheme = source.hasPrefix("/") ? "file" : String(source.prefix { $0 != ":" }).lowercased()
        switch scheme {
        case "file": return "file,crypto,data"
        case "http", "https": return "http,https,tcp,tls,crypto,data"
        case "rtsp", "rtsps": return "rtp,srtp,udp,tcp,tls,http,https"
        case "rtmp", "rtmps", "rtmpt", "rtmpts": return "rtmp,rtmps,rtmpt,rtmpts,tcp,tls,http,https"
        case "udp": return "udp,udplite"
        case "rtp": return "rtp,srtp,udp"
        default: return "none"          // (nothing else is ever opened)
        }
    }

    /// A name for a link: the file name without its extension — or, for the stock names streams use
    /// (index.m3u8, playlist.m3u8, manifest.mpd …), the folder it's in, else the host.
    package static func title(for url: URL) -> String {
        let generic: Set<String> = ["", "/", "index", "playlist", "master", "manifest", "chunklist", "stream", "live",
                                    "video", "mono", "prog_index", "hls", "dash", "media", "main"]
        let parts = url.deletingPathExtension().pathComponents.map { $0.removingPercentEncoding ?? $0 }
        if let name = parts.reversed().first(where: { !generic.contains($0.lowercased()) }) { return name }
        if let h = url.host, !h.isEmpty { return h }
        // udp://@:1234 — listening on a port
        return url.port.map { "\((url.scheme ?? "").uppercased()) port \($0)" } ?? url.absoluteString
    }

    /// rtsp:// rtmp:// udp:// … — a camera, a broadcast or a multicast channel: live by nature.
    package static func streamTrack(_ url: URL, name: String? = nil) -> Track {
        var t = Track(kind: .remote, source: url.absoluteString, autoTitle: name ?? title(for: url))
        t.live = true
        return t
    }

    package static func isPlaylistList(_ url: URL) -> Bool {
        if ["m3u", "m3u8", "pls"].contains(url.pathExtension.lowercased()) { return true }
        // IPTV providers' list links: …/get.php?username=…&type=m3u_plus
        let q = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        return q.contains { $0.name.lowercased() == "type" && ($0.value ?? "").lowercased().hasPrefix("m3u") }
    }

    package static func readText(_ url: URL) -> String? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return decodeText(data)
    }
    /// .m3u8 is UTF-8; plain .m3u is often Latin-1 (Winamp era).
    package static func decodeText(_ data: Data) -> String? {
        String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1)
    }

    /// An HLS playlist (it describes one stream's segments or variants, not a list of things to play).
    package static func isHLS(_ text: String) -> Bool {
        ["#EXT-X-TARGETDURATION", "#EXT-X-STREAM-INF", "#EXT-X-MEDIA-SEQUENCE", "#EXT-X-PLAYLIST-TYPE", "#EXT-X-MAP", "#EXT-X-KEY"]
            .contains { text.contains($0) }
    }

    /// The tracks in an M3U / M3U8 / PLS list. An HLS playlist is one stream: the list itself, as one track.
    package static func tracks(forList text: String, base: URL, hlsTitle: String) -> [Track] {
        if isHLS(text) { return [Track(kind: base.isFileURL ? .local : .remote, source: base.absoluteString, autoTitle: hlsTitle)] }
        let entries = text.range(of: "[playlist]", options: [.caseInsensitive, .anchored]) != nil
            || text.lowercased().contains("\nfile1=") ? parsePLS(text) : parseM3U(text)
        return entries.compactMap { e in
            guard let u = resolve(e.location, base: base) else { return nil }
            var t: Track
            if u.isFileURL {
                t = Track(kind: .local, source: u.absoluteString, autoTitle: u.deletingPathExtension().lastPathComponent)
            } else if isStreamScheme(u) {
                t = streamTrack(u)
            } else if ["http", "https"].contains(u.scheme?.lowercased() ?? "") {
                t = Track(kind: .remote, source: u.absoluteString, autoTitle: title(for: u))
            } else { return nil }
            if let n = e.title?.trimmingCharacters(in: .whitespaces), !n.isEmpty { t.autoTitle = n }
            if let d = e.duration, d > 0 { t.duration = d }
            return t
        }
    }

    package struct ListEntry { package var location: String; package var title: String?; package var duration: Double? }

    /// Extended M3U: `#EXTINF:<seconds> [attributes],<title>` then the location. Plain M3U: just locations.
    package static func parseM3U(_ text: String) -> [ListEntry] {
        var out: [ListEntry] = []
        var title: String?, duration: Double?
        for raw in text.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: "\u{FEFF}"))
            if line.isEmpty { continue }
            if line.uppercased().hasPrefix("#EXTINF:") {
                let info = String(line.dropFirst(8))
                // the title follows the first comma that isn't inside an attribute's quotes
                var inQuotes = false, comma: String.Index?
                for i in info.indices {
                    if info[i] == "\"" { inQuotes.toggle() } else if info[i] == ",", !inQuotes { comma = i; break }
                }
                let head = comma.map { String(info[..<$0]) } ?? info
                duration = Double(head.split(separator: " ").first.map(String.init) ?? "")
                title = comma.map { String(info[info.index(after: $0)...]) }
                if title?.trimmingCharacters(in: .whitespaces).isEmpty != false,
                   let m = head.firstMatch(of: #/tvg-name="([^"]*)"/#) { title = String(m.1) }
                continue
            }
            if line.hasPrefix("#") { continue }
            out.append(ListEntry(location: line, title: title, duration: duration))
            title = nil; duration = nil
        }
        return out
    }

    /// PLS (internet radio): `FileN=`, `TitleN=`, `LengthN=`.
    package static func parsePLS(_ text: String) -> [ListEntry] {
        var files: [Int: String] = [:], titles: [Int: String] = [:], lengths: [Int: Double] = [:]
        for raw in text.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard let eq = line.firstIndex(of: "="),
                  let m = line[..<eq].lowercased().firstMatch(of: #/^(file|title|length)(\d+)$/#), let n = Int(m.2) else { continue }
            let v = String(line[line.index(after: eq)...]).trimmingCharacters(in: .whitespaces)
            switch m.1 { case "file": files[n] = v; case "title": titles[n] = v; default: lengths[n] = Double(v) }
        }
        return files.keys.sorted().map { ListEntry(location: files[$0]!, title: titles[$0], duration: lengths[$0]) }
    }

    /// A list entry's location: a full link, or a path relative to the list (Windows-style too).
    private static func resolve(_ location: String, base: URL) -> URL? {
        let loc = location.trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
        if loc.contains("://"), let u = URL(string: loc) ?? URL(string: loc.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? "") {
            return u
        }
        if base.isFileURL {
            let path = loc.replacingOccurrences(of: "\\", with: "/")
            if path.hasPrefix("/") { return URL(fileURLWithPath: path) }
            if path.hasPrefix("~") { return URL(fileURLWithPath: (path as NSString).expandingTildeInPath) }
            return URL(fileURLWithPath: path, relativeTo: base.deletingLastPathComponent()).standardizedFileURL
        }
        return URL(string: loc, relativeTo: base)?.absoluteURL
            ?? loc.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed).flatMap { URL(string: $0, relativeTo: base)?.absoluteURL }
    }

}
