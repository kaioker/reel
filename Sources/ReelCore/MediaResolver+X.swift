import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking     // URLSession, outside Apple's systems
#endif

/// Videos and GIFs in posts on X (Twitter).
///
/// X's embed service (the one behind posts embedded on other web pages) says, without signing in, where a
/// public post's videos are: plain MP4 files in a few sizes. A track keeps the post, not the file's address,
/// and asks again each time it plays. Posts that need an account (protected, age-restricted) aren't offered.
extension MediaResolver {

    // MARK: Links

    /// The sites a post link can be on: X, its old name, and the mirrors people paste so previews work in chats.
    package static let xHosts: Set<String> = ["x.com", "twitter.com", "fxtwitter.com", "vxtwitter.com", "fixupx.com", "fixvx.com"]

    /// The post a link points at: its id, who posted it (when the link says) and, for …/video/2, which of its media.
    package static func parseX(_ url: URL) -> (id: String, handle: String?, media: Int?)? {
        guard let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme), var host = url.host?.lowercased() else { return nil }
        for prefix in ["www.", "mobile.", "m."] where host.hasPrefix(prefix) { host.removeFirst(prefix.count) }
        guard xHosts.contains(host),
              let m = url.path.firstMatch(of: #/^/(?:([A-Za-z0-9_]{1,15})|i/web)/status(?:es)?/([0-9]{1,20})(?:/video/([0-9]{1,2}))?(?:/|$)/#)
        else { return nil }
        let handle = m.1.map(String.init).flatMap { $0 == "i" ? nil : $0 }
        return (String(m.2), handle, m.3.flatMap { Int($0) })
    }

    /// X's short links (t.co/…), which posts use for everything they link to, their own video included.
    package static func isXShortLink(_ url: URL) -> Bool { url.host?.lowercased() == "t.co" && url.path.count > 1 }

    /// Where a t.co link leads (it answers with a redirect; that's read, not followed).
    package static func xShortLinkTarget(_ url: URL) async -> URL? {
        final class NoRedirect: NSObject, URLSessionTaskDelegate {
            package func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                            newRequest request: URLRequest) async -> URLRequest? { nil }
        }
        var req = URLRequest(url: url, timeoutInterval: 15)
        req.httpMethod = "HEAD"
        req.setValue("curl/8.7.1", forHTTPHeaderField: "User-Agent")   // a browser gets a page with a script instead
        guard let (_, resp) = try? await URLSession.shared.data(for: req, delegate: NoRedirect()),
              let http = resp as? HTTPURLResponse, (300..<400).contains(http.statusCode),
              let to = http.value(forHTTPHeaderField: "Location"), let target = URL(string: to, relativeTo: url)?.absoluteURL,
              let scheme = target.scheme?.lowercased(), ["http", "https"].contains(scheme) else { return nil }
        return target
    }

    // MARK: Posts

    package struct XVideo: Equatable {
        /// Its place among the post's pictures and videos, from 1 (what …/video/2 in a link counts).
        package var position: Int
        package var url: URL
        package var duration: Double?
        /// An animated GIF (X stores them as short silent videos; they loop).
        package var isGIF: Bool
    }

    package struct XPost: Equatable {
        package var id: String
        package var author: String
        package var handle: String
        package var text: String
        package var videos: [XVideo]

        /// What a track from this post is called: what the post says, or who posted it.
        package func title(for video: XVideo) -> String {
            var t = text.count > 90 ? text.prefix(88).trimmingCharacters(in: .whitespaces) + "…" : text
            if t.isEmpty { t = author.isEmpty ? "Post on X" : "\(author) on X" }
            guard videos.count > 1, let n = videos.firstIndex(of: video) else { return t }
            return "\(t) (\(n + 1) of \(videos.count))"
        }
    }

    /// Reads the embed service's answer. Nil when it isn't a post (deleted, protected, or not what was expected).
    package static func parseXPost(_ data: Data) -> XPost? {
        guard let top = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              top["__typename"] as? String == "Tweet", let id = top["id_str"] as? String else { return nil }
        // A post that only quotes one with a video: that video is what the link is for.
        var post = top
        if xVideos(in: top).isEmpty, let quoted = top["quoted_tweet"] as? [String: Any], !xVideos(in: quoted).isEmpty { post = quoted }
        // (the id and handle stay the linked post's, so the link back and the next lookup are the same post)
        let author = ((post["user"] as? [String: Any])?["name"] as? String ?? "").trimmingCharacters(in: .whitespaces)
        let handle = (top["user"] as? [String: Any])?["screen_name"] as? String ?? ""
        return XPost(id: id, author: author, handle: handle.wholeMatch(of: #/[A-Za-z0-9_]{1,15}/#) == nil ? "" : handle,
                     text: xText(of: post), videos: xVideos(in: post))
    }

    private static func xVideos(in post: [String: Any]) -> [XVideo] {
        let media = post["mediaDetails"] as? [[String: Any]] ?? []
        return media.enumerated().compactMap { i, m in
            guard let type = m["type"] as? String, ["video", "animated_gif"].contains(type),
                  let info = m["video_info"] as? [String: Any], let variants = info["variants"] as? [[String: Any]],
                  let url = bestXVariant(variants) else { return nil }
            let ms = (info["duration_millis"] as? Double) ?? (info["duration_millis"] as? Int).map(Double.init)
            return XVideo(position: i + 1, url: url, duration: ms.map { $0 / 1000 }, isGIF: type == "animated_gif")
        }
    }

    /// The largest MP4 (they're listed by bitrate); the HLS stream only if there's no MP4 at all.
    package static func bestXVariant(_ variants: [[String: Any]]) -> URL? {
        func link(_ v: [String: Any]) -> URL? {
            guard let s = v["url"] as? String, let u = URL(string: s), u.scheme?.lowercased() == "https", u.host != nil else { return nil }
            return u
        }
        let mp4s = variants.filter { $0["content_type"] as? String == "video/mp4" && link($0) != nil }
        if let best = mp4s.max(by: { ($0["bitrate"] as? Int ?? 0) < ($1["bitrate"] as? Int ?? 0) }) { return link(best) }
        return variants.first { $0["content_type"] as? String == "application/x-mpegURL" }.flatMap(link)
    }

    /// The words of a post: the part X shows (not the reply-to names in front or the media link at the end),
    /// on one line, with links to X's own shortener left out.
    private static func xText(of post: [String: Any]) -> String {
        var scalars = Array((post["text"] as? String ?? "").unicodeScalars)
        if let r = post["display_text_range"] as? [Int], r.count == 2, r[0] >= 0, r[0] <= r[1], r[1] <= scalars.count {
            scalars = Array(scalars[r[0]..<r[1]])
        }
        var s = String(String.UnicodeScalarView(scalars))
        s = s.replacing(#/https?://t\.co/[A-Za-z0-9]+/#, with: "")
        for (entity, char) in [("&lt;", "<"), ("&gt;", ">"), ("&amp;", "&")] { s = s.replacingOccurrences(of: entity, with: char) }
        return s.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    }

    /// The key the embed service expects with a post's id: the id as a number, scaled, written in base 36
    /// with zeros and the point taken out (what X's own embed script sends).
    package static func xToken(_ id: String) -> String {
        guard let n = Double(id) else { return "0" }
        return base36(n / 1e15 * .pi).filter { $0 != "0" && $0 != "." }
    }

    /// A number in base 36, written the way JavaScript's toString(36) writes it: the fewest digits after
    /// the point that still give the same number back. For numbers below 2^53 (a post id's key is under
    /// 60,000); JavaScript writes larger ones differently, and those give "0" here.
    package static func base36(_ value: Double) -> String {
        guard value.isFinite, value >= 0, value < 9007199254740992 else { return "0" }
        let chars = Array("0123456789abcdefghijklmnopqrstuvwxyz")
        var whole = value.rounded(.down), fraction = value - whole
        var delta = max(0.5 * (value.nextUp - value), Double.leastNonzeroMagnitude)
        var digits: [Int] = []
        if fraction >= delta {
            repeat {
                fraction *= 36; delta *= 36
                let d = Int(fraction)
                digits.append(d)
                fraction -= Double(d)
                if fraction > 0.5 || (fraction == 0.5 && d % 2 == 1), fraction + delta > 1 {
                    // round up, carrying through any z's (into the whole part if they all are)
                    while true {
                        guard let last = digits.popLast() else { whole += 1; break }
                        if last + 1 < 36 { digits.append(last + 1); break }
                    }
                    break
                }
            } while fraction >= delta
        }
        var front: [Character] = []
        repeat {
            let r = whole.truncatingRemainder(dividingBy: 36)
            front.append(chars[Int(r)])
            whole = (whole - r) / 36
        } while whole > 0
        return String(front.reversed()) + (digits.isEmpty ? "" : "." + String(digits.map { chars[$0] }))
    }

    package static func xPost(_ id: String) async -> XPost? {
        var c = URLComponents(string: "https://cdn.syndication.twimg.com/tweet-result")!
        c.queryItems = [URLQueryItem(name: "id", value: id), URLQueryItem(name: "token", value: xToken(id)),
                        URLQueryItem(name: "lang", value: "en")]
        guard let url = c.url, let data = await get(url, limit: 4 << 20) else { return nil }
        return parseXPost(data)
    }

    // MARK: Tracks

    /// A track's source: "post id|media position|handle". Position 0 is "the post's first video" (the usual
    /// case, and all a plain link says); the handle only makes the link back to the post a proper one.
    package static func xSource(id: String, position: Int, handle: String?) -> String {
        "\(id)|\(position)|\(handle ?? "")"
    }

    package static func xParts(_ source: String) -> (id: String, position: Int, handle: String?)? {
        let p = source.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
        guard p.count >= 2, !p[0].isEmpty, let position = Int(p[1]) else { return nil }
        return (p[0], position, p.count > 2 && !p[2].isEmpty ? p[2] : nil)
    }

    /// The link back to the post a track came from.
    package static func xLink(_ source: String) -> URL? {
        guard let p = xParts(source) else { return nil }
        return URL(string: "https://x.com/\(p.handle ?? "i/web")/status/\(p.id)" + (p.position > 0 ? "/video/\(p.position)" : ""))
    }

    /// The videos in a post, as tracks: one for a link to one of them (…/video/2), otherwise all of them.
    package static func xTracks(id: String, handle: String?, media: Int?) async -> [Track] {
        guard let post = await xPost(id) else { return [] }
        return xTracks(from: post, handle: handle, media: media)
    }

    package static func xTracks(from post: XPost, handle: String?, media: Int?) -> [Track] {
        var videos = post.videos
        if let media, let one = videos.first(where: { $0.position == media }) { videos = [one] }
        let name = post.handle.isEmpty ? handle : post.handle
        return videos.map { v in
            var t = Track(kind: .twitter, source: xSource(id: post.id, position: post.videos.count == 1 ? 0 : v.position, handle: name),
                          autoTitle: post.title(for: v))
            t.duration = v.duration
            t.loop = v.isGIF
            return t
        }
    }

    /// The file to play for a track, asked for afresh (so a link X has moved since still plays).
    package static func xVideo(_ source: String) async -> URL? {
        guard let p = xParts(source), let post = await xPost(p.id) else { return nil }
        return (post.videos.first { $0.position == p.position } ?? post.videos.first)?.url
    }
}
