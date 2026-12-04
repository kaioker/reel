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
