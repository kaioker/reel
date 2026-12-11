import UniformTypeIdentifiers
import ReelCore

/// Reel's own playlist file: `.reel` (JSON inside). Declared in Info.plist so Finder shows it with Reel's
/// icon and double-clicking opens Reel. Older `.json` exports still import.
extension UTType {
    /// Its own document type (JSON inside, but not declared as JSON/text: Finder would draw the text as the icon).
    static let reelPlaylist = UTType(exportedAs: "app.reel.reel-playlist", conformingTo: .data)
}
