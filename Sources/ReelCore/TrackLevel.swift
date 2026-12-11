import Foundation

/// A track's own volume, relative to Reel's volume: +/- dB, so a loud track on an album can be levelled against the
/// rest. Reel's volume stays the one control for everything; a track's level is applied on top of it while it plays.
/// Below full volume it's just a lower gain; above it (a quiet track turned up while Reel is at 100%) the samples
/// themselves are amplified, with a soft limit so peaks bend instead of clipping.
package enum TrackLevel {
    package static let range: ClosedRange<Double> = -24...12
    /// What the track-volume menu offers (finer steps with ⌥⌘↑ / ⌥⌘↓).
    package static let presets: [Double] = [12, 9, 6, 4, 3, 2, 1, 0, -1, -2, -3, -4, -6, -9, -12, -18, -24]

    package static func clamp(_ db: Double) -> Double { (min(range.upperBound, max(range.lowerBound, db)) * 2).rounded() / 2 }

    /// "+3 dB", "−4.5 dB" (a real minus sign), "0 dB".
    package static func label(_ db: Double) -> String {
        let n = abs(db).truncatingRemainder(dividingBy: 1) == 0 ? String(Int(abs(db))) : String(format: "%.1f", abs(db))
        return db > 0 ? "+\(n) dB" : db < 0 ? "−\(n) dB" : "0 dB"
    }

    /// dB → amplitude factor.
    package static func factor(_ db: Double) -> Float { powf(10, Float(db) / 20) }
}
