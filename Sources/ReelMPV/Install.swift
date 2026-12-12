import Foundation
import ReelCore

/// Linux: `reel-mpv --install` puts Reel in your apps menu and in "Open with" for videos, music and .reel
/// playlists, for you alone (files under ~/.local/share, nothing system-wide, no password). It points at the
/// AppImage where it is now, so run it again if you move the AppImage. `--uninstall` takes it all away again.
enum Installer {
    static let mimeTypes = "video/mp4;video/x-matroska;video/webm;video/quicktime;video/x-msvideo;video/mpeg;video/ogg;" +
        "video/x-flv;video/3gpp;audio/mpeg;audio/mp4;audio/flac;audio/ogg;audio/x-wav;audio/webm;application/x-reel-playlist;"

    static var dataHome: URL {
        if let d = ProcessInfo.processInfo.environment["XDG_DATA_HOME"], d.hasPrefix("/") { return URL(fileURLWithPath: d) }
        return URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(".local/share")
    }
    static var desktopFile: URL { dataHome.appendingPathComponent("applications/reel.desktop") }
    static var iconFile: URL { dataHome.appendingPathComponent("icons/hicolor/256x256/apps/reel.png") }
    static var mimeFile: URL { dataHome.appendingPathComponent("mime/packages/reel-playlist.xml") }

    /// What to run: the AppImage itself (the AppImage's runtime says where it is), else this program.
    static var target: String? {
        if let a = ProcessInfo.processInfo.environment["APPIMAGE"], FileManager.default.isExecutableFile(atPath: a) { return a }
        return Bundle.main.executablePath
    }

    /// The icon: inside the AppImage, or beside the program.
    static var icon: URL? {
        var places: [URL] = []
        if let d = ProcessInfo.processInfo.environment["APPDIR"] { places.append(URL(fileURLWithPath: d).appendingPathComponent("reel.png")) }
        if let me = Bundle.main.executableURL?.deletingLastPathComponent() {
            places += [me.appendingPathComponent("reel.png"), me.appendingPathComponent("../../reel.png").standardized]
        }
        return places.first { FileManager.default.fileExists(atPath: $0.path) }
    }

    static func install() -> Never {
        guard let target else { fail("couldn't tell where Reel is") }
        let fm = FileManager.default
        do {
            for f in [desktopFile, iconFile, mimeFile] {
                try fm.createDirectory(at: f.deletingLastPathComponent(), withIntermediateDirectories: true)
            }
            // a path with spaces is quoted, and a desktop entry's own escapes (\, ", `, $) are escaped
            let exec = "\"" + target.replacingOccurrences(of: "\\", with: "\\\\\\\\").replacingOccurrences(of: "\"", with: "\\\"")
                .replacingOccurrences(of: "`", with: "\\`").replacingOccurrences(of: "$", with: "\\$") + "\""
            let entry = """
                [Desktop Entry]
                Type=Application
                Name=Reel
                GenericName=Video Player
                Comment=A small video player that stays on top
                Exec=\(exec) %F
                TryExec=\(target)
                Icon=reel
                Terminal=false
                Categories=AudioVideo;Video;Player;
                Keywords=video;player;playlist;youtube;
                MimeType=\(mimeTypes)

                """
            try entry.write(to: desktopFile, atomically: true, encoding: .utf8)
            if let icon {
                try? fm.removeItem(at: iconFile)
                try fm.copyItem(at: icon, to: iconFile)
            }
            let mime = """
                <?xml version="1.0" encoding="UTF-8"?>
                <mime-info xmlns="http://www.freedesktop.org/standards/shared-mime-info">
                  <mime-type type="application/x-reel-playlist">
                    <comment>Reel playlist</comment>
                    <icon name="reel"/>
                    <glob pattern="*.reel"/>
                  </mime-type>
                </mime-info>

                """
            try mime.write(to: mimeFile, atomically: true, encoding: .utf8)
        } catch {
            fail("couldn't add Reel to your apps: \(error.localizedDescription)")
        }
        refresh()
        print("""
            Reel is in your apps menu, and in "Open with" for videos, music and .reel playlists.
            It runs \(target)
            (if you move it, run --install again; --uninstall takes Reel out of the menu).
            """)
        exit(0)
    }

    static func uninstall() -> Never {
        var removed = 0
        for f in [desktopFile, iconFile, mimeFile] where FileManager.default.fileExists(atPath: f.path) {
            do { try FileManager.default.removeItem(at: f); removed += 1 } catch { fail("couldn't remove \(f.path): \(error.localizedDescription)") }
        }
        refresh()
        print(removed > 0 ? "Reel is out of your apps menu. (Your playlists are kept; the AppImage is where you left it.)"
                          : "Reel wasn't in your apps menu.")
        exit(0)
    }

    /// Let the desktop know (whichever of these tools the system has; menus also notice on their own).
    static func refresh() {
        for (tool, args) in [("update-mime-database", [dataHome.appendingPathComponent("mime").path]),
                             ("update-desktop-database", [dataHome.appendingPathComponent("applications").path]),
                             ("gtk-update-icon-cache", ["-q", "-t", dataHome.appendingPathComponent("icons/hicolor").path]),
                             ("kbuildsycoca6", ["--noincremental"]), ("kbuildsycoca5", ["--noincremental"])] {
            guard let exe = findExecutable(tool) else { continue }
            _ = Subprocess.run(exe, args, timeout: 30)
        }
    }
}

#if os(Linux)
// (Foundation brings in the C library: glibc, or musl in the static Linux build)
#if canImport(Glibc)
private let streamSocket = Int32(SOCK_STREAM.rawValue)
#else
private let streamSocket = Int32(SOCK_STREAM)
#endif

/// One Reel at a time on Linux too: mpv listens on a socket in your runtime folder; opening files while Reel is
/// open (a file manager's "Open with") sends them to it, and starting Reel again with nothing to open just ends.
enum OneReel {
    static var socketPath: String? {
        guard let dir = ProcessInfo.processInfo.environment["XDG_RUNTIME_DIR"], dir.hasPrefix("/") else { return nil }
        return dir + "/reel-mpv.sock"
    }

    static func handOff(_ arguments: [String]) {
        guard let path = socketPath else { return }
        let fd = socket(AF_UNIX, streamSocket, 0)
        guard fd >= 0 else { return }
        defer { close(fd) }
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        guard bytes.count < MemoryLayout.size(ofValue: addr.sun_path) else { return }
        withUnsafeMutableBytes(of: &addr.sun_path) { raw in
            for (i, b) in bytes.enumerated() { raw[i] = b }
        }
        let connected = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        guard connected == 0 else { return }       // none open (or a stale socket mpv will replace)
        if arguments.isEmpty { exit(0) }
        let cwd = FileManager.default.currentDirectoryPath
        let paths = arguments.map { $0.contains("://") || $0.hasPrefix("/") ? $0 : URL(fileURLWithPath: $0, relativeTo: URL(fileURLWithPath: cwd, isDirectory: true)).standardizedFileURL.path }
        guard let list = try? JSONSerialization.data(withJSONObject: paths),
              let message = try? JSONSerialization.data(withJSONObject: ["command": ["script-message-to", "reel", "open", String(decoding: list, as: UTF8.self)]])
        else { return }
        let line = Array(message) + [10]
        if line.withUnsafeBytes({ send(fd, $0.baseAddress, $0.count, Int32(MSG_NOSIGNAL)) }) == line.count { exit(0) }
    }
}
#endif
