import AppKit
import ApplicationServices

/// Reel's hotkeys while the mouse is over the player — even when another app is active.
///
/// macOS only delivers key presses to the active app, so this uses an event tap (needs the Accessibility
/// permission). It steps in only when ALL of these hold: Reel isn't the active app, the pointer is over
/// Reel's window (and Reel is the top window there), and the key is one of Reel's hotkeys: a plain key
/// (⇧ allowed, except on arrows) or ⌘ with an arrow. Then Reel acts on it and swallows it, so e.g. Space doesn't also type into the
/// app you're in. Every other key passes through untouched.
final class HoverHotkeys {
    private weak var player: PlayerController?
    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private var retry: Timer?

    init(player: PlayerController) { self.player = player }

    var isActive: Bool { tap != nil }
    static var isTrusted: Bool {
        #if REEL_TESTING
        if let pretend = debugTrusted { return pretend }   // a test copy inherits the permission of whatever ran it
        #endif
        return AXIsProcessTrusted()
    }
    #if REEL_TESTING
    nonisolated(unsafe) static var debugTrusted: Bool?
    #endif

    /// Called (on the main thread) when the hook goes live after waiting for the permission.
    var onGranted: (() -> Void)?

    /// Starts now if permitted; otherwise starts as soon as the permission is granted.
    /// `eager`: the user has just been sent to Settings, so check every second instead of every three.
    func start(eager: Bool = false) {
        if debugLog { print("hover: start, trusted=\(HoverHotkeys.isTrusted)"); fflush(stdout) }
        retry?.invalidate(); retry = nil
        if install() { return }
        // not allowed yet: keep checking quietly and switch on once it is (asking is done by the setting)
        retry = Timer.scheduledTimer(withTimeInterval: eager ? 1 : 3, repeats: true) { [weak self] t in
            guard let self else { t.invalidate(); return }
            if self.install() { t.invalidate(); self.retry = nil; self.onGranted?() }
        }
    }

    /// Why the hook can't run at launch, given the setting and what macOS says.
    enum LaunchState: Equatable {
        case fine                    // off, or on and permitted
        case lostToUpdate            // on, but this is a different build from the last one that ran
        case switchedOffInSettings   // on, same build as last time: the permission was taken away by hand
    }

    /// macOS ties the Accessibility permission to the exact build of an app that isn't signed with a
    /// Developer ID, so every update leaves Reel listed and ticked in Settings but no longer permitted.
    /// `lastVersion` is the version that ran last time (nil: a version from before Reel kept track).
    static func launchState(wanted: Bool, trusted: Bool, lastVersion: String?, version: String?) -> LaunchState {
        guard wanted, !trusted else { return .fine }
        guard let version else { return .switchedOffInSettings }   // not an app bundle (a development run)
        return lastVersion == version ? .switchedOffInSettings : .lostToUpdate
    }

    /// Removes Reel's entry from Privacy & Security → Accessibility, so a box left ticked for an older
    /// build doesn't have to be removed by hand: asking again then lists Reel afresh, switched off, and
    /// one click switches it on. Needs no password. False when macOS wouldn't (e.g. Reel isn't installed).
    /// Blocks for a moment: call it off the main thread.
    static func clearStalePermission() -> Bool {
        guard let id = Bundle.main.bundleIdentifier, Bundle.main.bundleURL.pathExtension == "app" else { return false }
        let r = Subprocess.run("/usr/bin/tccutil", ["reset", "Accessibility", id], timeout: 10)
        if debugLog { print("hover: tccutil reset → \(r.ending) \(r.status)"); fflush(stdout) }
        return r.ending == .finished && r.status == 0
    }

    /// Shows the system prompt that links to Privacy & Security → Accessibility.
    func askForPermission() {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        _ = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
    }

    static func permissionTitle(afterUpdate: Bool) -> String {
        afterUpdate ? "Switch hotkeys while hovering back on?" : "One more step"
    }

    /// What the sheet says before sending the user to Settings. `cleared`: the old entry is gone, so
    /// Reel will be listed switched off and a single click is all that's left.
    static func permissionText(afterUpdate: Bool, cleared: Bool) -> String {
        let how = cleared
            ? "In System Settings → Privacy & Security → Accessibility, switch Reel on. It works again straight away."
            : "In System Settings → Privacy & Security → Accessibility, switch Reel on. If Reel is already listed there and switched on, macOS is holding a permission for an older copy: select Reel, remove it with −, then add it again with +."
        if afterUpdate {
            return "Updating Reel made macOS switch this off: it gives the permission to one exact copy of an app. " + how
        }
        return "Reel's hotkeys can work while the mouse is over it and another app is active. macOS asks you to allow that first. " + how
            + "\n\nReel only acts on its own hotkeys (Space, arrows, ⌘-arrows, F, L, M, S, V, [ ] = , .), and only while the mouse is over its window."
    }

    @discardableResult
    private func install() -> Bool {
        guard tap == nil else { return true }
        guard HoverHotkeys.isTrusted else { return false }
        let mask = CGEventMask(1 << CGEventType.keyDown.rawValue)
        let me = Unmanaged.passUnretained(self).toOpaque()
        if debugLog { print("hover: creating tap"); fflush(stdout) }
        guard let t = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
                                        eventsOfInterest: mask, callback: hoverTapCallback, userInfo: me) else {
            if debugLog { print("hover: tapCreate returned nil"); fflush(stdout) }
            return false
        }
        tap = t
        source = CFMachPortCreateRunLoopSource(nil, t, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: t, enable: true)
        if debugLog { print("hover hotkeys: active"); fflush(stdout) }
        return true
    }

    /// Turns hover hotkeys off completely (removes the event tap).
    func stop() {
        retry?.invalidate(); retry = nil
        if let tap { CGEvent.tapEnable(tap: tap, enable: false) }
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        tap = nil; source = nil
    }

    fileprivate func reenable() { if let tap { CGEvent.tapEnable(tap: tap, enable: true) } }

    /// The decision, separated out so it can be tested without a real tap.
    static func shouldHandle(keyCode: UInt16, flags: CGEventFlags, reelIsActive: Bool, pointerOverPlayer: Bool) -> Bool {
        guard !reelIsActive, pointerOverPlayer else { return false }
        if flags.contains(.maskControl) || flags.contains(.maskAlternate) { return false }
        let arrow = (123...126).contains(keyCode)
        if flags.contains(.maskCommand) { return arrow && !flags.contains(.maskShift) }   // ⌘-arrows: tracks / playlists
        if arrow && flags.contains(.maskShift) { return false }                           // ⇧-arrows stay with the other app
        return hotkeyCodes.contains(keyCode)
    }

    /// Reel's hotkeys by key position: Space, ← → ↑ ↓, Esc, F, L, M, S, V, [ ] =, , .
    static let hotkeyCodes: Set<UInt16> = [49, 123, 124, 125, 126, 53, 3, 37, 46, 1, 9, 33, 30, 24, 43, 47]

    /// Runs on the main thread (the tap's run-loop source is on the main run loop).
    fileprivate func handle(_ event: CGEvent) -> Bool {
        guard let player else { return false }
        let code = UInt16(event.getIntegerValueField(.keyboardEventKeycode))
        // REEL_DEBUG only: the tap sees every key on the Mac, so log just Reel's hotkeys pressed with the
        // pointer over Reel's window — never ordinary typing in other apps.
        if debugLog, HoverHotkeys.hotkeyCodes.contains(code), player.window.frame.contains(NSEvent.mouseLocation) {
            let pt = NSEvent.mouseLocation
            print("hover key \(code): reelActive=\(NSApp.isActive) over=\(player.isPointerOverPlayer()) inFrame=\(player.window.frame.contains(pt)) topWindow=\(NSWindow.windowNumber(at: pt, belowWindowWithWindowNumber: 0)) reelWindow=\(player.window.windowNumber) visible=\(player.window.isVisible)")
            fflush(stdout)
        }
        guard HoverHotkeys.shouldHandle(keyCode: code, flags: event.flags, reelIsActive: NSApp.isActive,
                                        pointerOverPlayer: player.isPointerOverPlayer()) else { return false }
        // letters by key position, so F / L / M work even if the event carries no characters
        let byPosition: [UInt16: String] = [3: "f", 37: "l", 46: "m", 1: "s", 9: "v", 33: "[", 30: "]", 24: "=", 43: ",", 47: "."]
        let chars = NSEvent(cgEvent: event)?.charactersIgnoringModifiers.flatMap { $0.isEmpty ? nil : $0 } ?? byPosition[code]
        let did = player.performHotkey(keyCode: code, command: event.flags.contains(.maskCommand),
                                     shift: event.flags.contains(.maskShift), chars: chars)
        if did { HoverHotkeys.handledCount += 1 }
        return did
    }
    static var handledCount = 0     // for the self-test
}

private func hoverTapCallback(proxy: CGEventTapProxy, type: CGEventType, event: CGEvent,
                              userInfo: UnsafeMutableRawPointer?) -> Unmanaged<CGEvent>? {
    guard let userInfo else { return Unmanaged.passUnretained(event) }
    let me = Unmanaged<HoverHotkeys>.fromOpaque(userInfo).takeUnretainedValue()
    switch type {
    case .tapDisabledByTimeout, .tapDisabledByUserInput:
        if debugLog { print("hover: tap was switched off by macOS (\(type == .tapDisabledByTimeout ? "timeout" : "user input")); turning it back on"); fflush(stdout) }
        me.reenable()                               // macOS switches slow taps off; turn it back on
        return Unmanaged.passUnretained(event)
    case .keyDown:
        return me.handle(event) ? nil : Unmanaged.passUnretained(event)   // nil = swallowed
    default:
        return Unmanaged.passUnretained(event)
    }
}

extension Prefs {
    /// The volume *level* you see as a percentage (0…1, perceptual — see `Loudness`).
    /// Older versions stored the raw gain under "volume"; that's converted so it sounds the same.
    /// Reel's hotkeys while the mouse is over it, even when another app is active. Off by default, but
    /// allowing Reel in Privacy & Security → Accessibility counts as turning it on (until you switch it off).
    static var hoverHotkeys: Bool {
        get { UserDefaults.standard.object(forKey: "hoverHotkeys") as? Bool ?? HoverHotkeys.isTrusted }
        set { UserDefaults.standard.set(newValue, forKey: "hoverHotkeys") }
    }
}
