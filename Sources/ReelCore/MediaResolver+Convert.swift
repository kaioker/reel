import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking     // URLSession, outside Apple's systems
#endif

/// Transparent WebM, and converting what macOS can't play (the bundled ffmpeg).
extension MediaResolver {
    // MARK: Transparent WebM

    /// Reel's own copy (inside the app, so nothing needs installing) first, then Homebrew's.
    package static func findFFmpeg() -> String? {
        let bundled = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/ffmpeg").path
        let override = TestEnv["REEL_FFMPEG"]   // tests
        return [override, bundled, "/opt/homebrew/bin/ffmpeg", "/usr/local/bin/ffmpeg"].compactMap { $0 }
            .first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    /// WebM files with an alpha channel carry Matroska "AlphaMode = 1" (EBML 53 C0 81 01) in the header.
    package static func webmHasAlpha(_ url: URL) async -> Bool {
        var head = Data()
        if url.isFileURL {
            guard let fh = try? FileHandle(forReadingFrom: url) else { return false }
            head = (try? fh.read(upToCount: 262_144)) ?? Data()
            try? fh.close()
        } else {
            var req = URLRequest(url: url)
            req.setValue("bytes=0-262143", forHTTPHeaderField: "Range")
            req.setValue(browserUA, forHTTPHeaderField: "User-Agent")
            head = (try? await URLSession.shared.data(for: req).0) ?? Data()
        }
        return head.range(of: Data([0x53, 0xC0, 0x81, 0x01])) != nil
    }

    /// Converts a transparent WebM to HEVC-with-alpha (which macOS plays with real transparency). Cached.
    package static func alphaMovie(for url: URL, cancel: CancelToken? = nil, progress: (@Sendable (Double) -> Void)? = nil) async -> URL? {
        await convertedMovie(for: url, keepAlpha: true, cancel: cancel, progress: progress)
    }

    /// Converts something macOS can't decode into HEVC it always can (cached). `keepAlpha` is for
    /// transparent WebM; otherwise it's a plain conversion (e.g. VP9 variants Apple's decoder rejects).
    /// Converts what macOS can't play into a movie it can (HEVC, cached). `cancel`: stops ffmpeg when you've moved
    /// on. It's also stopped if it goes 90 s without progress (stuck), after two hours whatever happens, and at once
    /// for something with no length (a live stream, which would never finish).
    package static func convertedMovie(for url: URL, keepAlpha: Bool, cancel: CancelToken? = nil,
                               progress: (@Sendable (Double) -> Void)? = nil) async -> URL? {
        guard let ffmpeg = findFFmpeg() else { return nil }
        let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(keepAlpha ? "Reel/alpha" : "Reel/converted", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var key = url.absoluteString
        if url.isFileURL, let a = try? FileManager.default.attributesOfItem(atPath: url.path) {
            key += "|\((a[.size] as? Int) ?? 0)|\((a[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0)"
        }
        let hash = String(format: "%016llx", key.utf8.reduce(UInt64(1469598103934665603)) { ($0 ^ UInt64($1)) &* 1099511628211 })
        let out = dir.appendingPathComponent(hash + ".mov")
        if FileManager.default.fileExists(atPath: out.path) { return out }
        let tmp = dir.appendingPathComponent(hash + ".part.mov")
        let input = url.isFileURL ? url.path : url.absoluteString
        // "info" so the input's Duration line is printed (read below for the % — no ffprobe needed)
        var args = ["-hide_banner", "-loglevel", "info", "-nostats", "-progress", "pipe:1", "-y", "-threads", "0"]
        if !url.isFileURL { args += ["-user_agent", browserUA] }
        // libvpx (not ffmpeg's native vp9 decoder) is what actually decodes the alpha plane. The software
        // VP9-with-alpha decode is the slow part; the hardware encoder runs in speed-priority mode (~1.8× faster).
        if keepAlpha { args += ["-c:v", "libvpx-vp9"] }
        args += ["-protocol_whitelist", ffmpegProtocols(for: input), "-i", input]
        let video = keepAlpha
            ? ["-c:v", "hevc_videotoolbox", "-alpha_quality", "0.9", "-tag:v", "hvc1", "-q:v", "70"]
            : ["-c:v", "hevc_videotoolbox", "-tag:v", "hvc1", "-q:v", "65"]
        args += video + ["-realtime", "1", "-prio_speed", "1", "-c:a", "aac", tmp.path]
        let duration = Locked(initialState: 0.0)
        let noLength = CancelToken()
        let result: Subprocess.Result = await withCheckedContinuation { cont in
            DispatchQueue.global(qos: .userInitiated).async { [args] in
                let r = Subprocess.run(ffmpeg, args, timeout: 2 * 3600, quietLimit: 90,
                    shouldStop: { cancel?.isCancelled == true || noLength.isCancelled },
                    stdout: { data in
                        let d = duration.withLock { $0 }
                        guard let progress, d > 0, let text = String(data: data, encoding: .utf8) else { return }
                        for line in text.split(separator: "\n") where line.hasPrefix("out_time_us=") {
                            if let us = Double(line.dropFirst(12)) { progress(min(1, us / 1_000_000 / d)) }
                        }
                    },
                    stderr: { data in
                        guard let text = String(data: data, encoding: .utf8) else { return }
                        // no length: a live stream, which would never finish converting (and would fill the disk)
                        if text.contains("Duration: N/A") { noLength.cancel(); return }
                        guard let m = text.firstMatch(of: #/Duration: (\d+):(\d+):(\d+(?:\.\d+)?)/#) else { return }
                        let d = (Double(m.1) ?? 0) * 3600 + (Double(m.2) ?? 0) * 60 + (Double(m.3) ?? 0)
                        duration.withLock { if $0 == 0 { $0 = d } }
                    })
                cont.resume(returning: r)
            }
        }
        if debugLog && !result.ok { print("convert ended: \(result.ending), status \(result.status)"); fflush(stdout) }
        guard result.ok else { try? FileManager.default.removeItem(at: tmp); return nil }
        try? FileManager.default.moveItem(at: tmp, to: out)
        return out
    }

}
