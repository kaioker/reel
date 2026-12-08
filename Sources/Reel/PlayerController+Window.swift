import AppKit
import AVFoundation
import UniformTypeIdentifiers

/// Layout, resizing (aspect lock, edges, panel) and the chrome that fades in and out.
extension PlayerController {
    // MARK: Layout

    func layoutAll() {
        let W = root.bounds.width, H = root.bounds.height
        var vw = W
        if let f = fixedVideoW {
            vw = f
        } else if panelOpen && isFullscreen {
            vw = max(0, W - panelW)
        } else if panelOpen {
            // Video keeps its shape from the window height; the playlist takes whatever is left.
            vw = max(minVideoW, min(W - minPanelW, (H * aspect).rounded()))
            panelW = W - vw
        }
        videoArea.frame = NSRect(x: 0, y: 0, width: vw, height: H)
        panel.frame = NSRect(x: vw, y: 0, width: panelW, height: H)
        panel.isHidden = !(panelOpen || fixedVideoW != nil)

        let b = videoArea.bounds
        backend?.view.frame = Letterbox.frame(for: crop, source: sourceAspect, in: b)
        videoGlass.frame = b
        interaction.frame = b
        titleOverlay.frame = NSRect(x: 0, y: b.height - 44, width: b.width, height: 44)
        titleOverlay.isHidden = b.height < 120
        overlay.frame = b
        waveform.frame = b
        flash.frame = b
        toast.frame = b
        dropHighlight.frame = b
        extras.overlay.frame = b
        extras.overlay.videoAspect = aspect
        placePlaylistDot()
        message.frame = NSRect(x: 12, y: b.height / 2 - 30, width: max(0, b.width - 24), height: 60)
        message.isHidden = message.stringValue.isEmpty || b.width < 180 || b.height < 110
        let hs = max(14, min(b.height * 0.3, b.width * 0.2))
        emptyHint.font = .systemFont(ofSize: hs, weight: .semibold)
        emptyHint.sizeToFit()
        emptyHint.frame.origin = NSPoint(x: (b.width - emptyHint.frame.width) / 2, y: (b.height - emptyHint.frame.height) / 2)
        emptyHint.isHidden = current != nil
    }

    /// Mirror the traffic lights onto the right edge of the title bar (fades along with them).
    /// The title-bar view that spans the whole window width. On some Macs the traffic lights sit in a
    /// smaller group view inside it, so "close.superview" isn't always the full-width bar.
    private var titlebarHost: NSView? {
        guard let close = window.standardWindowButton(.closeButton) else { return nil }
        var v: NSView? = close.superview
        while let cur = v, cur.frame.width < window.frame.width - 1, let up = cur.superview, up !== window.contentView?.superview { v = up }
        return v ?? close.superview
    }

    /// Mirror the close button onto the right edge, measured in whole-window coordinates so it lines
    /// up however macOS nests the buttons (notch laptops, other OS versions).
    private func placePlaylistDot() {
        guard let close = window.standardWindowButton(.closeButton), let host = titlebarHost else { return }
        if playlistDot.superview !== host { host.addSubview(playlistDot) }
        let c = close.convert(close.bounds, to: nil)          // close button in window coordinates
        let W = window.frame.width, H = window.frame.height
        let mirrored = NSRect(x: W - c.maxX, y: c.minY, width: c.width, height: c.height)
        playlistDot.frame = host.convert(mirrored, from: nil)
        playlistDot.isHidden = isFullscreen
        panel.titleRowCenterFromTop = H - c.midY
        interaction.titleStripHeight = max(28, (H - c.midY) * 2)
        panel.titleRowRightInset = c.maxX + 6
        playlistDot.active = window.isKeyWindow
    }
    func windowDidBecomeKey(_ notification: Notification) { playlistDot.active = true }
    func windowDidResignKey(_ notification: Notification) { playlistDot.active = false }
    func windowDidResize(_ notification: Notification) { placePlaylistDot() }

    // MARK: Resizing (QuickTime-style aspect lock, tiny minimum)

    func windowWillResize(_ sender: NSWindow, to frameSize: NSSize) -> NSSize {
        if isFullscreen { return frameSize }
        if panelOpen {
            // Not picky: height sets the video size (at its aspect), the playlist absorbs the width.
            let s = sender.screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1e5, height: 1e5)
            var H = min(frameSize.height, s.height)
            var vw = max(minVideoW, H * aspect)
            var W = min(frameSize.width, s.width)
            if W - vw < minPanelW {               // too narrow for both → the video gives way
                vw = max(minVideoW, W - minPanelW); H = vw / aspect
                W = max(W, vw + minPanelW)
            }
            if H < minHeightWithPanel {           // never shorter than 250 with the playlist open
                H = min(minHeightWithPanel, s.height); vw = H * aspect
                W = max(W, vw + minPanelW)
            }
            if W - vw > maxPanelW { W = vw + maxPanelW }
            return NSSize(width: W.rounded(), height: H.rounded())
        }
        let pw = panelOpen ? panelW : 0
        // Decide which side leads relative to where the drag *started* (not the last step), so a
        // corner drag never flip-flops between two sizes. The window keeps its aspect and the
        // cursor simply drifts off the corner, like QuickTime.
        let cur = (resizeStart ?? sender.frame).size
        let dw = abs(frameSize.width - cur.width), dh = abs(frameSize.height - cur.height)
        var vw = max(minVideoW, frameSize.width - pw)
        var vh: CGFloat
        if dw >= dh {
            vh = vw / aspect
        } else {
            vh = frameSize.height
            vw = max(minVideoW, vh * aspect)
            vh = vw / aspect
        }
        if let s = sender.screen?.visibleFrame {
            if vw + pw > s.width { vw = s.width - pw; vh = vw / aspect }
            if vh > s.height { vh = s.height; vw = vh * aspect }
        }
        return NSSize(width: (vw + pw).rounded(), height: vh.rounded())
    }

    func animate(to frame: NSRect, duration: TimeInterval = 0.22, completion: (() -> Void)? = nil) {
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = duration
            ctx.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            window.animator().setFrame(frame, display: true)
        }, completionHandler: { completion?() })
    }

    private var screenFrame: NSRect { (window.screen ?? NSScreen.main)?.visibleFrame ?? window.frame }

    /// Positions a new window size relative to the old frame, keeping whichever screen edges the
    /// window is parked against (e.g. bottom-left corner stays bottom-left), defaulting to the
    /// top-left corner, and always keeping the whole window on screen.
    func place(_ size: NSSize, from f: NSRect) -> NSRect {
        let s = screenFrame
        let eps: CGFloat = 12
        let atLeft = abs(f.minX - s.minX) < eps, atRight = abs(f.maxX - s.maxX) < eps
        let atBottom = abs(f.minY - s.minY) < eps, atTop = abs(f.maxY - s.maxY) < eps
        let w = min(size.width, s.width), h = min(size.height, s.height)
        var x = (atRight && !atLeft) ? f.maxX - w : f.minX
        var y = (atBottom && !atTop) ? f.minY : f.maxY - h
        if atRight && !atLeft { x = s.maxX - w }
        if atBottom && !atTop { y = s.minY }
        if atLeft { x = s.minX }
        if atTop && !atBottom { y = s.maxY - h }
        x = min(max(x, s.minX), s.maxX - w)
        y = min(max(y, s.minY), s.maxY - h)
        return NSRect(x: x, y: y, width: w, height: h).integral
    }

    /// Largest video size with this aspect that fits on screen next to `extraW` of panel.
    func clampVideo(_ vw: CGFloat, extraW: CGFloat) -> NSSize {
        let s = screenFrame
        var w = max(minVideoW, vw), h = w / aspect
        if w + extraW > s.width { w = s.width - extraW; h = w / aspect }
        if h > s.height { h = s.height; w = h * aspect }
        return NSSize(width: w, height: h)
    }

    /// Reshape the window to the current aspect ratio while keeping the video's on-screen *area*,
    /// so a tiny window stays tiny when a 4K (or portrait) video loads.
    func fitFrameToAspect(animate anim: Bool = true) {
        guard !isFullscreen, !window.inLiveResize, fixedVideoW == nil else { return }
        let f = window.frame
        let pw = panelOpen ? panelW : 0
        let area = max(minVideoW * minVideoW / aspect, (f.width - pw) * f.height)
        let v = clampVideo((area * aspect).squareRoot(), extraW: pw)
        let target = place(NSSize(width: v.width + pw, height: v.height), from: f)
        if target.equalTo(f) { return }
        if anim { animate(to: target) } else { window.setFrame(target, display: true) }
    }

    func setPanel(open: Bool) {
        guard open != panelOpen, fixedVideoW == nil else { return }
        if open { panel.showPlaying() }        // not where you were browsing: what's playing
        if isFullscreen {
            panelOpen = open
            updateOpacity()
            root.needsLayout = true
            return
        }
        let f = window.frame
        if open {
            // Keep the video size, but at least 250 px tall so the playlist is usable;
            // only shrink it if video + playlist can't fit on screen.
            let grownW = f.height < minHeightWithPanel ? minHeightWithPanel * aspect : f.width
            let v = clampVideo(grownW, extraW: panelW)
            let target = place(NSSize(width: v.width + panelW, height: v.height), from: f)
            restoreFrame = f
            openedFrame = target
            panelOpen = true
            fixedVideoW = v.width
            updateOpacity()
            root.needsLayout = true
            animate(to: target) { [weak self] in
                self?.fixedVideoW = nil
                self?.root.needsLayout = true
                self?.panel.revealCurrent(animated: false)
            }
        } else {
            func same(_ a: NSRect, _ b: NSRect) -> Bool {
                abs(a.minX - b.minX) < 2 && abs(a.minY - b.minY) < 2 && abs(a.width - b.width) < 2 && abs(a.height - b.height) < 2
            }
            var target: NSRect
            if let r = restoreFrame, let o = openedFrame, same(o, f) {
                target = r   // nothing changed while open: go back exactly where we were
            } else if let r = restoreFrame {
                // Back to the size from before the playlist opened (reshaped, same area, if a
                // differently shaped video loaded meanwhile), anchored where the window is now.
                var size = r.size
                if abs(size.width / max(1, size.height) - aspect) > 0.01 {
                    let area = size.width * size.height
                    size = NSSize(width: (area * aspect).squareRoot(), height: (area / aspect).squareRoot())
                }
                target = place(clampVideo(size.width, extraW: 0), from: f)
            } else {
                let v = clampVideo(f.width - panelW, extraW: 0)
                target = place(v, from: f)
            }
            fixedVideoW = target.width
            animate(to: target) { [weak self] in
                guard let self else { return }
                self.panelOpen = false
                self.fixedVideoW = nil
                self.updateOpacity()
                self.restoreFrame = nil
                self.root.needsLayout = true
            }
        }
    }

    /// After you drag-resize, pull the window back fully on screen if it went past an edge.
    func windowWillStartLiveResize(_ notification: Notification) { resizeStart = window.frame }

    func windowDidEndLiveResize(_ notification: Notification) {
        resizeStart = nil
        if panelOpen { UserDefaults.standard.set(Double(panelW), forKey: "panelWidth") }
        let f = window.frame
        if !screenFrame.contains(f.insetBy(dx: 1, dy: 1)) { animate(to: place(f.size, from: f), duration: 0.15) }
    }
    func windowDidExitFullScreen(_ notification: Notification) { fitFrameToAspect() }
    func windowWillClose(_ notification: Notification) { saveState() }

    func saveState() {
        Library.shared.saveNow()
        guard !isFullscreen else { return }
        var f = window.frame
        if panelOpen {
            f.size.width -= panelW
            f.size.height = f.size.width / aspect
            f.origin.y = window.frame.maxY - f.size.height
        }
        UserDefaults.standard.set(NSStringFromRect(f), forKey: "videoFrame")
        UserDefaults.standard.set(panelOpen, forKey: "panelOpen")
    }

    // MARK: Chrome (HUD + title bar fade)

    private func setChrome(_ visible: Bool) {
        guard visible != chromeVisible else { return }
        chromeVisible = visible
        if videoIsTransparent { refreshBackdrop() }
        if debugLog { print("chrome", visible ? "shown" : "hidden"); fflush(stdout) }
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = visible ? 0.12 : 0.35
            titleOverlay.animator().alphaValue = visible ? 1 : 0
            (titlebarHost ?? window.standardWindowButton(.closeButton)?.superview)?.animator().alphaValue = visible ? 1 : 0
        }
        if !visible && isFullscreen { NSCursor.setHiddenUntilMouseMoves(true) }
    }

    func pokeChrome() {
        setChrome(true)
        scheduleHide(after: 1.5)
    }

    /// Controls stay up only while the mouse is moving, or while it rests on the transport bar.
    func scheduleHide(after t: TimeInterval) {
        hideTimer?.invalidate()
        hideTimer = Timer.scheduledTimer(withTimeInterval: t, repeats: false) { [weak self] _ in
            guard let self else { return }
            if self.interaction.gesture != .none { self.scheduleHide(after: 0.5); return }
            self.setChrome(false)
        }
    }

    func showMessage(_ s: String) {
        message.stringValue = s
        root.needsLayout = true
    }

    func backendNotice(_ text: String) { showMessage(text) }
    func backendSeekFailed() { toast.show("Can't jump there in this video", symbol: "exclamationmark.triangle.fill", sticky: false) }

}
