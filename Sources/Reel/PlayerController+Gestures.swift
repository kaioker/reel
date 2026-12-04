import AppKit
import AVFoundation
import UniformTypeIdentifiers

/// Dragging and scrolling on the video: seek and volume.
extension PlayerController {
    // MARK: Drag gestures on the video

    /// REEL_GESTURE_TEST: drive synthetic drags through the real event handlers and snapshot the overlay.
    func runGestureTest(snapshotDir: String) {
        let v = interaction
        func ev(_ type: NSEvent.EventType, _ fx: CGFloat, _ fy: CGFloat) -> NSEvent {
            let p = v.convert(NSPoint(x: v.bounds.width * fx, y: v.bounds.height * fy), to: nil)
            return NSEvent.mouseEvent(with: type, location: p, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                                      context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
        }
        func snap(_ name: String) {
            overlay.alphaValue = 1
            if let rep = overlay.bitmapImageRepForCachingDisplay(in: overlay.bounds) {
                overlay.cacheDisplay(in: overlay.bounds, to: rep)
                try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: snapshotDir + "/" + name + ".png"))
            }
        }
        var moved = 0
        v.moveWindow = { _ in moved += 1 }
        print("before: t=\(String(format: "%.1f", backend?.currentTime ?? -1)) vol=\(volume)")
        // 1. quick drag → moves the window, no seek
        v.mouseDown(with: ev(.leftMouseDown, 0.1, 0.5))
        v.mouseDragged(with: ev(.leftMouseDragged, 0.6, 0.5))
        v.mouseUp(with: ev(.leftMouseUp, 0.6, 0.5))
        print("quick drag: window move calls=\(moved), t=\(String(format: "%.1f", backend?.currentTime ?? -1))")
        // 2. right-drag → scrub
        func rev(_ type: NSEvent.EventType, _ fx: CGFloat, _ fy: CGFloat) -> NSEvent { ev(type, fx, fy) }
        v.rightMouseDown(with: rev(.rightMouseDown, 0.1, 0.5))
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
            v.rightMouseDragged(with: rev(.rightMouseDragged, 0.4, 0.52))
            v.rightMouseDragged(with: rev(.rightMouseDragged, 0.75, 0.52))
            snap("scrub")
            v.rightMouseUp(with: rev(.rightMouseUp, 0.75, 0.52))
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                print("right-drag to 75%: t=\(String(format: "%.1f", self.backend?.currentTime ?? -1)) of \(self.backend?.duration ?? -1)")
                // 3. mouse wheel: 3 notches away from you = louder, shift-wheel = scrub
                self.volume = 0.5; self.muted = false
                for _ in 0..<3 {
                    let c = CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 1, wheel1: 1, wheel2: 0, wheel3: 0)!
                    v.scrollWheel(with: NSEvent(cgEvent: c)!)
                }
                print("wheel 3 notches up from 50%: vol=\(self.volume)")
                let before = self.backend?.currentTime ?? 0
                for _ in 0..<2 {
                    let c = CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 2, wheel1: 0, wheel2: -1, wheel3: 0)!
                    v.scrollWheel(with: NSEvent(cgEvent: c)!)
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                    print("horizontal wheel 2 notches: t \(String(format: "%.1f", before)) -> \(String(format: "%.1f", self.backend?.currentTime ?? -1))")
                    // 4. a click pauses — tried mid-clip, once playback has settled (at the very end the next
                    //    track may be starting just as the click lands)
                    self.backend?.seek(to: 2); self.backend?.play()
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                        let playing = self.backend?.isPlaying ?? false
                        v.mouseDown(with: ev(.leftMouseDown, 0.5, 0.5)); v.mouseUp(with: ev(.leftMouseUp, 0.5, 0.5))
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                            print("click toggled play: \(playing) -> \(self.backend?.isPlaying ?? false)"); fflush(stdout)
                            NSApp.terminate(nil)
                        }
                    }
                }
            }
        }
        fflush(stdout)
    }

    func gestureBegan(_ g: InteractionView.Gesture) {
        overlayHideWork?.cancel()
        if g == .volume { volumeAtDragStart = muted ? 0 : volume }
        overlay.show()
    }

    // Scroll / wheel adjusting (relative)

    func scheduleOverlayHide() {
        overlayHideWork?.cancel()
        let w = DispatchWorkItem { [weak self] in
            self?.overlay.hide(); self?.scrollTarget = nil; Prefs.volume = self?.volume ?? 1
        }
        overlayHideWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.7, execute: w)
    }

    /// `d` is trackpad points (or wheel notches ×10). Faster for long videos.
    func scrollScrub(_ d: Double) {
        if backend?.isLive == true { refuseLiveSeek(); return }
        guard let b = backend, b.duration > 0 else { return }
        let perPoint = max(0.15, b.duration / 2000)
        var t = (scrollTarget ?? b.currentTime) + d * perPoint
        t = max(0, min(t, b.duration - 0.1))
        scrollTarget = t
        if Date().timeIntervalSince(lastScrubSeek) > 0.06 { lastScrubSeek = Date(); b.seek(to: t) }
        overlay.axis = .horizontal
        overlay.fraction = CGFloat(t / b.duration)
        overlay.text = formatTime(t) + " / " + formatTime(b.duration)
        overlay.show()
        scheduleOverlayHide()
        // make sure the final position lands even if the last event was throttled
        let target = t
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
            if self?.scrollTarget == target { b.seek(to: target) }
        }
    }

    func scrollVolume(_ d: Double, precise: Bool) {
        let step = precise ? Float(d) / 300 : Float(d) * 0.05   // 300 pt swipe = full range; 5% per wheel notch
        let v = max(0, min(1, (muted ? 0 : volume) + step))
        volume = v; muted = false
        applyVolume()
        overlay.axis = .vertical
        overlay.fraction = CGFloat(v)
        overlay.text = v == 0 ? "Muted" : "\(Int((v * 100).rounded()))%"
        overlay.show()
        scheduleOverlayHide()
    }

    func scrubTo(fraction f: CGFloat, finished: Bool) {
        if backend?.isLive == true {
            overlay.axis = .horizontal; overlay.fraction = 1; overlay.text = "Live"
            if finished { overlay.hide() }
            return
        }
        guard let b = backend, b.duration > 0 else {
            overlay.axis = .horizontal; overlay.fraction = 0; overlay.text = "Can't seek"
            if finished { overlay.hide() }
            return
        }
        let t = Double(f) * b.duration
        overlay.axis = .horizontal
        overlay.fraction = f
        overlay.text = formatTime(t) + " / " + formatTime(b.duration)
        // Throttle seeks while dragging; always land exactly on release.
        if finished || Date().timeIntervalSince(lastScrubSeek) > 0.08 {
            lastScrubSeek = Date()
            b.seek(to: min(t, max(0, b.duration - 0.1)))
        }
        if finished { overlay.hide() }
    }

    func volumeDrag(delta: CGFloat, finished: Bool) {
        let v = max(0, min(1, volumeAtDragStart + Float(delta)))
        volume = v
        muted = false
        applyVolume()
        overlay.axis = .vertical
        overlay.fraction = CGFloat(v)
        overlay.text = v == 0 ? "Muted" : "\(Int((v * 100).rounded()))%"
        if finished { Prefs.volume = v; overlay.hide() }
    }

    func hudToggleMute() {
        muted.toggle()
        applyVolume()
        toast.show(muted ? "Muted" : "Sound on", symbol: muted ? "speaker.slash.fill" : "speaker.wave.2.fill", sticky: false)
    }

    // MARK: PlaylistPanelDelegate

    func panelPlay(playlist: UUID, track: UUID) { play(playlist: playlist, track: track) }

}
