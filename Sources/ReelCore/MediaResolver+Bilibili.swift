import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking     // URLSession, outside Apple's systems
#endif

/// Bilibili videos.
extension MediaResolver {
    // MARK: Bilibili

    package static let browserUA = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15"

    package static func isBilibili(_ url: URL) -> Bool {
        guard let h = url.host?.lowercased() else { return false }
        return h == "b23.tv" || h.hasSuffix("bilibili.com")
    }

    package static func bilibiliTracks(_ url: URL) async -> [Track] {
        var url = url
        if url.host?.lowercased() == "b23.tv" {   // short link → follow the redirect
            var req = URLRequest(url: url); req.setValue(browserUA, forHTTPHeaderField: "User-Agent")
            if let (_, resp) = try? await URLSession.shared.data(for: req), let final = resp.url { url = final }
        }
        let path = url.path
        var id: String?
        if let m = path.firstMatch(of: #/(BV[0-9A-Za-z]{10})/#) { id = String(m.1) }
        else if let m = path.lowercased().firstMatch(of: #/av(\d+)/#) { id = "av" + String(m.1) }
        guard let vid = id else { return [] }
        let page = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "p" }?.value.flatMap(Int.init)

        let q = vid.hasPrefix("BV") ? "bvid=\(vid)" : "aid=\(vid.dropFirst(2))"
        var req = URLRequest(url: URL(string: "https://api.bilibili.com/x/player/pagelist?\(q)")!)
        req.setValue(browserUA, forHTTPHeaderField: "User-Agent")
        guard let (data, _) = try? await URLSession.shared.data(for: req),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let pages = obj["data"] as? [[String: Any]], !pages.isEmpty else { return [] }
        return pages.compactMap { p -> Track? in
            guard let cid = p["cid"] as? Int else { return nil }
            let n = p["page"] as? Int ?? 1
            if let page, page != n { return nil }
            var title = (p["part"] as? String) ?? vid
            if pages.count > 1 { title = "P\(n) · " + title }
            var t = Track(kind: .bilibili, source: "\(vid)|\(cid)|\(n)", autoTitle: title)
            t.duration = (p["duration"] as? Double) ?? (p["duration"] as? Int).map(Double.init)
            return t
        }
    }

    /// Fresh stream URL for a Bilibili track (they expire, so this runs at play time).
    package static func bilibiliStream(_ source: String) async -> URL? {
        var parts = source.split(separator: "|").map(String.init)
        guard parts.count >= 2 else { return nil }
        let idParam = parts[0].hasPrefix("BV") ? "bvid=\(parts[0])" : "avid=\(parts[0].dropFirst(2))"
        if parts[1] == "0" {   // imported link: find the part's id first
            let page = parts.count > 2 ? parts[2] : "1"
            let ps = await bilibiliTracks(URL(string: "https://www.bilibili.com/video/\(parts[0])/?p=\(page)")!)
            guard let found = ps.first?.source.split(separator: "|").map(String.init), found.count >= 2 else { return nil }
            parts[1] = found[1]
        }
        let u = "https://api.bilibili.com/x/player/playurl?\(idParam)&cid=\(parts[1])&qn=80&fnval=1&platform=html5&high_quality=1"
        var req = URLRequest(url: URL(string: u)!)
        req.setValue(browserUA, forHTTPHeaderField: "User-Agent")
        req.setValue("https://www.bilibili.com/", forHTTPHeaderField: "Referer")
        guard let (data, _) = try? await URLSession.shared.data(for: req),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let d = obj["data"] as? [String: Any],
              let durl = d["durl"] as? [[String: Any]], let s = durl.first?["url"] as? String else { return nil }
        return URL(string: s)
    }

}
