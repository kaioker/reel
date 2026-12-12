import Foundation
import ReelCore

/// What reel-mpv remembers between runs that isn't part of a playlist: where you left off (playlist, track and
/// spot), the playlist you used last, and your place in long videos. The Mac app keeps the same things in its
/// settings; reel-mpv keeps them in one small JSON file, so it works the same way on every system:
///
///   Linux    $XDG_CONFIG_HOME/reel/state.json (normally ~/.config/reel/state.json)
///   Windows  %APPDATA%\Reel\state.json
///   macOS    ~/Library/Application Support/Reel/reel-mpv-state.json  (beside the Mac app's playlists)
///
/// Test builds read REEL_STATE instead.
struct State: Codable {
    struct Resume: Codable {
        var playlist: UUID
        var track: UUID
        var time: Double
    }
    var resume: Resume?
    var lastPlaylist: UUID?
    /// A long video's spot, by its source (so the same video in any playlist): [seconds, when it was saved].
    var positions: [String: [Double]] = [:]
    /// mpv's volume and whether shuffle was on, as you left them.
    var volume: Double?
    var shuffle: Bool?
    /// Cut black bars that are part of a video's picture (on unless you turned it off), as the Mac's ⇧⌘B.
    var cutBars: Bool?
    /// Windows: Reel's keys work with the pointer over it while another app is active (on unless turned off).
    var hoverKeys: Bool?
    /// When Reel last asked GitHub for a newer release (once a day).
    var updateChecked: Date?
    /// The last changes to playlists, newest last, for undo (see Editing.swift). Optional in the file, so state
    /// saved before undo existed still reads.
    private var undoSteps: [Backend.UndoStep]?
    var undo: [Backend.UndoStep] {
        get { undoSteps ?? [] }
        set { undoSteps = newValue.isEmpty ? nil : newValue }
    }

    /// The Mac app's rule: videos at least this long remember where you stopped (30 s in and 30 s from the end).
    static let resumeMinDuration: Double = 10 * 60

    static var url: URL {
        if let o = TestEnv["REEL_STATE"] { return URL(fileURLWithPath: o) }
        let env = ProcessInfo.processInfo.environment
        let home = FileManager.default.homeDirectoryForCurrentUser
        #if os(Windows)
        let base = env["APPDATA"].map { URL(fileURLWithPath: $0, isDirectory: true) }
            ?? home.appendingPathComponent("AppData/Roaming", isDirectory: true)
        return base.appendingPathComponent("Reel/state.json")
        #elseif os(macOS)
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("Reel/reel-mpv-state.json")
        #else
        let base = env["XDG_CONFIG_HOME"].flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0, isDirectory: true) }
            ?? home.appendingPathComponent(".config", isDirectory: true)
        return base.appendingPathComponent("reel/state.json")
        #endif
    }

    static func load() -> State {
        guard let data = try? Data(contentsOf: url), let s = try? JSONDecoder().decode(State.self, from: data) else { return State() }
        return s
    }

    func save() {
        let u = Self.url
        guard let data = try? JSONEncoder().encode(self) else { return }
        try? FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: u, options: .atomic)
    }

    func position(for source: String) -> Double? { positions[source]?.first }

    /// Remembers the spot in a long video, or forgets it (near the start or end, or a short video).
    mutating func remember(source: String, time: Double, duration: Double) {
        if duration >= Self.resumeMinDuration && time > 30 && time < duration - 30 {
            positions[source] = [time, Date().timeIntervalSince1970]
            if positions.count > 300 {                                   // keep the most recent 300
                for (k, _) in positions.sorted(by: { ($0.value.last ?? 0) < ($1.value.last ?? 0) }).prefix(positions.count - 300) {
                    positions[k] = nil
                }
            }
        } else {
            positions[source] = nil
        }
    }
}
