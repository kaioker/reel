import AppKit

/// Black bars in the picture: found while it plays, cut, and remembered for the track (see Letterbox).
extension PlayerController {
    /// A new track: start from what was found the last time it played, so the window is the right shape at once.
    func startLetterbox(for track: Track) {
        ytCaptionsShown = false
        letterbox = LetterboxTracker(remembered: Prefs.cropBars ? track.cropRect : nil)
        crop = letterbox.crop
        root.needsLayout = true
    }

    func backendPicture(_ found: Letterbox.Frame?, at time: Double) {
        // not for a see-through video (its "black" is nothing at all), or while YouTube draws captions low in the picture
        guard Prefs.cropBars, !audioOnly, !videoIsTransparent, !ytCaptionsShown, current != nil else { return }
        if debugLog, TestEnv["REEL_LETTERBOX_LOG"] != nil {
            func names(_ e: Letterbox.Sides) -> String {
                [(Letterbox.Sides.top, "top"), (.left, "left"), (.bottom, "bottom"), (.right, "right")].filter { e.contains($0.0) }.map(\.1).joined(separator: " ")
            }
            print(String(format: "letterbox: %.2f s ", time) + (found.map { String(format: "x %.3f–%.3f y %.3f–%.3f, picture edges: ", $0.box.minX, $0.box.maxX, $0.box.minY, $0.box.maxY) + names($0.edges) } ?? "dark")); fflush(stdout)
        }
        if let new = letterbox.add(found, at: time) { setCrop(new, remember: true) }
    }

    func setCrop(_ new: CGRect, remember: Bool) {
        guard new != crop else { return }
        if debugLog {
            print(String(format: "letterbox: showing x %.3f–%.3f, y %.3f–%.3f of the picture", new.minX, new.maxX, new.minY, new.maxY)); fflush(stdout)
        }
        crop = new
        applyCrop()
        if remember, currentTrack?.cropRect != Letterbox.valid(new) { mutateCurrentTrack { $0.cropRect = new } }
    }

    /// Show the whole picture, and forget what this play has seen so far.
    func clearCrop() {
        letterbox = LetterboxTracker()
        setCrop(Letterbox.whole, remember: false)
    }

    /// View → Cut Black Bars.
    @objc func menuCropBars(_ sender: Any?) {
        Prefs.cropBars.toggle()
        backend?.watchPicture = Prefs.cropBars
        if Prefs.cropBars {
            letterbox = LetterboxTracker(remembered: currentTrack?.cropRect)
            setCrop(letterbox.crop, remember: false)
        } else {
            clearCrop()
        }
        toast.show(Prefs.cropBars ? "Black bars: cut" : "Black bars: shown", symbol: "crop", sticky: false)
    }
}
