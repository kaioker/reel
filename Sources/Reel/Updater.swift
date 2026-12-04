import AppKit
import CryptoKit

/// Checks GitHub for a newer release on launch (and from Reel → Check for Updates…),
/// and can install it in place: download, swap the app bundle, relaunch.
enum Updater {
    static let repo = "kaioker/reel"
    /// Called right before quitting to install an update (saves where playback is).
    static var willRelaunch: (() -> Void)?
    /// True while quitting to install an update (so the saved spot resumes playing, not paused).
    static var isRelaunching = false

    struct Release { var tag: String; var version: [Int]; var zipURL: URL?; var sigURL: URL? = nil }

    /// The public half of Reel's release signing key (Ed25519). An update is installed only if Reel.zip.sig — made
    /// by scripts/release-signing.swift when releasing — checks out against it. The private half never leaves the
    /// releasing Macs' Keychains.
    static let releasePublicKey = "bSTiU/Y6T8Xompi0J9ltUtIWyaQOp4VNdF1fZvNIJ8o="

    static func signatureIsValid(_ signature: Data, for data: Data) -> Bool {
        guard let raw = Data(base64Encoded: releasePublicKey),
              let key = try? Curve25519.Signing.PublicKey(rawRepresentation: raw) else { return false }
        return key.isValidSignature(signature, for: data)
    }

    static var currentVersionString: String? { Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String }

    /// "v26.48.03" / "26.48.03" → [26, 48, 3]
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

    static var gh: String? {
        ["/opt/homebrew/bin/gh", "/usr/local/bin/gh"].first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    /// gh, ditto, codesign: each gets a few minutes at most (a stuck one fails the update instead of hanging it).
    @discardableResult
    static func run(_ exe: String, _ args: [String], timeout: TimeInterval = 300) -> (Int32, String) {
        let r = Subprocess.run(exe, args, timeout: timeout)
        guard r.ending == .finished else { return (-1, "") }
        return (r.status, String(data: r.output, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "")
    }

    /// Public repos answer the GitHub API directly; private ones go through your logged-in `gh`.
    static func latest() async -> Release? {
        var req = URLRequest(url: URL(string: "https://api.github.com/repos/\(repo)/releases/latest")!)
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        req.setValue("Reel-updater", forHTTPHeaderField: "User-Agent")
        req.timeoutInterval = 15
        if let (data, resp) = try? await URLSession.shared.data(for: req), (resp as? HTTPURLResponse)?.statusCode == 200,
           let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let tag = obj["tag_name"] as? String {
            let assets = obj["assets"] as? [[String: Any]] ?? []
            func asset(_ name: String) -> URL? {
                (assets.first { ($0["name"] as? String) == name }?["browser_download_url"] as? String).flatMap(URL.init(string:))
            }
            return Release(tag: tag, version: parse(tag), zipURL: asset("Reel.zip"), sigURL: asset("Reel.zip.sig"))
        }
        guard let gh else { return nil }
        let (code, tag) = await withCheckedContinuation { c in
            DispatchQueue.global().async { c.resume(returning: run(gh, ["release", "view", "--repo", repo, "--json", "tagName", "--jq", ".tagName"], timeout: 30)) }
        }
        guard code == 0, !tag.isEmpty else { return nil }
        return Release(tag: tag, version: parse(tag), zipURL: nil)
    }

    /// `interactive`: also say "you're up to date" / "couldn't check" (menu item). On launch it stays quiet unless there's an update.
    @MainActor
    static func check(interactive: Bool, window: NSWindow?) async {
        guard let cur = currentVersionString else {
            if interactive { alert("Updates aren't available for development builds.", nil, window: window) }
            return
        }
        guard let rel = await latest() else {
            if interactive { alert("Couldn't check for updates.", "Make sure you're online" + (gh == nil ? " and the GitHub CLI is installed and logged in (brew install gh, gh auth login)." : " and logged in to GitHub (gh auth login)."), window: window) }
            return
        }
        guard isNewer(rel.version, than: parse(cur)) else {
            if interactive { alert("Reel is up to date.", "You have v\(cur), the newest version.", window: window) }
            return
        }
        let a = NSAlert()
        a.messageText = "Reel \(rel.tag) is available"
        a.informativeText = "You have v\(cur). Update now? Reel will restart."
        a.addButton(withTitle: "Update")
        a.addButton(withTitle: "Later")
        let respond: (NSApplication.ModalResponse) -> Void = { r in
            if r == .alertFirstButtonReturn { Task { await install(rel, window: window) } }
        }
        if let window { a.beginSheetModal(for: window, completionHandler: respond) } else { respond(a.runModal()) }
    }

    // MARK: Installing

    /// Why an update couldn't be installed (Reel is left as it was).
    enum InstallError: LocalizedError {
        case download, unzip, unsigned, badSignature, notReel, wrongVersion(String), damaged, cantWrite(String), couldntStart(String)
        var errorDescription: String? {
            switch self {
            case .download: return "The download didn't finish."
            case .unsigned: return "The download isn't signed with Reel's release key."
            case .badSignature: return "The download's signature doesn't match Reel's release key, so it may not be genuine."
            case .unzip: return "The download couldn't be unpacked."
            case .notReel: return "The download isn't Reel."
            case .wrongVersion(let v): return "The download is version \(v), not the one announced."
            case .damaged: return "The downloaded app is damaged (its signature doesn't check out)."
            case .cantWrite(let dir): return "Reel can't replace itself in “\(dir)”."
            case .couldntStart(let why): return "The installer couldn't start (\(why))."
            }
        }
    }

    /// The bundle Reel is installed as, and the hidden places beside it used while updating.
    private static var target: URL { Bundle.main.bundleURL }
    private static var staged: URL { target.deletingLastPathComponent().appendingPathComponent(".Reel.app.update") }
    private static var previous: URL { target.deletingLastPathComponent().appendingPathComponent(".Reel.app.previous") }
    /// Written by the swap helper when it had to put the old version back; read (and removed) at the next launch.
    private static var resultFile: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Reel/update-failed.txt")
    }
    /// Written just before quitting to update (the version being installed); the next launch checks it took.
    private static var pendingFile: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Reel/update-pending.txt")
    }
    private static var logFile: URL {
        FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0].appendingPathComponent("Logs/Reel/update.log")
    }

    /// Downloads, checks and stages the update while Reel keeps running, then quits so the helper can swap it in.
    /// Anything that goes wrong before the swap leaves Reel exactly as it was, and says why.
    @MainActor
    static func install(_ rel: Release, window: NSWindow?) async {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("reel-update-\(UUID().uuidString)")
        do {
            // (blocking work — downloading, unzipping, checking — on a plain background queue)
            try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
                DispatchQueue.global(qos: .userInitiated).async {
                    do { try prepare(rel, in: tmp); c.resume() } catch { c.resume(throwing: error) }
                }
            }
            // the version exactly as the staged app writes it ("26.49.01", leading zero and all): the helper
            // compares it as text once the app is in place
            guard let staged = shortVersion(of: staged) else { throw InstallError.notReel }
            try? FileManager.default.createDirectory(at: pendingFile.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? staged.write(to: pendingFile, atomically: true, encoding: .utf8)
            try startSwap(version: staged, tmp: tmp)
        } catch {
            try? FileManager.default.removeItem(at: staged)
            try? FileManager.default.removeItem(at: tmp)
            alert("The update couldn't be installed.", (error as? LocalizedError)?.errorDescription ?? error.localizedDescription, window: window)
            return
        }
        isRelaunching = true
        willRelaunch?()
        Library.shared.saveNow()
        NSApp.terminate(nil)
    }

    /// Download → unpack → check it's the right Reel and undamaged → copy beside the installed app → check again.
    private static func prepare(_ rel: Release, in tmp: URL) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: tmp, withIntermediateDirectories: true)
        let zip = tmp.appendingPathComponent("Reel.zip"), sig = tmp.appendingPathComponent("Reel.zip.sig")
        let env = ProcessInfo.processInfo.environment
        if let local = env["REEL_UPDATE_ZIP"] {                                         // tests: files on disk
            try fm.copyItem(at: URL(fileURLWithPath: local), to: zip)
            if let s = env["REEL_UPDATE_SIG"] { try fm.copyItem(at: URL(fileURLWithPath: s), to: sig) }
        } else if let url = rel.zipURL {
            try download(url, to: zip)
            if let s = rel.sigURL { try? download(s, to: sig) }
        } else if let gh {
            guard run(gh, ["release", "download", rel.tag, "--repo", repo, "--pattern", "Reel.zip*", "--dir", tmp.path]).0 == 0 else { throw InstallError.download }
        } else { throw InstallError.download }
        guard fm.fileExists(atPath: zip.path) else { throw InstallError.download }

        // Signed with Reel's release key? Checked before anything in the download is unpacked or run.
        guard let text = try? String(contentsOf: sig, encoding: .utf8),
              let signature = Data(base64Encoded: text.trimmingCharacters(in: .whitespacesAndNewlines)) else { throw InstallError.unsigned }
        guard let bytes = try? Data(contentsOf: zip, options: .mappedIfSafe), signatureIsValid(signature, for: bytes) else {
            throw InstallError.badSignature
        }

        let unzipped = tmp.appendingPathComponent("new")
        guard run("/usr/bin/ditto", ["-x", "-k", zip.path, unzipped.path]).0 == 0 else { throw InstallError.unzip }
        let app = unzipped.appendingPathComponent("Reel.app")
        try check(app, expected: rel.version)

        // Staged beside the installed app (same disk), so the swap after quitting is two quick renames.
        let dir = target.deletingLastPathComponent()
        guard fm.isWritableFile(atPath: dir.path) else { throw InstallError.cantWrite(dir.path) }
        try? fm.removeItem(at: staged)
        guard run("/usr/bin/ditto", [app.path, staged.path]).0 == 0 else { throw InstallError.cantWrite(dir.path) }
        try check(staged, expected: rel.version)
    }

    private static func shortVersion(of app: URL) -> String? {
        (NSDictionary(contentsOf: app.appendingPathComponent("Contents/Info.plist")) as? [String: Any])?["CFBundleShortVersionString"] as? String
    }

    /// Fetches `url` into `file` (on a background queue: this waits).
    private static func download(_ url: URL, to file: URL) throws {
        let sem = DispatchSemaphore(value: 0)
        var failure: Error? = InstallError.download
        URLSession.shared.downloadTask(with: url) { f, r, _ in
            defer { sem.signal() }
            guard let f, (r as? HTTPURLResponse)?.statusCode == 200 else { return }
            do { try FileManager.default.moveItem(at: f, to: file); failure = nil } catch { failure = error }
        }.resume()
        sem.wait()
        if let failure { throw failure }
    }

    /// It's Reel (same bundle identifier), the announced version, and its code signature verifies — which
    /// catches a damaged or half-unpacked download.
    private static func check(_ app: URL, expected: [Int]) throws {
        // read straight from the file: Bundle caches by path, and the staged copy reuses one
        let info = NSDictionary(contentsOf: app.appendingPathComponent("Contents/Info.plist")) as? [String: Any]
        guard (info?["CFBundleIdentifier"] as? String) == (Bundle.main.bundleIdentifier ?? "app.reel.player"),
              FileManager.default.isExecutableFile(atPath: app.appendingPathComponent("Contents/MacOS/Reel").path) else { throw InstallError.notReel }
        let v = info?["CFBundleShortVersionString"] as? String ?? "?"
        guard parse(v) == expected else { throw InstallError.wrongVersion(v) }
        guard run("/usr/bin/codesign", ["--verify", "--deep", "--strict", app.path]).0 == 0 else { throw InstallError.damaged }
    }

    /// The helper that swaps the staged app in once Reel has quit: the old app is moved aside (not deleted), the
    /// new one renamed into place and checked, and on any failure the old one goes back and the next launch says
    /// so. Paths go in as arguments (never pasted into the script). It logs to ~/Library/Logs/Reel/update.log.
    private static func startSwap(version: String, tmp: URL) throws {
        try? FileManager.default.createDirectory(at: logFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(at: resultFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        let script = #"""
        pid=$1 target=$2 staged=$3 previous=$4 version=$5 result=$6 tmp=$7 relaunch=$8 testBreak=$9 swap=${10}
        say() { print -r -- "$(date '+%F %T') $*" >> "$LOG" }
        fail() { say "FAILED: $1"; print -r -- "$1" > "$result" }
        ok() { [[ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$target/Contents/Info.plist" 2>/dev/null)" == "$version" ]] \
               && /usr/bin/codesign --verify --deep --strict "$target" 2>>"$LOG" }
        say "updating to $version: waiting for Reel ($pid) to quit"
        for i in {1..300}; do kill -0 $pid 2>/dev/null || break; sleep 0.2; done
        if kill -0 $pid 2>/dev/null; then fail "Reel didn't quit."; rm -rf "$staged" "$tmp"; exit 1; fi
        if [[ -x "$swap" ]]; then
          # One step: the installed app and the staged one change places, so the app is always one or the other,
          # even if this is cut off. Checked in place; a second swap puts the old one back.
          [[ $testBreak == 1 ]] && rm -f "$staged/Contents/MacOS/Reel"
          if ! "$swap" "$staged" "$target" 2>>"$LOG"; then
            fail "The new version couldn't be put in place."; rm -rf "$staged" "$tmp"
            [[ $relaunch == 1 ]] && /usr/bin/open "$target"; exit 1
          fi
          if ok; then
            /usr/bin/xattr -dr com.apple.quarantine "$target" 2>/dev/null
            rm -rf "$staged"; rm -f "$result"; say "installed $version"
          elif "$swap" "$staged" "$target" 2>>"$LOG"; then
            rm -rf "$staged"; fail "The new version didn't check out once in place, so the previous one was put back."
          else
            fail "The new version didn't check out, and the previous one couldn't be put back: it's at $staged"
          fi
          rm -rf "$tmp"
          [[ $relaunch == 1 ]] && /usr/bin/open "$target"
          exit 0
        fi
        # (an app without the swap helper: two renames)
        rm -rf "$previous"
        if ! mv "$target" "$previous"; then
          fail "The old version couldn't be moved aside."; rm -rf "$staged" "$tmp"
          [[ $relaunch == 1 ]] && /usr/bin/open "$target"; exit 1
        fi
        [[ $testBreak == 1 ]] && rm -f "$staged/Contents/MacOS/Reel"
        if mv "$staged" "$target"            && /usr/bin/codesign --verify --deep --strict "$target" 2>>"$LOG"            && [[ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$target/Contents/Info.plist" 2>/dev/null)" == "$version" ]]; then
          /usr/bin/xattr -dr com.apple.quarantine "$target" 2>/dev/null
          rm -rf "$previous"; rm -f "$result"
          say "installed $version"
        else
          rm -rf "$target" "$staged"
          if mv "$previous" "$target"; then fail "The new version didn't check out once in place, so the previous one was put back."
          else fail "The new version didn't check out, and the previous one couldn't be put back: it's at $previous"; fi
        fi
        rm -rf "$tmp"
        [[ $relaunch == 1 ]] && /usr/bin/open "$target"
        exit 0
        """#
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/zsh")
        let env = ProcessInfo.processInfo.environment
        p.arguments = ["-c", script, "reel-update", String(ProcessInfo.processInfo.processIdentifier), target.path, staged.path,
                       previous.path, version, resultFile.path, tmp.path, env["REEL_UPDATE_NOOPEN"] == nil ? "1" : "0",
                       env["REEL_UPDATE_BREAK"] == nil ? "0" : "1", swapHelper(in: tmp)]
        p.environment = ["LOG": logFile.path, "PATH": "/usr/bin:/bin:/usr/sbin:/sbin"]
        do { try p.run() } catch { throw InstallError.couldntStart(error.localizedDescription) }
    }

    /// A copy of reel-swap (in this app's Helpers) next to the download, so the helper script can still run it
    /// once the apps have changed places. "" when this app doesn't have one (the script then uses two renames).
    private static func swapHelper(in tmp: URL) -> String {
        let mine = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/reel-swap")
        let copy = tmp.appendingPathComponent("reel-swap")
        guard (try? FileManager.default.copyItem(at: mine, to: copy)) != nil else { return "" }
        return copy.path
    }

    /// At launch, after an update: tidy up anything left beside the app, and if the update was rolled back or cut
    /// off before it finished, say so (once). True if something was reported.
    @MainActor @discardableResult
    static func finishUpdate(window: NSWindow?) -> Bool {
        let fm = FileManager.default
        for leftover in [staged, previous] where leftover.path != Bundle.main.bundleURL.path && fm.fileExists(atPath: leftover.path) {
            try? fm.removeItem(at: leftover)
        }
        let pending = (try? String(contentsOf: pendingFile, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines)
        try? fm.removeItem(at: pendingFile)
        if let why = try? String(contentsOf: resultFile, encoding: .utf8) {
            try? fm.removeItem(at: resultFile)
            alert("The last update couldn't be installed.", why.trimmingCharacters(in: .whitespacesAndNewlines)
                  + " You're still on v\(currentVersionString ?? "?").", window: window)
            return true
        }
        if let pending, !pending.isEmpty, pending != currentVersionString {
            alert("The update to v\(pending) didn't finish.", "It was cut off before it was done (Reel didn't quit, or the Mac "
                  + "restarted). You're still on v\(currentVersionString ?? "?"); it'll be offered again.", window: window)
            return true
        }
        return false
    }

    @MainActor
    private static func alert(_ title: String, _ info: String?, window: NSWindow?) {
        if ProcessInfo.processInfo.environment["REEL_UPDATE_TEST"] != nil {          // tests: no dialog to block on
            print("ALERT: \(title) \(info ?? "")"); fflush(stdout); NSApp.terminate(nil); return
        }
        let a = NSAlert()
        a.messageText = title
        if let info { a.informativeText = info }
        if let window { a.beginSheetModal(for: window) } else { a.runModal() }
    }
}
