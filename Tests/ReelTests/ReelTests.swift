import Foundation
import Testing
@testable import Reel

// Pure logic, no app running: lists and links, levels and loudness, versions and signed updates, the .reel format.
// (Scenarios that drive the real app are in TestHooks.swift; scripts/test.sh runs both.)

@Suite("Lists and links") struct ListsAndLinks {
    let base = URL(fileURLWithPath: "/Users/test/Lists/radio.m3u")

    @Test func extendedM3U() {
        let text = "\u{FEFF}#EXTM3U\n#EXTINF:215,Artist - Song\nMusic/song one.mp3\n"
            + "#EXTINF:-1 group-title=\"News, World\" tvg-name=\"Channel 7\",\nhttp://tv.example/7.m3u8\n"
            + "#EXTINF:-1,Cam\nrtsp://cam.local/stream1\nVideos\\clip.mp4\n/Volumes/Media/film.mkv\n"
        let t = MediaResolver.tracks(forList: text, base: base, hlsTitle: "-")
        #expect(t.map(\.displayName) == ["Artist - Song", "Channel 7", "Cam", "clip", "film"])
        #expect(t[0].source == "file:///Users/test/Lists/Music/song%20one.mp3" && t[0].duration == 215)
        #expect(t[1].kind == .remote && !t[1].isLive)
        #expect(t[2].isLive && t[2].needsInAppDecoder)                       // RTSP: live, Reel's own decoder
        #expect(t[3].source == "file:///Users/test/Lists/Videos/clip.mp4")   // a Windows-style relative path
    }

    @Test func plsAndHLS() {
        let pls = "[playlist]\nFile1=http://radio.example:8000/stream\nTitle1=Example FM\nLength1=-1\nFile2=http://radio.example:8000/aac\nTitle2=Example FM (AAC)\n"
        #expect(MediaResolver.tracks(forList: pls, base: URL(string: "http://radio.example/l.pls")!, hlsTitle: "-").map(\.displayName)
                == ["Example FM", "Example FM (AAC)"])
        let hls = "#EXTM3U\n#EXT-X-TARGETDURATION:6\n#EXTINF:6,\nseg0.ts\n"
        let one = MediaResolver.tracks(forList: hls, base: URL(string: "https://cdn.example/live/index.m3u8")!, hlsTitle: "Live")
        #expect(one.count == 1 && one[0].displayName == "Live" && one[0].isStream)   // an HLS playlist is one stream
    }

    @Test func linksAndTitles() {
        for ok in ["rtsp://nvr:554/ch1", "udp://@:1234", "rtmp://live.example/app/key", "youtu.be/abc", "https://x.example/a.mp4"] {
            #expect(MediaResolver.normalizedURL(ok) != nil, "\(ok)")
        }
        for no in ["rtsp://", "ftp://x.example/a.mp4", "notalink", "http://localhost"] { #expect(MediaResolver.normalizedURL(no) == nil, "\(no)") }
        #expect(MediaResolver.title(for: URL(string: "https://cdn.example/news/hls/index.m3u8")!) == "news")
        #expect(MediaResolver.title(for: URL(string: "udp://@:1234")!) == "UDP port 1234")
    }
}

@Suite("Levels and loudness") struct Levels {
    @Test func trackLevel() {
        #expect(TrackLevel.clamp(40) == 12 && TrackLevel.clamp(-99) == -24 && TrackLevel.clamp(2.3) == 2.5)
        #expect(TrackLevel.label(3) == "+3 dB" && TrackLevel.label(-4.5) == "−4.5 dB" && TrackLevel.label(0) == "0 dB")
        #expect(abs(TrackLevel.factor(-6) - 0.501) < 0.001 && abs(TrackLevel.factor(6) - 1.995) < 0.001)
    }

    @Test func amplifyBendsPeaksInsteadOfClipping() {
        var s: [Float] = [0.1, -0.2, 0.5, -0.5, 0.95]
        s.withUnsafeMutableBufferPointer { TrackLevel.amplify($0.baseAddress!, count: $0.count, gain: 2) }
        #expect(abs(s[0] - 0.2) < 1e-6 && abs(s[1] + 0.4) < 1e-6)       // below the knee: plain gain
        #expect(s[2] < 1 && s[2] > 0.89 && s[4] <= 1 && s[4] > s[2])    // above it: bent, never past full scale
        // (a peak far over full scale bends to within a hair of 1, which is 1 exactly in single precision)
        #expect(s[3] == -s[2])                                           // symmetrical
        var quiet: [Float] = [0.3]
        quiet.withUnsafeMutableBufferPointer { TrackLevel.amplify($0.baseAddress!, count: 1, gain: 1) }
        #expect(quiet == [0.3])                                          // gain 1: untouched
    }

    @Test func loudnessIsDecibels() {
        #expect(Loudness.gain(1) == 1 && Loudness.gain(0) == 0)
        #expect(abs(Loudness.gain(0.5) - powf(10, -22.5 / 20)) < 1e-4)    // half way = half the 45 dB range
        for l: Float in [0.2, 0.5, 0.9] { #expect(abs(Loudness.level(forGain: Loudness.gain(l)) - l) < 1e-4) }
    }
}

@Suite("Updates") struct Updates {
    @Test func versions() {
        #expect(Updater.parse("v26.48.03") == [26, 48, 3])
        #expect(Updater.isNewer([26, 49, 1], than: [26, 48, 9]) && Updater.isNewer([27, 1, 1], than: [26, 52, 40]))
        #expect(!Updater.isNewer([26, 48, 3], than: [26, 48, 3]) && !Updater.isNewer([26, 48, 2], than: [26, 48, 3]))
    }

    /// A message signed with Reel's real release key (scripts/release-signing.swift), so this checks the key
    /// built into the app is the right one, and that anything else is turned away.
    @Test func signedUpdates() {
        let message = Data("Reel signed-update test".utf8)
        let sig = Data(base64Encoded: "PvNydXdvwihz6aauGGUxuOEWb31BNEzzbAsscJC4/zjKziExoBrG/m8ybOtVWpfvwcsflq2R+ao9EX9h9ZHfDg==")!
        #expect(Updater.signatureIsValid(sig, for: message))
        #expect(!Updater.signatureIsValid(sig, for: message + Data([0])))          // a changed file
        var bent = sig; bent[0] ^= 1
        #expect(!Updater.signatureIsValid(bent, for: message))                      // a changed signature
        #expect(!Updater.signatureIsValid(Data(), for: message))
    }
}

@Suite("The .reel format") struct ReelFormat {
    @Test func roundTripKeepsLevelsLoopsAndSkips() throws {
        var a = Track(kind: .local, source: "file:///tmp/a.mp4", autoTitle: "A"); a.loop = true; a.levelDB = -4
        var b = Track(kind: .remote, source: "rtsp://cam.local/1", autoTitle: "Cam"); b.skip = true
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("roundtrip-\(UUID()).reel")
        defer { try? FileManager.default.removeItem(at: url) }
        try PlaylistFile(Playlist(name: "Mix", tracks: [a, b])).encoded().write(to: url)
        let (name, back) = try #require(PlaylistFile.readNamed(url))
        #expect(name == "Mix" && back.count == 2)
        #expect(back[0].loop && back[0].levelDB == -4 && back[0].kind == .local)
        #expect(back[1].isSkipped && back[1].isLive && back[1].kind == .remote)    // stream links come back as streams
    }

    @Test func anUnencodablePlaylistThrowsInsteadOfWritingNothing() {
        var t = Track(kind: .local, source: "file:///tmp/a.mp4", autoTitle: "A"); t.duration = .nan
        #expect(throws: (any Error).self) { try PlaylistFile(Playlist(name: "Bad", tracks: [t]), full: true).encoded() }
    }
}

@Suite("Untrusted playlists and links") struct Untrusted {
    @Test func tracksMustLookLikeReelMadeThem() {
        func t(_ k: TrackKind, _ s: String) -> Track { Track(kind: k, source: s, autoTitle: "x") }
        #expect(t(.local, "file:///Users/a/b.mp4").isWellFormed)
        #expect(t(.remote, "https://x.example/a.m3u8").isWellFormed && t(.remote, "rtsp://cam/1").isWellFormed && t(.remote, "udp://@:1234").isWellFormed)
        #expect(t(.youtube, "dQw4w9WgXcQ").isWellFormed && t(.bilibili, "BV1xx411c7mD|0|1").isWellFormed)
        #expect(!t(.local, "https://x.example/a.mp4").isWellFormed)              // a link pretending to be a file
        #expect(!t(.remote, "file:///etc/hosts").isWellFormed)                    // a file pretending to be a link
        for bad in ["ftp://x.example/a.mp4", "javascript:alert(1)", "smb://nas/a.mp4", "data:text/plain,hi", "https:///nohost"] {
            #expect(!t(.remote, bad).isWellFormed, "\(bad)")
        }
        #expect(!t(.youtube, "../../etc/passwd").isWellFormed && !t(.bilibili, "BV1|<script>").isWellFormed)
    }

    @Test func aCraftedReelFileGetsOnlyWellFormedTracks() throws {
        func entry(_ name: String, _ source: String, kind: String, embedded: String) -> String {
            #"{"name":"\#(name)","source":"\#(source)","loop":false,"skip":false,"track":{"kind":"\#(kind)","source":"\#(embedded)","autoTitle":"\#(name)","loop":false,"id":"\#(UUID().uuidString)"}}"#
        }
        let json = #"{"format":"reel-playlist","version":2,"name":"Shared","tracks":["#
            + [entry("Fine", "https://x.example/ok.mp4", kind: "remote", embedded: "https://x.example/ok.mp4"),
               entry("Disguised", "https://x.example/b.mp4", kind: "remote", embedded: "file:///etc/hosts"),   // → rebuilt from its link
               entry("FTP", "ftp://x.example/c.mp4", kind: "remote", embedded: "ftp://x.example/c.mp4"),       // → left out
               entry("Fake id", "x", kind: "youtube", embedded: "../../etc/passwd")].joined(separator: ",") + "]}"
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("crafted-\(UUID()).reel")
        defer { try? FileManager.default.removeItem(at: url) }
        try Data(json.utf8).write(to: url)
        let tracks = try #require(PlaylistFile.readNamed(url)).1
        #expect(tracks.map(\.source) == ["https://x.example/ok.mp4", "https://x.example/b.mp4"])
        #expect(tracks.allSatisfy { $0.isWellFormed })
    }

    @Test func ffmpegNeverGetsFileForANetworkSource() {
        for net in ["https://x.example/a.m3u8", "http://x/a.mpd", "rtsp://cam/1", "rtmp://x/live/k", "udp://@:1234", "rtp://239.0.0.1:5000"] {
            #expect(!MediaResolver.ffmpegProtocols(for: net).split(separator: ",").contains("file"), "\(net)")
        }
        #expect(MediaResolver.ffmpegProtocols(for: "/Users/a/b.mkv") == "file,crypto,data")
        #expect(MediaResolver.ffmpegProtocols(for: "gopher://x") == "none")
    }
}

@Suite("Running other programs") struct Subprocesses {
    @Test func collectsOutput() {
        let r = Subprocess.run("/bin/echo", ["hello"], timeout: 5)
        #expect(r.ok && String(data: r.output, encoding: .utf8) == "hello\n")
    }

    @Test func stopsAtItsDeadline() {
        let t = Date()
        let r = Subprocess.run("/bin/sleep", ["30"], timeout: 0.5)
        #expect(r.ending == .timedOut && Date().timeIntervalSince(t) < 3)
    }

    @Test func stopsWhenItGoesQuiet() {
        let r = Subprocess.run("/bin/sh", ["-c", "echo started; sleep 30"], timeout: 60, quietLimit: 0.6)
        #expect(r.ending == .wentQuiet && String(data: r.output, encoding: .utf8) == "started\n")
    }

    @Test func stopsWhenNoLongerWanted() {
        let token = CancelToken()
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.3) { token.cancel() }
        let t = Date()
        let r = Subprocess.run("/bin/sleep", ["30"], timeout: 60, shouldStop: { token.isCancelled })
        #expect(r.ending == .cancelled && Date().timeIntervalSince(t) < 3)
    }

    @Test func killsWhatIgnoresAPoliteStop() {
        let t = Date()
        let r = Subprocess.run("/bin/sh", ["-c", "trap '' TERM; sleep 30 & wait; sleep 30"], timeout: 0.4)
        #expect(r.ending == .timedOut && Date().timeIntervalSince(t) < 6)      // SIGTERM ignored → SIGKILL after 3 s
    }

    @Test func aMissingProgramFailsCleanly() {
        #expect(Subprocess.run("/nonexistent/tool", [], timeout: 5).ending == .couldntStart)
    }
}

@Suite("Sharing playlists") struct Sharing {
    func t(_ k: TrackKind, _ s: String) -> Track { Track(kind: k, source: s, autoTitle: "x") }

    @Test func findsPasswordsInLinks() {
        #expect(PlaylistFile.hasSecrets(t(.remote, "rtsp://admin:hunter2@cam.local/stream1")))
        #expect(PlaylistFile.hasSecrets(t(.remote, "http://iptv.example/get.php?username=me&password=s3cret&type=m3u_plus")))
        #expect(PlaylistFile.hasSecrets(t(.remote, "https://cdn.example/live.m3u8?token=abc123")))
        #expect(!PlaylistFile.hasSecrets(t(.remote, "rtsp://admin@cam.local/stream1")))          // a user name alone
        #expect(!PlaylistFile.hasSecrets(t(.remote, "https://x.example/a.mp4?quality=hd")))
        #expect(!PlaylistFile.hasSecrets(t(.local, "file:///Users/a/password=1.mp4")))
    }

    @Test func leavesThemOutAndKeepsTheRest() {
        #expect(PlaylistFile.withoutSecrets("rtsp://admin:hunter2@cam.local:554/stream1") == "rtsp://cam.local:554/stream1")
        #expect(PlaylistFile.withoutSecrets("http://iptv.example/get.php?username=me&password=s3cret&type=m3u_plus")
                == "http://iptv.example/get.php?username=me&type=m3u_plus")
        #expect(PlaylistFile.withoutSecrets("https://cdn.example/live.m3u8?token=abc") == "https://cdn.example/live.m3u8")
    }

    @Test func exportsHomeFilesAsTildePathsAndSecretsOnlyWhenAsked() throws {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let p = Playlist(name: "Mix", tracks: [t(.local, URL(fileURLWithPath: home + "/Movies/My clip.mp4").absoluteString),
                                               t(.remote, "rtsp://admin:hunter2@cam.local/1")])
        let shared = PlaylistFile(p), stripped = PlaylistFile(p, withoutSecrets: true), own = PlaylistFile(p, full: true)
        #expect(shared.tracks[0].source == "~/Movies/My clip.mp4" && shared.tracks[0].track == nil)
        #expect(shared.tracks[1].source == "rtsp://admin:hunter2@cam.local/1")                // included when chosen
        #expect(stripped.tracks[1].source == "rtsp://cam.local/1")
        #expect(own.tracks[0].source.hasPrefix("file://") && own.tracks[0].track != nil)       // Reel's own copy: unchanged
        // and a ~/ path comes back as the same file
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("share-\(UUID()).reel")
        defer { try? FileManager.default.removeItem(at: url) }
        try shared.encoded().write(to: url)
        let back = try #require(PlaylistFile.readNamed(url)).1
        #expect(back[0].kind == .local && back[0].url?.path == home + "/Movies/My clip.mp4")
    }
}

@Suite("Accessibility") struct Accessibility {
    @Test func spokenNamesLeaveOutShortcutsAndExplanations() {
        #expect(spokenLabel("Search this playlist (⌘F)") == "Search this playlist")
        #expect(spokenLabel("Loop this track (L)") == "Loop this track")
        #expect(spokenLabel("Skip — stays in the playlist, playback passes over it") == "Skip")
        #expect(spokenLabel("Track volume — level this track against the others (⌥⌘↑ / ⌥⌘↓ while it plays)") == "Track volume")
        #expect(spokenLabel("Shuffle") == "Shuffle")
    }
}

@Suite("Hover hotkeys after an update") struct HoverAfterUpdate {
    @Test func whatLaunchFinds() {
        func state(_ wanted: Bool, _ trusted: Bool, _ last: String?, _ now: String? = "26.50.01") -> HoverHotkeys.LaunchState {
            HoverHotkeys.launchState(wanted: wanted, trusted: trusted, lastVersion: last, version: now)
        }
        #expect(state(false, false, "26.49.03") == .fine)                    // the setting is off: nothing to say
        #expect(state(true, true, "26.49.03") == .fine)                      // still permitted
        #expect(state(true, false, "26.49.03") == .lostToUpdate)             // first run of a new version
        #expect(state(true, false, nil) == .lostToUpdate)                    // updated from a version that kept no track
        #expect(state(true, false, "26.50.01") == .switchedOffInSettings)    // same version as last time
        #expect(state(true, false, "26.49.03", nil) == .switchedOffInSettings)   // a development run, not an app
    }

    @Test func whatTheSheetSays() {
        let cleared = HoverHotkeys.permissionText(afterUpdate: true, cleared: true)
        #expect(cleared.contains("Updating Reel") && cleared.contains("switch Reel on") && !cleared.contains("remove it"))
        // when macOS wouldn't clear the old entry, the by-hand way is still explained
        #expect(HoverHotkeys.permissionText(afterUpdate: true, cleared: false).contains("remove it with −"))
        #expect(!HoverHotkeys.permissionText(afterUpdate: false, cleared: true).contains("Updating"))
    }
}

@Suite("Posts on X (Twitter)") struct XPosts {
    private func u(_ s: String) -> URL { URL(string: s)! }

    @Test func linksToPosts() {
        let a = MediaResolver.parseX(u("https://x.com/NASA/status/1623739803874349067?s=20&t=abc"))
        #expect(a?.id == "1623739803874349067" && a?.handle == "NASA" && a?.media == nil)
        let b = MediaResolver.parseX(u("https://mobile.twitter.com/some_one/status/719944021058060289/video/2"))
        #expect(b?.id == "719944021058060289" && b?.handle == "some_one" && b?.media == 2)
        #expect(MediaResolver.parseX(u("https://twitter.com/i/web/status/20"))?.handle == nil)
        #expect(MediaResolver.parseX(u("https://x.com/i/status/20/"))?.id == "20")
        #expect(MediaResolver.parseX(u("https://www.vxtwitter.com/a/statuses/123/photo/1"))?.id == "123")
        for notAPost in ["https://x.com/NASA", "https://x.com/NASA/status/abc", "https://x.com/NASA/status/12x", "https://x.com/search?q=status/123",
                         "https://notx.com/a/status/123", "https://x.com.evil.example/a/status/123", "ftp://x.com/a/status/123"] {
            #expect(MediaResolver.parseX(u(notAPost)) == nil, "\(notAPost)")
        }
        // pasted without https://, and X's short links
        #expect(MediaResolver.normalizedURL("x.com/NASA/status/20") != nil && MediaResolver.normalizedURL("twitter.com/a/status/20") != nil)
        #expect(MediaResolver.isXShortLink(u("https://t.co/GpgYi9xMJI")) && !MediaResolver.isXShortLink(u("https://t.co/")))
        #expect(MediaResolver.linkCount(in: "look https://x.com/NASA/status/20 and t.co/abc") == 2)
    }

    @Test func theKeyTheEmbedServiceExpects() {
        // (what JavaScript gives for ((Number(id) / 1e15) * Math.PI).toString(36) with zeros and the point removed)
        for (id, token) in [("719944021058060289", "1qtrrnvqpw"), ("1623739803874349067", "3xp4n8gajy"), ("20", "6dq1a2xwd93"),
                            ("1577855540407197696", "3toz99oivuy"), ("1001551623938805763", "2fegtisuq5")] {
            #expect(MediaResolver.xToken(id) == token, "\(id)")
        }
        for (value, text) in [(0.0, "0"), (0.5, "0.i"), (255, "73"), (1.0 / 3, "0.c"), (Double.pi, "3.53i5ab8p5f"),
                              (35.999999999999996, "z.zzzzzzzzz"), (4503599627370495.5, "18ce53un18f.i"), (0.1, "0.3lllllllllm"),
                              (1295.9999999999998, "zz.zzzzzzzzd")] {
            #expect(MediaResolver.base36(value) == text, "\(value)")
        }
    }

    private func media(_ type: String, _ files: [(String, Int?, String)], ms: Int? = nil) -> String {
        let variants = files.map { "{\"content_type\":\"\($0.0)\"\($0.1.map { ",\"bitrate\":\($0)" } ?? ""),\"url\":\"\($0.2)\"}" }.joined(separator: ",")
        return type == "photo" ? "{\"type\":\"photo\",\"media_url_https\":\"https://pbs.twimg.com/media/a.jpg\"}"
            : "{\"type\":\"\(type)\",\"video_info\":{\(ms.map { "\"duration_millis\":\($0)," } ?? "")\"variants\":[\(variants)]}}"
    }
    private func post(id: String = "1577855540407197696", text: String, range: [Int]? = nil, media: [String], extra: String = "") -> Data {
        let r = range.map { ",\"display_text_range\":[\($0[0]),\($0[1])]" } ?? ""
        return Data("{\"__typename\":\"Tweet\",\"id_str\":\"\(id)\",\"text\":\"\(text)\"\(r),\"user\":{\"name\":\"Oshtru \",\"screen_name\":\"oshtru\"},\"mediaDetails\":[\(media.joined(separator: ","))]\(extra)}".utf8)
    }
    private let files: [(String, Int?, String)] = [
        ("application/x-mpegURL", nil, "https://video.twimg.com/ext_tw_video/1/pu/pl/a.m3u8?tag=12"),
        ("video/mp4", 632000, "https://video.twimg.com/ext_tw_video/1/pu/vid/320x400/a.mp4?tag=12"),
        ("video/mp4", 2176000, "https://video.twimg.com/ext_tw_video/1/pu/vid/720x900/c.mp4?tag=12"),
        ("video/mp4", 950000, "https://video.twimg.com/ext_tw_video/1/pu/vid/480x600/b.mp4?tag=12")]

    @Test func aPostWithAPictureAndAVideo() throws {
        let data = post(text: "@someone gm ✨️ now I can post image &amp; video.\\nnice update. https://t.co/cG7XgiINOm", range: [9, 61],
                        media: [media("photo", []), media("video", files, ms: 30030)])
        let p = try #require(MediaResolver.parseXPost(data))
        #expect(p.author == "Oshtru" && p.handle == "oshtru" && p.text == "gm ✨️ now I can post image & video. nice update.")
        #expect(p.videos == [.init(position: 2, url: u("https://video.twimg.com/ext_tw_video/1/pu/vid/720x900/c.mp4?tag=12"), duration: 30.03, isGIF: false)])
        let t = MediaResolver.xTracks(from: p, handle: nil, media: nil)
        #expect(t.count == 1 && t[0].kind == .twitter && t[0].source == "1577855540407197696|0|oshtru" && t[0].isWellFormed)
        #expect(t[0].displayName == "gm ✨️ now I can post image & video. nice update." && t[0].duration == 30.03 && !t[0].loop)
        #expect(t[0].subtitle == "X · @oshtru" && t[0].url?.absoluteString == "https://x.com/oshtru/status/1577855540407197696")
        // an exported playlist carries the link to the post, and reading it back gives the same track
        let back = try #require(MediaResolver.track(fromSource: t[0].url!.absoluteString, name: "Kept name"))
        #expect(back.kind == .twitter && back.source == t[0].source && back.displayName == "Kept name")
    }

    @Test func severalVideosAndGIFs() throws {
        let gif = media("animated_gif", [("video/mp4", 0, "https://video.twimg.com/tweet_video/g.mp4")])
        let p = try #require(MediaResolver.parseXPost(post(text: "https://t.co/abc", media: [media("video", files, ms: 5000), gif])))
        #expect(p.videos.map(\.position) == [1, 2] && p.videos[1].isGIF && p.videos[1].duration == nil)
        let all = MediaResolver.xTracks(from: p, handle: nil, media: nil)
        #expect(all.map(\.displayName) == ["Oshtru on X (1 of 2)", "Oshtru on X (2 of 2)"])     // a post with no words
        #expect(all.map(\.source) == ["1577855540407197696|1|oshtru", "1577855540407197696|2|oshtru"] && all[1].loop && !all[0].loop)
        #expect(all[1].url?.absoluteString == "https://x.com/oshtru/status/1577855540407197696/video/2")
        #expect(MediaResolver.xTracks(from: p, handle: nil, media: 2).map(\.source) == ["1577855540407197696|2|oshtru"])   // …/video/2
        #expect(MediaResolver.xTracks(from: p, handle: nil, media: 7).count == 2)               // no such one: offer them all
        #expect(MediaResolver.parseX(all[1].url!)?.media == 2)
    }

    @Test func postsWithNothingToPlay() throws {
        #expect(MediaResolver.parseXPost(Data(#"{"__typename":"TweetTombstone","tombstone":{"text":{"text":"This post is unavailable."}}}"#.utf8)) == nil)
        #expect(MediaResolver.parseXPost(Data("<html>".utf8)) == nil && MediaResolver.parseXPost(Data("{}".utf8)) == nil)
        let words = try #require(MediaResolver.parseXPost(post(text: "just words", media: [media("photo", [])])))
        #expect(words.videos.isEmpty && MediaResolver.xTracks(from: words, handle: "oshtru", media: nil).isEmpty)
        // only files served over https count, and a post with only an HLS stream still plays
        #expect(MediaResolver.bestXVariant([["content_type": "video/mp4", "bitrate": 9, "url": "file:///etc/hosts"],
                                            ["content_type": "video/mp4", "bitrate": 1, "url": "https://video.twimg.com/a.mp4"]])
                == u("https://video.twimg.com/a.mp4"))
        #expect(MediaResolver.bestXVariant([["content_type": "application/x-mpegURL", "url": "https://video.twimg.com/a.m3u8"]]) == u("https://video.twimg.com/a.m3u8"))
        #expect(MediaResolver.bestXVariant([["content_type": "video/mp4", "url": "javascript:alert(1)"]]) == nil)
    }

    @Test func aPostQuotingOneWithAVideo() throws {
        let quoted = ",\"quoted_tweet\":{\"id_str\":\"99\",\"text\":\"the original\",\"user\":{\"name\":\"First\",\"screen_name\":\"first\"},\"mediaDetails\":[\(media("video", files, ms: 1000))]}"
        let p = try #require(MediaResolver.parseXPost(post(text: "look at this", media: [], extra: quoted)))
        #expect(p.id == "1577855540407197696" && p.handle == "oshtru" && p.author == "First" && p.text == "the original" && p.videos.count == 1)
    }

    @Test func tracksMustLookLikeReelMadeThem() {
        func t(_ s: String) -> Track { Track(kind: .twitter, source: s, autoTitle: "x") }
        #expect(t("20|0|").isWellFormed && t("1577855540407197696|2|oshtru").isWellFormed)
        for bad in ["", "20", "abc|0|", "20|0|../../x", "20|0|a b", "20|x|", "https://x.com/a/status/20", "20|0|name|more"] {
            #expect(!t(bad).isWellFormed, "\(bad)")
        }
        #expect(t("20|0|").subtitle == "X (Twitter)" && t("20|0|").url?.absoluteString == "https://x.com/i/web/status/20")
    }
}
