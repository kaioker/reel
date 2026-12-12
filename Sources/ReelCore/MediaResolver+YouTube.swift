import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking     // URLSession, outside Apple's systems
#endif

/// YouTube links, titles and playlists.
extension MediaResolver {
    // MARK: YouTube

    /// YouTube links in some text that point at a playlist (watch?v=…&list=… or playlist?list=…).
    package static func youtubePlaylistLinks(in text: String) -> [(link: String, video: String?, list: String)] {
        text.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).compactMap { tok in
            let str = String(tok)
            guard let u = normalizedURL(str), let yt = parseYouTube(u), let list = yt.list else { return nil }
            return (str, yt.video, list)
        }
    }

    /// The playlist's title, for naming a new Reel playlist after it.
    package static func youtubePlaylistTitle(_ list: String) async -> String? {
        guard let data = await get(URL(string: "https://www.youtube.com/playlist?list=\(list)&hl=en")!),
              let html = String(data: data, encoding: .utf8) else { return nil }
        if let m = html.firstMatch(of: #/<meta property="og:title" content="([^"]+)"/#) {
            let t = String(m.1).replacingOccurrences(of: "&amp;", with: "&").replacingOccurrences(of: "&#39;", with: "'").replacingOccurrences(of: "&quot;", with: "\"")
            if !t.isEmpty { return t }
        }
        if let m = html.firstMatch(of: #/<title>(.*?)( - YouTube)?</title>/#) {
            let t = String(m.1); if !t.isEmpty && t != "YouTube" { return t }
        }
        return list.hasPrefix("RD") ? "YouTube Mix" : nil
    }

    package struct YouTubeRef { package var video: String?; package var list: String? }

    package static func parseYouTube(_ url: URL) -> YouTubeRef? {
        guard let host = url.host?.lowercased() else { return nil }
        let comps = URLComponents(url: url, resolvingAgainstBaseURL: false)
        func q(_ name: String) -> String? { comps?.queryItems?.first { $0.name == name }?.value }
        let path = url.pathComponents.filter { $0 != "/" }

        if host == "youtu.be" {
            return YouTubeRef(video: path.first, list: q("list"))
        }
        guard host.hasSuffix("youtube.com") || host.hasSuffix("youtube-nocookie.com") else { return nil }
        var video = q("v")
        if video == nil, path.count >= 2, ["shorts", "embed", "live", "v"].contains(path[0]) { video = path[1] }
        let list = q("list")
        if video == nil && list == nil { return nil }
        return YouTubeRef(video: video, list: list)
    }

    private static let ua = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15"

    /// Downloads a list (M3U / PLS), giving up past `limit` bytes so a link to something huge isn't pulled in.
    package static func get(_ url: URL, limit: Int) async -> Data? {
        var req = URLRequest(url: url, timeoutInterval: 20)
        req.setValue(browserUA, forHTTPHeaderField: "User-Agent")
        #if canImport(FoundationNetworking)
        // Outside Apple's systems URLSession can't hand the bytes over as they arrive, so the size can only be
        // checked against what the server says up front, and again at the end.
        guard let (data, response) = try? await URLSession.shared.data(for: req),
              (response as? HTTPURLResponse).map({ (200..<300).contains($0.statusCode) }) ?? true,
              response.expectedContentLength <= Int64(limit), data.count <= limit else { return nil }
        return data
        #else
        guard let (bytes, response) = try? await URLSession.shared.bytes(for: req),
              (response as? HTTPURLResponse).map({ (200..<300).contains($0.statusCode) }) ?? true,
              response.expectedContentLength <= Int64(limit) else { return nil }
        var data = Data()
        do {
            for try await b in bytes {
                data.append(b)
                if data.count > limit { return nil }
            }
        } catch { return nil }
        return data
        #endif
    }

    package static func get(_ url: URL) async -> Data? {
        var req = URLRequest(url: url)
        req.setValue(ua, forHTTPHeaderField: "User-Agent")
        req.setValue("en-US,en;q=0.9", forHTTPHeaderField: "Accept-Language")
        req.setValue("SOCS=CAI; CONSENT=YES+1", forHTTPHeaderField: "Cookie")
        return try? await URLSession.shared.data(for: req).0
    }

    package static func youtubeTitle(_ id: String) async -> String? {
        let target = "https://www.youtube.com/watch?v=\(id)"
        var c = URLComponents(string: "https://www.youtube.com/oembed")!
        c.queryItems = [URLQueryItem(name: "url", value: target), URLQueryItem(name: "format", value: "json")]
        guard let data = await get(c.url!),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return obj["title"] as? String
    }

    /// Expand a playlist. Uses yt-dlp if you have it, otherwise reads YouTube's page data directly.
    package static func youtubePlaylist(list: String, videoID: String?) async -> [Track] {
        if let ytdlp = findYtDlp() {
            let items = await ytdlpPlaylist(ytdlp, list: list)
            if !items.isEmpty { return items }
        }
        var items = await scrapePlaylistPage(list: list)
        if items.isEmpty, let v = videoID {
            // Mixes ("RD…") and some auto lists only exist on the watch page
            items = await scrapeWatchPanel(video: v, list: list)
        }
        return items
    }

    /// Where else yt-dlp might be, checked first (reel-mpv puts the one it found here: on PATH or in its download).
    package static let otherYtDlp = Locked<String?>(initialState: nil)

    package static func findYtDlp() -> String? {
        ([otherYtDlp.withLock { $0 }].compactMap { $0 }
            + ["/opt/homebrew/bin/yt-dlp", "/usr/local/bin/yt-dlp", NSHomeDirectory() + "/.local/bin/yt-dlp"])
            .first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    private static func ytdlpPlaylist(_ bin: String, list: String) async -> [Track] {
        await withCheckedContinuation { cont in
            DispatchQueue.global().async {
                // (a playlist of a few thousand videos takes yt-dlp well under a minute)
                let r = Subprocess.run(bin, ["--flat-playlist", "-J", "https://www.youtube.com/playlist?list=\(list)"], timeout: 90)
                guard r.ok, let obj = try? JSONSerialization.jsonObject(with: r.output) as? [String: Any],
                      let entries = obj["entries"] as? [[String: Any]] else { cont.resume(returning: []); return }
                let tracks = entries.compactMap { e -> Track? in
                    guard let id = e["id"] as? String else { return nil }
                    var t = Track(kind: .youtube, source: id, autoTitle: (e["title"] as? String) ?? id)
                    t.duration = e["duration"] as? Double
                    return t
                }
                cont.resume(returning: tracks)
            }
        }
    }

    private static func extractJSON(after marker: String, in html: String) -> Any? {
        guard let r = html.range(of: marker) else { return nil }
        // Walk braces to find the end of the object
        let s = html[r.upperBound...]
        guard let start = s.firstIndex(of: "{") else { return nil }
        var depth = 0, inStr = false, esc = false
        var idx = start
        while idx < s.endIndex {
            let ch = s[idx]
            if inStr {
                if esc { esc = false } else if ch == "\\" { esc = true } else if ch == "\"" { inStr = false }
            } else {
                if ch == "\"" { inStr = true }
                else if ch == "{" { depth += 1 }
                else if ch == "}" { depth -= 1; if depth == 0 { break } }
            }
            idx = s.index(after: idx)
        }
        guard idx < s.endIndex else { return nil }
        let json = String(s[start...idx])
        return try? JSONSerialization.jsonObject(with: Data(json.utf8))
    }

    /// Like walk, but also reports whether we're inside the playlist's own item list.
    private static func walkScoped(_ node: Any, inList: Bool = false, _ visit: (String, [String: Any], Bool) -> Void) {
        let listKeys: Set<String> = ["itemSectionRenderer", "appendContinuationItemsAction", "playlistVideoListRenderer",
                                     "playlistPanelRenderer", "reloadContinuationItemsCommand"]
        if let d = node as? [String: Any] {
            for (k, v) in d {
                let scoped = inList || listKeys.contains(k)
                if let vd = v as? [String: Any] { visit(k, vd, scoped) }
                walkScoped(v, inList: scoped, visit)
            }
        } else if let a = node as? [Any] {
            for v in a { walkScoped(v, inList: inList, visit) }
        }
    }

    private static func walk(_ node: Any, _ visit: (String, [String: Any]) -> Void) {
        if let d = node as? [String: Any] {
            for (k, v) in d {
                if let vd = v as? [String: Any] { visit(k, vd) }
                walk(v, visit)
            }
        } else if let a = node as? [Any] {
            for v in a { walk(v, visit) }
        }
    }

    private static func text(_ obj: Any?) -> String? {
        guard let d = obj as? [String: Any] else { return nil }
        if let s = d["simpleText"] as? String { return s }
        if let runs = d["runs"] as? [[String: Any]] { return runs.compactMap { $0["text"] as? String }.joined() }
        return nil
    }

    private static func parseClock(_ s: String) -> Double? {
        let parts = s.split(separator: ":").compactMap { Double($0) }
        guard !parts.isEmpty, parts.count == s.split(separator: ":").count else { return nil }
        return parts.reduce(0) { $0 * 60 + $1 }
    }

    /// Collects videos from both the classic renderers and the newer "lockupViewModel" layout.
    private static func collect(_ root: Any, rendererKey: String, lockups: Bool,
                                into tracks: inout [Track], seen: inout Set<String>) -> String? {
        var token: String?
        walkScoped(root) { key, d, inList in
            if key == rendererKey, let id = d["videoId"] as? String, !seen.contains(id) {
                seen.insert(id)
                var t = Track(kind: .youtube, source: id, autoTitle: text(d["title"]) ?? id)
                if let secs = d["lengthSeconds"] as? String { t.duration = Double(secs) }
                else if let l = text(d["lengthText"]) { t.duration = parseClock(l) }
                tracks.append(t)
            }
            if lockups, inList, key == "lockupViewModel", (d["contentType"] as? String) == "LOCKUP_CONTENT_TYPE_VIDEO",
               let id = d["contentId"] as? String, !seen.contains(id) {
                seen.insert(id)
                let meta = (d["metadata"] as? [String: Any])?["lockupMetadataViewModel"] as? [String: Any]
                let title = ((meta?["title"] as? [String: Any])?["content"] as? String) ?? id
                var t = Track(kind: .youtube, source: id, autoTitle: title)
                walk(d["contentImage"] ?? [:]) { k, b in
                    if t.duration == nil, k == "thumbnailBadgeViewModel", let txt = b["text"] as? String { t.duration = parseClock(txt) }
                }
                tracks.append(t)
            }
            if inList, key == "continuationCommand", let tok = d["token"] as? String { token = tok }
        }
        return token
    }

    private static func scrapePlaylistPage(list: String) async -> [Track] {
        guard let data = await get(URL(string: "https://www.youtube.com/playlist?list=\(list)&hl=en")!),
              let html = String(data: data, encoding: .utf8),
              let initial = extractJSON(after: "ytInitialData = ", in: html) ?? extractJSON(after: "ytInitialData\"] = ", in: html)
        else { return [] }

        var tracks: [Track] = []
        var seen = Set<String>()
        var token = collect(initial, rendererKey: "playlistVideoRenderer", lockups: true, into: &tracks, seen: &seen)

        let version = html.firstMatch(of: #/"INNERTUBE_CLIENT_VERSION":"([^"]+)"/#).map { String($0.1) } ?? "2.20250101.00.00"
        var pages = 0
        while let tok = token, pages < 60 {
            pages += 1
            var req = URLRequest(url: URL(string: "https://www.youtube.com/youtubei/v1/browse?prettyPrint=false")!)
            req.httpMethod = "POST"
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.setValue(ua, forHTTPHeaderField: "User-Agent")
            let body: [String: Any] = [
                "context": ["client": ["clientName": "WEB", "clientVersion": version, "hl": "en"]],
                "continuation": tok,
            ]
            req.httpBody = try? JSONSerialization.data(withJSONObject: body)
            guard let (d, _) = try? await URLSession.shared.data(for: req),
                  let obj = try? JSONSerialization.jsonObject(with: d) else { break }
            let before = tracks.count
            token = collect(obj, rendererKey: "playlistVideoRenderer", lockups: true, into: &tracks, seen: &seen)
            if tracks.count == before { break }
        }
        return tracks
    }

    private static func scrapeWatchPanel(video: String, list: String) async -> [Track] {
        guard let data = await get(URL(string: "https://www.youtube.com/watch?v=\(video)&list=\(list)&hl=en")!),
              let html = String(data: data, encoding: .utf8),
              let initial = extractJSON(after: "ytInitialData = ", in: html) else { return [] }
        var tracks: [Track] = []
        var seen = Set<String>()
        _ = collect(initial, rendererKey: "playlistPanelVideoRenderer", lockups: false, into: &tracks, seen: &seen)
        return tracks
    }
}
