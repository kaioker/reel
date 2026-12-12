import Foundation
import ReelCore
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto       // swift-crypto: the same API as Apple's CryptoKit, on Linux and Windows
#endif

/// Updates for Reel on Linux and Windows, as the Mac app does them: once a day Reel asks GitHub for the latest
/// release; if it's newer, the panel offers it (Ctrl+U). Installing downloads the new AppImage (Linux) or the new
/// installer (Windows, when Reel was installed with it), checks it's signed with Reel's release key — the same key
/// and check as the Mac app (Sources/Reel/Updater.swift) — and only then puts it in place: the AppImage is swapped
/// for the new one; the installer runs quietly once Reel has closed. Reel opens again where you were. Copies that
/// weren't installed that way (the Windows zip, the .tar.gz) are pointed at the release page instead.
extension Backend {
    static let repo = "kaioker/reel"
    static let releasePublicKey = "bSTiU/Y6T8Xompi0J9ltUtIWyaQOp4VNdF1fZvNIJ8o="

    static func signatureIsValid(_ signature: Data, for data: Data) -> Bool {
        guard let raw = Data(base64Encoded: releasePublicKey),
              let key = try? Curve25519.Signing.PublicKey(rawRepresentation: raw) else { return false }
        return key.isValidSignature(signature, for: data)
    }

    /// This build's version (nil: a build of your own, which doesn't update). Test builds can pretend.
    static var version: String? { TestEnv["REEL_VERSION"] ?? reelVersion }

    static func parse(_ s: String) -> [Int] {
        s.trimmingCharacters(in: CharacterSet(charactersIn: "vV ")).split(separator: ".").compactMap { Int($0) }
    }
    static func isNewer(_ a: [Int], than b: [Int]) -> Bool {
        for i in 0..<max(a.count, b.count) {
            let x = i < a.count ? a[i] : 0, y = i < b.count ? b[i] : 0
            if x != y { return x > y }
        }
        return false
    }

    /// How this copy updates itself: replacing the AppImage, running the installer, or not at all (release page).
    enum UpdateKind: String { case appImage = "install", installer = "install-windows", page }
    /// The AppImage this runs from (test builds: a stand-in file, on any system).
    static var appImagePath: String? { TestEnv["REEL_UPDATE_APPIMAGE"] ?? ProcessInfo.processInfo.environment["APPIMAGE"] }
    static var updateKind: UpdateKind {
        if TestEnv["REEL_UPDATE_APPIMAGE"] != nil { return .appImage }
        #if os(Linux)
        if let a = appImagePath, FileManager.default.isWritableFile(atPath: a) { return .appImage }
        #elseif os(Windows)
        if let dir = Bundle.main.executableURL?.deletingLastPathComponent(),
           FileManager.default.fileExists(atPath: dir.appendingPathComponent("unins000.exe").path) { return .installer }
        #endif
        return .page
    }
    /// The release file that replaces this copy.
    static var updateAsset: String? {
        switch updateKind {
        case .appImage:
            #if arch(arm64)
            return "Reel-linux-aarch64.AppImage"
            #else
            return "Reel-linux-x86_64.AppImage"
            #endif
        case .installer: return "Reel-Setup-windows-x86_64.exe"
        case .page: return nil
        }
    }

    struct Release { var tag: String; var page: String; var assets: [String: URL] }
    struct UpdateAnswer: Encodable {
        var current: String?
        var tag: String?            // set when there's a newer release
        var kind: String?
        var page: String?
        var error: String?
    }

    static var gh: String? { findExecutable("gh") }

    /// The latest release: GitHub's API directly, or through your logged-in `gh` (the repository is private).
    /// Test builds read a stand-in from REEL_UPDATE_URL.
    static func latestRelease() async -> Release? {
        func read(_ data: Data) -> Release? {
            guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let tag = obj["tag_name"] as? String else { return nil }
            var assets: [String: URL] = [:]
            for a in obj["assets"] as? [[String: Any]] ?? [] {
                if let n = a["name"] as? String, let u = (a["browser_download_url"] as? String).flatMap(URL.init(string:)) { assets[n] = u }
            }
            return Release(tag: tag, page: obj["html_url"] as? String ?? "https://github.com/\(repo)/releases/latest", assets: assets)
        }
        var req = URLRequest(url: URL(string: TestEnv["REEL_UPDATE_URL"] ?? "https://api.github.com/repos/\(repo)/releases/latest")!)
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        req.setValue("Reel-updater", forHTTPHeaderField: "User-Agent")
        req.timeoutInterval = 15
        if let (data, resp) = try? await URLSession.shared.data(for: req), (resp as? HTTPURLResponse)?.statusCode == 200, let r = read(data) {
            return r
        }
        guard TestEnv["REEL_UPDATE_URL"] == nil, let gh else { return nil }
        let r = Subprocess.run(gh, ["api", "repos/\(repo)/releases/latest"], timeout: 30)
        return r.ok ? read(r.output) : nil
    }

    /// `update-check [now]`: once a day (or now), is there a newer Reel?
    static func updateCheck(now: Bool) async -> Never {
        guard let version else { reply(UpdateAnswer(current: nil)) }
        var state = State.load()
        if !now, let last = state.updateChecked, Date().timeIntervalSince(last) < 20 * 3600 { reply(UpdateAnswer(current: version)) }
        guard let rel = await latestRelease() else { reply(UpdateAnswer(current: version, error: "couldn't reach GitHub")) }
        state = State.load()
        state.updateChecked = Date()
        state.save()
        guard isNewer(parse(rel.tag), than: parse(version)) else { reply(UpdateAnswer(current: version)) }
        // the new release's file for this copy may not be up yet (the Mac's comes first): offer it once it is
        var kind = updateKind
        if let name = updateAsset, rel.assets[name] == nil || rel.assets[name + ".sig"] == nil { kind = .page }
        reply(UpdateAnswer(current: version, tag: rel.tag, kind: kind.rawValue, page: rel.page))
    }

    /// `update-install`: download, check the signature, put it in place, and have Reel open again after it quits.
    static func updateInstall() async -> Never {
        guard let name = updateAsset else { refuse("this copy of Reel doesn't update itself (see the release page)") }
        guard let rel = await latestRelease() else { refuse("couldn't reach GitHub") }
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("reel-update-\(ProcessInfo.processInfo.processIdentifier)")
        try? FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        let file = tmp.appendingPathComponent(name), sig = tmp.appendingPathComponent(name + ".sig")
        for (n, to) in [(name, file), (name + ".sig", sig)] {
            guard await download(rel, n, to: to) else { refuse("couldn't download \(n)") }
        }
        guard let text = try? String(contentsOf: sig, encoding: .utf8),
              let signature = Data(base64Encoded: text.trimmingCharacters(in: .whitespacesAndNewlines)),
              let bytes = try? Data(contentsOf: file, options: .mappedIfSafe), signatureIsValid(signature, for: bytes) else {
            try? FileManager.default.removeItem(at: tmp)
            refuse("the download isn't signed with Reel's release key, so it wasn't installed")
        }
        switch updateKind {
        case .appImage:
            // swap the file in one step (the running copy keeps its own until it closes), keeping it runnable
            let target = URL(fileURLWithPath: appImagePath!)
            let next = target.deletingLastPathComponent().appendingPathComponent("." + target.lastPathComponent + ".new")
            do {
                try? FileManager.default.removeItem(at: next)
                try FileManager.default.moveItem(at: file, to: next)
                // rename(2) swaps it in one step, taking the new file as it is (replaceItemAt would copy the old
                // one's attributes over); then make sure it runs
                guard rename(next.path, target.path) == 0 else { throw CocoaError(.fileWriteUnknown) }
                try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: target.path)
            } catch {
                try? FileManager.default.removeItem(at: next)
                refuse("couldn't replace the AppImage: \(error.localizedDescription)")
            }
            afterQuit(run: target.path, arguments: [])
        case .installer:
            afterQuit(run: nativePath(file), arguments: ["/VERYSILENT", "/SUPPRESSMSGBOXES", "/NORESTART", "/relaunch=1"])
        case .page:
            break
        }
        reply(["tag": rel.tag])
    }

    static func download(_ rel: Release, _ name: String, to: URL) async -> Bool {
        if let url = rel.assets[name] {
            var req = URLRequest(url: url)
            req.setValue("Reel-updater", forHTTPHeaderField: "User-Agent")
            req.timeoutInterval = 600
            if let (data, resp) = try? await URLSession.shared.data(for: req), (resp as? HTTPURLResponse)?.statusCode == 200,
               (try? data.write(to: to)) != nil { return true }
        }
        guard TestEnv["REEL_UPDATE_URL"] == nil, let gh else { return false }
        return Subprocess.run(gh, ["release", "download", rel.tag, "--repo", repo, "--pattern", name, "--output", nativePath(to), "--clobber"],
                              timeout: 900).ok
    }

    /// What the launcher runs once mpv has closed (it's waiting for mpv, outside it): the new AppImage, or the
    /// installer, which opens Reel again when it's done.
    static func afterQuit(run: String, arguments: [String]) {
        guard let session = ProcessInfo.processInfo.environment["REEL_MPV_SESSION"] else { return }
        let file = URL(fileURLWithPath: session).deletingLastPathComponent().appendingPathComponent("after-quit.json")
        if let data = try? JSONSerialization.data(withJSONObject: ["run": run, "arguments": arguments]) { try? data.write(to: file) }
    }

    /// `open-page <url>`: the release page in your browser.
    static func openPage(_ url: String) -> Never {
        guard url.hasPrefix("https://") else { refuse("not a web page") }
        #if os(Windows)
        let opener = findExecutable("explorer.exe").map { ($0, [url]) }
        #else
        let opener = findExecutable("xdg-open").map { ($0, [url]) }
        #endif
        guard let (exe, args) = opener else { refuse("couldn't open a browser") }
        Subprocess.run(exe, args, timeout: 20)
        reply(OK())
    }
}
