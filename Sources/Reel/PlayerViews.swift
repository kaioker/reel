import AppKit
import AVFoundation
import UniformTypeIdentifiers

/// The views and window classes the player is made of (PlayerController puts them together).

/// Transparent layer over the video.
/// left click = play/pause · left drag = move the window · double-click = full screen
/// right drag (or ⌃-drag / two-finger-click drag): ←→ scrub, ↑↓ volume · right click = menu
/// two-finger scroll / wheel: adjust without clicking
final class InteractionView: NSView, RightClickHandling {
    enum Gesture { case none, pending, adjustPending, move, scrub, volume }
    enum ScrollAxis { case none, horizontal, vertical }

    var onClick: (() -> Void)?
    /// Height of the title strip at the top (where the window buttons and title sit). A click there only
    /// brings Reel forward — it never plays/pauses.
    var titleStripHeight: CGFloat = 32
    var onDoubleClick: (() -> Void)?
    var onDrop: ((NSPasteboard) -> Bool)?
    var onContextMenu: ((NSEvent) -> Void)?
    var onGestureBegin: ((Gesture) -> Void)?
    var onScrub: ((CGFloat, Bool) -> Void)?    // (fraction across the video 0…1, finished)
    var onVolume: ((CGFloat, Bool) -> Void)?   // (change since drag start, +1 = full height up, finished)
    var onScrollScrub: ((Double) -> Void)?     // + = forward (trackpad points, or wheel notches ×10)
    var onScrollVolume: ((Double, Bool) -> Void)? // (+ = louder, precise trackpad?)
    var onScrollEnded: (() -> Void)?
    lazy var moveWindow: (NSEvent) -> Void = { [weak self] e in self?.window?.performDrag(with: e) }

    private var downEvent: NSEvent?
    private var start = NSPoint.zero
    private(set) var gesture: Gesture = .none
    private var scrollAxis: ScrollAxis = .none
    private var scrollAccum = CGSize.zero

    override init(frame: NSRect) {
        super.init(frame: frame)
        // for VoiceOver: what this is and how to drive it (the gestures have keyboard equivalents)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Video")
        setAccessibilityHelp("Space plays or pauses, ← → skip 10 seconds, ↑ ↓ change track. Right-click for more.")
        registerForDraggedTypes([.fileURL, .URL, .string])
    }
    required init?(coder: NSCoder) { fatalError() }

    override var mouseDownCanMoveWindow: Bool { false }
    /// A click plays/pauses (and a drag moves the window) even when Reel isn't the active app.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    private var isFullscreen: Bool { window?.styleMask.contains(.fullScreen) ?? false }

    // MARK: Left button: click / move window

    override func mouseDown(with e: NSEvent) {
        if e.modifierFlags.contains(.control) { rightMouseDown(with: e); return }
        downEvent = e
        start = convert(e.locationInWindow, from: nil)
        gesture = .pending
        if e.clickCount == 2 { gesture = .none; onDoubleClick?() }
    }

    override func mouseDragged(with e: NSEvent) {
        if gesture == .adjustPending || gesture == .scrub || gesture == .volume { rightMouseDragged(with: e); return }
        guard gesture == .pending else { return }
        let p = convert(e.locationInWindow, from: nil)
        guard hypot(p.x - start.x, p.y - start.y) >= 4 else { return }
        if isFullscreen {
            gesture = .adjustPending; rightMouseDragged(with: e)   // nothing to move in full screen
        } else if let down = downEvent {
            gesture = .move
            moveWindow(down)
        }
    }

    override func mouseUp(with e: NSEvent) {
        if gesture == .adjustPending || gesture == .scrub || gesture == .volume { rightMouseUp(with: e); return }
        if gesture == .pending, e.clickCount == 1, convert(e.locationInWindow, from: nil).y < bounds.height - titleStripHeight { onClick?() }
        gesture = .none
        downEvent = nil
    }

    // MARK: Right button: drag to adjust, click for the menu

    override func rightMouseDown(with e: NSEvent) {
        downEvent = e
        start = convert(e.locationInWindow, from: nil)
        gesture = .adjustPending
    }

    override func rightMouseDragged(with e: NSEvent) {
        let p = convert(e.locationInWindow, from: nil)
        let dx = p.x - start.x, dy = p.y - start.y
        switch gesture {
        case .adjustPending:
            guard hypot(dx, dy) >= 3 else { return }
            gesture = abs(dx) >= abs(dy) ? .scrub : .volume
            onGestureBegin?(gesture)
            rightMouseDragged(with: e)
        case .scrub: onScrub?(max(0, min(1, p.x / max(1, bounds.width))), false)
        case .volume: onVolume?(dy / max(bounds.height, 200), false)
        default: break
        }
    }

    override func rightMouseUp(with e: NSEvent) {
        let p = convert(e.locationInWindow, from: nil)
        switch gesture {
        case .adjustPending:   // plain right click → menu
            onContextMenu?(e)
        case .scrub: onScrub?(max(0, min(1, p.x / max(1, bounds.width))), true)
        case .volume: onVolume?((p.y - start.y) / max(bounds.height, 200), true)
        default: break
        }
        gesture = .none
        downEvent = nil
    }

    // Menu is shown on right-button *release* (so right-drag can adjust instead).
    override func menu(for event: NSEvent) -> NSMenu? { nil }

    // Two-finger scroll (trackpad) or mouse wheel. Fingers right = forward, fingers up = louder.
    override func scrollWheel(with e: NSEvent) {
        if !e.momentumPhase.isEmpty { return }       // no coasting: stop where your fingers stop
        let flip: CGFloat = e.isDirectionInvertedFromDevice ? 1 : -1
        let fx = e.scrollingDeltaX * flip            // + = fingers moved right
        let fy = -e.scrollingDeltaY * flip           // + = fingers moved up
        let precise = e.hasPreciseScrollingDeltas
        if e.phase.contains(.began) || e.phase.isEmpty && !precise { scrollAxis = .none; scrollAccum = .zero }
        if scrollAxis == .none {
            scrollAccum.width += fx; scrollAccum.height += fy
            if precise && hypot(scrollAccum.width, scrollAccum.height) < 3 && !e.phase.isEmpty { return }
            scrollAxis = abs(scrollAccum.width) > abs(scrollAccum.height) ? .horizontal : .vertical
        }
        switch scrollAxis {
        case .horizontal: onScrollScrub?(Double(precise ? fx : fx * 10))
        case .vertical: onScrollVolume?(Double(fy), precise)
        case .none: break
        }
        if e.phase.contains(.ended) || e.phase.contains(.cancelled) { scrollAxis = .none; onScrollEnded?() }
        if e.phase.isEmpty && !precise { onScrollEnded?() }
    }

    /// Return false to refuse the drag (nothing addable in it).
    var onDragEnter: ((NSPasteboard) -> Bool)?
    var onDragExit: (() -> Void)?
    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        (onDragEnter?(sender.draggingPasteboard) ?? true) ? .copy : []
    }
    override func draggingExited(_ sender: NSDraggingInfo?) { onDragExit?() }
    override func draggingEnded(_ sender: NSDraggingInfo) { onDragExit?() }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        onDragExit?()
        return onDrop?(sender.draggingPasteboard) ?? false
    }
}

/// While dragging, the video itself becomes the bar: everything past the current
/// position is dimmed (left→right for time, bottom→top for volume) with a readout in the middle.
final class GestureOverlay: NSView {
    enum Axis { case horizontal, vertical }
    var axis: Axis = .horizontal { didSet { needsDisplay = true } }
    var fraction: CGFloat = 0 { didSet { needsDisplay = true } }
    var text: String = "" { didSet { needsDisplay = true } }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        alphaValue = 0
    }
    required init?(coder: NSCoder) { fatalError() }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        let b = bounds
        let f = max(0, min(1, fraction))
        let dim: NSRect, edge: NSRect
        switch axis {
        case .horizontal:
            let x = (b.width * f).rounded()
            dim = NSRect(x: x, y: 0, width: b.width - x, height: b.height)
            edge = NSRect(x: x - 1, y: 0, width: 2, height: b.height)
        case .vertical:
            let y = (b.height * f).rounded()
            dim = NSRect(x: 0, y: y, width: b.width, height: b.height - y)
            edge = NSRect(x: 0, y: y - 1, width: b.width, height: 2)
        }
        NSColor.black.withAlphaComponent(0.45).setFill()
        dim.fill()
        NSColor.white.withAlphaComponent(0.55).setFill()
        edge.fill()

        guard !text.isEmpty else { return }
        let size = max(11, min(24, b.height * 0.16, b.width * 0.09))
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: size, weight: .semibold),
            .foregroundColor: NSColor.white,
        ]
        let str = NSAttributedString(string: text, attributes: attrs)
        let ts = str.size()
        let pill = NSRect(x: b.midX - ts.width / 2 - size * 0.6, y: b.midY - ts.height / 2 - size * 0.25,
                          width: ts.width + size * 1.2, height: ts.height + size * 0.5)
        NSColor.black.withAlphaComponent(0.55).setFill()
        NSBezierPath(roundedRect: pill, xRadius: pill.height / 2, yRadius: pill.height / 2).fill()
        str.draw(at: NSPoint(x: b.midX - ts.width / 2, y: b.midY - ts.height / 2))
    }

    func show() { animator().alphaValue = 1 }
    func hide() {
        NSAnimationContext.runAnimationGroup { ctx in ctx.duration = 0.3; self.animator().alphaValue = 0 }
    }
}

/// Views that handle right-click / right-drag themselves (icon menu, seek, volume).
protocol RightClickHandling: NSView {}

/// Reel's application object. Any click on Reel's window (left or right) brings Reel forward *and* does
/// what the click does. While Reel isn't active, AppKit would otherwise spend a right-click just focusing
/// the window (the menu needed a second click), so right-button events go straight to the player.
final class ReelApplication: NSApplication {
    override func sendEvent(_ event: NSEvent) {
        if !isActive, [.leftMouseDown, .rightMouseDown, .otherMouseDown].contains(event.type), let w = event.window as? PlayerWindow {
            activate(ignoringOtherApps: true)
            w.makeKeyAndOrderFront(nil)
        }
        if !isActive, [.rightMouseDown, .rightMouseDragged, .rightMouseUp].contains(event.type),
           let w = event.window as? PlayerWindow {
            w.sendEvent(event)
            return
        }
        super.sendEvent(event)
    }
}

/// The player window. Right-clicks (menu) and right-drags (seek / volume) work even when Reel
/// isn't focused — normally macOS would spend that click just bringing the window forward.
final class PlayerWindow: NSWindow {
    private weak var rightTarget: NSView?

    override func sendEvent(_ event: NSEvent) {
        // Clicking away from a name you're editing just finishes the rename; the click is used up
        // (it doesn't also play/pause the video or start a track).
        if [.leftMouseDown, .rightMouseDown, .otherMouseDown].contains(event.type),
           let field = (firstResponder as? NSTextView)?.delegate as? TripleClickField, field.editingName,
           !field.bounds.contains(field.convert(event.locationInWindow, from: nil)) {
            makeFirstResponder(contentView)   // ends editing → commits the name
            return
        }
        switch event.type {
        case .rightMouseDown:
            // Same path focused or not: hand it to the nearest view that handles right-clicks.
            if let frameView = contentView?.superview,
               var v = frameView.hitTest(frameView.convert(event.locationInWindow, from: nil)) as NSView? {
                while !(v is RightClickHandling), let up = v.superview { v = up }
                if v is RightClickHandling {
                    rightTarget = v
                    v.rightMouseDown(with: event)
                    return
                }
            }
        case .rightMouseDragged:
            if let t = rightTarget { t.rightMouseDragged(with: event); return }
        case .rightMouseUp:
            if let t = rightTarget { rightTarget = nil; t.rightMouseUp(with: event); return }
        default: break
        }
        super.sendEvent(event)
    }
}

final class RootView: NSView {
    var layoutHandler: (() -> Void)?
    var onMouseMoved: (() -> Void)?
    var onMouseExited: (() -> Void)?
    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        // Not quite clear: macOS sends clicks and drags *through* fully transparent pixels to the
        // window behind, which made drops miss Reel whenever the glass backdrop was showing.
        layer?.backgroundColor = NSColor(white: 0, alpha: 0.012).cgColor
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }
    required init?(coder: NSCoder) { fatalError() }
    override func layout() { super.layout(); layoutHandler?() }
    override func mouseMoved(with event: NSEvent) { onMouseMoved?() }
    override func mouseEntered(with event: NSEvent) { onMouseMoved?() }
    override func mouseExited(with event: NSEvent) { onMouseExited?() }
    override var acceptsFirstResponder: Bool { true }
}
