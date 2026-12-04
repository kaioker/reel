import AppKit
import UniformTypeIdentifiers

/// The pieces the playlist panel is built from: rows, the list, the title field, the loose-items bar, scrolling.
final class TripleClickField: NSTextField, NSTextFieldDelegate {
    var onCommit: ((String) -> Void)?
    private var original = ""
    private(set) var editingName = false
    /// Cells in the track table let the table decide (so it can cancel a pending double-click play).
    var handlesRenameClick = true
    /// When set, a click calls this instead (the playlist title: click to see all playlists).
    var onClick: (() -> Void)?

    func configureAsLabel(size: CGFloat, weight: NSFont.Weight) {
        isEditable = false; isSelectable = false; isBordered = false; drawsBackground = false
        font = .systemFont(ofSize: size, weight: weight)
        lineBreakMode = .byTruncatingTail
        cell?.truncatesLastVisibleLine = true
        cell?.usesSingleLineMode = true
        focusRingType = .none
        delegate = self
    }
    override var mouseDownCanMoveWindow: Bool { false }

    /// A faded-out title (the playlist name and "Playlists" share a spot and cross-fade) doesn't catch clicks.
    override func hitTest(_ point: NSPoint) -> NSView? { alphaValue < 0.05 ? nil : super.hitTest(point) }

    override func mouseDown(with event: NSEvent) {
        if let onClick, !editingName { onClick(); return }
        if handlesRenameClick && event.clickCount == 2 && !editingName { beginRename(); return }
        super.mouseDown(with: event)
    }

    func beginRename() {
        guard let window else { return }
        superview?.needsLayout = true
        original = stringValue
        editingName = true
        isEditable = true; isSelectable = true
        drawsBackground = true
        backgroundColor = NSColor.black.withAlphaComponent(0.35)
        window.makeFirstResponder(self)
        currentEditor()?.selectAll(nil)
    }

    private func finish(commit: Bool) {
        guard editingName else { return }
        editingName = false
        let v = stringValue
        isEditable = false; isSelectable = false; drawsBackground = false
        if commit { onCommit?(v) } else { stringValue = original }
        window?.makeFirstResponder(window?.contentView)
    }

    func controlTextDidEndEditing(_ obj: Notification) { finish(commit: true) }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy sel: Selector) -> Bool {
        if sel == #selector(NSResponder.cancelOperation(_:)) {
            finish(commit: false); return true
        }
        if sel == #selector(NSResponder.insertNewline(_:)) {
            window?.makeFirstResponder(window?.contentView)  // triggers end editing → commit
            return true
        }
        return false
    }
}

final class TrackCell: NSTableCellView {
    let title = TripleClickField()
    let detail = NSTextField(labelWithString: "")
    let badge = NSImageView()
    let fixBtn = NSButton(title: "Fix", target: nil, action: nil)
    let loopBtn = IconButton("repeat.1", size: 12, tip: "Loop this track", target: nil, action: nil)
    var trackID: UUID?
    var playlistID: UUID?

    override init(frame: NSRect) {
        super.init(frame: frame)
        title.configureAsLabel(size: 13, weight: .medium)
        title.textColor = .white
        title.handlesRenameClick = false
        detail.font = .systemFont(ofSize: 11)
        detail.textColor = NSColor.white.withAlphaComponent(0.5)
        detail.lineBreakMode = .byTruncatingTail
        badge.imageScaling = .scaleProportionallyDown
        badge.contentTintColor = .controlAccentColor
        fixBtn.bezelStyle = .push
        fixBtn.controlSize = .small
        fixBtn.font = .systemFont(ofSize: 11, weight: .medium)
        fixBtn.toolTip = "This file isn't on this Mac — choose where it is"
        fixBtn.isHidden = true
        [title, detail, badge, fixBtn].forEach(addSubview)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        let w = bounds.width, h = bounds.height
        badge.frame = NSRect(x: 6, y: (h - 14) / 2, width: 16, height: 14)
        let right: CGFloat = fixBtn.isHidden ? 12 : 58
        fixBtn.frame = NSRect(x: w - 52, y: (h - 22) / 2, width: 46, height: 22)
        title.frame = NSRect(x: 26, y: h / 2 - 1, width: w - 26 - right, height: 18)
        detail.frame = NSRect(x: 27, y: h / 2 - 17, width: w - 27 - right, height: 15)
    }

    /// Double-click only renames when it lands on the title text.
    func titleHit(_ windowPoint: NSPoint) -> Bool {
        title.frame.insetBy(dx: 0, dy: -3).contains(convert(windowPoint, from: nil))
    }
}

final class TrackTable: NSTableView, RightClickHandling {
    var onRightClick: ((Int, NSEvent) -> Void)?
    override func rightMouseDown(with event: NSEvent) {
        let row = self.row(at: convert(event.locationInWindow, from: nil))
        if row >= 0 { onRightClick?(row, event) }
    }
    override func menu(for event: NSEvent) -> NSMenu? { nil }
    /// Drag left the list or finished (the delegate only hears about entering/dropping).
    var onDragExit: (() -> Void)?
    override func draggingExited(_ sender: NSDraggingInfo?) { super.draggingExited(sender); onDragExit?() }
    override func draggingEnded(_ sender: NSDraggingInfo) {
        // draggingEnded is optional in NSDraggingDestination and NSTableView doesn't implement it, so only pass it on
        // if it ever does: calling a missing super throws "unrecognized selector" while AppKit is finishing the drag,
        // which leaves the drag half-finished (later drops are refused) and sometimes crashes Reel.
        if NSTableView.instancesRespond(to: #selector(NSDraggingDestination.draggingEnded(_:))) { super.draggingEnded(sender) }
        onDragExit?()
    }
    var onPlay: ((Int) -> Void)?
    var onRename: ((Int, NSPoint) -> Void)?
    var onDelete: (() -> Void)?

    override var mouseDownCanMoveWindow: Bool { false }

    override func mouseDown(with event: NSEvent) {
        let row = self.row(at: convert(event.locationInWindow, from: nil))
        if event.clickCount == 2 {
            if row >= 0 { onRename?(row, event.locationInWindow) }   // double-click a title → rename
            return
        }
        let downAt = event.locationInWindow
        super.mouseDown(with: event)   // selection + drag-to-reorder tracking; returns on mouse-up
        // Single click plays — unless it turned into a drag or was a ⌘/⇧ multi-select click.
        let mods = event.modifierFlags.intersection([.command, .shift])
        guard row >= 0, mods.isEmpty, let up = NSApp.currentEvent, up.type == .leftMouseUp,
              hypot(up.locationInWindow.x - downAt.x, up.locationInWindow.y - downAt.y) < 4 else { return }
        onPlay?(row)
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 51 || event.keyCode == 117 { onDelete?(); return }
        if event.keyCode == 36, selectedRow >= 0 { onPlay?(selectedRow); return }
        super.keyDown(with: event)
    }
}

final class LooseBar: NSView {
    private let caption = NSTextField(labelWithString: "Not in a playlist")
    private let title = NSTextField(labelWithString: "")
    let button = NSButton(title: "Add", target: nil, action: nil)

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.cornerRadius = 9
        layer?.backgroundColor = NSColor.white.withAlphaComponent(0.08).cgColor
        caption.font = .systemFont(ofSize: 10, weight: .medium)
        caption.textColor = NSColor.white.withAlphaComponent(0.5)
        title.font = .systemFont(ofSize: 12, weight: .semibold)
        title.textColor = .white
        title.lineBreakMode = .byTruncatingTail
        button.controlSize = .small
        button.bezelStyle = .push
        button.font = .systemFont(ofSize: 11, weight: .medium)
        [caption, title, button].forEach(addSubview)
    }
    required init?(coder: NSCoder) { fatalError() }
    override var mouseDownCanMoveWindow: Bool { false }

    convenience init(caption c: String, buttonTitle b: String) {
        self.init(frame: .zero)
        caption.stringValue = c
        button.title = b
    }

    func set(title t: String, tip: String) {
        title.stringValue = t
        title.toolTip = t
        button.toolTip = tip
    }

    override func layout() {
        super.layout()
        button.sizeToFit()
        let bw = button.frame.width
        button.frame = NSRect(x: bounds.width - bw - 6, y: (bounds.height - button.frame.height) / 2, width: bw, height: button.frame.height)
        let tw = button.frame.minX - 10 - 6
        caption.frame = NSRect(x: 10, y: bounds.height - 18, width: tw, height: 13)
        title.frame = NSRect(x: 10, y: 6, width: tw, height: 17)
    }
}

final class RoundedRowView: NSTableRowView {
    override func drawSelection(in dirtyRect: NSRect) {
        guard selectionHighlightStyle != .none else { return }
        NSColor.white.withAlphaComponent(isEmphasized ? 0.16 : 0.1).setFill()
        NSBezierPath(roundedRect: bounds.insetBy(dx: 2, dy: 0), xRadius: 6, yRadius: 6).fill()
    }
}

/// Knob only — never draws the scroll track behind it.
/// The lists' scroll views: up/down scrolls as usual; a sideways two-finger swipe goes to `onSwipe`
/// (switching between all playlists and the shown playlist).
final class PaneScrollView: NSScrollView {
    var onSwipe: ((NSEvent) -> Bool)?
    override func scrollWheel(with event: NSEvent) {
        if onSwipe?(event) == true { return }
        super.scrollWheel(with: event)
    }
}

final class TracklessScroller: NSScroller {
    override class var isCompatibleWithOverlayScrollers: Bool { true }
    override func drawKnobSlot(in slotRect: NSRect, highlight flag: Bool) {}
}
