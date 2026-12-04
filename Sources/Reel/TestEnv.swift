import Foundation

/// Reel's test switches: REEL_… environment variables that point it at test playlists, put windows on a chosen
/// display, run a scenario, hand the updater a local file, and so on. Only test builds read them — built with
/// REEL_TESTING=1 (scripts/test.sh does); the app build.sh / release.sh make behaves the same whatever its
/// environment says. (Three diagnostics work in any build: REEL_DEBUG and REEL_FFLOG for logging, and
/// REEL_SOFTWARE_DECODE to turn hardware decoding off.)
enum TestEnv {
    #if REEL_TESTING
    static let values = ProcessInfo.processInfo.environment.filter { $0.key.hasPrefix("REEL_") }
    #else
    static let values: [String: String] = [:]
    #endif
    static subscript(_ key: String) -> String? { values[key] }
}
